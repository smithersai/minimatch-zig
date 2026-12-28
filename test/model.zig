const std = @import("std");
const mm = @import("minimatch");
const t = std.testing;

fn boolean(word: []const u8) !bool {
    if (std.mem.eql(u8, word, "true")) return true;
    if (std.mem.eql(u8, word, "false")) return false;
    return error.InvalidBoolean;
}

test "compiled paths agree with the verified globstar recurrence" {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("model_cases"), '\n');
    var count: usize = 0;
    var storage: [16384]u8 = undefined;
    while (lines.next()) |line| {
        errdefer std.debug.print("globstar case: {s}\n", .{line});
        var parts = std.mem.splitScalar(u8, line, '\t');
        const pattern = parts.next() orelse return error.MissingPattern;
        const path = parts.next() orelse return error.MissingPath;
        const dot = try boolean(parts.next() orelse return error.MissingOption);
        const expected = try boolean(parts.next() orelse return error.MissingAnswer);
        try t.expect(parts.next() == null);
        var fixed = std.heap.FixedBufferAllocator.init(&storage);
        try t.expectEqual(expected, try mm.minimatch(fixed.allocator(), path, pattern, .{ .dot = dot }));
        count += 1;
    }
    try t.expectEqual((6 + 36 + 216 + 1296) * 8 * 2, count);
}
