// SPDX-License-Identifier: BlueOak-1.0.0
//! POSIX path selection for Smithers build tools. No filesystem traversal.
const std = @import("std");
const glob = @import("glob");
const braces = @import("brace_expansion");
const Allocator = std.mem.Allocator;
const Text = []const u8;
const eq = std.mem.eql;

pub const ExpansionLimits = braces.Limits;

pub const Options = struct {
    /// Reject a partial brace expansion under these bounds. Null preserves
    /// the reference behavior of keeping a bounded list of alternatives.
    strict_brace_limits: ?ExpansionLimits = null,
    dot: bool = false,
    match_base: bool = false,
    nocase: bool = false,
    noext: bool = false,
    nobrace: bool = false,
    noglobstar: bool = false,
    nonegate: bool = false,
    nocomment: bool = false,
    windows_paths_no_escape: bool = false,
    max_cells: usize = 4 * 1024 * 1024,
};

/// Escape a literal name. Enable magical_braces to quote braces as well.
pub fn escape(a: Allocator, name: Text, magical_braces: bool) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(a);
    for (name, 0..) |c, i| {
        const quote = switch (c) {
            '!', '#' => i == 0,
            '{', '}' => magical_braces,
            '?', '*', '(', ')', '[', ']', '\\' => true,
            else => false,
        };
        if (quote) try output.append(a, '\\');
        try output.append(a, c);
    }
    return output.toOwnedSlice(a);
}

/// Write an escaped pattern using bracket classes. Backslashes in the name
/// are kept as path separators when windows_paths_no_escape is enabled.
pub fn escapeBrackets(a: Allocator, name: Text, magical_braces: bool) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(a);
    for (name, 0..) |c, i| {
        const quote = switch (c) {
            '!', '#' => i == 0,
            '{', '}' => magical_braces,
            '?', '*', '(', ')', '[', ']' => true,
            else => false,
        };
        if (!quote) {
            try output.append(a, c);
        } else if (c == '!') {
            try output.appendSlice(a, "@(!)");
        } else try output.appendSlice(a, &.{ '[', c, ']' });
    }
    return output.toOwnedSlice(a);
}

fn hasBraces(pattern: Text) bool {
    var open = false;
    for (pattern, 0..) |c, i| switch (c) {
        '{' => open = true,
        '}' => if (open) return true,
        '\n', '\r' => open = false,
        0xe2 => if (std.mem.startsWith(u8, pattern[i..], "\u{2028}") or
            std.mem.startsWith(u8, pattern[i..], "\u{2029}"))
        {
            open = false;
        },
        else => {},
    };
    return false;
}

/// Expand alternatives while preserving the quoting needed by later
/// path matching. The result owns every item. Call deinit once.
pub fn braceExpand(a: Allocator, pattern: Text, options: Options) !braces.Expansion {
    try validate(pattern);
    if (options.nobrace or !hasBraces(pattern)) {
        const items = try a.alloc(Text, 1);
        errdefer a.free(items);
        items[0] = try a.dupe(u8, pattern);
        return .{ .allocator = a, .items = items };
    }
    var quoted: std.ArrayList(u8) = .empty;
    defer quoted.deinit(a);
    var i: usize = 0;
    while (i < pattern.len) : (i += 1) {
        // A literal backslash must survive both expansion and glob parsing.
        if (std.mem.startsWith(u8, pattern[i..], "\\\\")) {
            try quoted.appendSlice(a, "\\\\\\\\");
            i += 1;
        } else {
            const c = pattern[i];
            if (options.windows_paths_no_escape and (c == '{' or c == '}') and
                i > 0 and pattern[i - 1] == '[' and i + 1 < pattern.len and pattern[i + 1] == ']')
                try quoted.append(a, '\\');
            try quoted.append(a, c);
        }
    }
    if (options.strict_brace_limits) |limits| return braces.expandStrict(a, quoted.items, limits);
    return braces.expand(a, quoted.items, .{});
}

fn validate(pattern: Text) !void {
    if (pattern.len > 65536) return error.PatternTooLong;
    if (!std.unicode.utf8ValidateSlice(pattern)) return error.InvalidUtf8;
}

/// The Linux reference reduces a segment to a string before applying dot
/// restrictions if there is no wildcard or case-folding work left.
fn literalPart(a: Allocator, part: Text, options: Options) !?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    var i: usize = 0;
    while (i < part.len) : (i += 1) {
        var c = part[i];
        switch (c) {
            '*', '?' => return null,
            '@', '!', '+' => if (!options.noext and i + 1 < part.len and part[i + 1] == '(') return null,
            '\\' => if (i + 1 < part.len) {
                i += 1;
                c = part[i];
            },
            '[' => {
                if (i + 2 >= part.len or part[i + 2] != ']') return null;
                c = part[i + 1];
                if (c == '!' or c == '^' or c == '\\' or c == ']') return null;
                i += 2;
            },
            else => {},
        }
        if (options.nocase and (std.ascii.isAlphabetic(c) or c > 127)) return null;
        try out.append(a, c);
    }
    return try out.toOwnedSlice(a);
}

const Segment = union(enum) {
    empty,
    globstar,
    pattern: glob.Matcher,
    literal: []u8,

    fn deinit(self: *Segment, a: Allocator) void {
        if (self.* == .literal) a.free(self.literal);
        if (self.* == .pattern) self.pattern.deinit();
    }
};

const Path = struct {
    segments: []Segment,

    fn deinit(self: *Path, a: Allocator) void {
        for (self.segments) |*s| s.deinit(a);
        a.free(self.segments);
    }

    fn compile(a: Allocator, pattern: Text, options: Options) !Path {
        const parts = try split(a, pattern, if (options.noglobstar) .single_star else .pattern);
        defer a.free(parts);
        var compiled: std.ArrayList(Segment) = .empty;
        errdefer {
            for (compiled.items) |*s| s.deinit(a);
            compiled.deinit(a);
        }
        try compiled.ensureTotalCapacity(a, parts.len);
        for (parts) |part| {
            if (part.len == 0) {
                compiled.appendAssumeCapacity(.empty);
            } else if (eq(u8, part, "**")) {
                if (compiled.getLastOrNull()) |s| if (s == .globstar) continue;
                compiled.appendAssumeCapacity(.globstar);
            } else if (try literalPart(a, part, options)) |literal| {
                compiled.appendAssumeCapacity(.{ .literal = literal });
            } else {
                const m = try glob.Matcher.init(a, part, .{ .dot = options.dot, .noext = options.noext, .nocase = options.nocase });
                compiled.appendAssumeCapacity(.{ .pattern = m });
            }
        }
        return .{ .segments = try compiled.toOwnedSlice(a) };
    }

    fn accepts(self: Path, a: Allocator, parts: []const Text, dot: bool, budget: *usize) !bool {
        const width = parts.len + 1;
        if (self.segments.len > budget.* / width) return error.MatchLimit;
        budget.* -= width * self.segments.len;
        // reachable[k] means that the pattern prefix consumed k path parts.
        // Ordinary parts advance in reverse. A globstar propagates forward
        // over every admissible component without recursive backtracking.
        const reachable = try a.alloc(bool, width);
        defer a.free(reachable);
        @memset(reachable, false);
        reachable[0] = true;
        for (self.segments) |*s| {
            if (s.* == .globstar) {
                reachable[parts.len] = false;
                for (parts, 0..) |part, i| {
                    if (!reachable[i]) continue;
                    if (eq(u8, part, ".") or eq(u8, part, "..")) continue;
                    if (!dot and part.len > 0 and part[0] == '.') continue;
                    reachable[i + 1] = true;
                }
            } else {
                var i = parts.len;
                while (i > 0) {
                    i -= 1;
                    reachable[i + 1] = reachable[i] and switch (s.*) {
                        .empty => parts[i].len == 0,
                        .literal => |lit| eq(u8, lit, parts[i]),
                        .pattern => |*m| parts[i].len != 0 and try m.matchesUnchecked(a, parts[i]),
                        .globstar => unreachable,
                    };
                }
                reachable[0] = false;
            }
        }
        return reachable[parts.len] or (parts.len > 0 and parts[parts.len - 1].len == 0 and reachable[parts.len - 1]);
    }
};

const SplitMode = enum { file, pattern, single_star };

fn split(a: Allocator, text: Text, mode: SplitMode) ![]Text {
    var parts: std.ArrayList(Text) = .empty;
    defer parts.deinit(a);
    var i: usize = 0;
    while (true) {
        const end = std.mem.findScalarPos(u8, text, i, '/') orelse text.len;
        // A disabled globstar is a single segment before parent resolution.
        // File names are always literal, even when the name is "**".
        const raw = text[i..end];
        const p = if (mode == .single_star and eq(u8, raw, "**")) "*" else raw;
        const before = parts.getLastOrNull() orelse "";
        if (mode != .file and eq(u8, p, "..") and before.len > 0 and !eq(u8, before, "..") and !eq(u8, before, ".") and !eq(u8, before, "**")) {
            _ = parts.pop();
        } else try parts.append(a, p);
        if (end == text.len) break;
        i = end + 1;
        while (i < text.len and text[i] == '/') i += 1;
    }
    // A fully cancelled pattern still matches the empty path component.
    if (parts.items.len == 0) try parts.append(a, "");
    return parts.toOwnedSlice(a);
}

pub const Matcher = struct {
    allocator: Allocator,
    options: Options,
    paths: std.ArrayList(Path) = .empty,
    negated: bool = false,
    empty: bool = false,

    /// Compile once and use across paths. No references to pattern are retained.
    pub fn init(a: Allocator, pattern: Text, options: Options) !Matcher {
        try validate(pattern);
        var m: Matcher = .{ .allocator = a, .options = options, .empty = pattern.len == 0 };
        errdefer m.deinit();
        if (m.empty or (!options.nocomment and pattern[0] == '#')) return m;
        const normalized = if (options.windows_paths_no_escape) try a.dupe(u8, pattern) else null;
        defer if (normalized) |buf| a.free(buf);
        if (normalized) |buf| for (buf) |*c| {
            if (c.* == '\\') c.* = '/';
        };
        var p: Text = normalized orelse pattern;
        if (!options.nonegate) {
            while (p.len > 0 and p[0] == '!') {
                m.negated = !m.negated;
                p = p[1..];
            }
        }
        if (!options.nobrace and hasBraces(p)) {
            var expanded = try braceExpand(a, p, options);
            defer expanded.deinit();
            for (expanded.items) |item| try m.add(item);
        } else try m.add(p);
        return m;
    }
    fn add(self: *Matcher, p: Text) !void {
        try self.paths.ensureUnusedCapacity(self.allocator, 1);
        self.paths.appendAssumeCapacity(try Path.compile(self.allocator, p, self.options));
    }
    pub fn deinit(self: *Matcher) void {
        for (self.paths.items) |*p| p.deinit(self.allocator);
        self.paths.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn matches(self: *const Matcher, scratch: Allocator, file: Text) !bool {
        if (!std.unicode.utf8ValidateSlice(file)) return error.InvalidUtf8;
        if (self.empty) return file.len == 0;
        const parts = try split(scratch, file, .file);
        defer scratch.free(parts);
        var base = parts.len;
        while (base > 1 and parts[base - 1].len == 0) base -= 1;
        var budget = self.options.max_cells;
        for (self.paths.items) |path| {
            const target = if (self.options.match_base and path.segments.len == 1) parts[base - 1 .. base] else parts;
            if (try path.accepts(scratch, target, self.options.dot, &budget)) return !self.negated;
        }
        return self.negated;
    }
};

/// One-shot match. For repeated checks use Matcher.init instead.
pub fn minimatch(a: Allocator, file: Text, pattern: Text, options: Options) !bool {
    var m = try Matcher.init(a, pattern, options);
    defer m.deinit();
    return m.matches(a, file);
}

const t = std.testing;
test "build inputs include nested and top-level modules" {
    var m = try Matcher.init(t.allocator, "src/**/+(a|b).{ts,zig}", .{ .dot = true });
    defer m.deinit();
    try t.expect(try m.matches(t.allocator, "src/a.ts"));
    try t.expect(try m.matches(t.allocator, "src/.cache/abb.zig"));
    try t.expect(!try m.matches(t.allocator, "src/../b.ts"));
    try t.expect(!try m.matches(t.allocator, "src/b.tsx"));
}

test "literal review names preserve brackets and leading negation" {
    for ([_]Text{ "src/a[1].ts", "docs/a[1].md", "#readme", "!important", "a(abc)", "{x,y}" }) |name| {
        const pattern = try escape(t.allocator, name, true);
        defer t.allocator.free(pattern);
        try t.expect(try minimatch(t.allocator, name, pattern, .{}));
    }
    try t.expect(!try minimatch(t.allocator, "src/a1.ts", "src/a\\[1\\].ts", .{}));
}

test "escaping preserves parent components but matching simplifies only the pattern" {
    const name = "a/../b";
    for ([_]Options{ .{}, .{ .windows_paths_no_escape = true } }) |options| {
        const pattern = if (options.windows_paths_no_escape)
            try escapeBrackets(t.allocator, name, true)
        else
            try escape(t.allocator, name, true);
        defer t.allocator.free(pattern);
        try t.expectEqualStrings(name, pattern);
        try t.expect(!try minimatch(t.allocator, name, pattern, options));
        try t.expect(try minimatch(t.allocator, "b", pattern, options));
    }
}

test "parent resolution follows the globstar option and precedes basename selection" {
    const a = t.allocator;
    const one: Options = .{ .noglobstar = true };
    const pattern = "a/**/../x";
    var m = try Matcher.init(a, pattern, one);
    defer m.deinit();
    for ([_]Text{ "a/x", "a/q/../x", "a/q/x", "a/../x" }, [_]bool{ true, false, false, false }) |file, expected| {
        try t.expectEqual(expected, try m.matches(a, file));
        try t.expectEqual(expected, try minimatch(a, file, pattern, one));
    }
    try t.expect(!try minimatch(a, "a/x", pattern, .{}));
    try t.expect(try minimatch(a, "a/q/../x", pattern, .{}));
    try t.expect(try minimatch(a, "a/q/x", "a/**/**/../x", one));
    try t.expect(!try minimatch(a, "a/x", "a/**/**/../x", one));
    try t.expect(try minimatch(a, "pkg/x", "**/../x", .{ .noglobstar = true, .match_base = true }));
    try t.expect(!try minimatch(a, "pkg/x", "**/../x", one));
    try t.expect(try minimatch(a, "**", "\\*\\*", one));
}

test "cancelling all pattern parts leaves one empty component" {
    for ([_]Text{ "a/..", "a/../b/..", "**/.." }) |pattern| {
        for ([_]Text{ "", "/", "a", ".", "a/.." }, [_]bool{ true, true, false, false, false }) |file, expected| {
            try t.expectEqual(expected, try minimatch(t.allocator, file, pattern, .{ .noglobstar = true }));
        }
    }
    try t.expect(try minimatch(t.allocator, "/", "a/..", .{}));
    try t.expect(!try minimatch(t.allocator, "/", "", .{}));
}

test "basename selection, comments and negation" {
    try t.expect(try minimatch(t.allocator, "pkg/sub/test.ts", "*.ts", .{ .match_base = true }));
    try t.expect(!try minimatch(t.allocator, "pkg/test.ts", "*.ts", .{}));
    try t.expect(!try minimatch(t.allocator, "#test", "#test", .{}));
    try t.expect(try minimatch(t.allocator, "a", "!!a", .{}));
    try t.expect(!try minimatch(t.allocator, "a", "!a", .{}));
}

test "require all brace choices before matching even the first one" {
    const a = t.allocator;
    const pattern = "{src,lib}/A{1..2}.sol";
    const small: Options = .{ .strict_brace_limits = .{ .max_results = 3 } };
    try t.expectError(error.ExpansionLimit, braceExpand(a, pattern, small));
    try t.expectError(error.ExpansionLimit, Matcher.init(a, pattern, small));
    try t.expectError(error.ExpansionLimit, minimatch(a, "src/A1.sol", pattern, small));
    try t.expect(try minimatch(a, "lib/A2.sol", pattern, .{ .strict_brace_limits = .{ .max_results = 4 } }));
    try t.expect(try minimatch(a, "src/A1.sol", pattern, .{}));
}

test "strict expansion respects byte limits and the nobrace option" {
    const a = t.allocator;
    const limits: ExpansionLimits = .{ .max_bytes = 2 };
    try t.expectError(error.ExpansionLimit, minimatch(a, "a", "{a,bc}", .{ .strict_brace_limits = limits }));
    try t.expect(try minimatch(a, "{a,bc}", "{a,bc}", .{ .strict_brace_limits = limits, .nobrace = true }));
    try t.expect(try minimatch(a, "file", "file", .{ .strict_brace_limits = limits }));
}

test "work limit and invalid input are distinct from mismatches" {
    try t.expectError(error.MatchLimit, minimatch(t.allocator, "a/b", "**/b", .{ .max_cells = 1 }));
    try t.expectError(error.InvalidUtf8, minimatch(t.allocator, "\xff", "**", .{}));
}

fn exercise(a: Allocator) !void {
    var m = try Matcher.init(a, "src/**/{a,b}[1-4].ts", .{});
    defer m.deinit();
    try t.expect(try m.matches(a, "src/build/b4.ts"));
}

test "cleanup after allocation failures during compilation and matching" {
    try t.checkAllAllocationFailures(t.allocator, exercise, .{});
}

test "leading singleton dot class becomes literal only on literal paths" {
    try t.expect(try minimatch(t.allocator, ".x", "[.]x", .{}));
    try t.expect(!try minimatch(t.allocator, ".x", "[.]x", .{ .nocase = true }));
}

test "preserve a quoted backslash beside braces through both parsers" {
    const path = "src/{x,y}\\file.ts";
    const escaped = try escape(t.allocator, path, true);
    defer t.allocator.free(escaped);
    try t.expect(try minimatch(t.allocator, path, escaped, .{}));
    var alternatives = try braceExpand(t.allocator, "dir/{one,two}\\\\a", .{});
    defer alternatives.deinit();
    try t.expectEqualStrings("dir/one\\\\a", alternatives.items[0]);
    try t.expectEqualStrings("dir/two\\\\a", alternatives.items[1]);
    var empty = try braceExpand(t.allocator, "", .{});
    defer empty.deinit();
    try t.expectEqualDeep(@as([]const Text, &.{""}), empty.items);
}

test "bracket escaping for review paths and backslash separators" {
    const options: Options = .{ .windows_paths_no_escape = true, .dot = true };
    for ([_]struct { Text, Text }{
        .{ "src/file[1].ts", "src/file[[]1[]].ts" },
        .{ "src/{a,b}.ts", "src/[{]a,b[}].ts" },
        .{ "!index.ts", "@(!)index.ts" },
        .{ "#file.md", "[#]file.md" },
        .{ "a*.ts", "a[*].ts" },
    }) |row| {
        const pattern = try escapeBrackets(t.allocator, row[0], true);
        defer t.allocator.free(pattern);
        try t.expectEqualStrings(row[1], pattern);
        try t.expect(try minimatch(t.allocator, row[0], pattern, options));
    }
    try t.expect(try minimatch(t.allocator, "src/a.ts", "src\\*.ts", options));
}

test "bracket escaping a leading exclamation mark requires extglobs" {
    const name = "!index.ts";
    const pattern = try escapeBrackets(t.allocator, name, true);
    defer t.allocator.free(pattern);
    try t.expectEqualStrings("@(!)index.ts", pattern);
    try t.expect(try minimatch(t.allocator, name, pattern, .{ .windows_paths_no_escape = true }));
    const noext: Options = .{ .windows_paths_no_escape = true, .noext = true };
    try t.expect(!try minimatch(t.allocator, name, pattern, noext));
    try t.expect(try minimatch(t.allocator, "@(!)index.ts", pattern, noext));
}

test "compiled ranges respect the same nesting bound as lists" {
    const deepest = comptime blk: {
        var p: Text = "{1..2}";
        for (0..63) |_| p = "{," ++ p ++ "}";
        break :blk p;
    };
    var ok = try Matcher.init(t.allocator, deepest, .{});
    defer ok.deinit();
    try t.expect(try ok.matches(t.allocator, "1"));
    try t.expect(try ok.matches(t.allocator, "2"));
    if (Matcher.init(t.allocator, "{," ++ deepest ++ "}", .{})) |m| {
        var unexpected = m;
        unexpected.deinit();
        return error.ExpectedDepthLimit;
    } else |err| try t.expectEqual(error.DepthLimit, err);
}

test "rooted and directory-only paths retain empty components after simplification" {
    try t.expect(try minimatch(t.allocator, "/pkg/", "/src/../pkg/", .{}));
    try t.expect(!try minimatch(t.allocator, "pkg/", "/src/../pkg/", .{}));
    try t.expect(!try minimatch(t.allocator, "/pkg", "/src/../pkg/", .{}));
}

test "a Unicode line break prevents a brace pair from spanning lines" {
    inline for (.{ "\u{2028}", "\u{2029}" }) |separator| {
        const pattern = "src/{a," ++ separator ++ "b}.ts";
        try t.expect(try minimatch(t.allocator, pattern, pattern, .{}));
        try t.expect(!try minimatch(t.allocator, "src/a.ts", pattern, .{}));
    }
}

test "literal brace expansion releases its slice when copying fails" {
    const Case = struct {
        fn literal(a: Allocator) !void {
            var result = try braceExpand(a, "file.txt", .{});
            defer result.deinit();
            try t.expectEqualDeep(@as([]const Text, &.{"file.txt"}), result.items);
        }
    };
    try t.checkAllAllocationFailures(t.allocator, Case.literal, .{});
}

test "cell budgets span alternatives, stop on a hit and restart per call" {
    // Three segments times four positions for each visited alternative.
    const pattern = "{a,b}/**/x";
    var matcher = try Matcher.init(t.allocator, pattern, .{ .max_cells = 23 });
    defer matcher.deinit();
    try t.expectError(error.MatchLimit, matcher.matches(t.allocator, "b/c/x"));
    try t.expect(try matcher.matches(t.allocator, "a/c/x"));
    try t.expect(try minimatch(t.allocator, "b/c/x", pattern, .{ .max_cells = 24 }));
    try t.expect(!try minimatch(t.allocator, "b/c/y", pattern, .{ .max_cells = 24 }));
    try t.expectError(error.MatchLimit, minimatch(t.allocator, "a/c/x", pattern, .{ .max_cells = 11 }));
}

test "the pattern limit is in bytes, including multibyte literals" {
    const text: [16384][4]u8 = @splat("😀".*);
    var pattern: [65537]u8 = undefined;
    @memcpy(pattern[0..65536], std.mem.asBytes(&text));
    pattern[65536] = 'x';
    try t.expect(try minimatch(t.allocator, pattern[0..65536], pattern[0..65536], .{}));
    try t.expectError(error.PatternTooLong, Matcher.init(t.allocator, &pattern, .{}));
    try t.expectError(error.PatternTooLong, braceExpand(t.allocator, &pattern, .{}));
    try t.expectError(error.InvalidUtf8, Matcher.init(t.allocator, pattern[0..65535], .{}));
}

test {
    _ = @import("tests.zig");
}
