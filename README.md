# minimatch for Zig

Select POSIX paths using shell-style patterns. Compile once and match many names without touching the filesystem. This package builds on [brace-expansion-zig](https://github.com/smithersai/brace-expansion-zig) and [nonrecursive-glob-match-zig](https://github.com/smithersai/nonrecursive-glob-match-zig). It targets the path selection used in [Smithers build inputs](https://github.com/smithersai/smithers/blob/9ce10e71f26e415b6801dbb7e55e57c0bf99e44c/packages/smithers/build/targets/src/Input.ts) and [ownership rules](https://github.com/smithersai/smithers/blob/9ce10e71f26e415b6801dbb7e55e57c0bf99e44c/packages/smithers/build/build-cli/src/Owners.ts#L177).

## First match

Use Zig 0.17.1 on Linux. Install the ICU headers and library with `sudo apt-get install libicu-dev` on Ubuntu. A first build needs access to GitHub for the pinned Zig dependencies.

```sh
git clone https://github.com/smithersai/minimatch-zig.git
cd minimatch-zig
zig build test --summary all
```

All tests should pass. If linking fails for `icuuc`, install the development package for the target and check `pkg-config --libs icu-uc`. If a package hash fails, verify the revision and archive before updating a pin.

## Use from another checkout

Add `.minimatch = .{ .path = "../minimatch-zig" },` inside the dependencies table of your project's `build.zig.zon`. In `build.zig`, use the same target and optimization mode as the consuming executable or tests.

```zig
const dep = b.dependency("minimatch", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("minimatch", dep.module("minimatch"));
```

```zig
const std = @import("std");
const mm = @import("minimatch");

test "select sources under src, including hidden directories" {
    const a = std.testing.allocator;
    var sources = try mm.Matcher.init(a, "src/**/*.{ts,zig}", .{ .dot = true });
    defer sources.deinit();
    try std.testing.expect(try sources.matches(a, "src/app.ts"));
    try std.testing.expect(try sources.matches(a, "src/.generated/lib.zig"));
    try std.testing.expect(!try sources.matches(a, "test/app.ts"));
    try std.testing.expect(try mm.minimatch(a, "docs/README.md", "*.md", .{ .match_base = true }));
}
```

## Matching and ownership

- `Matcher.init` owns its compiled data. The source pattern can be freed after construction. Pass scratch storage to `matches`. Call `deinit` once on each successful initialization. For a single path use `minimatch(allocator, file, pattern, options)`.
- `*`, `?`, character classes and extglobs operate within a path component. A whole `**` component can consume multiple directories. Dot files require an explicit dot or `.dot = true`. A globstar never consumes `.` or `..`.
- `match_base` selects the last named component for one-component patterns. `nocase` requests case-insensitive comparison. To disable syntax, set `noext`, `nobrace`, `noglobstar`, `nonegate` or `nocomment`. A leading `#` normally comments out a pattern and each leading `!` toggles negation.
- `escape(a, name, true)` quotes a literal path including braces. Use `escapeBrackets(a, name, true)` with `windows_paths_no_escape`, where pattern backslashes are separators. Free either result with `a.free`.
- Normalize paths and use forward slashes before escaping and matching. Both helpers leave `a/../b` unchanged. The matcher simplifies that pattern to `b`, so it matches the file name `b` and fails to match `a/../b`.
- Leave extglobs enabled when using `escapeBrackets` on names starting with `!`. It turns `!index.ts` into `@(!)index.ts`, which `.noext = true` treats as literal text.
- `braceExpand` returns an owned expansion with the quoting needed for path matching. Call its `deinit` even for empty output.

## Scope and limits

The comparison target is minimatch 11.0.15 on Linux. This API omits filesystem traversal, JavaScript regular expression generation, Windows drives and UNC roots, partial matches and configurable optimization levels. No claim of full npm compatibility is made. Check your inputs before replacing an existing selector.

Invalid UTF-8 returns `error.InvalidUtf8`. Patterns are limited to 65,536 bytes. Path selection uses a row of reachable positions and a default budget of 4,194,304 cells per call across alternatives. Overruns return `error.MatchLimit`. Components have their own work limits. Brace lists and ranges share a 64-level nesting limit. Deeper inputs return `error.DepthLimit`. Expansion retains its default bounds of 100,000 results and 4,000,000 bytes per list and can truncate oversized lists. Keep expansions within those limits for complete results. Allocation failure is reported to the caller.

When a component ends in unmatched opening brackets, those brackets are literal. For example, `src/[ab][[?.ts` matches `src/a[[x.ts`. The first class selects `a` or `b` and the question mark consumes one character.

### Require complete brace expansion

For build inputs, pass `.strict_brace_limits = .{}` to reject partial lists.
For example, the following call returns `error.ExpansionLimit` even though
the first alternative matches. The full product needs four entries.

```zig
try std.testing.expectError(error.ExpansionLimit, mm.minimatch(
    std.testing.allocator,
    "src/A1.sol",
    "{src,lib}/A{1..2}.sol",
    .{ .strict_brace_limits = .{ .max_results = 3 } },
));
```

The same option works with `Matcher.init` and `braceExpand`. It applies
to expanded alternatives, including intermediate lists. Plain patterns
and `.nobrace = true` bypass expansion. Leave the option at `null` for
the existing bounded list behavior.

## Parent components and globstars

Set `.noglobstar = true` to treat each `**` as one `*` before simplifying
the pattern. In this mode `a/**/../x` selects `a/x` and rejects `a/q/../x`.
With globstars enabled the same two results are reversed. File names are
never simplified. A pattern that cancels completely, such as `a/..`,
selects the empty path and `/`. An empty input pattern only selects the
empty path.

## Verify or upgrade

The native tests check both entry points against an independent recursive model. They cover 57,232 combinations of two pattern components, one to three named path components and both dot-file modes. Run `zig build test --fuzz=100K -Doptimize=ReleaseSafe` for longer paths and combinations of brace, globstar, negation and case options.

With Lean 4.35.0 on the path, run `zig build test-model --summary all`. The [Lean model](test/Globstar.lean) proves that the forward globstar update agrees with checking every admissible split and that consecutive globstars can be collapsed. The test then compares the model with Zig on 24,864 relative paths and pattern combinations. The proofs cover the row recurrence. Parsing and compilation are checked by the comparison.

With Node 24 and npm available, run `./test/check.sh` to check formatting, native behavior, allocation failures and 104,960 comparisons across 80 patterns, 82 paths and 16 combinations of dot, basename, case and globstar options with the exact packages in `test/package-lock.json`. Node is only needed to generate the comparison data. Remove `test/node_modules`, `test/vectors.jsonl` and `.zig-cache` to clean up.

When upgrading from [7fa6c95](https://github.com/smithersai/minimatch-zig/commit/7fa6c955194eebb45c4d4d634631049e9fea3ccb), check selectors containing `..` against the examples above. The previous revision retained disabled globstars before parent components and could miss `/` after complete cancellation.

Pin the revision that passes your application's path selection tests. Before upgrading, compare selected paths and their order on representative repositories and rerun the example. Revert the revision to roll back. The library stores no persistent state.
