# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM cross-platform rules)
Compiler: `zil 0.10.0` (`zil-lang/zil` `main@d1c6f78`)

## Completed & Integrated on `main` (16 Packages + 2 Flagship Apps · 172/172 Native Tests PASS)

| Target | Latest Merge / Commit | Tests | Verification Scope |
|---|---|---|---|
| `packages/zui_abi` | `b953cf8` | 5/5 | Native Linux x86_64: float geom, GM #4 physical-edge snap (1.25x/1.5x/2.625x), OKLCH/sRGB-188, 5 lifecycles, GM #1 `PopupAnchor`, GM #2 `GestureToken`/`AsyncReqTicket` |
| `packages/zui_core` | `7ebb685` | 15/15 | Native Linux x86_64 (100% safe ZIL): non-wrapping `SlotStore`, `Root`/`Scope`/revoke-before-reclaim, `Sig`/`Calc`(diamond)/`ASig`/`KeySel`, `batch`/`tx`/`tent`/`Cmd`, staged projection, passive `Scheduler` |
| `packages/zui_style` | `714ed35` | 15/15 | Native Linux x86_64 (100% safe ZIL): ZSS parser/cache, OKLCH ramps + WCAG AA dark/light muted contrast, button/tab hierarchy recipes, float Flex/Split/Scroll, 2-pass `ViewportDemand`, GM #1 in-surface `PopupAnchor` |
| `packages/zui_text` | `bae2b58` | 11/11 | Native Linux x86_64 + **live `libfreetype.so.6` & `libharfbuzz.so.0`**: GM #3 `UnicodeProvider`, `"A😀中"`→5/3/2, real CJK shaping & raster, fixed-replay no-silent-fallback, `ParagraphLayout`, LRU glyph cache |
| `packages/zui_2d` | `55ba59e` | 9/9 | Native Linux x86_64 (zero UI/platform deps): `DrawList`, linear-light premul software rasterizer (`188`, nested opacity isolation 0.5, GM #4 zero-seam, SDF rounded rects, glyph mask blitting, BGRA/PPM) |
| `packages/zui_gfx` | `1f626e1` | 9/9 | Native Linux x86_64: `RenderPlan` target identity (`root`/`surface`/`device`/`env_rev`/`output_seq`), 3 `PassAuthority` modes, `DeviceState.validate_render_plan` + `begin_plan_ticket`, culling/batcher, WGSL reflection manifest |
| `packages/zui_host` | `995f690` | 7/7 | Native Linux x86_64: real `zui_core.Scheduler` deadlines/budget in `HostDriver.step`, `PresentOutcome` receipt preserving dirty state on rejection, `TextSession`, `SemanticsTree`/`SemanticsAction`, GM #2 `AsyncServiceHub`, GM #1 PopupHost |
| `packages/zui_data` | `49c9848` | 19/19 | Native Linux x86_64: strict `.zrec` v1 decoder (`MalformedRow` with 1-based line/field diagnostics), bilateral per-step diffs (`1v3`/`3v1` symmetric), bilateral pair filter, dual-source stale `AsyncQuery`, Fenwick var-height index, non-overscan `VirtualList.screen_start..screen_end` |
| `packages/zui_controls` | `1376ee3` | 16/16 | Native Linux x86_64 (zero platform deps, 100% safe ZIL): plain ZIL `UiBuilder`, key-stable `reconcile_virtual_list_slots` + `GestureArena.cancel_revoked_bindings`, `FocusManager` `ItemKey` identity preservation across scroll, `relayout_node_paragraph`, `sync_semantics_live` |
| `packages/zui_platform_linux` | `995f690` | 14/14 | Native Linux x86_64 + **live `libX11.so.6`, `libvulkan.so.1`, `libwayland-client.so.0` + 52 system fonts**: `monotonic_now_ns`, `X11LiveWindow.present_surface_checked` (single BGRA pass) & `wait_for_event_deadline`, `WlShmPresenter` receipt routing, lifecycle-checked `VulkanBackend.compile_prepared_frame`, Wayland protocols, AT-SPI bridge |
| `packages/zui_platform_win32` | `1f626e1` | 5/5 | Strictly isolated leaf package; protocol-verified on Linux x86_64: strict `D3D12Backend` surface/device/`env_rev`/`FrameTicket` validation, late pre-detach ticket retirement, `recover_device` `gen+1`, Per-Monitor V2 DPI DIB, TSF/UIA adapters (real Windows x64 OS run pending Windows host) |
| `packages/zui_timeline` | `cffa1a4` | 7/7 | Native Linux x86_64 (zero UI-tree deps): 1000-span independent 2D Timeline, ruler ticks + zero bottom clipping, 3D/Engine Borrowed-Pass HUD, Dual-Camera World-Panel ray-hit chain, 3 clocks / 500 floating world markers |
| `packages/zui_ts_bridge` | `5d0c72b` | 7/7 | Native Linux x86_64: Same-Source ZIT+ZSS TS Desktop Adapter, `AsIs`/`Adapted`/`UnsupportedWebOnly` audit table, atomic batch commit/rollback |
| `packages/zui_web_mobile` | `08990ac` | 10/10 | Native Linux x86_64 contract verification: Web/Wasm32 (`bytes-v1`) + WebGPU, Apple/Metal (`Memoryless`, iOS floating keyboard, UTF-16 marked text), Android (`SurfaceHolder` sync destroy, `InputConnection`, `2.625x`, process-kill recovery) |
| `packages/zui_devtools` | `95953d3` | 5/5 | Native Linux x86_64: opt-in bounded `DiagRecorder` with strict password redaction, pixel/`ItemKey` `InspectIndex`, honest 8-target `PlatformCapabilityRow` matrix |
| `packages/zui_inspector_core` | Round-4 (`main`) | 6/6 | Shared cross-platform Chinese Replay Inspector core consumed by both Linux & Win32: strict `MalformedRow` errors, bilateral symmetry, zero-match selection guard, key-stable scroll focus preservation, last-row `#519` unclipped visibility, real `Sig->Calc` reactive theme/detail consumption, partial theme paragraph relayout + independent semantics sync, real `driver.env.rev` propagation |
| `apps/replay_inspector` | Round-4 (`main`) | 6/6 | Native Linux x86_64 O2 runnable CLI + **live Xvfb X11 window verified** (single-present exit, `PresentOutcome` receipt, `CLOCK_MONOTONIC` + `wait_for_event_deadline`, bounded event batching, `0.000s / 3.00s` O2 idle CPU, zero Win32 dependency) |
| `apps/inspector_win32` | Round-4 (`main`) | 6/6 | Native Linux x86_64 dual-host parity runnable binary (`zil run` PASS): rejects stale pre-detach `b150.prepared` on re-attached surface, retires pre-detach `ticket_150` as late, encodes fresh post-rebind frame, verifies `DXGI_ERROR_DEVICE_REMOVED` + `recover_device` (real Windows x64 OS run pending Windows host) |

## Docs & CI
- `docs/contracts.md` — Frozen v0.6.2 + 4 GM rules contract & ZIL 0.10 avoidance rules
- `docs/upstream-zil-feedback.md` — Companion feedback (`ZIL-MOD-DEDUP` minimal repro + `#311`/`#315`–`#318` tracking)
- `docs/guide/{getting-started,style-reference,platform-and-backend-matrix}.md`
- `tools/ci.sh` — Portable 18-target test suite + Win32 zero-reverse-dependency architectural gate

## Remaining Real-Device Verification Queue (Environment-Bound)
- Real Windows x64 host: live HWND `StretchDIBits` window, OS TSF IME, OS UIA Narrator, D3D12 GPU submission.
- Real Linux Wayland compositor session (`WAYLAND_DISPLAY`): live `xdg_surface`/`xdg_positioner` popup & `zwp_text_input_v3` IME + real Vulkan GPU swapchain submission.
- Upstream ZIL toolchain prerequisites: persistent Wasm32 host runtime, ARM64/Apple/Android cross-targets, and `ZIL-MOD-DEDUP` canonical-path module deduplication fix.
