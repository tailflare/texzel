//! Parts of a surface, copied in their own format without decoding.
const Dimensions = @import("Dimensions.zig");
const Format = @import("format.zig").Format;

/// In texels, from the surface's top left.
pub const Region = struct { x: u32, y: u32, width: u32, height: u32 };

pub const Error = error{
    /// It doesn't start and end on block edges, or the surface's.
    Unaligned,

    /// It's empty, or goes past the surface.
    Outside,

    /// The bytes aren't as many as their size takes.
    WrongSize,
};

/// Whether `region` of a surface of `dimensions` can be copied without decoding.
pub fn fitsBlocks(format: Format, dimensions: Dimensions, region: Region) bool {
    const b = format.block() orelse return false;
    return region.x % b.width == 0 and region.y % b.height == 0 and
        (region.width % b.width == 0 or region.x + region.width == dimensions.width) and
        (region.height % b.height == 0 or region.y + region.height == dimensions.height);
}

/// Bytes `region` takes on its own.
pub fn size(format: Format, region: Region) usize {
    return format.imageSize(.{ .width = region.width, .height = region.height });
}

/// Copies `region` of `from`, one 2D surface of `dimensions`, into `into`, which is `size` long.
pub fn copy(format: Format, dimensions: Dimensions, from: []const u8, region: Region, into: []u8) Error!void {
    if (region.width == 0 or region.height == 0 or region.x >= dimensions.width or region.y >= dimensions.height or
        region.width > dimensions.width - region.x or region.height > dimensions.height - region.y) return error.Outside;
    if (!fitsBlocks(format, dimensions, region)) return error.Unaligned;
    // Named, as it fits
    const b = format.block().?;
    const all = format.pitch(.{ .width = dimensions.width, .height = dimensions.height });
    const part = format.pitch(.{ .width = region.width, .height = region.height });
    if (from.len != all.row * all.rows or into.len != part.row * part.rows) return error.WrongSize;
    const skip = @as(usize, region.x / b.width) * b.bytes;
    const top: usize = region.y / b.height;
    for (0..part.rows) |r| @memcpy(into[r * part.row ..][0..part.row], from[(top + r) * all.row + skip ..][0..part.row]);
}

const tests = struct {
    const std = @import("std");

    const testing = std.testing;

    test "a region is copied by its blocks, when it's on their edges" {
        var texels: [4 * 3]u32 = undefined;
        for (&texels, 0..) |*t, i| t.* = @intCast(i);
        const dims: Dimensions = .{ .width = 4, .height = 3 };
        var three: [3]u32 = undefined;
        try copy(.r8g8b8a8_unorm, dims, std.mem.sliceAsBytes(&texels), .{ .x = 1, .y = 1, .width = 3, .height = 1 }, std.mem.sliceAsBytes(&three));
        try testing.expectEqualSlices(u32, &.{ 5, 6, 7 }, &three);
        try testing.expectError(error.Outside, copy(.r8g8b8a8_unorm, dims, std.mem.sliceAsBytes(&texels), .{ .x = 4, .y = 0, .width = 1, .height = 1 }, std.mem.sliceAsBytes(three[0..1])));

        // Two by one blocks of 8 bytes, 6 texels wide so the last block is cut
        var blocks: [16]u8 = undefined;
        for (&blocks, 0..) |*b, i| b.* = @intCast(i);
        const bc: Dimensions = .{ .width = 6, .height = 4 };
        var one: [8]u8 = undefined;
        try testing.expect(fitsBlocks(.bc1_rgba_unorm, bc, .{ .x = 4, .y = 0, .width = 2, .height = 4 }));
        try copy(.bc1_rgba_unorm, bc, &blocks, .{ .x = 4, .y = 0, .width = 2, .height = 4 }, &one);
        try testing.expectEqualSlices(u8, blocks[8..], &one);
        try testing.expectEqual(8, size(.bc1_rgba_unorm, .{ .x = 4, .y = 0, .width = 2, .height = 4 }));
        try testing.expectError(error.Unaligned, copy(.bc1_rgba_unorm, bc, &blocks, .{ .x = 1, .y = 0, .width = 2, .height = 2 }, &one));
    }
};

test {
    _ = tests;
}
