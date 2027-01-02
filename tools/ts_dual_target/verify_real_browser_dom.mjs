#!/usr/bin/env node
// Layer 2 (Real Browser DOM Target): Real Headless Google Chrome / Chromium Verifier
// (`tools/ts_dual_target/verify_real_browser_dom.mjs`)
//
// Zero npm dependencies! Uses Node.js 22 built-in `http`, `fetch`, `WebSocket`, and
// `module.stripTypeScriptTypes` to:
//   1. Serve the EXACT SAME `examples/ts_same_source/settings_card.ts` over local HTTP
//      (with only TS type annotations stripped on-the-fly — ZERO separate copy!).
//   2. Launch REAL headless Google Chrome / Chromium and mount the component via
//      `browser_dom_adapter.mjs` into real browser DOM + ZSS CSS + real `style.width`/`style.height`.
//   3. Drive REAL user interactions via Chrome DevTools Protocol (CDP):
//      - `Input.dispatchMouseEvent` at live `getBoundingClientRect()` centers
//      - `Input.insertText` for real Chinese UTF-8 input (`"渲染"`)
//      - `Input.dispatchKeyEvent` (`ArrowLeft`) for real caret movement
//      - Unrelated incremental DOM update proving `document.activeElement` & `selectionStart`/`selectionEnd`
//        stay intact with ZERO DOM node recreation (`dom_creates` unchanged!)
//      - Real browser disabled rejection on clicks & text input + focus revocation on disable
//      - Real `getBoundingClientRect().width` layout measurement (`200 -> 220 -> 240`)
//      - Real Chrome `Page.captureScreenshot` PNG capture

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import { stripTypeScriptTypes } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { auditPortableSource } from './portable_runtime.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '../..');

export function findChromeBinary() {
  const candidates = [
    process.env.CHROME_BIN,
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
    'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
    'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
    'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
    'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
  ].filter(Boolean);
  for (const c of candidates) {
    if (fs.existsSync(c)) return c;
  }
  return null;
}

class CdpClient {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.ws = null;
    this.nextId = 1;
    this.pending = new Map();
    this.eventHandlers = new Map();
  }

  async connect() {
    await new Promise((resolve, reject) => {
      const ws = new WebSocket(this.wsUrl);
      this.ws = ws;
      ws.addEventListener('open', () => resolve());
      ws.addEventListener('error', (err) => reject(new Error(`CDP WebSocket error: ${err?.message || err}`)));
      ws.addEventListener('message', (ev) => {
        const msg = JSON.parse(String(ev.data));
        if (msg.id && this.pending.has(msg.id)) {
          const { resolve: res, reject: rej } = this.pending.get(msg.id);
          this.pending.delete(msg.id);
          if (msg.error) {
            rej(new Error(`CDP ${msg.error.code}: ${msg.error.message}`));
          } else {
            res(msg.result);
          }
        } else if (msg.method && this.eventHandlers.has(msg.method)) {
          for (const fn of this.eventHandlers.get(msg.method)) {
            fn(msg.params);
          }
        }
      });
    });
  }

  on(method, fn) {
    if (!this.eventHandlers.has(method)) this.eventHandlers.set(method, []);
    this.eventHandlers.get(method).push(fn);
  }

  send(method, params = {}) {
    return new Promise((resolve, reject) => {
      const id = this.nextId++;
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async evalJson(expression) {
    const res = await this.send('Runtime.evaluate', {
      expression,
      returnByValue: true,
      awaitPromise: true,
    });
    if (res.exceptionDetails) {
      const txt = res.exceptionDetails.exception?.description || res.exceptionDetails.text || 'unknown JS exception';
      throw new Error(`Browser JS exception: ${txt}`);
    }
    return res.result ? res.result.value : undefined;
  }

  close() {
    if (this.ws && this.ws.readyState <= 1) {
      this.ws.close();
    }
  }
}

function startSameSourceHttpServer(repoRoot, tsComponentPath) {
  const relTs = '/' + path.relative(repoRoot, path.resolve(tsComponentPath)).split(path.sep).join('/');
  const htmlPage = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <title>ZUI W5 Same-Source Real Browser DOM Target</title>
  <style>
    html, body {
      margin: 0;
      padding: 12px;
      background: #0f172a;
      color: #f1f5f9;
      font-family: system-ui, "Noto Sans CJK SC", "WenQuanYi Zen Hei", sans-serif;
    }
  </style>
</head>
<body>
  <div id="app"></div>
  <script type="module">
    import SettingsCard from ${JSON.stringify(relTs)};
    import { mountPortableComponentToRealDom } from '/tools/ts_dual_target/browser_dom_adapter.mjs';

    const container = document.getElementById('app');
    const mount = mountPortableComponentToRealDom(SettingsCard, container);
    window.__ZUI_REAL_DOM__ = {
      ready: true,
      componentSourcePath: ${JSON.stringify(relTs)},
      mount,
    };
  </script>
</body>
</html>`;

  const server = http.createServer((req, res) => {
    const urlPath = (req.url || '/').split('?')[0];
    if (urlPath === '/' || urlPath === '/index.html') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(htmlPage);
      return;
    }

    const safeRel = path.normalize(urlPath).replace(/^(\.\.[/\\])+/, '').replace(/^[/\\]+/, '');
    const absFile = path.resolve(repoRoot, safeRel);
    const rootPrefix = repoRoot + path.sep;
    const inRoot = process.platform === 'win32'
      ? absFile.toLowerCase().startsWith(rootPrefix.toLowerCase())
      : absFile.startsWith(rootPrefix);
    if (!inRoot || !fs.existsSync(absFile)) {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end(`Not found: ${urlPath}`);
      return;
    }

    try {
      const raw = fs.readFileSync(absFile, 'utf8');
      if (absFile.endsWith('.ts')) {
        // Serve the EXACT SAME .ts file on disk with ONLY TypeScript type annotations stripped on-the-fly!
        const stripped = stripTypeScriptTypes(raw, { mode: 'strip' });
        res.writeHead(200, { 'Content-Type': 'text/javascript; charset=utf-8' });
        res.end(stripped);
        return;
      }
      if (absFile.endsWith('.mjs') || absFile.endsWith('.js')) {
        res.writeHead(200, { 'Content-Type': 'text/javascript; charset=utf-8' });
        res.end(raw);
        return;
      }
      res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end(raw);
    } catch (err) {
      res.writeHead(500, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end(String(err));
    }
  });

  return new Promise((resolve, reject) => {
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({
        server,
        baseUrl: `http://127.0.0.1:${addr.port}`,
        relTs,
      });
    });
  });
}

async function launchHeadlessChrome(chromePath, startUrl, profileDir) {
  const args = [
    '--headless=new',
    '--no-sandbox',
    '--disable-gpu',
    '--disable-dev-shm-usage',
    '--disable-background-networking',
    '--disable-default-apps',
    '--disable-extensions',
    '--no-first-run',
    '--window-size=640,480',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    startUrl,
  ];
  const proc = spawn(chromePath, args, { stdio: ['ignore', 'pipe', 'pipe'] });
  const stderrChunks = [];

  const debugPort = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      reject(new Error(`Timed out waiting for headless Chrome DevTools URL. stderr:\n${stderrChunks.join('')}`));
    }, 15000);

    proc.stderr.on('data', (chunk) => {
      const text = chunk.toString('utf8');
      stderrChunks.push(text);
      const m = stderrChunks.join('').match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//);
      if (m) {
        clearTimeout(timer);
        resolve(Number(m[1]));
      }
    });

    proc.on('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`Chrome exited prematurely with code ${code}. stderr:\n${stderrChunks.join('')}`));
    });
  });

  // Fetch the page WebSocket endpoint from /json/list
  let pageWsUrl = null;
  let browserVersion = 'unknown';
  for (let attempt = 0; attempt < 30; attempt++) {
    try {
      const verRes = await fetch(`http://127.0.0.1:${debugPort}/json/version`);
      if (verRes.ok) {
        const verJson = await verRes.json();
        browserVersion = verJson.Browser || browserVersion;
      }
      const listRes = await fetch(`http://127.0.0.1:${debugPort}/json/list`);
      if (listRes.ok) {
        const targets = await listRes.json();
        const pageTarget = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
        if (pageTarget) {
          pageWsUrl = pageTarget.webSocketDebuggerUrl;
          break;
        }
      }
    } catch {
      // retry briefly while DevTools finishes initializing
    }
    await new Promise((r) => setTimeout(r, 100));
  }

  if (!pageWsUrl) {
    proc.kill('SIGTERM');
    throw new Error('Failed to locate CDP page target WebSocket URL');
  }

  return { proc, debugPort, pageWsUrl, browserVersion };
}

export async function runRealBrowserDomScript(tsComponentPath, steps, { screenshotDir, chromePath } = {}) {
  const resolvedChrome = chromePath || findChromeBinary();
  if (!resolvedChrome) {
    throw new Error('No Google Chrome / Chromium binary found for real browser DOM verification');
  }

  const absTsPath = path.resolve(tsComponentPath);
  const srcText = fs.readFileSync(absTsPath, 'utf8');
  const audit = auditPortableSource(srcText, absTsPath);
  assert.equal(audit.ok, true, `Portable audit failed on ${absTsPath}`);

  const profileDir = fs.mkdtempSync(path.join(os.tmpdir(), 'zui-w5-chrome-'));
  const { server, baseUrl, relTs } = await startSameSourceHttpServer(REPO_ROOT, absTsPath);
  let chrome = null;
  let cdp = null;

  try {
    chrome = await launchHeadlessChrome(chromePath || resolvedChrome, `${baseUrl}/`, profileDir);
    cdp = new CdpClient(chrome.pageWsUrl);
    await cdp.connect();

    const pageErrors = [];
    cdp.on('Runtime.exceptionThrown', (params) => {
      const desc = params?.exceptionDetails?.exception?.description || params?.exceptionDetails?.text || 'page exception';
      pageErrors.push(desc);
    });

    await cdp.send('Runtime.enable');
    await cdp.send('Page.enable');
    await cdp.send('Emulation.setDeviceMetricsOverride', {
      width: 640,
      height: 480,
      deviceScaleFactor: 1,
      mobile: false,
    });

    // Wait for ES module SettingsCard to load & mount into real DOM
    let ready = false;
    for (let i = 0; i < 60; i++) {
      ready = await cdp.evalJson('Boolean(window.__ZUI_REAL_DOM__ && window.__ZUI_REAL_DOM__.ready)');
      if (ready) break;
      await new Promise((r) => setTimeout(r, 100));
    }
    if (!ready) {
      throw new Error(`Real browser DOM did not become ready. Page errors: ${pageErrors.join('; ')}`);
    }
    if (pageErrors.length > 0) {
      throw new Error(`Uncaught browser errors during mount: ${pageErrors.join('; ')}`);
    }

    const loadedRelPath = await cdp.evalJson('window.__ZUI_REAL_DOM__.componentSourcePath');
    assert.equal(loadedRelPath, relTs, 'Browser must load exact same settings_card.ts');

    const trace = [];
    const screenshots = [];

    const readLiveState = () => cdp.evalJson('window.__ZUI_REAL_DOM__.mount.snapshotLiveDom()');

    for (const step of steps) {
      const before = await readLiveState();
      let eventResult = { accepted: true, reason: 'ok' };

      if (step.action === 'click') {
        const rect = before.rects[step.key];
        assert.ok(rect && rect.w > 0 && rect.h > 0, `Real Chrome DOM missing valid rect for "${step.key}": ${JSON.stringify(rect)}`);
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        const cx = rect.x + rect.w * 0.5;
        const cy = rect.y + rect.h * 0.5;

        // Dispatch REAL browser mouse click at live getBoundingClientRect() center!
        await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: cx, y: cy });
        await cdp.send('Input.dispatchMouseEvent', {
          type: 'mousePressed',
          x: cx,
          y: cy,
          button: 'left',
          clickCount: 1,
        });
        await cdp.send('Input.dispatchMouseEvent', {
          type: 'mouseReleased',
          x: cx,
          y: cy,
          button: 'left',
          clickCount: 1,
        });

        const afterClick = await readLiveState();
        if (wasDisabled && afterClick.snapshot.published_rev === before.snapshot.published_rev) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else if (afterClick.snapshot.published_rev > before.snapshot.published_rev) {
          eventResult = { accepted: true, reason: 'ok', key: step.key };
        } else {
          eventResult = { accepted: false, reason: 'no_effect', key: step.key };
        }
      } else if (step.action === 'click_preserve_focus') {
        // Real DOM click() on an unrelated control while filter_input holds focus,
        // proving incremental DOM patching preserves document.activeElement & selectionStart/End!
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        await cdp.evalJson(`(() => {
          const rec = window.__ZUI_REAL_DOM__.mount.findByKey(${JSON.stringify(step.key)});
          if (!rec) throw new Error('Missing element for key ' + ${JSON.stringify(step.key)});
          rec.controlEl.click();
        })()`);
        const afterClick = await readLiveState();
        if (wasDisabled && afterClick.snapshot.published_rev === before.snapshot.published_rev) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else if (afterClick.snapshot.published_rev > before.snapshot.published_rev) {
          eventResult = { accepted: true, reason: 'ok', key: step.key };
        } else {
          eventResult = { accepted: false, reason: 'no_effect', key: step.key };
        }
      } else if (step.action === 'focus') {
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else {
          const ok = await cdp.evalJson(`(() => {
            const rec = window.__ZUI_REAL_DOM__.mount.findByKey(${JSON.stringify(step.key)});
            if (!rec || rec.controlEl.disabled) return false;
            rec.controlEl.focus();
            return document.activeElement === rec.controlEl;
          })()`);
          eventResult = ok
            ? { accepted: true, reason: 'ok', key: step.key }
            : { accepted: false, reason: 'disabled', key: step.key };
        }
      } else if (step.action === 'input') {
        const rect = before.rects[step.key];
        assert.ok(rect && rect.w > 0 && rect.h > 0, `Real Chrome DOM missing valid rect for "${step.key}"`);
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        const cx = rect.x + rect.w * 0.5;
        const cy = rect.y + rect.h * 0.5;

        // Click <input> to focus ONLY when it is not already focused (so an active mid-string caret
        // moved via ArrowLeft / preserved across unrelated updates is NOT reset to the end before typing!).
        if (before.focused_key !== step.key) {
          await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: cx, y: cy });
          await cdp.send('Input.dispatchMouseEvent', {
            type: 'mousePressed',
            x: cx,
            y: cy,
            button: 'left',
            clickCount: 1,
          });
          await cdp.send('Input.dispatchMouseEvent', {
            type: 'mouseReleased',
            x: cx,
            y: cy,
            button: 'left',
            clickCount: 1,
          });
        }
        await cdp.send('Input.insertText', { text: step.text });

        const afterInput = await readLiveState();
        if (wasDisabled && afterInput.snapshot.published_rev === before.snapshot.published_rev) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else if (afterInput.snapshot.published_rev > before.snapshot.published_rev) {
          const editSeq = await cdp.evalJson('window.__ZUI_REAL_DOM__.mount.editSeq');
          eventResult = { accepted: true, reason: 'ok', key: step.key, edit_seq: editSeq };
        } else {
          eventResult = { accepted: false, reason: 'no_effect', key: step.key };
        }
      } else if (step.action === 'set_caret') {
        // Move real browser caret using REAL CDP ArrowLeft / ArrowRight key events!
        const curSel = before.selections[step.key];
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled || !curSel) {
          eventResult = { accepted: false, reason: wasDisabled ? 'disabled' : 'not_found', key: step.key };
        } else {
          const delta = step.charIndex - curSel.char_start;
          const key = delta < 0 ? 'ArrowLeft' : 'ArrowRight';
          const code = key;
          const vk = delta < 0 ? 37 : 39;
          for (let k = 0; k < Math.abs(delta); k++) {
            await cdp.send('Input.dispatchKeyEvent', {
              type: 'keyDown',
              key,
              code,
              windowsVirtualKeyCode: vk,
              nativeVirtualKeyCode: vk,
            });
            await cdp.send('Input.dispatchKeyEvent', {
              type: 'keyUp',
              key,
              code,
              windowsVirtualKeyCode: vk,
              nativeVirtualKeyCode: vk,
            });
          }
          eventResult = { accepted: true, reason: 'ok', key: step.key, char_index: step.charIndex };
        }
      } else if (step.action === 'key_edit') {
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else {
          if (before.focused_key !== step.key) {
            await cdp.evalJson(`(() => {
              const rec = window.__ZUI_REAL_DOM__.mount.findByKey(${JSON.stringify(step.key)});
              if (rec) rec.controlEl.focus();
            })()`);
          }
          const vkMap = {
            Home: 36,
            End: 35,
            ArrowLeft: 37,
            ArrowRight: 39,
            Backspace: 8,
            Delete: 46,
          };
          const vk = vkMap[step.editKey];
          assert.ok(vk !== undefined, `Unsupported key_edit key "${step.editKey}"`);
          const modifiers = step.shift ? 8 : 0; // CDP Shift modifier bit = 8
          const repeat = step.repeat || 1;
          for (let r = 0; r < repeat; r++) {
            await cdp.send('Input.dispatchKeyEvent', {
              type: 'keyDown',
              key: step.editKey,
              code: step.editKey,
              windowsVirtualKeyCode: vk,
              nativeVirtualKeyCode: vk,
              modifiers,
            });
            await cdp.send('Input.dispatchKeyEvent', {
              type: 'keyUp',
              key: step.editKey,
              code: step.editKey,
              windowsVirtualKeyCode: vk,
              nativeVirtualKeyCode: vk,
              modifiers,
            });
          }
          eventResult = { accepted: true, reason: 'ok', key: step.key };
        }
      } else if (step.action === 'ime_preedit') {
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else {
          if (before.focused_key !== step.key) {
            await cdp.evalJson(`(() => {
              const rec = window.__ZUI_REAL_DOM__.mount.findByKey(${JSON.stringify(step.key)});
              if (rec) rec.controlEl.focus();
            })()`);
          }
          // Drive REAL browser IME composition via CDP Input.imeSetComposition!
          await cdp.send('Input.imeSetComposition', {
            text: step.text,
            selectionStart: step.text.length,
            selectionEnd: step.text.length,
          });
          eventResult = { accepted: true, reason: 'ok', key: step.key };
        }
      } else if (step.action === 'ime_cancel') {
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else {
          // Cancel active real browser IME composition via empty Input.imeSetComposition!
          await cdp.send('Input.imeSetComposition', {
            text: '',
            selectionStart: 0,
            selectionEnd: 0,
          });
          eventResult = { accepted: true, reason: 'ok', key: step.key };
        }
      } else if (step.action === 'ime_commit') {
        const wasDisabled = Boolean(before.snapshot.disabled[step.key]);
        if (wasDisabled) {
          eventResult = { accepted: false, reason: 'disabled', key: step.key };
        } else {
          if (before.focused_key !== step.key) {
            await cdp.evalJson(`(() => {
              const rec = window.__ZUI_REAL_DOM__.mount.findByKey(${JSON.stringify(step.key)});
              if (rec) rec.controlEl.focus();
            })()`);
          }
          // Commit active real browser IME composition via CDP Input.insertText!
          await cdp.send('Input.insertText', { text: step.text });
          const afterCommit = await readLiveState();
          if (afterCommit.snapshot.published_rev > before.snapshot.published_rev) {
            const editSeq = await cdp.evalJson('window.__ZUI_REAL_DOM__.mount.editSeq');
            eventResult = { accepted: true, reason: 'ok', key: step.key, edit_seq: editSeq };
          } else {
            eventResult = { accepted: false, reason: 'no_effect', key: step.key };
          }
        }
      }

      if (pageErrors.length > 0) {
        throw new Error(`Uncaught browser errors during step "${step.name}": ${pageErrors.join('; ')}`);
      }

      const live = await readLiveState();
      let screenshotInfo = null;
      if (step.pngName && screenshotDir) {
        const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
        const pngBuf = Buffer.from(shot.data, 'base64');
        // Verify PNG magic signature: 89 50 4E 47 0D 0A 1A 0A
        assert.equal(pngBuf.subarray(0, 8).toString('hex'), '89504e470d0a1a0a', 'Invalid PNG header from Chrome screenshot');
        const pngPath = path.join(screenshotDir, step.pngName);
        fs.writeFileSync(pngPath, pngBuf);
        screenshotInfo = {
          step: step.name,
          png_path: pngPath,
          bytes: pngBuf.length,
        };
        screenshots.push(screenshotInfo);
      }

      trace.push({
        step: step.name,
        action: step.action,
        event_result: eventResult,
        snapshot: live.snapshot,
        rects: live.rects,
        focused_key: live.focused_key,
        selections: live.selections,
        preedits: live.preedits || {},
        raw_dom_values: live.raw_dom_values || {},
        dom_creates: live.dom_creates,
        dom_patches: live.dom_patches,
        screenshot: screenshotInfo,
      });
    }

    return {
      target: 'real_browser_chromium_dom',
      browser_version: chrome.browserVersion,
      chrome_path: resolvedChrome,
      component_url: `${baseUrl}${relTs}`,
      audit,
      screenshots,
      trace,
    };
  } finally {
    if (cdp) {
      try { await cdp.send('Browser.close'); } catch {}
      cdp.close();
    }
    if (chrome && chrome.proc) {
      const waitExit = new Promise((resolve) => {
        if (chrome.proc.exitCode !== null) return resolve();
        chrome.proc.once('exit', () => resolve());
        setTimeout(resolve, 400);
      });
      try { chrome.proc.kill('SIGTERM'); } catch {}
      await waitExit;
      if (chrome.proc.exitCode === null) {
        try { chrome.proc.kill('SIGKILL'); } catch {}
        await new Promise((r) => setTimeout(r, 150));
      }
    }
    await new Promise((resolve) => server.close(() => resolve()));
    try {
      fs.rmSync(profileDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
    } catch {
      // Ignore transient ENOTEMPTY / file-lock during headless browser profile teardown
    }
  }
}

// Standalone execution entry point
if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  const steps = [
    { name: 'step_0_initial', action: 'observe', pngName: 'chrome_0_initial.png' },
    { name: 'step_1_toggle_high_refresh', action: 'click', key: 'high_refresh_switch' },
    { name: 'step_2_type_chinese_query', action: 'input', key: 'filter_input', text: '渲染' },
    { name: 'step_3_move_caret_mid_cjk', action: 'set_caret', key: 'filter_input', charIndex: 1 },
    { name: 'step_4_unrelated_stepper_preserves_focus_caret', action: 'click_preserve_focus', key: 'stepper_inc' },
    { name: 'step_5_insert_mid_cjk_at_caret', action: 'input', key: 'filter_input', text: '新' },
    { name: 'step_6_enable_power_lock_revokes_focus', action: 'click_preserve_focus', key: 'power_lock_switch', pngName: 'chrome_6_locked.png' },
    { name: 'step_7_locked_click_rejected', action: 'click', key: 'high_refresh_switch' },
    { name: 'step_8_locked_input_rejected', action: 'input', key: 'filter_input', text: '非法修改' },
    { name: 'step_9_unlock_power_lock', action: 'click', key: 'power_lock_switch' },
    { name: 'step_10_stepper_inc_final', action: 'click', key: 'stepper_inc', pngName: 'chrome_10_final.png' },
  ];
  const tmpShotDir = fs.mkdtempSync(path.join(os.tmpdir(), 'zui-w5-chrome-shots-'));
  try {
    const res = await runRealBrowserDomScript(
      path.join(REPO_ROOT, 'examples/ts_same_source/settings_card.ts'),
      steps,
      { screenshotDir: tmpShotDir },
    );
    console.log(`Real Browser: ${res.browser_version} (${res.chrome_path})`);
    console.log(`stepper_bar getBoundingClientRect().width: ${res.trace[0].rects.stepper_bar.w} -> ${res.trace[4].rects.stepper_bar.w} -> ${res.trace[10].rects.stepper_bar.w}`);
    console.log(`Step 4 focus=${res.trace[4].focused_key}, sel=${JSON.stringify(res.trace[4].selections.filter_input)}, dom_creates=${res.trace[0].dom_creates}->${res.trace[4].dom_creates}`);
    console.log(`Step 5 mid-CJK insert: value="${res.trace[5].snapshot.text_values.filter_input}", sel=${JSON.stringify(res.trace[5].selections.filter_input)}`);
    console.log(`Step 6 (locked) focus=${res.trace[6].focused_key}, disabled=${res.trace[6].snapshot.disabled.filter_input}`);
    console.log(`Final status: ${res.trace[10].snapshot.derived_status}`);
    console.log(`Screenshots captured: ${res.screenshots.map((s) => `${path.basename(s.png_path)}(${s.bytes}B)`).join(', ')}`);
  } finally {
    fs.rmSync(tmpShotDir, { recursive: true, force: true });
  }
}
