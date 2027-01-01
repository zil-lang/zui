# ZUI — Cross-Platform Native UI Framework in ZIL

Independent ZIL consumer project implementing the **ZUI v0.6.2** architecture (with all 4 GM cross-platform boundary rules).

## Architecture Overview

16 independent ZIL packages + 2 flagship applications organized as a strict unidirectional DAG (deleting `packages/zui_platform_win32` leaves every shared module, Linux host, and `apps/replay_inspector` building and passing cleanly):

- **Foundation**: `packages/zui_abi`, `packages/zui_core`, `packages/zui_style`, `packages/zui_text`, `packages/zui_2d`, `packages/zui_gfx`, `packages/zui_host`, `packages/zui_data`
- **Controls, App Core & Extensions**: `packages/zui_controls`, `packages/zui_timeline`, `packages/zui_inspector_core`, `packages/zui_ts_bridge`, `packages/zui_devtools`
- **Platform Adapters**: `packages/zui_platform_linux`, `packages/zui_platform_win32`, `packages/zui_web_mobile`
- **Applications**: `apps/replay_inspector` (Linux headless + X11/Wayland/Vulkan Chinese Replay Inspector & Offline First-Diff Viewer), `apps/inspector_win32` (Win32/TSF/UIA/D3D12 dual-host consumer sharing `packages/zui_inspector_core`)

## Quick Start

```sh
# Optional if `zil` is already on PATH (otherwise point ZIL to your built compiler)
export ZIL=/path/to/zil

# Run full 18-target CI suite + Win32 zero-reverse-dependency boundary check
./tools/ci.sh

# Build the Chinese Replay Inspector (O2 native binary)
"$ZIL" lock apps/replay_inspector
"$ZIL" build --opt O2 apps/replay_inspector -o out/replay_inspector

# Headless dual-recording offline first-diff + PPM screenshot export
./out/replay_inspector \
  --a examples/recordings/baseline_a.zrec \
  --b examples/recordings/candidate_c_diff108.zrec \
  --only-diff --ppm /tmp/zui_inspector.ppm

# Live Linux X11 desktop window (requires DISPLAY / Xvfb)
./out/replay_inspector \
  --a examples/recordings/baseline_a.zrec \
  --b examples/recordings/candidate_c_diff108.zrec \
  --live-window
```

## Documentation

- [Frozen Contracts (`docs/contracts.md`)](docs/contracts.md)
- [Getting Started (`docs/guide/getting-started.md`)](docs/guide/getting-started.md)
- [ZSS Style Reference (`docs/guide/style-reference.md`)](docs/guide/style-reference.md)
- [Platform & Backend Matrix (`docs/guide/platform-and-backend-matrix.md`)](docs/guide/platform-and-backend-matrix.md)
- [ZIL Companion Feedback (`docs/upstream-zil-feedback.md`)](docs/upstream-zil-feedback.md)
- [Engineering Board (`BOARD.md`)](BOARD.md)
