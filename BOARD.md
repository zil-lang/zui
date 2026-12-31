# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM cross-platform rules)
Compiler: `zil 0.10.0` (`zil-lang/zil` `main@d1c6f78`)

## Completed & Integrated on `main` (15 Packages + 2 Flagship Apps · 133/133 Native Tests PASS)

| Target | Merge SHA | Tests | Verification Scope |
|---|---|---|---|
| `packages/zui_abi` | `b953cf8` | 5/5 | Native Linux x86_64: float geom, GM #4 physical-edge snap (1.25x/1.5x/2.625x), OKLCH/sRGB-188, 5 lifecycles, GM #1 `PopupAnchor`, GM #2 `GestureToken`/`AsyncReqTicket` |
| `packages/zui_core` | `7ebb685` | 15/15 | Native Linux x86_64 (100% safe ZIL): non-wrapping `SlotStore`, `Root`/`Scope`/revoke-before-reclaim, `Sig`/`Calc`(diamond)/`ASig`/`KeySel`, `batch`/`tx`/`tent`/`Cmd`, staged projection, passive `Scheduler` |
| `packages/zui_style` | `714ed35` | 13/13 | Native Linux x86_64 (100% safe ZIL): ZSS parser/cache, OKLCH ramps + WCAG AA, `tone`/`dis:`/`clear` precedence, float Flex/Split(600→360/240)/Scroll, 2-pass `ViewportDemand`, GM #1 in-surface `PopupAnchor` |
| `packages/zui_text` | `bae2b58` | 11/11 | Native Linux x86_64 + **live `libfreetype.so.6` & `libharfbuzz.so.0`**: GM #3 `UnicodeProvider` (UAX #29/14/9/24 + ICU seam), `"A😀中"`→5/3/2, real CJK shaping & raster (`wqy-zenhei.ttc`, `NotoSansCJK-Bold.ttc`, `DejaVuSans.ttf`), fixed-replay no-silent-fallback, `ParagraphLayout`, LRU glyph cache |
| `packages/zui_2d` | `55ba59e` | 9/9 | Native Linux x86_64 (zero UI/platform deps): `DrawList`, linear-light premul software rasterizer (`188`, nested opacity isolation 0.5, GM #4 zero-seam, SDF rounded rects, glyph mask blitting, BGRA/PPM) |
| `packages/zui_gfx` | `55ba59e` | 8/8 | Native Linux x86_64: `RenderPlan` (`Load`/`Clear`/`DiscardPrevious`, `Store`/`Discard`, `Resolve`), 3 `PassAuthority` modes, culling/batcher, device/surface ticket lifecycle, WGSL reflection manifest |
| `packages/zui_host` | `5c36309` | 5/5 | Native Linux x86_64: `TextSession` (§5.6), `SemanticsTree`/`SemanticsAction` (§5.7), GM #2 `AsyncServiceHub`, GM #1 PopupHost, 5-lifecycle Headless Host |
| `packages/zui_data` | `ab06ab0` | 10/10 | Native Linux x86_64: `SliceSource`/`PagedSource`, Fenwick var-height index, `VirtualList` aligner + pinned composing row protection, `AsyncQuery`, 520-event Chinese `ReplayDocument` + Two-Recording First-Diff Comparator |
| `packages/zui_controls` | `67a2127` | 8/8 | Native Linux x86_64 (zero platform deps, 100% safe ZIL): plain ZIL `UiBuilder` (`u.col`/`btn`/`inp`/`check`/`when`/`list_item`/`split`/`tabs`/`popup`), Focus/Modal/ActionRouter, Pointer/Multi-Touch Arena, Shared Chinese Editor, E2E layout + CJK paint + semantics |
| `packages/zui_platform_linux` | `0817b3f` | 8/8 | Native Linux x86_64 + **live `libvulkan.so.1` (Vulkan 1.3.275) & `libwayland-client.so.0` + 52 system fonts**: Wayland `xdg_positioner`/`wp-fractional-scale-v1`/`zwp_text_input_v3`/`wl_data_offer`/`wl_shm`, AT-SPI bridge, Vulkan `RenderPlan` backend (live compositor window pending Wayland display) |
| `packages/zui_platform_win32` | `ab06ab0` | 4/4 | Strictly isolated leaf package; protocol-verified on Linux x86_64 (real Windows x64 HWND/TSF/UIA/D3D12 device verification pending Windows host) |
| `packages/zui_timeline` | `cffa1a4` | 6/6 | Native Linux x86_64 (zero UI-tree deps): 1000-span independent 2D Timeline + 3D/Engine Borrowed-Pass HUD + Dual-Camera (`C9`/`C10`) World-Panel ray-hit chain & feedback guard + 3 clocks / 500 world markers |
| `packages/zui_ts_bridge` | `5d0c72b` | 7/7 | Native Linux x86_64: Same-Source ZIT+ZSS TS Desktop Adapter, `AsIs`/`Adapted`/`UnsupportedWebOnly` audit table, atomic batch commit/rollback, Expander Filter / Controlled Search / Splitter |
| `packages/zui_web_mobile` | `08990ac` | 10/10 | Native Linux x86_64 contract verification: Web/Wasm32 (`bytes-v1`) + WebGPU, Apple/Metal (`Memoryless`, iOS floating keyboard, UTF-16 marked text), Android (`SurfaceHolder` sync destroy, `InputConnection`, `2.625x`, process-kill recovery) |
| `packages/zui_devtools` | `95953d3` | 5/5 | Native Linux x86_64: opt-in bounded `DiagRecorder` with strict password redaction, pixel/`ItemKey` `InspectIndex`, honest 8-target `PlatformCapabilityRow` matrix |
| `apps/replay_inspector` | `bb9284d` | 4/4 | Native Linux x86_64 runnable CLI + **visually verified 960×540 CJK PNG/PPM** (264 FreeType/HarfBuzz Chinese glyphs, Stages 1–4 E2E, **physically verified buildable & passing after deleting `zui_platform_win32`**) |
| `apps/inspector_win32` | `b5eb435` | 5/5 | Native Linux x86_64 dual-host parity runnable binary (125%→150% DPI DIB, TSF, UIA, GM #1/#2, D3D12 standalone & borrowed HUD; real Windows x64 OS run pending Windows host) |

## Docs & Companion Artifacts
- `docs/contracts.md` — Frozen v0.6.2 + 4 GM rules contract & ZIL 0.10 avoidance rules
- `docs/upstream-zil-feedback.md` — Companion feedback (`ZIL-MOD-DEDUP` minimal repro + `#311`/`#315`–`#318` tracking)
- `docs/guide/{getting-started,style-reference,platform-and-backend-matrix}.md` (`136b4b6`)
- `tools/ci.sh` — Full 17-target test suite + Win32 decoupling architectural gate

## Remaining Real-Device Verification Queue (Environment-Bound)
- Real Windows x64 host: live HWND `StretchDIBits` window, OS TSF IME, OS UIA Narrator, D3D12 GPU submission.
- Real Linux Wayland compositor session (`WAYLAND_DISPLAY`): live `xdg_surface`/`xdg_positioner` popup & `zwp_text_input_v3` IME + Vulkan GPU swapchain submission.
- Upstream ZIL toolchain prerequisites: persistent Wasm32 host runtime, ARM64/Apple/Android cross-targets, and `ZIL-MOD-DEDUP` canonical-path module deduplication fix.
