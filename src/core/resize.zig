//! Images at another size, filtered in float as mips are. Smaller averages the area each texel covers, larger is bicubic.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Dimensions = @import("Dimensions.zig");
const mips = @import("mips.zig");
const RawImageData = @import("raw_image_data.zig").RawImageData;
const RGBA32F = @import("../pixel_formats.zig").RGBA32F;

const Raw = RawImageData(RGBA32F);

/// `image` at `dimensions`, which can't have a 0. Ignores `options`' levels and alpha cutoff. Free it with `deinit`.
pub fn resize(allocator: Allocator, comptime PixelFormat: type, image: *const RawImageData(PixelFormat), dimensions: Dimensions, options: mips.Options) !*RawImageData(PixelFormat) {
    std.debug.assert(dimensions.width > 0 and dimensions.height > 0 and dimensions.depth > 0);
    var at = try image.convertTo(allocator, RGBA32F);
    defer at.deinit();
    for (at.data) |*t| t.* = mips.toWorking(t.*, options);
    inline for (.{ "width", "height", "depth" }) |axis| {
        if (@field(at.dimensions, axis) != @field(dimensions, axis)) {
            const next = try along(allocator, at, axis, @field(dimensions, axis));
            at.deinit();
            at = next;
        }
    }
    for (at.data) |*t| t.* = mips.fromWorking(t.*, options);
    if (options.bleed and options.normals == .none) try mips.bleedFloat(allocator, at, .{});
    return at.convertTo(allocator, PixelFormat);
}

/// A source texel, and how much of an output one it is.
const Tap = struct { at: u32, weight: f32 };

/// `from` with one axis `to` texels long.
fn along(allocator: Allocator, from: *const Raw, comptime axis: []const u8, to: u32) !*Raw {
    const n = @field(from.dimensions, axis);
    var dims = from.dimensions;
    @field(dims, axis) = to;
    const out = try Raw.init(allocator, dims);
    errdefer out.deinit();

    // Texels between neighbours on the axis, and rows of them
    const step: usize = if (axis[0] == 'w') 1 else if (axis[0] == 'h') dims.width else @as(usize, dims.width) * dims.height;
    const rows = from.data.len / (step * n);
    var taps: std.ArrayList(Tap) = .empty;
    defer taps.deinit(allocator);
    for (0..to) |i| {
        taps.clearRetainingCapacity();
        if (to < n) try cover(allocator, &taps, i, n, to) else try cubic(allocator, &taps, i, n, to);
        for (0..rows) |row| for (0..step) |s| {
            var sum: @Vector(4, f32) = @splat(0);
            var least: @Vector(4, f32) = @splat(std.math.floatMax(f32));
            var most: @Vector(4, f32) = @splat(-std.math.floatMax(f32));
            for (taps.items) |tap| {
                const t = from.data[(row * n + tap.at) * step + s];
                const v: @Vector(4, f32) = .{ t.r, t.g, t.b, t.a };
                sum += v * @as(@Vector(4, f32), @splat(tap.weight));
                least = @min(least, v);
                most = @max(most, v);
            }
            // Cubic overshoots, which rings and takes alpha out of range
            const c = @min(@max(sum, least), most);
            out.data[(row * to + i) * step + s] = .{ .r = c[0], .g = c[1], .b = c[2], .a = c[3] };
        };
    }
    return out;
}

/// All that `i` covers, by how much of each.
fn cover(allocator: Allocator, taps: *std.ArrayList(Tap), i: usize, from: u32, to: u32) !void {
    const scale = @as(f64, @floatFromInt(from)) / @as(f64, @floatFromInt(to));
    const start = @as(f64, @floatFromInt(i)) * scale;
    const end = start + scale;
    var s: u32 = @intFromFloat(@floor(start));
    while (s < from and @as(f64, @floatFromInt(s)) < end) : (s += 1) {
        const here: f64 = @floatFromInt(s);
        const covered = @min(end, here + 1) - @max(start, here);
        if (covered > 0) try taps.append(allocator, .{ .at = s, .weight = @floatCast(covered / scale) });
    }
}

/// Catmull-Rom through the four around `i`'s middle.
fn cubic(allocator: Allocator, taps: *std.ArrayList(Tap), i: usize, from: u32, to: u32) !void {
    const middle = (@as(f64, @floatFromInt(i)) + 0.5) * @as(f64, @floatFromInt(from)) / @as(f64, @floatFromInt(to)) - 0.5;
    const first = @floor(middle);
    const t: f32 = @floatCast(middle - first);
    const weights = [4]f32{
        ((-0.5 * t + 1) * t - 0.5) * t,
        (1.5 * t - 2.5) * t * t + 1,
        ((-1.5 * t + 2) * t + 0.5) * t,
        (0.5 * t - 0.5) * t * t,
    };
    for (weights, 0..) |weight, k| {
        const s = @as(i64, @intFromFloat(first)) + @as(i64, @intCast(k)) - 1;
        if (weight != 0) try taps.append(allocator, .{ .at = @intCast(std.math.clamp(s, 0, from - 1)), .weight = weight });
    }
}

const tests = struct {
    const testing = std.testing;
    const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

    test "a flat colour stays as it is at any size" {
        const image = try RawImageData(RGBA8U).init(testing.allocator, .{ .width = 5, .height = 3 });
        defer image.deinit();
        @memset(image.data, .{ .r = 200, .g = 10, .b = 90, .a = 130 });
        for ([_]Dimensions{ .{ .width = 1, .height = 1 }, .{ .width = 13, .height = 2 }, .{ .width = 5, .height = 3 }, .{ .width = 2, .height = 17, .depth = 2 } }) |dims| {
            const out = try resize(testing.allocator, RGBA8U, image, dims, .{ .srgb = true });
            defer out.deinit();
            try testing.expectEqual(dims, out.dimensions);
            for (out.data) |t| try testing.expectEqual(image.data[0], t);
        }
    }

    test "half the size is the first mip" {
        const image = try RawImageData(RGBA8U).init(testing.allocator, .{ .width = 8, .height = 6 });
        defer image.deinit();
        for (image.data, 0..) |*t, i| t.* = .{ .r = @truncate(i * 37), .g = @truncate(i * 11), .b = @truncate(i * 5), .a = if (i % 3 == 0) 0 else 255 };
        const chain = try mips.generate(testing.allocator, RGBA8U, image, .{ .srgb = true, .max_levels = 1 });
        defer chain.deinit();
        const out = try resize(testing.allocator, RGBA8U, image, .{ .width = 4, .height = 3 }, .{ .srgb = true });
        defer out.deinit();
        for (chain.levels[0].data, out.data) |a, b| inline for (.{ "r", "g", "b", "a" }) |c| {
            try testing.expect(@abs(@as(i16, @field(a, c)) - @field(b, c)) <= 1);
        };
    }

    test "larger is smooth, keeps to the range there was, and doesn't darken at clear edges" {
        const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 4, .height = 1 });
        defer image.deinit();
        for (image.data, 0..) |*t, i| t.* = if (i < 2) .{ .r = 1, .a = 1 } else .{ .a = 0 };
        const out = try resize(testing.allocator, RGBA32F, image, .{ .width = 16, .height = 1 }, .{});
        defer out.deinit();
        var before: f32 = 1;
        for (out.data, 0..) |t, i| {
            try testing.expect(t.a >= 0 and t.a <= before);
            before = t.a;
            if (i < 11) try testing.expectApproxEqAbs(1, t.r, 1e-5);
        }
        try testing.expect(out.data[7].a > 0.5 and out.data[8].a < 0.5);
    }
};

test {
    _ = tests;
}
