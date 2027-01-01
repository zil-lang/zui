#!/usr/bin/env node
// ZUI Workstream W5 Dual-Target Parity Verifier (`tools/ts_dual_target/verify_dual_target.mjs`)
//
// Proves real same-source TypeScript consumption across:
//   Target 1: Web DOM Target (semantic HTML + compiled ZSS CSS)
//   Target 2: Native ZUI Desktop Target (compiled `apps/ts_native_host` ZIL binary, ZERO WebView!)
//
// Asserts:
//   - SupportLevel v0.6.2 §6.4 audit rejects Web-only APIs (`document.querySelector`, `window.alert`,
//     `innerHTML`, `getBoundingClientRect`, target forks `isWeb`, `<iframe>`, arbitrary CSS selectors)
//   - Native `zui_ts_bridge.TsBridgeRoot` rejects `DomInnerHtml` atomically with rollback
//   - 100% step-by-step parity between Web DOM and Native ZUI on roles, labels, checked, disabled,
//     UTF-8 Chinese text values, disabled-lock click/input rejection, and derived status
//   - Real Linux FreeType + HarfBuzz CJK glyph rendering and non-zero pixel diffs across native PPM frames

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
  // Skip single whitespace byte after maxval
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
  // 1. Source-level Web-only API rejections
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

  // 2. Runtime VNode tag & prop rejections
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

// Exact same interaction script executed on BOTH Web DOM and Native ZUI Desktop!
const SHARED_INTERACTION_STEPS = [
  { name: 'step_0_initial', action: 'observe', ppmName: 'frame_0_initial.ppm' },
  { name: 'step_1_toggle_high_refresh', action: 'click', key: 'high_refresh_switch' },
  { name: 'step_2_type_chinese_query', action: 'input', key: 'filter_input', text: '渲染' },
  { name: 'step_3_enable_power_lock', action: 'click', key: 'power_lock_switch', ppmName: 'frame_3_locked.ppm' },
  { name: 'step_4_locked_click_rejected', action: 'click', key: 'high_refresh_switch' },
  { name: 'step_5_locked_input_rejected', action: 'input', key: 'filter_input', text: '非法修改' },
  { name: 'step_6_unlock_power_lock', action: 'click', key: 'power_lock_switch' },
  { name: 'step_7_stepper_inc_1', action: 'click', key: 'stepper_inc' },
  { name: 'step_8_stepper_inc_2_final', action: 'click', key: 'stepper_inc', ppmName: 'frame_8_final.ppm' },
];

async function main() {
  const args = process.argv.slice(2);
  let keepArtifactsDir = null;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--keep-artifacts' && i + 1 < args.length) {
      keepArtifactsDir = path.resolve(args[i + 1]);
      i += 1;
    }
  }

  const zilBin = resolveZilCompiler();
  const componentPath = path.join(REPO_ROOT, 'examples/ts_same_source/settings_card.ts');
  const hostPkgDir = path.join(REPO_ROOT, 'apps/ts_native_host');

  console.log('=== ZUI W5 Dual-Target Same-Source TypeScript Verification (ZERO WebView) ===');
  console.log(`Component: ${path.relative(REPO_ROOT, componentPath)}`);
  console.log(`Compiler:  ${zilBin}`);
  console.log(`Node.js:   ${process.version}`);

  // 1. Negative SupportLevel v0.6.2 §6.4 audit tests
  runNegativeSupportLevelAuditTests();
  console.log('PASS [1/4]: v0.6.2 §6.4 SupportLevel audit rejected all Web-only APIs (document.querySelector, window.alert, innerHTML, getBoundingClientRect, isWeb, <iframe>, raw CSS).');

  // 2. Compile Native ZUI Desktop Host binary (`apps/ts_native_host`)
  const tmpDir = keepArtifactsDir || fs.mkdtempSync(path.join(os.tmpdir(), 'zui-w5-dual-'));
  fs.mkdirSync(tmpDir, { recursive: true });
  const hostBin = path.join(tmpDir, 'ts_native_host');

  try {
    execFileSync(zilBin, ['lock', hostPkgDir], { stdio: 'pipe' });
    execFileSync(zilBin, ['build', hostPkgDir, '-o', hostBin], { stdio: 'pipe' });
    assert.ok(fs.existsSync(hostBin), 'Expected compiled ts_native_host binary to exist');
    console.log('PASS [2/4]: Compiled native ZUI desktop host (apps/ts_native_host) cleanly.');

    // 3. Run EXACT SAME `.ts` component & interaction script on BOTH targets
    const domRes = await runDomTargetScript(componentPath, SHARED_INTERACTION_STEPS);
    const nativeRes = await runNativeZuiTargetScript(hostBin, componentPath, SHARED_INTERACTION_STEPS, {
      ppmDir: tmpDir,
    });

    // Save HTML + CSS artifacts if keeping artifacts
    if (keepArtifactsDir) {
      fs.writeFileSync(path.join(tmpDir, 'web_dom_output.html'), domRes.html + '\n', 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'web_dom_output.css'), domRes.css + '\n', 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'dom_trace.json'), JSON.stringify(domRes.trace, null, 2), 'utf8');
      fs.writeFileSync(path.join(tmpDir, 'native_trace.json'), JSON.stringify(nativeRes.trace, null, 2), 'utf8');
    }

    // Verify rendered HTML & CSS from Web DOM target
    assert.ok(domRes.html.includes('渲染与语言设置'), 'DOM HTML must contain Chinese title');
    assert.ok(domRes.html.includes('value="渲染"'), 'DOM HTML must contain Chinese input value');
    assert.ok(domRes.css.includes('.Panel'), 'DOM CSS must include compiled ZSS .Panel rule');

    // Verify native wire-level UnsupportedWebOnly rollback proof
    assert.equal(nativeRes.wire_rollback_proof.status, 'RejectedUnsupportedProp');
    assert.equal(nativeRes.wire_rollback_proof.prop_code, 900);
    assert.equal(nativeRes.wire_rollback_proof.rev_preserved, true);

    // 4. Assert 100% step-by-step parity between Web DOM and Native ZUI Desktop!
    assert.equal(domRes.trace.length, SHARED_INTERACTION_STEPS.length);
    assert.equal(nativeRes.trace.length, SHARED_INTERACTION_STEPS.length);

    for (let i = 0; i < SHARED_INTERACTION_STEPS.length; i++) {
      const d = domRes.trace[i];
      const n = nativeRes.trace[i];
      assert.equal(n.step, d.step);
      assert.equal(n.event_result.accepted, d.event_result.accepted, `Step ${d.step}: accepted mismatch`);
      assert.equal(n.event_result.reason, d.event_result.reason, `Step ${d.step}: reason mismatch`);
      assert.deepEqual(n.snapshot, d.snapshot, `Step ${d.step}: canonical semantics snapshot mismatch!`);
    }

    // Verify critical behavioral assertions explicitly
    assert.equal(nativeRes.trace[0].snapshot.derived_status, '状态: 60Hz | 关键字=无 | 宽度=200px | 锁定=否');
    assert.equal(nativeRes.trace[1].snapshot.checked.high_refresh_switch, true);
    assert.equal(nativeRes.trace[2].snapshot.text_values.filter_input, '渲染');
    assert.equal(nativeRes.trace[3].snapshot.checked.power_lock_switch, true);
    assert.equal(nativeRes.trace[3].snapshot.disabled.high_refresh_switch, true);
    assert.equal(nativeRes.trace[3].snapshot.disabled.filter_input, true);
    assert.equal(nativeRes.trace[3].snapshot.disabled.stepper_inc, true);
    assert.equal(nativeRes.trace[4].event_result.accepted, false);
    assert.equal(nativeRes.trace[4].event_result.reason, 'disabled');
    assert.equal(nativeRes.trace[4].snapshot.checked.high_refresh_switch, true);
    assert.equal(nativeRes.trace[5].event_result.accepted, false);
    assert.equal(nativeRes.trace[5].event_result.reason, 'disabled');
    assert.equal(nativeRes.trace[5].snapshot.text_values.filter_input, '渲染');
    assert.equal(nativeRes.trace[6].snapshot.checked.power_lock_switch, false);
    assert.equal(nativeRes.trace[6].snapshot.disabled.stepper_inc, false);
    assert.equal(nativeRes.trace[8].snapshot.derived_status, '状态: 120Hz | 关键字=渲染 | 宽度=240px | 锁定=否');

    // Verify native stepper_bar layout rect grew from 200px to 240px!
    const initBarW = nativeRes.trace[0].rects.stepper_bar.w;
    const finalBarW = nativeRes.trace[8].rects.stepper_bar.w;
    assert.ok(Math.abs(initBarW - 200) < 0.5, `Expected initial stepper_bar width ~200, got ${initBarW}`);
    assert.ok(Math.abs(finalBarW - 240) < 0.5, `Expected final stepper_bar width ~240, got ${finalBarW}`);

    console.log(
      `PASS [3/4]: 100% dual-target parity verified across all ${SHARED_INTERACTION_STEPS.length} interaction steps (DOM === Native ZUI ZERO-WebView).`,
    );

    // 5. Inspect real native FreeType/HarfBuzz + SoftwareSurface PPM renders & pixel diffs
    assert.equal(nativeRes.renders.length, 3);
    const parsedPpms = nativeRes.renders.map((r) => {
      assert.equal(r.ppm_written, true, `Expected PPM written at ${r.ppm_path}`);
      assert.equal(r.freetype, true, 'Expected real Linux FreeType CJK renderer active');
      assert.equal(r.harfbuzz, true, 'Expected real Linux HarfBuzz CJK shaper active');
      assert.ok(r.glyphs > 30, `Expected >30 shaped CJK/Latin glyphs, got ${r.glyphs}`);
      assert.ok(r.masks > 15, `Expected >15 rasterized FreeType glyph masks, got ${r.masks}`);
      const img = parsePpmP6(r.ppm_path);
      assert.ok(img.distinctColors >= 10, `Expected non-empty multi-color render, got ${img.distinctColors}`);
      return { meta: r, img };
    });

    const diffInitToLocked = diffPpmPixels(parsedPpms[0].img, parsedPpms[1].img);
    const diffLockedToFinal = diffPpmPixels(parsedPpms[1].img, parsedPpms[2].img);
    const diffInitToFinal = diffPpmPixels(parsedPpms[0].img, parsedPpms[2].img);

    assert.ok(diffInitToLocked.changedPixels > 500, `Expected substantial pixel diff initial->locked, got ${diffInitToLocked.changedPixels}`);
    assert.ok(diffLockedToFinal.changedPixels > 500, `Expected substantial pixel diff locked->final, got ${diffLockedToFinal.changedPixels}`);
    assert.ok(diffInitToFinal.changedPixels > 500, `Expected substantial pixel diff initial->final, got ${diffInitToFinal.changedPixels}`);
    assert.notEqual(parsedPpms[0].meta.checksum, parsedPpms[1].meta.checksum);
    assert.notEqual(parsedPpms[1].meta.checksum, parsedPpms[2].meta.checksum);
    assert.notEqual(parsedPpms[0].meta.checksum, parsedPpms[2].meta.checksum);

    console.log('PASS [4/4]: Real native FreeType/HarfBuzz CJK + SoftwareSurface PPM renders & pixel diffs verified:');
    for (const p of parsedPpms) {
      console.log(
        `  - ${p.meta.step}: ${p.img.width}x${p.img.height} (${p.img.fileBytes} B), glyphs=${p.meta.glyphs}, masks=${p.meta.masks}, colors=${p.img.distinctColors}, checksum=${p.meta.checksum}`,
      );
    }
    console.log(
      `  - Pixel diff initial -> locked: ${diffInitToLocked.changedPixels}/${diffInitToLocked.totalPixels} px (${diffInitToLocked.changedPct}%)`,
    );
    console.log(
      `  - Pixel diff locked  -> final:  ${diffLockedToFinal.changedPixels}/${diffLockedToFinal.totalPixels} px (${diffLockedToFinal.changedPct}%)`,
    );
    console.log(
      `  - Pixel diff initial -> final:  ${diffInitToFinal.changedPixels}/${diffInitToFinal.totalPixels} px (${diffInitToFinal.changedPct}%)`,
    );
    console.log(`  - Native stepper_bar layout width: ${initBarW}px -> ${finalBarW}px`);
    console.log(
      `  - Native TsBridgeRoot wire rollback proof: DomInnerHtml -> ${nativeRes.wire_rollback_proof.status} (code=${nativeRes.wire_rollback_proof.prop_code}, rev_preserved=${nativeRes.wire_rollback_proof.rev_preserved})`,
    );
    console.log('=== W5 DUAL-TARGET PARITY PASSED (100% DOM === NATIVE ZUI, ZERO WEBVIEW) ===');
  } finally {
    if (!keepArtifactsDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    } else {
      fs.rmSync(hostBin, { force: true });
      console.log(`Artifacts preserved in: ${tmpDir}`);
    }
  }
}

main().catch((err) => {
  console.error('FAIL:', err);
  process.exit(1);
});
