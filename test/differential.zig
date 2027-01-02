const std = @import("std");
const mm = @import("minimatch");
const t = std.testing;
const Case = struct { pattern: []const u8, dot: bool, match_base: bool, nocase: bool, noglobstar: bool, expected: []const bool };
test "match Linux paths against the exact minimatch reference" {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("vectors.jsonl"), '\n');
    const inputs = try std.json.parseFromSlice([]const []const u8, t.allocator, lines.next().?, .{});
    defer inputs.deinit();
    try t.expectEqual(82, inputs.value.len);
    var count: usize = 0;
    var mismatch: usize = 0;
    while (lines.next()) |line| {
        const row = try std.json.parseFromSlice(Case, t.allocator, line, .{});
        defer row.deinit();
        const c = row.value;
        var m = try mm.Matcher.init(t.allocator, c.pattern, .{ .dot = c.dot, .match_base = c.match_base, .nocase = c.nocase, .noglobstar = c.noglobstar });
        defer m.deinit();
        try t.expectEqual(c.expected.len, inputs.value.len);
        for (inputs.value, c.expected) |file, expected| {
            const actual = try m.matches(t.allocator, file);
            if (actual != expected) {
                if (mismatch < 80) std.debug.print("pattern={s} file={s} dot={} base={} nocase={} noglobstar={} got={}\n", .{ c.pattern, file, c.dot, c.match_base, c.nocase, c.noglobstar, actual });
                mismatch += 1;
            }
            count += 1;
        }
    }
    try t.expectEqual(80 * 82 * 16, count);
    try t.expectEqual(0, mismatch);
}
