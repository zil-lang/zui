# ZUI — Cross-Platform Native UI Framework in ZIL

Independent ZIL consumer project implementing the **ZUI v0.6.2** architecture (with all 4 GM cross-platform boundary rules).

## Architecture Overview

15 independent ZIL packages + 2 flagship applications organized as a strict unidirectional DAG (deleting `packages/zui_platform_win32` leaves every shared module, Linux host, and `apps/replay_inspector` building and passing cleanly):

- **Foundation**: `packages/zui_abi`, `packages/zui_core`, `packages/zui_style`, `packages/zui_text`, `packages/zui_2d`, `packages/zui_gfx`, `packages/zui_host`, `packages/zui_data`
- **Controls & Extensions**: `packages/zui_controls`, `packages/zui_timeline`, `packages/zui_ts_bridge`, `packages/zui_devtools`
- **Platform Adapters**: `packages/zui_platform_linux`, `packages/zui_platform_win32`, `packages/zui_web_mobile`
- **Applications**: `apps/replay_inspector` (Linux headless + Wayland/Vulkan Chinese Replay Inspector & Offline Regression Diff Viewer), `apps/inspector_win32` (Win32/TSF/UIA/D3D12 dual-host consumer)

## Quick Start

```sh
export ZIL=/home/antigravity/zil-lang/zil/target/release/zil

# Run full 17-target CI suite (133/133 tests + Win32 decoupling check)
./tools/ci.sh

# Build & run the Chinese Replay Inspector (exports 960x540 CJK PPM screenshot)
$ZIL lock apps/replay_inspector
$ZIL build apps/replay_inspector -o out/replay_inspector
./out/replay_inspector
```

## Documentation

- [Frozen Contracts (`docs/contracts.md`)](docs/contracts.md)
- [Getting Started (`docs/guide/getting-started.md`)](docs/guide/getting-started.md)
- [ZSS Style Reference (`docs/guide/style-reference.md`)](docs/guide/style-reference.md)
- [Platform & Backend Matrix (`docs/guide/platform-and-backend-matrix.md`)](docs/guide/platform-and-backend-matrix.md)
- [ZIL Companion Feedback (`docs/upstream-zil-feedback.md`)](docs/upstream-zil-feedback.md)
- [Engineering Board (`BOARD.md`)](BOARD.md)
