# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM rules)
Compiler: `zil 0.10.0` (`main@d1c6f78`)

## Done (Integrated on `main`)
- `zui_abi` — Frozen shared ABI (geom + GM #4 snapping, 5 lifecycles, OKLCH/linear sRGB 188, input + GM #2 tickets, LayoutEnv + GM #1 PopupAnchor, narrow text/glyph types). Verified: 5/5 native `zil test`.

## In Progress (Wave 1 Parallel)
- **Stream A (`feat/core-runtime`)**: `packages/zui_core` — Store, Root/Scope, Sig/Calc/ASig/KeySel, tx/tent/Cmd undo-redo, staged projection, scheduler `step`.
- **Stream B (`feat/style-layout`)**: `packages/zui_style` — ZSS parser/cache, semantic theme + OKLCH ramps, `tone`/`dis:` precedence, float flex/stack/split/scroll layout + 2-pass `ViewportDemand` + `PopupAnchor` placement.
- **Stream C (`feat/text-engine`)**: `packages/zui_text` — `UnicodeProvider` (UAX #29/14/9/24 + pluggable seam), UTF-8/16/scalar/grapheme mapper, FreeType/HarfBuzz dynamic C ABI + fallback, `ParagraphLayout`, glyph cache.
- **Stream D (`feat/z2d-zgfx`)**: `packages/zui_2d` + `packages/zui_gfx` — Independent `DrawList`, linear-light software rasterizer (PPM export), `RenderPlan` (Load/Clear/DiscardPrevious, Store/Discard, Resolve), `PassAuthority`, culling/batcher, device/surface ticket lifecycle, WGSL reflection manifest.
- **Stream H1 (`feat/data-replay`)**: `packages/zui_data` — `SliceSource`/`PagedSource`, Fenwick var-height index, `ViewportWindow` aligner, generation-guarded `AsyncQuery`, Chinese `ReplayDocument` + Two-Recording First-Diff engine.
- **Chief Architect (`main` / `feat/host-contract`)**: `packages/zui_host` — HostDriver, `TextSession` (§5.6), `SemanticsUpdate`/`SemanticsAction` (§5.7), async Clipboard/DnD/FilePick (GM #2), PopupHostContract (GM #1), Headless Windowless Consumer Host.

## Queued (Wave 2 & 3)
- **Stream G**: `packages/zui_controls` (plain ZIL author API, focus, actions, pointer arena, Chinese editor, widgets).
- **Stream F2**: `packages/zui_platform_linux` (Wayland + `xdg_positioner` + `wp-fractional-scale-v1` + `zwp_text_input_v3` + AT-SPI + Vulkan).
- **Stream E**: `packages/zui_platform_win32` (Win32 HWND/DIB + Per-Monitor DPI + TSF + UIA + D3D12 independent & borrowed pass).
- **Stream H2**: `apps/replay_inspector` & `apps/inspector_win32` (formal Chinese Replay Inspector & Offline Regression Viewer).
- **Wave 3**: `packages/zui_timeline` (independent 2D timeline + 3D/Engine HUD bridge), `packages/zui_ts_bridge` (ZIT same-source TS desktop adapter), Wasm/WebGPU & Apple/Mobile platform contract alignment.
