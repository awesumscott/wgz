#!/usr/bin/env bash
# Line coverage (kcov over the Debug LLVM-backend test exe) for src/, via tools/coverage.zig.
#   tools/coverage.sh [--check|--update [--force]]
# Output lives under $HOME/.cache/wgz-coverage (not the repo). Baseline: coverage-baseline.json. Zig comes from $ZIG, else PATH.
set -u
export COV_ROOT="$(cd "$(dirname "$0")/.." && pwd)" COV_OUT="${COV_OUT:-$HOME/.cache/wgz-coverage}"
exec "${ZIG:-zig}" run "$COV_ROOT/tools/coverage.zig" -- "$@"
