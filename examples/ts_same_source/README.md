# ZUI Same-Source TypeScript Dual-Target Example (Workstream W5)

Single real TypeScript component ([`settings_card.ts`](settings_card.ts)) consumed identically by **two targets** with **zero target-specific forks** (`if (isWeb)` is forbidden and statically rejected):

1. **Target 1 — Web DOM (`tools/ts_dual_target/dom_target.mjs`)**:
   - Mounts `settings_card.ts` into semantic HTML/DOM + compiled ZSS CSS stylesheet.
   - Enforces `disabled` on click/input and outputs canonical semantics JSON trace.
2. **Target 2 — Native ZUI Desktop, ZERO WebView (`apps/ts_native_host/` + `tools/ts_dual_target/native_target.mjs`)**:
   - Executes the exact same `settings_card.ts` through the portable runtime (`tools/ts_dual_target/portable_runtime.mjs`).
   - Streams typed `zui_ts_bridge` wire-batch operations over JSON-Lines stdin/stdout to the compiled native ZIL desktop binary (`apps/ts_native_host`).
   - Commits atomically through `zui_ts_bridge.TsBridgeRoot`, projects to a real `zui_controls.ControlTree`, lays out via `zui_controls.layout_controls` with real Linux FreeType/HarfBuzz CJK fonts, paints via `zui_controls.paint_controls` + `zui_2d.SoftwareSurface` to inspectable PPM images, handles real coordinate `zui_controls.hit_test_tree` pointer clicks and `zui_ts_bridge.ControlledSearchInput` UTF-8 Chinese input, and publishes canonical semantics from `zui_host.SemanticsTree`.

## Quick Verification

```bash
ZIL=/path/to/zil node tools/ts_dual_target/verify_dual_target.mjs
# Optionally keep rendered PPM/HTML/CSS/JSON artifacts:
ZIL=/path/to/zil node tools/ts_dual_target/verify_dual_target.mjs --keep-artifacts /tmp/zui-w5-artifacts
```

## Honesty Boundary (Real Scope & Current Limitations)

### Proven Today
- **Single `.ts` source, zero target forks**: `examples/ts_same_source/settings_card.ts` executes natively under Node.js 22 with zero external npm dependencies and zero `isWeb` branches.
- **v0.6.2 §6.4 `SupportLevel` audit**: Static source audit + runtime VNode validator + native `zui_ts_bridge.TsBridgeRoot` explicitly reject Web-only APIs (`document.querySelector`, `window.alert`, `innerHTML` / `DomInnerHtml`, `getBoundingClientRect`, `<iframe>`, raw inline `style`, arbitrary CSS descendant selectors) with `UnsupportedWebOnly` diagnostics and atomic rollback.
- **100% DOM === Native ZUI parity**: Identical step-by-step roles, Chinese labels, checked states, disabled-lock rejection on clicks & text input, UTF-8 Chinese text values (`"渲染"`), stepper width layout (`200px` -> `240px`), and derived status across all 9 interaction steps.
- **Real native rendering (ZERO WebView/Chromium/Electron)**: FreeType + HarfBuzz CJK glyph shaping/rasterization onto `zui_2d.SoftwareSurface` with verified non-empty P6 PPM outputs and substantial pixel diffs between initial, locked, and final frames.

### Not Yet Implemented (Tracked Separately)
- **Embedded in-process QuickJS-NG C ABI runtime**: Currently the TS portable runtime runs out-of-process in Node.js 22 communicating with `apps/ts_native_host` over typed JSON-Lines wire batches (stdin/stdout) rather than linking QuickJS-NG in-process via C FFI.
- **Interactive live OS window loop for `apps/ts_native_host`**: `apps/ts_native_host` currently renders headlessly to `zui_2d.SoftwareSurface` / PPM and processes scripted coordinate clicks & text input over IPC rather than hosting a live Wayland/Win32 window event loop (live OS windows exist in `apps/replay_inspector` and `apps/inspector_win32_live`).
- **Windows native `apps/ts_native_host` build**: `apps/ts_native_host` currently uses `zui_platform_linux.create_linux_font_registry()` for real Linux FreeType/HarfBuzz CJK fonts; `packages/zui_ts_bridge` itself remains 100% OS-agnostic and Win64-clean.
