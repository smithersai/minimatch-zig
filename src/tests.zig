// SPDX-License-Identifier: BlueOak-1.0.0
const std = @import("std");
const mm = @import("root.zig");
const t = std.testing;
const components = [_][]const u8{ "a", "b", "*", "**", ".x", "{a,b}", "?" };
const names = [_][]const u8{ "a", "b", ".x", ".", "..", "😀", "A", "{a,b}" };

fn wildcard(name: []const u8, dot: bool) bool {
    if (name[0] != '.') return true;
    return dot and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
}

// Try all possible globstar lengths on a short list of named components.
// No splitting, compiled automata, brace expansion or shared matching code.
fn matches(pattern: []const u8, path: []const u8, opts: mm.Options) bool {
    if (pattern.len == 0) return path.len == 0;
    if (path.len == 0) return false; // a trailing /** still requires a slash
    if (pattern[0] == 3 and !opts.noglobstar) {
        for (path, 0..) |part, i| {
            if (matches(pattern[1..], path[i..], opts)) return true;
            if (!wildcard(names[part], opts.dot)) return false;
        }
        return pattern.len == 1;
    }

    const name = names[path[0]];
    const a = path[0] == 0 or (opts.nocase and path[0] == 6);
    const accepted = switch (pattern[0]) {
        0 => a,
        1 => path[0] == 1,
        2, 3 => wildcard(name, opts.dot),
        4 => path[0] == 2,
        5 => if (opts.nobrace) path[0] == 7 else a or path[0] == 1,
        6 => wildcard(name, opts.dot) and (name.len == 1 or path[0] == 5),
        else => unreachable,
    };
    return accepted and matches(pattern[1..], path[1..], opts);
}

fn render(writer: *std.Io.Writer, parts: []const u8, words: []const []const u8) !void {
    for (parts, 0..) |part, i| {
        if (i != 0) try writer.writeByte('/');
        try writer.writeAll(words[part]);
    }
}

fn check(pattern: []const u8, path: []const u8, opts: mm.Options, negate: bool) !void {
    var p: [64]u8 = undefined;
    var s: [64]u8 = undefined;
    var source = std.Io.Writer.fixed(&p);
    var file = std.Io.Writer.fixed(&s);
    if (negate) try source.writeAll("!!!");
    try render(&source, pattern, &components);
    try render(&file, path, &names);
    const expected = matches(pattern, path, opts) != negate;
    var storage: [131072]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&storage, t.allocator);
    const a = backing.allocator();
    try t.expectEqual(expected, try mm.minimatch(a, file.buffered(), source.buffered(), opts));
    backing = .init(&storage, t.allocator);
    var matcher = try mm.Matcher.init(a, source.buffered(), opts);
    defer matcher.deinit();
    @memset(&p, 0);
    try t.expectEqual(expected, try matcher.matches(a, file.buffered()));
}

test "all component pairs over short paths with and without dot files" {
    for (0..components.len) |i| {
        for (0..components.len) |j| {
            for (1..585) |word| {
                var path: [3]u8 = undefined;
                var len: usize = 0;
                var n = word;
                while (n != 0) : (n = (n - 1) / names.len) {
                    path[len] = @intCast((n - 1) % names.len);
                    len += 1;
                }
                for ([_]bool{ false, true }) |dot| {
                    try check(&.{ @intCast(i), @intCast(j) }, path[0..len], .{ .dot = dot }, false);
                }
            }
        }
    }
}

test "longest generated brace product includes all 64 alternatives" {
    const alternatives = [_]u8{ 5, 5, 5, 5, 5, 5 };
    try check(&alternatives, &.{ 1, 1, 1, 1, 1, 1 }, .{ .nocase = true }, false);
    try check(&alternatives, &.{ 0, 6, 6, 0, 6, 0 }, .{ .nocase = true }, true);
    try check(&alternatives, &.{ 7, 7, 7, 7, 7, 7 }, .{ .nobrace = true }, false);
}

fn fuzzPaths(_: void, smith: *t.Smith) !void {
    var p: [6]u8 = undefined;
    var s: [8]u8 = undefined;
    const pattern = p[0 .. 1 + smith.index(p.len)];
    const path = s[0 .. 1 + smith.index(s.len)];
    for (pattern) |*part| part.* = @intCast(smith.index(components.len));
    for (path) |*part| part.* = @intCast(smith.index(names.len));
    const opts: mm.Options = .{
        .dot = smith.value(bool),
        .nocase = smith.value(bool),
        .noglobstar = smith.value(bool),
        .nobrace = smith.value(bool),
    };
    try check(pattern, path, opts, smith.value(bool));
}

test "fuzz path selection against recursive globstar partitions" {
    try t.fuzz({}, fuzzPaths, .{});
}
