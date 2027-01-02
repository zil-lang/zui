#!/usr/bin/env node
// ZUI Workstream W5 Dual-Target Parity Verifier (`tools/ts_dual_target/verify_dual_target.mjs`)
//
// Proves real same-source TypeScript consumption (`examples/ts_same_source/settings_card.ts`) across
// three clearly separated verification layers:
//   Layer 1: In-Memory DOM Model Fast-Check (`dom_target.mjs` — fast Node-only structural/CSS model, NOT a browser)
//   Layer 2: Real Headless Google Chrome / Chromium Browser DOM (`browser_dom_adapter.mjs` + `verify_real_browser_dom.mjs`)
//            — serves the exact same `settings_card.ts` over local HTTP, mounts real DOM nodes + ZSS CSS +
//              real `style.width`/`style.height`, drives real CDP mouse/keyboard/UTF-8 input, measures real
//              `getBoundingClientRect().width`, and verifies live `document.activeElement` + `selectionStart/End`!
//   Layer 3: Zero-WebView Native ZUI Desktop (`apps/ts_native_host` + `native_target.mjs`)
//            — compiled native ZIL desktop binary with incremental in-place `ControlTree` reconciliation,
//              `FocusManager` focus/caret preservation, Linux FreeType/HarfBuzz CJK rendering, `SoftwareSurface` PPM,
//              and atomic `TsBridgeRoot` wire rollback!

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import {
  SupportLevel,
  auditPortableSource,
  h,
  zss,
  PortableSupportError,
} from './portable_runtime.mjs';
import { runDomTargetScript } from './dom_target.mjs';
import { findChromeBinary, runRealBrowserDomScript } from './verify_real_browser_dom.mjs';
import { runNativeZuiTargetScript } from './native_target.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '../..');

function resolveZilCompiler() {
  if (process.env.ZIL && fs.existsSync(process.env.ZIL)) {
    return process.env.ZIL;
  }
  const sibling = path.resolve(REPO_ROOT, '../zil/target/release/zil');
  if (fs.existsSync(sibling)) {
    return sibling;
  }
  return 'zil';
}

function parsePpmP6(filePath) {
  const buf = fs.readFileSync(filePath);
  let offset = 0;
  function readToken() {
    while (offset < buf.length) {
      const b = buf[offset];
      if (b === 35) {
        while (offset < buf.length && buf[offset] !== 10) offset++;
      } else if (b === 32 || b === 9 || b === 10 || b === 13) {
        offset++;
      } else {
        break;
      }
    }
    const start = offset;
    while (offset < buf.length) {
      const b = buf[offset];
      if (b === 32 || b === 9 || b === 10 || b === 13) break;
      offset++;
    }
    return buf.subarray(start, offset).toString('ascii');
  }
  const magic = readToken();
  assert.equal(magic, 'P6', `Expected P6 PPM magic in ${filePath}`);
  const width = Number(readToken());
  const height = Number(readToken());
  const maxval = Number(readToken());
  assert.equal(maxval, 255, `Expected maxval 255 in ${filePath}`);
  offset += 1;
  const pixels = buf.subarray(offset);
  assert.equal(pixels.length, width * height * 3, `PPM pixel payload length mismatch in ${filePath}`);

  const uniqueColors = new Set();
  for (let i = 0; i < pixels.length; i += 3) {
    const key = (pixels[i] << 16) | (pixels[i + 1] << 8) | pixels[i + 2];
    uniqueColors.add(key);
  }
  return { width, height, pixels, fileBytes: buf.length, distinctColors: uniqueColors.size };
}

function diffPpmPixels(a, b) {
  assert.equal(a.width, b.width);
  assert.equal(a.height, b.height);
  const totalPixels = a.width * a.height;
  let changedPixels = 0;
  for (let i = 0; i < a.pixels.length; i += 3) {
    if (
      a.pixels[i] !== b.pixels[i] ||
      a.pixels[i + 1] !== b.pixels[i + 1] ||
      a.pixels[i + 2] !== b.pixels[i + 2]
    ) {
      changedPixels += 1;
    }
  }
  return {
    totalPixels,
    changedPixels,
    changedPct: Number(((changedPixels / totalPixels) * 100).toFixed(3)),
  };
}

function runNegativeSupportLevelAuditTests() {
  const badSamples = [
    { name: 'document.querySelector', src: 'const el = document.querySelector(".foo");' },
    { name: 'window.alert', src: 'window.alert("nope");' },
    { name: 'innerHTML', src: 'node.innerHTML = "<b>x</b>";' },
    { name: 'getBoundingClientRect', src: 'const r = el.getBoundingClientRect();' },
    { name: 'isWeb target fork', src: 'if (isWeb) { doDom(); }' },
  ];

  for (const sample of badSamples) {
    const res = auditPortableSource(sample.src, `<neg:${sample.name}>`);
    assert.equal(res.ok, false, `Expected static audit to reject ${sample.name}`);
    assert.equal(res.diagnostics[0].level, SupportLevel.UnsupportedWebOnly);
  }

  assert.throws(
    () => h('iframe', { key: 'bad_frame' }),
    (err) => err instanceof PortableSupportError && err.level === SupportLevel.UnsupportedWebOnly,
    'Expected <iframe> tag to be rejected as UnsupportedWebOnly',
  );
  assert.throws(
    () => h('div', { innerHTML: '<b>bad</b>' }),
    (err) => err instanceof PortableSupportError && err.level === SupportLevel.UnsupportedWebOnly && err.code === 900,
    'Expected innerHTML prop to be rejected as UnsupportedWebOnly (code 900)',
  );
  assert.throws(
    () => h('div', { style: 'color: red' }),
    (err) => err instanceof PortableSupportError && err.level === SupportLevel.UnsupportedWebOnly && err.code === 901,
    'Expected raw inline style prop to be rejected as UnsupportedWebOnly (code 901)',
  );
  assert.throws(
    () => zss('div > span'),
    (err) => err instanceof PortableSupportError && err.level === SupportLevel.UnsupportedWebOnly,
    'Expected arbitrary CSS descendant selector to be rejected',
  );
}

// Exact same 24-step interaction script executed on ALL THREE layers:
//   (1) In-memory DOM model fast-check
//   (2) Real headless Google Chrome / Chromium browser DOM
//   (3) Zero-WebView Native ZUI Desktop (`apps/ts_native_host` / `apps/ts_native_host_win`)
const SHARED_INTERACTION_STEPS = [
  { name: 'step_0_initial', action: 'observe', ppmName: 'frame_0_initial.ppm', pngName: 'chrome_0_initial.png' },
  { name: 'step_1_toggle_high_refresh', action: 'click', key: 'high_refresh_switch' },
  { name: 'step_2_type_chinese_query', action: 'input', key: 'filter_input', text: '渲染' },
  { name: 'step_3_move_caret_mid_cjk', action: 'set_caret', key: 'filter_input', charIndex: 1 },
  { name: 'step_4_unrelated_stepper_preserves_focus_caret', action: 'click_preserve_focus', key: 'stepper_inc' },
  { name: 'step_5_insert_mid_cjk_at_caret', action: 'input', key: 'filter_input', text: '新' },
  { name: 'step_6_enable_power_lock_revokes_focus', action: 'click_preserve_focus', key: 'power_lock_switch', ppmName: 'frame_6_locked.ppm', pngName: 'chrome_6_locked.png' },
  { name: 'step_7_locked_click_rejected', action: 'click', key: 'high_refresh_switch' },
  { name: 'step_8_locked_input_rejected', action: 'input', key: 'filter_input', text: '非法修改' },
  { name: 'step_9_unlock_power_lock', action: 'click', key: 'power_lock_switch' },
  { name: 'step_10_stepper_inc_final', action: 'click', key: 'stepper_inc', ppmName: 'frame_10_final.ppm', pngName: 'chrome_10_final.png' },
  // Round-27 Extended Real Desktop DOM Text-Editing & IME Parity Suite (steps 11..23):
  { name: 'step_11_focus_filter_input', action: 'focus', key: 'filter_input' },
  { name: 'step_12_move_caret_end', action: 'key_edit', key: 'filter_input', editKey: 'End' },
  { name: 'step_13_select_cjk_range_shift_left', action: 'key_edit', key: 'filter_input', editKey: 'ArrowLeft', shift: true, repeat: 2 },
  { name: 'step_14_replace_cjk_selection', action: 'input', key: 'filter_input', text: '引擎' },
  { name: 'step_15_home_caret_to_start', action: 'key_edit', key: 'filter_input', editKey: 'Home' },
  { name: 'step_16_insert_ascii_prefix_at_home', action: 'input', key: 'filter_input', text: 'Z2-' },
  { name: 'step_17_forward_delete_cjk_at_mid_caret', action: 'key_edit', key: 'filter_input', editKey: 'Delete' },
  { name: 'step_18_end_caret_mixed_ascii_cjk', action: 'key_edit', key: 'filter_input', editKey: 'End' },
  { name: 'step_19_backspace_one_cjk_at_end', action: 'key_edit', key: 'filter_input', editKey: 'Backspace' },
  { name: 'step_20_ime_preedit_uncommitted', action: 'ime_preedit', key: 'filter_input', text: 'ceshi' },
  { name: 'step_21_ime_cancel_restores_original', action: 'ime_cancel', key: 'filter_input' },
  { name: 'step_22_ime_preedit_before_commit', action: 'ime_preedit', key: 'filter_input', text: 'hexin' },
  { name: 'step_23_ime_commit_chinese_final', action: 'ime_commit', key: 'filter_input', text: '核心', ppmName: 'frame_23_ime_final.ppm', pngName: 'chrome_23_ime_final.png' },
];

async function main() {
  const args = process.argv.slice(2);
  let keepArtifactsDir = null;
  let requireBrowser = false;
  let skipBrowser = false;
  let explicitZil = null;
  let explicitNativeBin = null;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--keep-artifacts' && i + 1 < args.length) {
      keepArtifactsDir = path.resolve(args[i + 1]);
      i += 1;
    } else if (args[i] === '--zil' && i + 1 < args.length) {
      explicitZil = path.resolve(args[i + 1]);
      i += 1;
    } else if (args[i] === '--native-bin' && i + 1 < args.length) {
      explicitNativeBin = path.resolve(args[i + 1]);
      i += 1;
    } else if (args[i] === '--require-browser') {
      requireBrowser = true;
    } else if (args[i] === '--skip-browser') {
      skipBrowser = true;
    }
  }

  const zilBin = explicitZil || resolveZilCompiler();
  const chromeBin = skipBrowser ? null : findChromeBinary();
  const componentPath = path.join(REPO_ROOT, 'examples/ts_same_source/settings_card.ts');
  const hostPkgDir = path.join(
    REPO_ROOT,
    process.platform === 'win32' ? 'apps/ts_native_host_win' : 'apps/ts_native_host',
  );

  console.log('=== ZUI W5 Same-Source TypeScript Dual-Target Verification ===');
  console.log(`Platform:  ${process.platform}-${process.arch}`);
  console.log(`Component: ${path.relative(REPO_ROOT, componentPath)}`);
  console.log(`Compiler:  ${explicitNativeBin ? `(prebuilt native binary: ${explicitNativeBin})` : zilBin}`);
  console.log(`Node.js:   ${process.version}`);
  console.log(`Browser:   ${chromeBin || (skipBrowser ? '(skipped via --skip-browser)' : '(not installed)')}`);

  if (requireBrowser && !chromeBin) {
    throw new Error('--require-browser was passed, but no Google Chrome / Chromium / Edge binary was found');
  }

  // 1. Negative SupportLevel v0.6.2 §6.4 audit tests
  runNegativeSupportLevelAuditTests();
  console.log('PASS [1/5]: v0.6.2 §6.4 SupportLevel audit rejected all Web-only APIs (document.querySelector, window.alert, innerHTML, getBoundingClientRect, isWeb, <iframe>, raw CSS).');

  // 2. Compile (or locate prebuilt) Native ZUI Desktop Host binary
  const tmpDir = keepArtifactsDir || fs.mkdtempSync(path.join(os.tmpdir(), 'zui-w5-dual-'));
  fs.mkdirSync(tmpDir, { recursive: true });
  const builtHostBin = path.join(tmpDir, process.platform === 'win32' ? 'ts_native_host_win.exe' : 'ts_native_host');
  const hostBin = explicitNativeBin || builtHostBin;

  try {
    if (explicitNativeBin) {
      assert.ok(fs.existsSync(hostBin), `Expected prebuilt native host binary to exist at ${hostBin}`);
      console.log(`PASS [2/5]: Using prebuilt native ZUI desktop host (${path.basename(hostBin)}).`);
    } else {
      execFileSync(zilBin, ['lock', hostPkgDir], { stdio: 'pipe' });
      execFileSync(zilBin, ['build', hostPkgDir, '-o', hostBin], { stdio: 'pipe' });
      assert.ok(fs.existsSync(hostBin), 'Expected compiled native host binary to exist');
      console.log(`PASS [2/5]: Compiled native ZUI desktop host (${path.relative(REPO_ROOT, hostPkgDir)}) cleanly.`);
    }

    // 3. Run EXACT SAME `.ts` component & 11-step interaction script across:
    //    (a) Layer 1: In-memory DOM model fast-check
    //    (b) Layer 2: Real headless Google Chrome / Chromium Browser DOM (when available)
    //    (c) Layer 3: Zero-WebView Native ZUI Desktop Host
    const modelRes = await runDomTargetScript(componentPath, SHARED_INTERACTION_STEPS);
    const nativeRes = await runNativeZuiTargetScript(hostBin, componentPath, SHARED_INTERACTION_STEPS, {
      ppmDir: tmpDir,
    });
    const browserRes = chromeBin
      ? await runRealBrowserDomScript(componentPath, SHARED_INTERACTION_STEPS, {
          screenshotDir: tmpDir,
          chromePath: chromeBin,
        })
      : null;

    if (keepArtifactsDir) {
      fs.writeFileSync(path.join(tmpDir, 'dom_model_output.html'), modelRes.html + '\n', 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'dom_model_output.css'), modelRes.css + '\n', 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'dom_model_trace.json'), JSON.stringify(modelRes.trace, null, 2), 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'native_trace.json'), JSON.stringify(nativeRes.trace, null, 2), 'utf8');
      if (browserRes) {
        fs.writeFileSync(path.join(tmpDir, 'real_browser_trace.json'), JSON.stringify(browserRes.trace, null, 2), 'utf8');
      }
    }

    // Verify Layer 1 in-memory DOM model HTML/CSS output (including real CSS width/height px!)
    assert.equal(modelRes.target, 'dom_model_in_memory');
    assert.ok(modelRes.html.includes('渲染与语言设置'), 'DOM model HTML must contain Chinese title');
    assert.ok(modelRes.html.includes('value="Z2-引核心"'), 'DOM model HTML must contain final edited Chinese+ASCII value "Z2-引核心"');
    assert.ok(modelRes.html.includes('width: 240px; height: 24px;'), 'DOM model HTML must emit real CSS width/height px on stepper_bar');
    assert.ok(modelRes.css.includes('.Panel'), 'DOM model CSS must include compiled ZSS .Panel rule');

    // Verify native wire-level UnsupportedWebOnly rollback proof
    assert.equal(nativeRes.wire_rollback_proof.status, 'RejectedUnsupportedProp');
    assert.equal(nativeRes.wire_rollback_proof.prop_code, 900);
    assert.equal(nativeRes.wire_rollback_proof.rev_preserved, true);

    // 4. Assert 100% step-by-step parity: Layer 1 (In-memory DOM model) === Layer 3 (Native ZUI)
    assert.equal(modelRes.trace.length, SHARED_INTERACTION_STEPS.length);
    assert.equal(nativeRes.trace.length, SHARED_INTERACTION_STEPS.length);

    for (let i = 0; i < SHARED_INTERACTION_STEPS.length; i++) {
      const m = modelRes.trace[i];
      const n = nativeRes.trace[i];
      assert.equal(n.step, m.step);
      assert.equal(n.event_result.accepted, m.event_result.accepted, `Model vs Native step ${m.step}: accepted mismatch`);
      assert.equal(n.event_result.reason, m.event_result.reason, `Model vs Native step ${m.step}: reason mismatch`);
      assert.deepEqual(n.snapshot, m.snapshot, `Model vs Native step ${m.step}: canonical semantics mismatch`);
      assert.equal(n.focused_key, m.focused_key, `Model vs Native step ${m.step}: focused_key mismatch`);
      assert.equal(
        n.selections.filter_input.char_start,
        m.selections.filter_input.char_start,
        `Model vs Native step ${m.step}: caret char_start mismatch`,
      );
      assert.equal(
        n.selections.filter_input.char_end,
        m.selections.filter_input.char_end,
        `Model vs Native step ${m.step}: caret char_end mismatch`,
      );
      assert.deepEqual(
        n.preedits.filter_input,
        m.preedits.filter_input,
        `Model vs Native step ${m.step}: IME preedit state mismatch`,
      );
    }

    // Verify critical Native ZUI behavioral & incremental reconciliation assertions (steps 0..10 preserved 100%)
    assert.equal(nativeRes.trace[0].snapshot.derived_status, '状态: 60Hz | 关键字=无 | 宽度=200px | 锁定=否');
    assert.equal(nativeRes.trace[1].snapshot.checked.high_refresh_switch, true);
    assert.equal(nativeRes.trace[2].snapshot.text_values.filter_input, '渲染');
    assert.equal(nativeRes.trace[2].focused_key, 'filter_input');
    assert.equal(nativeRes.trace[2].selections.filter_input.start_byte, 6);
    assert.equal(nativeRes.trace[2].selections.filter_input.char_start, 2);
    assert.equal(nativeRes.trace[3].selections.filter_input.start_byte, 3);
    assert.equal(nativeRes.trace[3].selections.filter_input.char_start, 1);

    // Step 4: Unrelated stepper_inc update MUST preserve focus & caret with ZERO ControlTree rebuild!
    assert.equal(nativeRes.trace[4].tree_rebuilds, 1, 'Native ControlTree must NOT destructively rebuild on prop-only update!');
    assert.ok(nativeRes.trace[4].incremental_updates >= 3, 'Expected incremental in-place updates on prop-only commits');
    assert.equal(nativeRes.trace[4].focused_key, 'filter_input', 'Native focus must stay on filter_input across unrelated update');
    assert.equal(nativeRes.trace[4].focused_has_caret, true, 'Native caret must stay active on filter_input');
    assert.equal(nativeRes.trace[4].selections.filter_input.start_byte, 3, 'Native caret UTF-8 byte offset must stay at 3');
    assert.equal(nativeRes.trace[4].selections.filter_input.end_byte, 3, 'Native caret UTF-8 byte end must stay at 3');
    assert.equal(nativeRes.trace[4].selections.filter_input.char_start, 1, 'Native caret char index must stay at 1');
    assert.equal(nativeRes.trace[4].snapshot.text_values.filter_input, '渲染');

    // Step 5: Typing "新" at the preserved mid-string caret (byte 3 / char 1) MUST produce "渲新染" (NOT "渲染新"!)
    // with caret at byte 6 / char 2 and matching derived status!
    assert.equal(nativeRes.trace[5].event_result.accepted, true);
    assert.equal(nativeRes.trace[5].snapshot.text_values.filter_input, '渲新染', 'Mid-string CJK insert must produce "渲新染"');
    assert.equal(nativeRes.trace[5].snapshot.derived_status, '状态: 120Hz | 关键字=渲新染 | 宽度=220px | 锁定=否');
    assert.equal(nativeRes.trace[5].focused_key, 'filter_input');
    assert.equal(nativeRes.trace[5].focused_has_caret, true);
    assert.equal(nativeRes.trace[5].selections.filter_input.start_byte, 6, 'Caret after mid-string "新" must be at byte 6');
    assert.equal(nativeRes.trace[5].selections.filter_input.end_byte, 6);
    assert.equal(nativeRes.trace[5].selections.filter_input.char_start, 2, 'Caret after mid-string "新" must be at char 2');
    assert.equal(nativeRes.trace[5].selections.filter_input.char_end, 2);
    assert.equal(nativeRes.trace[5].tree_rebuilds, 1);

    // Step 6: Disabling filter_input via power_lock_switch MUST cleanly revoke focus!
    assert.equal(nativeRes.trace[6].snapshot.checked.power_lock_switch, true);
    assert.equal(nativeRes.trace[6].snapshot.disabled.high_refresh_switch, true);
    assert.equal(nativeRes.trace[6].snapshot.disabled.filter_input, true);
    assert.equal(nativeRes.trace[6].snapshot.disabled.stepper_inc, true);
    assert.equal(nativeRes.trace[6].focused_key, '', 'Native focus must be revoked when filter_input becomes disabled');
    assert.equal(nativeRes.trace[6].focused_has_caret, false, 'Native caret must be cleared when disabled');

    // Steps 7-10: Disabled rejection, unlock, 240px width
    assert.equal(nativeRes.trace[7].event_result.accepted, false);
    assert.equal(nativeRes.trace[7].event_result.reason, 'disabled');
    assert.equal(nativeRes.trace[7].snapshot.checked.high_refresh_switch, true);
    assert.equal(nativeRes.trace[8].event_result.accepted, false);
    assert.equal(nativeRes.trace[8].event_result.reason, 'disabled');
    assert.equal(nativeRes.trace[8].snapshot.text_values.filter_input, '渲新染');
    assert.equal(nativeRes.trace[9].snapshot.checked.power_lock_switch, false);
    assert.equal(nativeRes.trace[9].snapshot.disabled.stepper_inc, false);
    assert.equal(nativeRes.trace[10].snapshot.derived_status, '状态: 120Hz | 关键字=渲新染 | 宽度=240px | 锁定=否');

    // Steps 11-14: Mid-string Chinese selection replacement ("渲新染" -> select "新染" via 2x Shift+ArrowLeft -> replace with "引擎" -> "渲引擎")
    assert.equal(nativeRes.trace[11].focused_key, 'filter_input');
    assert.equal(nativeRes.trace[12].selections.filter_input.start_byte, 9);
    assert.equal(nativeRes.trace[12].selections.filter_input.char_start, 3);
    assert.equal(nativeRes.trace[13].selections.filter_input.start_byte, 3);
    assert.equal(nativeRes.trace[13].selections.filter_input.end_byte, 9);
    assert.equal(nativeRes.trace[13].selections.filter_input.char_start, 1);
    assert.equal(nativeRes.trace[13].selections.filter_input.char_end, 3);
    assert.equal(nativeRes.trace[14].snapshot.text_values.filter_input, '渲引擎', 'Chinese selection replacement must produce "渲引擎"');
    assert.equal(nativeRes.trace[14].selections.filter_input.start_byte, 9);
    assert.equal(nativeRes.trace[14].selections.filter_input.char_start, 3);

    // Steps 15-19: Home -> insert "Z2-" -> Forward Delete '渲' -> End -> Backspace '擎' -> "Z2-引" (byte 6 / char 4)
    assert.equal(nativeRes.trace[15].selections.filter_input.start_byte, 0);
    assert.equal(nativeRes.trace[15].selections.filter_input.char_start, 0);
    assert.equal(nativeRes.trace[16].snapshot.text_values.filter_input, 'Z2-渲引擎');
    assert.equal(nativeRes.trace[16].selections.filter_input.start_byte, 3);
    assert.equal(nativeRes.trace[16].selections.filter_input.char_start, 3);
    assert.equal(nativeRes.trace[17].snapshot.text_values.filter_input, 'Z2-引擎', 'Forward Delete must remove full 3-byte UTF-8 CJK char');
    assert.equal(nativeRes.trace[17].selections.filter_input.start_byte, 3);
    assert.equal(nativeRes.trace[17].selections.filter_input.char_start, 3);
    assert.equal(nativeRes.trace[18].selections.filter_input.start_byte, 9);
    assert.equal(nativeRes.trace[18].selections.filter_input.char_start, 5);
    assert.equal(nativeRes.trace[19].snapshot.text_values.filter_input, 'Z2-引', 'Backspace at End must remove full 3-byte UTF-8 CJK char');
    assert.equal(nativeRes.trace[19].selections.filter_input.start_byte, 6);
    assert.equal(nativeRes.trace[19].selections.filter_input.char_start, 4);

    // Steps 20-23: IME Preedit ("ceshi") -> Cancel (value untouched!) -> Preedit ("hexin") -> Commit ("核心") -> "Z2-引核心"
    assert.equal(nativeRes.trace[20].snapshot.text_values.filter_input, 'Z2-引', 'Uncommitted IME preedit must NOT mutate committed value');
    assert.equal(nativeRes.trace[20].snapshot.published_rev, nativeRes.trace[19].snapshot.published_rev);
    assert.deepEqual(nativeRes.trace[20].preedits.filter_input, { active: true, text: 'ceshi' });
    assert.equal(nativeRes.trace[21].snapshot.text_values.filter_input, 'Z2-引', 'IME cancel must leave original value untouched');
    assert.equal(nativeRes.trace[21].snapshot.published_rev, nativeRes.trace[19].snapshot.published_rev);
    assert.equal(nativeRes.trace[21].selections.filter_input.start_byte, 6);
    assert.equal(nativeRes.trace[21].selections.filter_input.char_start, 4);
    assert.deepEqual(nativeRes.trace[21].preedits.filter_input, { active: false, text: '' });
    assert.deepEqual(nativeRes.trace[22].preedits.filter_input, { active: true, text: 'hexin' });
    assert.equal(nativeRes.trace[23].snapshot.text_values.filter_input, 'Z2-引核心');
    assert.equal(nativeRes.trace[23].snapshot.derived_status, '状态: 120Hz | 关键字=Z2-引核心 | 宽度=240px | 锁定=否');
    assert.equal(nativeRes.trace[23].selections.filter_input.start_byte, 12);
    assert.equal(nativeRes.trace[23].selections.filter_input.char_start, 6);
    assert.deepEqual(nativeRes.trace[23].preedits.filter_input, { active: false, text: '' });
    assert.equal(nativeRes.trace[23].tree_rebuilds, 1, 'Native ControlTree must have exactly 1 mount build and 0 destructive rebuilds across entire 24-step session!');

    const initBarW = nativeRes.trace[0].rects.stepper_bar.w;
    const midBarW = nativeRes.trace[4].rects.stepper_bar.w;
    const finalBarW = nativeRes.trace[23].rects.stepper_bar.w;
    assert.ok(Math.abs(initBarW - 200) < 0.5, `Expected initial native stepper_bar width ~200, got ${initBarW}`);
    assert.ok(Math.abs(midBarW - 220) < 0.5, `Expected mid native stepper_bar width ~220, got ${midBarW}`);
    assert.ok(Math.abs(finalBarW - 240) < 0.5, `Expected final native stepper_bar width ~240, got ${finalBarW}`);

    console.log(
      `PASS [3/5]: Layer 1 (In-memory DOM model fast-check) === Layer 3 (Native ZUI) across all ${SHARED_INTERACTION_STEPS.length} steps (native tree_rebuilds=${nativeRes.trace[23].tree_rebuilds}, incremental_updates=${nativeRes.trace[23].incremental_updates}).`,
    );

    // 5. Assert 100% step-by-step parity: Layer 2 (REAL Headless Google Chrome DOM) === Layer 3 (Native ZUI)!
    if (browserRes) {
      assert.equal(browserRes.trace.length, SHARED_INTERACTION_STEPS.length);
      for (let i = 0; i < SHARED_INTERACTION_STEPS.length; i++) {
        const b = browserRes.trace[i];
        const n = nativeRes.trace[i];
        assert.equal(b.step, n.step);
        assert.equal(b.event_result.accepted, n.event_result.accepted, `Real Chrome vs Native step ${b.step}: accepted mismatch`);
        assert.equal(b.event_result.reason, n.event_result.reason, `Real Chrome vs Native step ${b.step}: reason mismatch`);
        assert.deepEqual(b.snapshot, n.snapshot, `Real Chrome vs Native step ${b.step}: canonical semantics mismatch`);
        assert.equal(b.focused_key, n.focused_key, `Real Chrome vs Native step ${b.step}: focused_key mismatch`);
        assert.equal(
          b.selections.filter_input.char_start,
          n.selections.filter_input.char_start,
          `Real Chrome vs Native step ${b.step}: selectionStart/char_start mismatch`,
        );
        assert.equal(
          b.selections.filter_input.char_end,
          n.selections.filter_input.char_end,
          `Real Chrome vs Native step ${b.step}: selectionEnd/char_end mismatch`,
        );
        assert.deepEqual(
          b.preedits.filter_input,
          n.preedits.filter_input,
          `Real Chrome vs Native step ${b.step}: IME preedit mismatch`,
        );
      }

      // Verify real Chrome live <input>.value during IME composition & after cancel/commit!
      assert.equal(browserRes.trace[20].raw_dom_values.filter_input, 'Z2-引ceshi', 'Chrome must display live preedit inside <input> during step 20');
      assert.equal(browserRes.trace[21].raw_dom_values.filter_input, 'Z2-引', 'Chrome must restore original <input>.value after IME cancel');
      assert.equal(browserRes.trace[22].raw_dom_values.filter_input, 'Z2-引hexin', 'Chrome must display live preedit inside <input> during step 22');
      assert.equal(browserRes.trace[23].raw_dom_values.filter_input, 'Z2-引核心', 'Chrome must commit IME text cleanly inside <input>');

      // Real Chrome getBoundingClientRect().width MUST match Native ZUI layout rect (200 -> 220 -> 240)!
      const chromeInitW = browserRes.trace[0].rects.stepper_bar.w;
      const chromeMidW = browserRes.trace[4].rects.stepper_bar.w;
      const chromeFinalW = browserRes.trace[23].rects.stepper_bar.w;
      assert.ok(Math.abs(chromeInitW - 200) < 0.5, `Expected Chrome initial getBoundingClientRect().width ~200, got ${chromeInitW}`);
      assert.ok(Math.abs(chromeMidW - 220) < 0.5, `Expected Chrome mid getBoundingClientRect().width ~220, got ${chromeMidW}`);
      assert.ok(Math.abs(chromeFinalW - 240) < 0.5, `Expected Chrome final getBoundingClientRect().width ~240, got ${chromeFinalW}`);
      assert.ok(Math.abs(chromeInitW - initBarW) < 0.5, 'Chrome vs Native initial stepper_bar width mismatch');
      assert.ok(Math.abs(chromeFinalW - finalBarW) < 0.5, 'Chrome vs Native final stepper_bar width mismatch');

      // Real Chrome incremental DOM patching MUST NOT recreate DOM nodes on prop-only updates!
      assert.equal(
        browserRes.trace[0].dom_creates,
        browserRes.trace[23].dom_creates,
        `Expected Chrome dom_creates to remain constant (${browserRes.trace[0].dom_creates}), got ${browserRes.trace[23].dom_creates}`,
      );
      assert.equal(browserRes.screenshots.length, 4, 'Expected 4 real Chrome PNG screenshots');

      console.log(
        `PASS [4/5]: Layer 2 (REAL ${browserRes.browser_version} DOM) === Layer 3 (Native ZUI) across all ${SHARED_INTERACTION_STEPS.length} steps:`,
      );
      console.log(
        `  - Real Chrome stepper_bar.getBoundingClientRect().width: ${chromeInitW}px -> ${chromeMidW}px -> ${chromeFinalW}px (Native ZUI: ${initBarW}px -> ${midBarW}px -> ${finalBarW}px)`,
      );
      console.log(
        `  - Unrelated update (step 4): Chrome activeElement=${browserRes.trace[4].focused_key} sel=${browserRes.trace[4].selections.filter_input.char_start}..${browserRes.trace[4].selections.filter_input.char_end} (dom_creates=${browserRes.trace[0].dom_creates}->${browserRes.trace[23].dom_creates}) === Native focused_key=${nativeRes.trace[4].focused_key} bytes=${nativeRes.trace[4].selections.filter_input.start_byte}..${nativeRes.trace[4].selections.filter_input.end_byte} char=${nativeRes.trace[4].selections.filter_input.char_start}..${nativeRes.trace[4].selections.filter_input.char_end} (tree_rebuilds=${nativeRes.trace[23].tree_rebuilds})`,
      );
      console.log(
        `  - Mid-CJK selection replace (steps 13-14): Chrome sel=${browserRes.trace[13].selections.filter_input.char_start}..${browserRes.trace[13].selections.filter_input.char_end} -> "${browserRes.trace[14].snapshot.text_values.filter_input}" (caret ${browserRes.trace[14].selections.filter_input.char_start}) === Native bytes=${nativeRes.trace[13].selections.filter_input.start_byte}..${nativeRes.trace[13].selections.filter_input.end_byte} -> "${nativeRes.trace[14].snapshot.text_values.filter_input}" (bytes ${nativeRes.trace[14].selections.filter_input.start_byte})`,
      );
      console.log(
        `  - Home/Insert/Delete/End/Backspace (steps 15-19): Chrome "${browserRes.trace[16].snapshot.text_values.filter_input}" -> "${browserRes.trace[17].snapshot.text_values.filter_input}" -> "${browserRes.trace[19].snapshot.text_values.filter_input}" (caret ${browserRes.trace[19].selections.filter_input.char_start}) === Native "${nativeRes.trace[19].snapshot.text_values.filter_input}" (bytes ${nativeRes.trace[19].selections.filter_input.start_byte}, char ${nativeRes.trace[19].selections.filter_input.char_start})`,
      );
      console.log(
        `  - IME Preedit -> Cancel -> Commit (steps 20-23): Chrome preedit="${browserRes.trace[20].preedits.filter_input.text}" -> cancel="${browserRes.trace[21].snapshot.text_values.filter_input}" -> commit="${browserRes.trace[23].snapshot.text_values.filter_input}" (caret ${browserRes.trace[23].selections.filter_input.char_start}) === Native "${nativeRes.trace[23].snapshot.text_values.filter_input}" (bytes ${nativeRes.trace[23].selections.filter_input.start_byte}, char ${nativeRes.trace[23].selections.filter_input.char_start})`,
      );
      console.log(
        `  - Real Chrome PNG screenshots: ${browserRes.screenshots.map((s) => `${path.basename(s.png_path)}(${s.bytes} B)`).join(', ')}`,
      );
    } else {
      console.log(
        skipBrowser
          ? 'SKIP [4/5]: Real browser DOM step skipped via --skip-browser.'
          : 'SKIP [4/5]: Real Chrome/Chromium/Edge binary not found on host (pass --require-browser to fail when absent).',
      );
    }

    // 6. Inspect real native font (Linux FreeType/HarfBuzz or Win32 GDI32) + SoftwareSurface PPM renders & pixel diffs
    assert.equal(nativeRes.renders.length, 4);
    const parsedPpms = nativeRes.renders.map((r) => {
      assert.equal(r.ppm_written, true, `Expected PPM written at ${r.ppm_path}`);
      assert.equal(
        typeof r.system_glyph_backend,
        'boolean',
        'Expected RENDER response to report boolean system_glyph_backend',
      );
      assert.equal(
        typeof r.system_glyphs,
        'boolean',
        'Expected RENDER response to report boolean system_glyphs',
      );
      if (process.platform === 'win32') {
        assert.equal(
          r.system_glyph_backend,
          true,
          `Expected active Win32 GDI32 system_glyph_backend=true, got ${r.system_glyph_backend}`,
        );
        assert.equal(
          r.system_glyphs,
          true,
          `Expected real Win32 GDI32 system_glyphs=true, got ${r.system_glyphs}`,
        );
      } else {
        assert.equal(r.freetype, true, 'Expected real Linux FreeType CJK renderer active');
        assert.equal(r.harfbuzz, true, 'Expected real Linux HarfBuzz CJK shaper active');
        assert.equal(r.system_glyphs, true, 'Expected real Linux system_glyphs=true');
      }
      assert.ok(r.glyphs > 30, `Expected >30 shaped CJK/Latin glyphs, got ${r.glyphs}`);
      assert.ok(r.masks > 15, `Expected >15 rasterized native glyph masks, got ${r.masks}`);
      const img = parsePpmP6(r.ppm_path);
      assert.ok(img.distinctColors >= 10, `Expected non-empty multi-color render, got ${img.distinctColors}`);
      return { meta: r, img };
    });

    const diffInitToLocked = diffPpmPixels(parsedPpms[0].img, parsedPpms[1].img);
    const diffLockedToMid = diffPpmPixels(parsedPpms[1].img, parsedPpms[2].img);
    const diffMidToImeFinal = diffPpmPixels(parsedPpms[2].img, parsedPpms[3].img);
    const diffInitToFinal = diffPpmPixels(parsedPpms[0].img, parsedPpms[3].img);

    assert.ok(diffInitToLocked.changedPixels > 500, `Expected substantial pixel diff initial->locked, got ${diffInitToLocked.changedPixels}`);
    assert.ok(diffLockedToMid.changedPixels > 500, `Expected substantial pixel diff locked->step10, got ${diffLockedToMid.changedPixels}`);
    assert.ok(diffMidToImeFinal.changedPixels > 100, `Expected non-empty pixel diff step10->ime_final, got ${diffMidToImeFinal.changedPixels}`);
    assert.ok(diffInitToFinal.changedPixels > 500, `Expected substantial pixel diff initial->final, got ${diffInitToFinal.changedPixels}`);
    assert.notEqual(parsedPpms[0].meta.checksum, parsedPpms[1].meta.checksum);
    assert.notEqual(parsedPpms[1].meta.checksum, parsedPpms[2].meta.checksum);
    assert.notEqual(parsedPpms[2].meta.checksum, parsedPpms[3].meta.checksum);
    assert.notEqual(parsedPpms[0].meta.checksum, parsedPpms[3].meta.checksum);

    const fontLabel = parsedPpms[0].meta.freetype
      ? 'Linux FreeType/HarfBuzz CJK'
      : parsedPpms[0].meta.system_glyph_backend
        ? 'Win32 GDI32 System Fonts (Segoe UI + Microsoft YaHei UI)'
        : 'Procedural Fallback Fonts';
    console.log(`PASS [5/5]: Real native ${fontLabel} + SoftwareSurface PPM renders & pixel diffs verified:`);
    for (const p of parsedPpms) {
      console.log(
        `  - ${p.meta.step}: ${p.img.width}x${p.img.height} (${p.img.fileBytes} B), glyphs=${p.meta.glyphs}, masks=${p.meta.masks}, colors=${p.img.distinctColors}, checksum=${p.meta.checksum}`,
      );
    }
    console.log(
      `  - Pixel diff initial -> locked:    ${diffInitToLocked.changedPixels}/${diffInitToLocked.totalPixels} px (${diffInitToLocked.changedPct}%)`,
    );
    console.log(
      `  - Pixel diff locked  -> step10:    ${diffLockedToMid.changedPixels}/${diffLockedToMid.totalPixels} px (${diffLockedToMid.changedPct}%)`,
    );
    console.log(
      `  - Pixel diff step10  -> ime_final: ${diffMidToImeFinal.changedPixels}/${diffMidToImeFinal.totalPixels} px (${diffMidToImeFinal.changedPct}%)`,
    );
    console.log(
      `  - Pixel diff initial -> ime_final: ${diffInitToFinal.changedPixels}/${diffInitToFinal.totalPixels} px (${diffInitToFinal.changedPct}%)`,
    );
    console.log(
      `  - Native TsBridgeRoot wire rollback proof: DomInnerHtml -> ${nativeRes.wire_rollback_proof.status} (code=${nativeRes.wire_rollback_proof.prop_code}, rev_preserved=${nativeRes.wire_rollback_proof.rev_preserved})`,
    );
    console.log(
      browserRes
        ? `=== W5 DUAL-TARGET PARITY PASSED (${SHARED_INTERACTION_STEPS.length} STEPS: DOM MODEL === REAL CHROME DOM === NATIVE ZUI ZERO-WEBVIEW) ===`
        : `=== W5 DUAL-TARGET PARITY PASSED (${SHARED_INTERACTION_STEPS.length} STEPS: DOM MODEL === NATIVE ZUI ZERO-WEBVIEW; real Chrome skipped) ===`,
    );
  } finally {
    if (!keepArtifactsDir) {
      try {
        fs.rmSync(tmpDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
      } catch {
        // Ignore transient temp cleanup lock
      }
    } else {
      if (!explicitNativeBin) {
        fs.rmSync(hostBin, { force: true });
      }
      console.log(`Artifacts preserved in: ${tmpDir}`);
    }
  }
}

main().catch((err) => {
  console.error('FAIL:', err);
  process.exit(1);
});
