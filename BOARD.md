# ZUI Engineering Kanban Board

Baseline: `zil-lang/zil@14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + 4 GM rules)
Compiler: `zil 0.10.0` (`main@d1c6f78`)

## Done (Integrated & Verified on `main` — 80/80 Native Tests PASS)
- `packages/zui_abi` (`9dfb750` / `b953cf8`) — Frozen shared ABI, GM #1/#2/#4, OKLCH/sRGB-188, 5 lifecycles. **5/5 PASS**
- `packages/zui_host` (`8b4f435` / `5c36309`) — `TextSession` (§5.6), `SemanticsTree` (§5.7), GM #2 Async Services, GM #1 PopupHost, 5-lifecycle Headless Host. **5/5 PASS**
- `packages/zui_2d` (`5974a29` / `55ba59e`) — Independent `DrawList`, GM #4 edge-snapped linear-light software rasterizer (sRGB 188, opacity isolation 0.5, SDF rounded rects, glyph blitting, BGRA/PPM). **9/9 PASS**
- `packages/zui_gfx` (`5974a29` / `55ba59e`) — `RenderPlan` (`Load`/`Clear`/`DiscardPrevious`, `Store`/`Discard`, `Resolve`), 3 `PassAuthority` modes, culling/batcher, device/surface ticket lifecycle, WGSL reflection manifest. **8/8 PASS**
- `packages/zui_platform_win32` (`8e88b5c` / `ab06ab0`) — Strictly isolated Win32 host (Per-Monitor DPI, DIB, PopupAnchor, TSF UTF-16 lock, UIA, async clipboard, D3D12 standalone & borrowed HUD). **4/4 PASS** (Linux protocol-verified; real Windows x64 device verification pending Windows host)
- `packages/zui_data` (`9c560ca` / `ab06ab0`) — `SliceSource`/`PagedSource`, Fenwick var-height index, `VirtualList` aligner + pinned composing row protection, `AsyncQuery`, Chinese `ReplayDocument` + Two-Recording First-Diff Comparator. **10/10 PASS**
- `packages/zui_style` (`e353a3b` / `714ed35`) — ZSS parser/cache, OKLCH semantic themes + WCAG AA, intent-first `tone`/`dis:` precedence, float flex/split/scroll layout, 2-pass `ViewportDemand`, GM #1 `PopupAnchor` in-surface placement. **13/13 PASS**
- `packages/zui_text` (`d5ccc7f` / `bae2b58`) — GM #3 `UnicodeProvider` (UAX #29/14/9/24 + ICU seam), UTF-8/16/scalar/grapheme mapper (`A😀中`->5/3/2), real live FreeType (`libfreetype.so.6`) + HarfBuzz (`libharfbuzz.so.0`) CJK shaping & rasterization (`wqy-zenhei.ttc`, `NotoSansCJK-Bold.ttc`, `DejaVuSans.ttf`), `ParagraphLayout`, bounded LRU glyph cache. **11/11 PASS**
- `packages/zui_core` (`b99e08d` / `7ebb685`) — Non-wrapping `SlotStore`, `Root`/`Scope`/revoke-before-reclaim, `Sig`/`Calc` (diamond glitch-free)/`ASig`/`KeySel`, `batch`/`tx`/`tent`/`Cmd` undo-redo, staged projection + optimistic receipt tracker, passive `Scheduler`. **15/15 PASS**

## In Progress (Wave 2 + Wave 3 Parallel — 5 Isolated Worktrees)
- **Stream F2 (`feat/platform-linux`)**: `packages/zui_platform_linux` — Live `libwayland-client.so.0` / `libvulkan.so.1` probing, Wayland `xdg_positioner` / `wp-fractional-scale-v1` / `zwp_text_input_v3` / `wl_data_offer` / `wl_shm`, AT-SPI bridge, Vulkan `RenderPlan` backend.
- **Stream G (`feat/controls`)**: `packages/zui_controls` — Plain ZIL Author API (`u.col`/`btn`/`inp`/`check`/`when`/`list_item`/`split`/`tabs`/`popup`), Focus/Modal/ActionRouter, Pointer/Multi-Touch Gesture Arena, Shared Chinese Editor, Layout + Real CJK Paint + Semantics.
- **Stream T (`feat/timeline-engine`)**: `packages/zui_timeline` — Independent 2D Timeline + 3D/Engine Borrowed-Pass HUD + Dual-Camera World Terminal Ray-Hit Bridge.
- **Stream TS (`feat/ts-bridge`)**: `packages/zui_ts_bridge` — Same-Source ZIT+ZSS TS Desktop Adapter (Expander Filter, Controlled Search, Splitter + atomic batch protocol).
- **Stream W (`feat/web-mobile`)**: `packages/zui_web_mobile` — Web/Wasm32 (`bytes-v1`) + WebGPU, Apple (AppKit/UIKit/Metal), Android (SurfaceHolder/InputConnection/2.625x/Process-Kill Recovery).

## Next Up (Immediately upon `zui_controls` merge)
- **Stream H2 (`apps/replay_inspector`)**: Flagship Chinese Replay Inspector & Offline Two-Recording First-Diff Viewer (Stages 1–4 end-to-end: Chinese search, filter, virtual list, split detail, keyboard + a11y path, surface detach/rebind survival, real CJK rendered PPM image output, Linux headless + Win32 dual-host parity).
- **Upstream ZIL Feedback**: File/record `ZIL-MOD-DEDUP` (`crates/zil-driver/src/lib.rs:2369`) minimal repro alongside #311/#315–#318 audit.
