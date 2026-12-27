#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
zig fmt --check build.zig build.zig.zon src test
zig build test
npm ci --prefix test --ignore-scripts --no-audit --no-fund
node test/oracle.mjs
zig build differential
