# ZUI Same-Source TypeScript Dual-Target Example (Workstream W5)

Single real TypeScript component ([`settings_card.ts`](settings_card.ts)) consumed identically with **zero target-specific forks** (`if (isWeb)` is forbidden and statically rejected) and verified across **three clearly separated layers**:

1. **Layer 1 — In-Memory DOM Model Fast-Check (`tools/ts_dual_target/dom_target.mjs`)**:
   - Fast, Node.js-only in-memory structural/HTML/CSS model check (explicitly **NOT** a browser).
   - Compiles portable ZSS tokens to CSS and emits explicit `width: <N>px; height: <N>px;` sizing rules on rendered elements.
   - Verifies semantic HTML, compiled ZSS CSS, disabled-control rejection, focus/caret model, and canonical semantics trace in milliseconds.
2. **Layer 2 — Real Headless Chromium / Google Chrome Browser DOM (`tools/ts_dual_target/browser_dom_adapter.mjs` + `tools/ts_dual_target/verify_real_browser_dom.mjs`)**:
   - Serves the **exact same** `examples/ts_same_source/settings_card.ts` over local `http://127.0.0.1:<ephemeral_port>` (stripping only TypeScript type annotations on-the-fly via Node.js 22 `module.stripTypeScriptTypes` — zero separate copy of the component).
   - Mounts real browser DOM elements (`<section>`, `<div>`, `<span>`, `<button>`, `<label>` + `<input type="checkbox" role="switch">`, `<input type="text">`) with real compiled ZSS `<style>` rules and real `element.style.width` / `element.style.height`.
   - Drives real headless Google Chrome / Chromium via Chrome DevTools Protocol (CDP, zero npm dependencies): real `Input.dispatchMouseEvent` clicks at `getBoundingClientRect()` centers, real Chinese UTF-8 `Input.insertText("渲染")`, real `ArrowLeft` caret movement, unrelated incremental update proving live `document.activeElement` + `selectionStart`/`selectionEnd` preservation with zero DOM node recreation (`dom_creates` unchanged), focus revocation when disabled, real browser disabled rejection, real `stepperBar.getBoundingClientRect().width` measurement (`200px -> 220px -> 240px`), and real `Page.captureScreenshot` PNG capture.
3. **Layer 3 — Zero-WebView Native ZUI Desktop (`apps/ts_native_host/` + `tools/ts_dual_target/native_target.mjs`)**:
   - Executes the exact same `settings_card.ts` through the isomorphic portable runtime (`tools/ts_dual_target/portable_runtime.mjs`).
   - Streams typed `zui_ts_bridge` wire-batch operations over JSON-Lines stdin/stdout to the compiled native ZIL desktop binary (`apps/ts_native_host`).
   - Commits atomically through `zui_ts_bridge.TsBridgeRoot`, reconciles into `zui_controls.ControlTree` **in place** on prop-only updates (zero destructive full-tree rebuilds: `tree_rebuilds === 1` across the entire session), preserves `zui_controls.FocusManager` focus and `TextInput` UTF-8 caret (`sel_start_byte` / `sel_end_byte`) across unrelated updates, cleanly revokes focus when disabled, lays out via `zui_controls.layout_controls` with real Linux FreeType/HarfBuzz CJK fonts (`stepper_bar` rect `200px -> 220px -> 240px`), paints via `zui_controls.paint_controls` + `zui_2d.SoftwareSurface` to inspectable PPM images, handles real coordinate `zui_controls.hit_test_tree` clicks and `zui_ts_bridge.ControlledSearchInput` UTF-8 input, and publishes canonical semantics from `zui_host.SemanticsTree`.

## Quick Verification

```bash
# Run all 3 layers (in-memory DOM model + real headless Chrome DOM + zero-WebView Native ZUI):
ZIL=/path/to/zil node --experimental-strip-types tools/ts_dual_target/verify_dual_target.mjs --require-browser

# Optionally keep rendered native PPMs, real Chrome PNG screenshots, HTML/CSS, and JSON traces:
ZIL=/path/to/zil node --experimental-strip-types tools/ts_dual_target/verify_dual_target.mjs --require-browser --keep-artifacts /tmp/zui-w5-artifacts

# Run standalone real headless Chrome DOM verifier:
node tools/ts_dual_target/verify_real_browser_dom.mjs
```

## Honesty Boundary (Real Scope & Current Limitations)

### Proven Today
- **Single `.ts` source, zero target forks**: `examples/ts_same_source/settings_card.ts` executes identically in Node.js 22 AND in real Google Chrome V8 with zero external npm dependencies and zero `isWeb` branches.
- **v0.6.2 §6.4 `SupportLevel` audit**: Static source audit + runtime VNode validator + native `zui_ts_bridge.TsBridgeRoot` explicitly reject Web-only APIs (`document.querySelector`, `window.alert`, `innerHTML` / `DomInnerHtml`, `getBoundingClientRect`, `<iframe>`, raw inline `style`, arbitrary CSS descendant selectors) with `UnsupportedWebOnly` diagnostics and atomic rollback.
- **100% 3-Layer Parity (DOM Model === Real Chrome DOM === Native ZUI ZERO-WebView)**: Identical step-by-step roles, Chinese labels, checked states, disabled-lock rejection on real clicks & text input, UTF-8 Chinese text entry + mid-string caret insert (`"渲染"` -> caret between `'渲'`/`'染'` -> unrelated stepper update preserving live focus & caret -> insert `"新"` -> `"渲新染"` at `selectionStart=2..2` === UTF-8 `bytes=6..6` / `char=2..2`), clean focus revocation on disable, real layout width parity (`getBoundingClientRect().width` `200px -> 220px -> 240px` === native ZUI `rect.w` `200px -> 220px -> 240px`), and derived status across all 11 interaction steps.
- **Canonical Editing Session & UTF-8-Safe Selection Policy**: Each native `Input` control owns a single authoritative `zui_ts_bridge.ControlledSearchInput` session (wrapping `zui_host.TextSession`) from which `ControlTree` and `SemanticsTree` always project text and selection:
  - **Mid-string insert**: `SET_SELECTION` updates the canonical session (snapped strictly to valid UTF-8 boundaries), and `TEXT_INPUT` replaces `[sel_start..sel_end)` and places the caret at `sel_lo + inserted.len()`.
  - **Stale controlled ack protection**: A delayed TS batch carrying `EditSeqAck < session.edit_seq` (or an unacknowledged `Value` prop while local edits are in-flight) is rejected (`IgnoredStaleAck`) without overwriting canonical text, selection, `ControlTree`, or `SemanticsTree`.
  - **UTF-8-safe controlled rewrite remapping**: On an accepted controlled rewrite (e.g. `"渲染"` with caret at byte 3 / char 1 rewritten to `"A渲染"`), selection endpoints are remapped by preserving their Unicode scalar character offset clamped to the new text's character length and defended with `is_utf8_char_boundary` / `clamp_to_utf8_boundary` so a caret can **never** land on a UTF-8 continuation byte (`0x80..0xBF`, mapping `"渲染"` byte 3 -> `"A渲染"` byte 1 `"A|渲染"`).
- **Incremental in-place reconciliation**: Native `apps/ts_native_host` maintains `tree_rebuilds === 1` (zero destructive rebuilds on prop-only commits) and real Chrome maintains constant `dom_creates` (zero DOM node recreation).
- **Real native rendering (ZERO WebView/Chromium/Electron)**: FreeType + HarfBuzz CJK glyph shaping/rasterization onto `zui_2d.SoftwareSurface` with verified non-empty P6 PPM outputs and substantial pixel diffs between initial, locked, and final frames.

### Not Yet Implemented (Tracked Separately)
- **Embedded in-process QuickJS-NG C ABI runtime**: Currently the TS portable runtime runs out-of-process in Node.js 22 communicating with `apps/ts_native_host` over typed JSON-Lines wire batches (stdin/stdout) rather than linking QuickJS-NG in-process via C FFI.
- **Interactive live OS window loop for `apps/ts_native_host`**: `apps/ts_native_host` currently renders headlessly to `zui_2d.SoftwareSurface` / PPM and processes scripted coordinate clicks & text input over IPC rather than hosting a live Wayland/Win32 window event loop (live OS windows exist in `apps/replay_inspector` and `apps/inspector_win32_live`).
- **Windows native `apps/ts_native_host` build**: `apps/ts_native_host` currently uses `zui_platform_linux.create_linux_font_registry()` for real Linux FreeType/HarfBuzz CJK fonts; `packages/zui_ts_bridge` itself remains 100% OS-agnostic and Win64-clean.
