# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM cross-platform rules)
Compiler: `zil 0.10.0` (`zil-lang/zil` `main@d1c6f78`)

## Completed & Integrated on `main` (16 Packages + 2 Flagship Apps · 199/199 Native Tests PASS)

| Target | Latest Merge / Commit | Tests | Verification Scope |
|---|---|---|---|
| `packages/zui_abi` | `8774767` | 5/5 | Native Linux x86_64: float geom, GM #4 physical-edge snap (1.25x/1.5x/2.625x), OKLCH/sRGB-188, 5 lifecycles, `InstanceKey` contract, GM #1 `PopupAnchor`, GM #2 `GestureToken`/`AsyncReqTicket` |
| `packages/zui_core` | `7ebb685` | 15/15 | Native Linux x86_64 (100% safe ZIL): non-wrapping `SlotStore`, `Root`/`Scope`/revoke-before-reclaim, `Sig`/`Calc`(diamond)/`ASig`/`KeySel`, `batch`/`tx`/`tent`/`Cmd`, staged projection, passive `Scheduler` |
| `packages/zui_style` | `b37fe37` | 16/16 | Native Linux x86_64 (100% safe ZIL): ZSS parser/cache, OKLCH ramps + WCAG AA contrast, `ChromeDensity` & `ToolbarMetrics` compact/regular layout tokens, float Flex/Split/Scroll, 2-pass `ViewportDemand`, GM #1 in-surface `PopupAnchor` |
| `packages/zui_text` | `bae2b58` | 11/11 | Native Linux x86_64 + **live `libfreetype.so.6` & `libharfbuzz.so.0`**: GM #3 `UnicodeProvider`, `"A😀中"`→5/3/2, real CJK shaping & raster, fixed-replay no-silent-fallback, `ParagraphLayout`, LRU glyph cache |
| `packages/zui_2d` | `55ba59e` | 9/9 | Native Linux x86_64 (zero UI/platform deps): `DrawList`, linear-light premul software rasterizer (`188`, nested opacity isolation 0.5, GM #4 zero-seam, SDF rounded rects, glyph mask blitting, BGRA/PPM) |
| `packages/zui_gfx` | `86d6b1e` | 11/11 | Native Linux x86_64: `RenderPlan` target identity, bounded O(1) generation-tagged `FrameTicket` pool (`<=64` slots) with live `DetachedPendingComplete` ownership separated from 16-entry diagnostic ring (17 detached frames all accounted & retired safely + 64-slot backpressure + 512-frame reuse) |
| `packages/zui_host` | `7e3cf48` | 9/9 | Native Linux x86_64: real `zui_core.Scheduler` deadlines/budget, unified `PresentCandidate` pre-submit validation, target-scoped monotonic `output_seq` `PresentReceipt` ordering (`12 -> 11` rejected, late rev-1 rejections never re-dirty clean rev-2), `SemanticsNode.instance_key`, `TextSession`, GM #2 `AsyncServiceHub`, GM #1 PopupHost |
| `packages/zui_data` | `3ed831c` | 21/21 | Native Linux x86_64: strict `.zrec` v1 decoder (`MalformedRow` for truncated rows AND out-of-domain `category_id` 0..5 / `severity_id` 0..3 with 1-based line/field), stable load-time `occurrence` & `InstanceKey` (unique fast path + duplicate-key stability across filter/reorder), bilateral diffs (`1v3`/`3v1`), dual-source stale `AsyncQuery`, Fenwick var-height index, non-overscan `VirtualList` |
| `packages/zui_controls` | `b37fe37` | 21/21 | Native Linux x86_64 (zero platform deps, 100% safe ZIL): plain ZIL `UiBuilder`, `InstanceKey`-reconciled virtual list slots, `DispatchedAction.instance_key` + `SemanticsNode.instance_key`, `FocusManager.restore_focus_checked`, in-place identity-preserving `update_node_text_in_place` / `sync_node_style_and_text_in_place` / `sync_node_label_and_relayout`, `sync_semantics_live` |
| `packages/zui_platform_linux` | `2e148d3` | 18/18 | Native Linux x86_64 + **live `libX11.so.6`, `libvulkan.so.1`, `libwayland-client.so.0` + 52 system fonts**: unified `PresentCandidate` acceptance across legacy & new `VulkanBackend` and `WlShmPresenter` paths, compile/queue (`prepare_and_queue_present`) strictly separated from swapchain completion (`complete_present`), `X11LiveWindow.present_surface_checked` & `wait_for_event_deadline`, Wayland protocols, AT-SPI bridge |
| `packages/zui_platform_win32` | `95d27a4` | 8/8 | Strictly isolated leaf package; protocol-verified on Linux x86_64: pre-DIB `PresentCandidate` rejection of stale 64×48 software frames after detach+rebind to 96×72, `D3D12Backend` bounded 512-frame ticket reclamation & device recovery, isolated `Win32StandaloneWindowHost` contract, Per-Monitor V2 DPI DIB, TSF/UIA adapters (real Windows x64 OS run pending Windows host) |
| `packages/zui_timeline` | `cffa1a4` | 7/7 | Native Linux x86_64 (zero UI-tree deps): 1000-span independent 2D Timeline, ruler ticks + zero bottom clipping, 3D/Engine Borrowed-Pass HUD, Dual-Camera World-Panel ray-hit chain, 3 clocks / 500 floating world markers |
| `packages/zui_ts_bridge` | `5d0c72b` | 7/7 | Native Linux x86_64: Same-Source ZIT+ZSS TS Desktop Adapter, `AsIs`/`Adapted`/`UnsupportedWebOnly` audit table, atomic batch commit/rollback |
| `packages/zui_web_mobile` | `08990ac` | 10/10 | Native Linux x86_64 contract verification: Web/Wasm32 (`bytes-v1`) + WebGPU, Apple/Metal (`Memoryless`, iOS floating keyboard, UTF-16 marked text), Android (`SurfaceHolder` sync destroy, `InputConnection`, `2.625x`, process-kill recovery) |
| `packages/zui_devtools` | `95953d3` | 5/5 | Native Linux x86_64: opt-in bounded `DiagRecorder` with strict password redaction, pixel/`ItemKey` `InspectIndex`, honest 8-target `PlatformCapabilityRow` matrix |
| `packages/zui_inspector_core` | `e2a95f5` | 13/13 | Shared cross-platform Chinese Replay Inspector core: atomic swap-B resolution (selection/highlight/detail/timeline/focus unified, A-side intent preserved without B-only index inheritance or scroll yank), zero-collision exact `DetailContentIdentity` (immune to 131,073-row step-delta collision), unified construction/resize compact chrome (`ToolbarMetrics`), `ZUI_PREFS_V1` cross-launch file persistence |
| `apps/replay_inspector` | Round-6 (`main`) | 6/6 | Native Linux x86_64 O2 runnable CLI + **live Xvfb X11 window verified**: `PresentCandidate` pre-check, `--prefs <path>` cross-launch persistence, 131,073-row collision-free swap-B, 640×400 zero-truncation compact shrink (`tree_rebuilds == 1`), `0.0000s / 3.00s` O2 idle CPU, zero Win32 dependency |
| `apps/inspector_win32` | `95d27a4` | 7/7 | Native Linux x86_64 dual-host runnable binary (`zil run` PASS): separated `--live-window` standalone Win32 window entrypoint vs `--verify-protocol` suite (including stale 64×48→96×72 software frame rejection + D3D12 §6.5 recovery; real Windows x64 OS run pending Windows host) |

## Docs & CI
- `docs/contracts.md` — Frozen v0.6.2 + 4 GM rules contract & ZIL 0.10 avoidance rules
- `docs/upstream-zil-feedback.md` — Companion feedback (`ZIL-MOD-DEDUP` minimal repro + `#311`/`#315`–`#318` tracking)
- `docs/guide/{getting-started,style-reference,platform-and-backend-matrix}.md`
- `tools/ci.sh` — Portable 18-target test suite + Win32 zero-reverse-dependency architectural gate

## Remaining Real-Device Verification Queue (Environment-Bound)
- Real Windows x64 host: live HWND `StretchDIBits` window, OS TSF IME, OS UIA Narrator, D3D12 GPU submission.
- Real Linux Wayland compositor session (`WAYLAND_DISPLAY`): live `xdg_surface`/`xdg_positioner` popup & `zwp_text_input_v3` IME + real Vulkan GPU swapchain submission.
- Upstream ZIL toolchain prerequisites: persistent Wasm32 host runtime, ARM64/Apple/Android cross-targets, and `ZIL-MOD-DEDUP` canonical-path module deduplication fix.
