# wgz

Generic GPU/platform layer (see README). It stays app-agnostic: nothing here knows about maps, A2, guitar-tutor or any other consumer.

## Code style

- TDD: write tests before implementation.
- Zig follows `zig fmt`; JS uses tabs for indentation, spaces only for alignment within a line.
- Doc comments on all public APIs.
- `zig build check-style` enforces both; run it with the tests before committing.

## Build

- Zig 0.17.1: Linux `~/opt/zig-x86_64-linux-0.17.1/zig`, which the `~/.local/bin/zig` wrapper picks from `minimum_zig_version` (the scripts also take `$ZIG`), Windows `C:\tools\zig-x86_64-windows-0.17.1`.
- `zig build test` is the fast loop; `zig build test-windows` runs the Windows test exe from WSL on the real GPU: on the port, one step per leg (`test-windows-vulkan`, `-d3d12`, `-warp`, `-differential`); `-Dgpu-impl=wgpu_native` runs wgpu-native on D3D12, and a gate runs both. `zig build test-windows-input` runs the injected-touch tests on the real desktop, apart from `test-windows`: only when Win32 input code changes and at an arc's gate, with the desktop left alone. A passed run is cached (use a fresh `--cache-dir` to re-execute), and `failed command: …/test` beside "N/N tests passed" only means a test wrote to stderr.
- Coverage: `tools/coverage.sh --check` (kcov, line coverage of `src/`) fails more than 0.1 below `coverage-baseline.json` or on fewer tests; `--update` only raises it without `--force`. An unreachable branch is deleted or made reachable, never excluded.
- A fresh worktree lacks the gitignored `zig-pkg/` and `tests/shader_consumer/zig-pkg/`; copy them from the main checkout or let `zig build` refetch.

## Tracker

Work is tracked in-repo with `trk` (`.tracker/`), projected to `docs/TODO.md`; never hand-edit `TODO.md`.

## Consumers

A2 (`/mnt/c/dev/csharp/sketches/DITest`) vendors this repo into `native/wgz` with `run/sync-vendored.sh wgz`; change wgz here, never in A2's copy. guitar-tutor (`~/dev/sketches/guitar-tutor`) depends on this checkout by path.
