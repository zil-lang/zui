// Target 2: Real Native ZUI Desktop Target, ZERO WebView (`tools/ts_dual_target/native_target.mjs`)
//
// Runs the EXACT SAME portable TypeScript component as Target 1 (Web DOM), emits typed
// `zui_ts_bridge` wire-batch operations over JSON-Lines stdin/stdout to the compiled native ZIL
// desktop host (`apps/ts_native_host`), exercises real native `zui_controls.hit_test_tree` pointer
// clicks, real `zui_ts_bridge.ControlledSearchInput` UTF-8 CJK input, real Linux FreeType/HarfBuzz
// CJK layout + `zui_2d.SoftwareSurface` PPM rendering, and reads canonical state from
// `zui_host.SemanticsTree`.

import { spawn } from 'node:child_process';
import path from 'node:path';
import readline from 'node:readline';
import {
  loadPortableComponentFile,
  createPortableSession,
  serializeBatchToNdjsonLines,
} from './portable_runtime.mjs';

export class NativeZuiHostClient {
  constructor(binaryPath, { width = 600, height = 400 } = {}) {
    this.proc = spawn(binaryPath, ['--width', String(width), '--height', String(height)], {
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.stderrChunks = [];
    this.proc.stderr.on('data', (chunk) => this.stderrChunks.push(chunk.toString('utf8')));

    this.rl = readline.createInterface({ input: this.proc.stdout });
    this.pendingResolvers = [];
    this.lineQueue = [];
    this.closed = false;

    this.rl.on('line', (line) => {
      if (this.pendingResolvers.length > 0) {
        const resolve = this.pendingResolvers.shift();
        resolve(line);
      } else {
        this.lineQueue.push(line);
      }
    });

    this.proc.on('close', (code) => {
      this.closed = true;
      while (this.pendingResolvers.length > 0) {
        const resolve = this.pendingResolvers.shift();
        resolve(null);
      }
      this.exitCode = code;
    });
  }

  async sendJson(obj) {
    return this.sendRawLine(JSON.stringify(obj));
  }

  async sendRawLine(lineStr) {
    if (this.closed) {
      throw new Error(`Native ZUI host closed prematurely (stderr: ${this.stderrChunks.join('')})`);
    }
    this.proc.stdin.write(lineStr + '\n', 'utf8');
    const respLine = await this.readNextLine();
    if (respLine === null) {
      throw new Error(`Native ZUI host closed without replying to ${lineStr} (stderr: ${this.stderrChunks.join('')})`);
    }
    return JSON.parse(respLine);
  }

  readNextLine() {
    if (this.lineQueue.length > 0) {
      return Promise.resolve(this.lineQueue.shift());
    }
    if (this.closed) {
      return Promise.resolve(null);
    }
    return new Promise((resolve) => {
      this.pendingResolvers.push(resolve);
    });
  }

  async commitBatch(batch) {
    const lines = serializeBatchToNdjsonLines(batch);
    let lastResp = null;
    for (const line of lines) {
      lastResp = await this.sendRawLine(line);
    }
    return lastResp;
  }

  async snapshot() {
    return this.sendJson({ cmd: 'SNAPSHOT' });
  }

  async renderPpm(ppmPath) {
    return this.sendJson({ cmd: 'RENDER', ppm: ppmPath });
  }

  async pointerClickXY(x, y, { preserveFocus = false } = {}) {
    return this.sendJson({ cmd: 'POINTER_CLICK_XY', x, y, preserve_focus: preserveFocus });
  }

  async focusKey(key) {
    return this.sendJson({ cmd: 'FOCUS', key });
  }

  async setSelection(key, startByte, endByte) {
    return this.sendJson({ cmd: 'SET_SELECTION', key, start_byte: startByte, end_byte: endByte });
  }

  async textInput(key, text) {
    return this.sendJson({ cmd: 'TEXT_INPUT', key, text });
  }

  async keyEdit(key, editKey, { shift = false } = {}) {
    return this.sendJson({ cmd: 'KEY_EDIT', key, edit_key: editKey, shift: Boolean(shift) });
  }

  async imePreedit(key, text) {
    return this.sendJson({ cmd: 'IME_PREEDIT', key, text });
  }

  async imeCancel(key) {
    return this.sendJson({ cmd: 'IME_CANCEL', key });
  }

  async close() {
    if (!this.closed) {
      try {
        await this.sendJson({ cmd: 'QUIT' });
      } catch {
        // Ignore if already shutting down
      }
      this.proc.stdin.end();
    }
    await new Promise((resolve) => {
      if (this.closed) return resolve();
      this.proc.once('close', resolve);
    });
    this.rl.close();
  }
}

function stripRectsForCanonicalSnapshot(rawSnap) {
  return {
    published_rev: rawSnap.published_rev,
    roles: rawSnap.roles,
    labels: rawSnap.labels,
    checked: rawSnap.checked,
    disabled: rawSnap.disabled,
    text_values: rawSnap.text_values,
    derived_status: rawSnap.derived_status,
  };
}

export async function runNativeZuiTargetScript(binaryPath, tsComponentPath, steps, { ppmDir } = {}) {
  const { component, audit } = await loadPortableComponentFile(tsComponentPath);
  const session = createPortableSession(component);
  const client = new NativeZuiHostClient(binaryPath, { width: 600, height: 400 });

  const trace = [];
  const renders = [];
  let wireRollbackProof = null;

  try {
    // 1. Mount via typed wire batch
    const mountBatch = session.mount();
    const mountReceipt = await client.commitBatch(mountBatch);
    if (!mountReceipt.ok || mountReceipt.status !== 'Committed') {
      throw new Error(`Native mount batch failed: ${JSON.stringify(mountReceipt)}`);
    }

    // 2. Execute exact same interaction steps using REAL native pointer hit-test coordinates & UTF-8 input
    let currentRawSnap = await client.snapshot();

    for (const step of steps) {
      let eventResult = { accepted: true, reason: 'ok' };

      if (step.action === 'click' || step.action === 'click_preserve_focus') {
        const rect = currentRawSnap.rects && currentRawSnap.rects[step.key];
        if (!rect || rect.w <= 0 || rect.h <= 0) {
          throw new Error(`Native ZUI Target: missing valid layout rect for "${step.key}": ${JSON.stringify(rect)}`);
        }
        // Real coordinate click at the center of the native-computed layout box!
        const cx = rect.x + rect.w * 0.5;
        const cy = rect.y + rect.h * 0.5;
        const nativeEvt = await client.pointerClickXY(cx, cy, {
          preserveFocus: step.action === 'click_preserve_focus',
        });

        if (nativeEvt.key !== step.key) {
          throw new Error(
            `Native hit_test_tree mismatch at (${cx.toFixed(1)}, ${cy.toFixed(1)}): expected "${step.key}", hit "${nativeEvt.key}"`,
          );
        }

        if (!nativeEvt.accepted) {
          eventResult = { accepted: false, reason: nativeEvt.reason, key: nativeEvt.key };
        } else {
          const nextBatch = session.invokeHandler(nativeEvt.handler_id);
          const rcpt = await client.commitBatch(nextBatch);
          if (!rcpt.ok || rcpt.status !== 'Committed') {
            throw new Error(`Native commit failed after click "${step.key}": ${JSON.stringify(rcpt)}`);
          }
          eventResult = { accepted: true, reason: 'ok', key: nativeEvt.key };
        }
      } else if (step.action === 'focus') {
        const nativeEvt = await client.focusKey(step.key);
        eventResult = nativeEvt.accepted
          ? { accepted: true, reason: 'ok', key: step.key }
          : { accepted: false, reason: nativeEvt.reason, key: step.key };
      } else if (step.action === 'input' || step.action === 'ime_commit') {
        const nativeEvt = await client.textInput(step.key, step.text);
        if (!nativeEvt.accepted) {
          eventResult = { accepted: false, reason: nativeEvt.reason, key: nativeEvt.key };
        } else {
          const nextBatch = session.invokeHandler(nativeEvt.handler_id, {
            value: nativeEvt.value,
            editSeq: nativeEvt.edit_seq,
          });
          const rcpt = await client.commitBatch(nextBatch);
          if (!rcpt.ok || rcpt.status !== 'Committed') {
            throw new Error(`Native commit failed after input "${step.key}": ${JSON.stringify(rcpt)}`);
          }
          eventResult = {
            accepted: true,
            reason: 'ok',
            key: nativeEvt.key,
            edit_seq: nativeEvt.edit_seq,
          };
        }
      } else if (step.action === 'set_caret') {
        const curText = (currentRawSnap.text_values && currentRawSnap.text_values[step.key]) || '';
        const byteOff = Buffer.byteLength(curText.slice(0, step.charIndex), 'utf8');
        const nativeEvt = await client.setSelection(step.key, byteOff, byteOff);
        if (!nativeEvt.accepted) {
          eventResult = { accepted: false, reason: nativeEvt.reason, key: step.key };
        } else {
          eventResult = {
            accepted: true,
            reason: 'ok',
            key: step.key,
            char_index: nativeEvt.char_start,
            byte_offset: nativeEvt.start_byte,
          };
        }
      } else if (step.action === 'key_edit') {
        const repeat = step.repeat || 1;
        let lastEvt = null;
        for (let r = 0; r < repeat; r++) {
          lastEvt = await client.keyEdit(step.key, step.editKey, { shift: Boolean(step.shift) });
          if (!lastEvt.accepted) break;
          if (lastEvt.mutated && lastEvt.handler_id) {
            const nextBatch = session.invokeHandler(lastEvt.handler_id, {
              value: lastEvt.value,
              editSeq: lastEvt.edit_seq,
            });
            const rcpt = await client.commitBatch(nextBatch);
            if (!rcpt.ok || rcpt.status !== 'Committed') {
              throw new Error(`Native commit failed after key_edit "${step.editKey}": ${JSON.stringify(rcpt)}`);
            }
          }
        }
        eventResult = lastEvt && lastEvt.accepted
          ? { accepted: true, reason: 'ok', key: step.key }
          : { accepted: false, reason: (lastEvt && lastEvt.reason) || 'error', key: step.key };
      } else if (step.action === 'ime_preedit') {
        const nativeEvt = await client.imePreedit(step.key, step.text);
        eventResult = nativeEvt.accepted
          ? { accepted: true, reason: 'ok', key: step.key }
          : { accepted: false, reason: nativeEvt.reason, key: step.key };
      } else if (step.action === 'ime_cancel') {
        const nativeEvt = await client.imeCancel(step.key);
        eventResult = nativeEvt.accepted
          ? { accepted: true, reason: 'ok', key: step.key }
          : { accepted: false, reason: nativeEvt.reason, key: step.key };
      }

      currentRawSnap = await client.snapshot();

      let renderInfo = null;
      if (step.ppmName && ppmDir) {
        const ppmPath = path.join(ppmDir, step.ppmName);
        renderInfo = await client.renderPpm(ppmPath);
        renderInfo.ppm_path = ppmPath;
        renderInfo.step = step.name;
        renders.push(renderInfo);
      }

      trace.push({
        step: step.name,
        action: step.action,
        event_result: eventResult,
        snapshot: stripRectsForCanonicalSnapshot(currentRawSnap),
        rects: currentRawSnap.rects,
        focused_key: currentRawSnap.focused_key,
        focused_has_caret: currentRawSnap.focused_has_caret,
        selections: currentRawSnap.selections,
        preedits: currentRawSnap.preedits || {},
        tree_rebuilds: currentRawSnap.tree_rebuilds,
        incremental_updates: currentRawSnap.incremental_updates,
        render: renderInfo,
      });
    }

    // 3. Native wire-level negative proof: send UnsupportedWebOnly prop (`DomInnerHtml`) over the wire
    // and verify TsBridgeRoot rejects atomically without advancing published_rev!
    const revBefore = currentRawSnap.published_rev;
    await client.sendJson({
      cmd: 'BEGIN_BATCH',
      base_rev: revBefore,
      next_rev: revBefore + 1,
      handler_gen: 999,
      root_node_id: 1,
    });
    await client.sendJson({
      cmd: 'OP',
      op: 'SetProp',
      node_id: 1,
      prop: 'DomInnerHtml',
      kind: 'Utf8',
      s: '<b>forbidden</b>',
      file_id: 42,
      line: 77,
      col: 5,
    });
    const badReceipt = await client.sendJson({ cmd: 'COMMIT_BATCH' });
    wireRollbackProof = {
      status: badReceipt.status,
      diag_reason: badReceipt.diag_reason,
      prop_code: badReceipt.prop_code,
      rev_preserved: badReceipt.published_rev === revBefore,
    };
  } finally {
    await client.close();
  }

  return {
    target: 'native_zui_zero_webview',
    audit,
    renders,
    wire_rollback_proof: wireRollbackProof,
    trace,
  };
}
