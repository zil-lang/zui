# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM cross-platform rules)
Compiler: `zil 0.10.0` (`zil-lang/zil` `main@d1c6f78`)

## Completed & Integrated on `main` (16 Packages + 2 Flagship Apps · 186/186 Native Tests PASS)

| Target | Latest Merge / Commit | Tests | Verification Scope |
|---|---|---|---|
| `packages/zui_abi` | `8774767` | 5/5 | Native Linux x86_64: float geom, GM #4 physical-edge snap (1.25x/1.5x/2.625x), OKLCH/sRGB-188, 5 lifecycles, `InstanceKey` contract, GM #1 `PopupAnchor`, GM #2 `GestureToken`/`AsyncReqTicket` |
| `packages/zui_core` | `7ebb685` | 15/15 | Native Linux x86_64 (100% safe ZIL): non-wrapping `SlotStore`, `Root`/`Scope`/revoke-before-reclaim, `Sig`/`Calc`(diamond)/`ASig`/`KeySel`, `batch`/`tx`/`tent`/`Cmd`, staged projection, passive `Scheduler` |
| `packages/zui_style` | `714ed35` | 15/15 | Native Linux x86_64 (100% safe ZIL): ZSS parser/cache, OKLCH ramps + WCAG AA dark/light muted contrast, button/tab hierarchy recipes, float Flex/Split/Scroll, 2-pass `ViewportDemand`, GM #1 in-surface `PopupAnchor` |
| `packages/zui_text` | `bae2b58` | 11/11 | Native Linux x86_64 + **live `libfreetype.so.6` & `libharfbuzz.so.0`**: GM #3 `UnicodeProvider`, `"A😀中"`→5/3/2, real CJK shaping & raster, fixed-replay no-silent-fallback, `ParagraphLayout`, LRU glyph cache |
| `packages/zui_2d` | `55ba59e` | 9/9 | Native Linux x86_64 (zero UI/platform deps): `DrawList`, linear-light premul software rasterizer (`188`, nested opacity isolation 0.5, GM #4 zero-seam, SDF rounded rects, glyph mask blitting, BGRA/PPM) |
| `packages/zui_gfx` | `33f0b94` | 10/10 | Native Linux x86_64: `RenderPlan` target identity (`root`/`surface`/`device`/`env_rev`/`output_seq`), 3 `PassAuthority` modes, bounded O(1) generation-tagged `FrameTicket` slot reclamation pool (`<=64` slots, immediate reclaim on 512+ frames + stale-ticket safety), culling/batcher, WGSL reflection manifest |
| `packages/zui_host` | `944b7f4` | 8/8 | Native Linux x86_64: real `zui_core.Scheduler` deadlines/budget, coverage-checked `PresentReceipt` (`env_rev` + `covered_layout_rev`/`covered_paint_rev`, `RejectedStaleEnv` preserving newer dirty flags), `SemanticsNode.instance_key`, `TextSession`, GM #2 `AsyncServiceHub`, GM #1 PopupHost |
| `packages/zui_data` | `3ed831c` | 21/21 | Native Linux x86_64: strict `.zrec` v1 decoder (`MalformedRow` for truncated rows AND out-of-domain `category_id` 0..5 / `severity_id` 0..3 with 1-based line/field), stable load-time `occurrence` & `InstanceKey` (O(N) unique fast path + duplicate-key stability across filter/reorder), bilateral diffs (`1v3`/`3v1`), dual-source stale `AsyncQuery`, Fenwick var-height index, non-overscan `VirtualList` |
| `packages/zui_controls` | `57107bb` | 19/19 | Native Linux x86_64 (zero platform deps, 100% safe ZIL): plain ZIL `UiBuilder`, `InstanceKey`-reconciled virtual list slots (`reconcile_virtual_list_instances`), `DispatchedAction.instance_key` + `SemanticsNode.instance_key`, `FocusManager.restore_focus_checked` (evicted dynamic rows never fall back to rebound `node_id`, static restore requires exact `BindingId`), `relayout_node_paragraph`, `sync_semantics_live` |
| `packages/zui_platform_linux` | `944b7f4` | 15/15 | Native Linux x86_64 + **live `libX11.so.6`, `libvulkan.so.1`, `libwayland-client.so.0` + 52 system fonts**: `monotonic_now_ns`, `X11LiveWindow.present_surface_checked` & `wait_for_event_deadline`, `WlShmPresenter.present_software_surface_checked`, `VulkanBackend.on_env_changed` & `submit_prepared_frame_for_driver` rejecting stale pre-configure `env_rev`, Wayland protocols, AT-SPI bridge |
| `packages/zui_platform_win32` | `33f0b94` | 6/6 | Strictly isolated leaf package; protocol-verified on Linux x86_64: `D3D12Backend` surface/device/`env_rev`/`FrameTicket` validation + bounded 512-frame ticket reclamation & stale-completion safety, late pre-detach ticket retirement, `recover_device` `gen+1`, Per-Monitor V2 DPI DIB, TSF/UIA adapters (real Windows x64 OS run pending Windows host) |
| `packages/zui_timeline` | `cffa1a4` | 7/7 | Native Linux x86_64 (zero UI-tree deps): 1000-span independent 2D Timeline, ruler ticks + zero bottom clipping, 3D/Engine Borrowed-Pass HUD, Dual-Camera World-Panel ray-hit chain, 3 clocks / 500 floating world markers |
| `packages/zui_ts_bridge` | `5d0c72b` | 7/7 | Native Linux x86_64: Same-Source ZIT+ZSS TS Desktop Adapter, `AsIs`/`Adapted`/`UnsupportedWebOnly` audit table, atomic batch commit/rollback |
| `packages/zui_web_mobile` | `08990ac` | 10/10 | Native Linux x86_64 contract verification: Web/Wasm32 (`bytes-v1`) + WebGPU, Apple/Metal (`Memoryless`, iOS floating keyboard, UTF-16 marked text), Android (`SurfaceHolder` sync destroy, `InputConnection`, `2.625x`, process-kill recovery) |
| `packages/zui_devtools` | `95953d3` | 5/5 | Native Linux x86_64: opt-in bounded `DiagRecorder` with strict password redaction, pixel/`ItemKey` `InspectIndex`, honest 8-target `PlatformCapabilityRow` matrix |
| `packages/zui_inspector_core` | Round-5 (`main`) | 11/11 | Shared cross-platform Chinese Replay Inspector core consumed by both Linux & Win32: strict `category_id`/`severity_id` rejection, `InstanceKey`-based selection/focus/highlight/detail for duplicate keys, checked dynamic/static focus restoration after filter eviction, shrink-window active-row visibility preservation (without overriding off-screen scroll), adaptive non-overlapping timeline track labels, and real `Sig(step,tab,source_rev)->Calc` gating of `sync_detail_texts` |
| `apps/replay_inspector` | Round-5 (`main`) | 6/6 | Native Linux x86_64 O2 runnable CLI + **live Xvfb X11 window verified** (coverage-checked `PresentReceipt`, `VulkanBackend.on_env_changed` on resize, `CLOCK_MONOTONIC` + `wait_for_event_deadline`, `0.0000s / 3.00s` O2 idle CPU, `detail_text_skips > 0`, `tree_rebuilds == 1` on shrink, zero Win32 dependency) |
| `apps/inspector_win32` | Round-5 (`main`) | 6/6 | Native Linux x86_64 dual-host parity runnable binary (`zil run` PASS): bounded `FrameTicket` reclamation, stale pre-detach frame rejection, late ticket retirement, fresh post-rebind frame encode, `DXGI_ERROR_DEVICE_REMOVED` + `recover_device` (real Windows x64 OS run pending Windows host) |

## Docs & CI
- `docs/contracts.md` — Frozen v0.6.2 + 4 GM rules contract & ZIL 0.10 avoidance rules
- `docs/upstream-zil-feedback.md` — Companion feedback (`ZIL-MOD-DEDUP` minimal repro + `#311`/`#315`–`#318` tracking)
- `docs/guide/{getting-started,style-reference,platform-and-backend-matrix}.md`
- `tools/ci.sh` — Portable 18-target test suite + Win32 zero-reverse-dependency architectural gate

## Remaining Real-Device Verification Queue (Environment-Bound)
- Real Windows x64 host: live HWND `StretchDIBits` window, OS TSF IME, OS UIA Narrator, D3D12 GPU submission.
- Real Linux Wayland compositor session (`WAYLAND_DISPLAY`): live `xdg_surface`/`xdg_positioner` popup & `zwp_text_input_v3` IME + real Vulkan GPU swapchain submission.
- Upstream ZIL toolchain prerequisites: persistent Wasm32 host runtime, ARM64/Apple/Android cross-targets, and `ZIL-MOD-DEDUP` canonical-path module deduplication fix.
