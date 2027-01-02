// Layer 1 (Fast Model Check): In-Memory DOM Model (`tools/ts_dual_target/dom_target.mjs`)
//
// NOTE: This module is a fast, Node.js-only in-memory DOM/HTML/CSS model check (NOT a real browser).
// For REAL browser DOM execution (headless Google Chrome/Chromium mounting the exact same
// `settings_card.ts` with real DOM events, `document.activeElement`, `selectionStart`/`selectionEnd`,
// and real `getBoundingClientRect()`), see `browser_dom_adapter.mjs` and `verify_real_browser_dom.mjs`.

import {
  loadPortableComponentFile,
  createPortableSession,
} from './portable_runtime.mjs';

function escapeHtml(str) {
  return String(str)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// Compile portable ZSS tokens into real CSS rules (shared by in-memory model & real browser adapter).
export const ZSS_CSS_MAP = Object.freeze({
  Panel: 'padding: 16px; border-radius: 8px; background: #1e2430; border: 1px solid #384152;',
  Act: 'background: #3b82f6; color: #f8fafc; border-radius: 6px; padding: 8px 12px; border: none;',
  Sec: 'background: #273040; color: #e2e8f0; border: 1px solid #475569; border-radius: 6px; padding: 6px 12px;',
  Ctl: 'background: #111827; color: #f1f5f9; border: 1px solid #475569; border-radius: 6px; padding: 6px 8px;',
  col: 'display: flex; flex-direction: column;',
  row: 'display: flex; flex-direction: row;',
  'items-center': 'align-items: center;',
  'p-16': 'padding: 16px;',
  'px-8': 'padding-left: 8px; padding-right: 8px;',
  'px-10': 'padding-left: 10px; padding-right: 10px;',
  'py-4': 'padding-top: 4px; padding-bottom: 4px;',
  'py-6': 'padding-top: 6px; padding-bottom: 6px;',
  'gap-8': 'gap: 8px;',
  'gap-10': 'gap: 10px;',
  'r-4': 'border-radius: 4px;',
  'r-6': 'border-radius: 6px;',
  'bw-1': 'border-width: 1px; border-style: solid;',
  'fs-12': 'font-size: 12px;',
  'fs-13': 'font-size: 13px;',
  'fs-16': 'font-size: 16px;',
  'lh-16': 'line-height: 16px;',
  'lh-18': 'line-height: 18px;',
  'lh-22': 'line-height: 22px;',
  'bg-back': 'background: #111827;',
  'bg-main': 'background: #3b82f6;',
  'tx-ink': 'color: #f1f5f9;',
  'tx-back': 'color: #0f172a;',
  'tx-mut': 'color: #94a3b8;',
  'bd-line': 'border-color: #475569;',
});

export const ZSS_DISABLED_CSS_MAP = Object.freeze({
  'dis:bg-dis': 'background: #334155;',
  'dis:tx-dis': 'color: #94a3b8;',
  'dis:bd-dis': 'border-color: #475569;',
});

function cssEscapeClass(tok) {
  return tok.replace(/:/g, '\\:');
}

export function compileZssStylesheet(usedTokens) {
  const lines = [
    '/* Auto-compiled ZSS portable subset CSS */',
    '.zui-root, .zui-root *, .zui-root *::before, .zui-root *::after { box-sizing: border-box; }',
    '.zui-root { font-family: system-ui, "Noto Sans CJK SC", "WenQuanYi Zen Hei", sans-serif; }',
    '.zui-sized { display: inline-flex; align-items: center; flex-shrink: 0; }',
    '.zui-sized.col { display: flex; flex-direction: column; align-items: flex-start; }',
    'label.zui-switch { display: inline-flex; align-items: center; gap: 8px; cursor: pointer; flex-shrink: 0; }',
    'button.zui-sized { justify-content: center; cursor: pointer; }',
    'input.zui-sized { display: block; flex-shrink: 0; }',
  ];
  const sorted = Array.from(usedTokens).sort();
  for (const tok of sorted) {
    if (tok in ZSS_CSS_MAP) {
      lines.push(`.${cssEscapeClass(tok)} { ${ZSS_CSS_MAP[tok]} }`);
    } else if (tok in ZSS_DISABLED_CSS_MAP) {
      lines.push(`.${cssEscapeClass(tok)}[disabled], .${cssEscapeClass(tok)}[aria-disabled="true"] { ${ZSS_DISABLED_CSS_MAP[tok]} }`);
    } else if (tok === 'dk:tx-ink') {
      lines.push(`@media (prefers-color-scheme: dark) { .${cssEscapeClass(tok)} { color: #f1f5f9; } }`);
    }
  }
  return lines.join('\n');
}

function bridgeTagToDomSpec(bridgeTag) {
  switch (bridgeTag) {
    case 'Section':
      return { htmlTag: 'section', role: 'panel' };
    case 'Div':
      return { htmlTag: 'div', role: 'panel' };
    case 'Span':
      return { htmlTag: 'span', role: 'status' };
    case 'Button':
      return { htmlTag: 'button', role: 'button' };
    case 'Switch':
      return { htmlTag: 'label', role: 'checkbox', isSwitch: true };
    case 'Input':
      return { htmlTag: 'input', role: 'text_input', isInput: true };
    default:
      return { htmlTag: 'div', role: 'panel' };
  }
}

class DomModelNode {
  constructor(nodeId, bridgeTag) {
    const spec = bridgeTagToDomSpec(bridgeTag);
    this.nodeId = nodeId;
    this.bridgeTag = bridgeTag;
    this.htmlTag = spec.htmlTag;
    this.role = spec.role;
    this.isSwitch = Boolean(spec.isSwitch);
    this.isInput = Boolean(spec.isInput);
    this.nodeKey = '';
    this.zssClass = '';
    this.textContent = '';
    this.ariaLabel = '';
    this.value = '';
    this.placeholder = '';
    this.disabled = false;
    this.hidden = false;
    this.checked = false;
    this.ariaExpanded = false;
    this.widthPx = 0;
    this.heightPx = 0;
    this.clickHandlerId = 0;
    this.inputHandlerId = 0;
    this.childrenIds = [];
    this.selectionStart = 0;
    this.selectionEnd = 0;
    this.preeditActive = false;
    this.preeditText = '';
  }
}

export class InMemoryDomModelTarget {
  constructor() {
    this.nodes = new Map();
    this.rootNodeId = 0;
    this.publishedRev = 0;
    this.editSeq = 0;
    this.usedZssTokens = new Set();
    this.focusedNodeId = 0;
  }

  commitBatch(batch) {
    if (batch.base_rev !== this.publishedRev) {
      throw new Error(`DOM Model base_rev mismatch: expected ${this.publishedRev}, got ${batch.base_rev}`);
    }
    this.rootNodeId = batch.root_node_id || this.rootNodeId;

    for (const op of batch.ops) {
      switch (op.op) {
        case 'CreateNode':
          this.nodes.set(op.node_id, new DomModelNode(op.node_id, op.tag));
          break;
        case 'RemoveNode':
          if (this.focusedNodeId === op.node_id) this.focusedNodeId = 0;
          this.nodes.delete(op.node_id);
          break;
        case 'SetProp': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) throw new Error(`DOM Model SetProp missing node ${op.node_id}`);
          switch (op.prop) {
            case 'ClassZss':
              nd.zssClass = op.s || '';
              for (const tok of nd.zssClass.split(/\s+/)) {
                if (tok) this.usedZssTokens.add(tok);
              }
              break;
            case 'TextContent':
              nd.textContent = op.s || '';
              break;
            case 'AriaLabel':
              nd.ariaLabel = op.s || '';
              break;
            case 'Value': {
              const nextVal = op.s || '';
              if (nd.value !== nextVal) {
                nd.value = nextVal;
                const maxLen = nextVal.length;
                if (nd.selectionStart > maxLen) nd.selectionStart = maxLen;
                if (nd.selectionEnd > maxLen) nd.selectionEnd = maxLen;
              }
              break;
            }
            case 'Placeholder':
              nd.placeholder = op.s || '';
              break;
            case 'Disabled':
              nd.disabled = Boolean(op.b);
              if (nd.disabled && this.focusedNodeId === nd.nodeId) {
                this.focusedNodeId = 0;
              }
              break;
            case 'Hidden':
              nd.hidden = Boolean(op.b);
              if (nd.hidden && this.focusedNodeId === nd.nodeId) {
                this.focusedNodeId = 0;
              }
              break;
            case 'Checked':
              nd.checked = Boolean(op.b);
              break;
            case 'AriaExpanded':
              nd.ariaExpanded = Boolean(op.b);
              break;
            case 'WidthPx':
              nd.widthPx = Number(op.f || 0);
              break;
            case 'HeightPx':
              nd.heightPx = Number(op.f || 0);
              break;
            case 'NodeKey':
              nd.nodeKey = op.s || '';
              break;
            case 'EditSeqAck':
              break;
            default:
              throw new Error(`DOM Model SetProp unsupported prop "${op.prop}"`);
          }
          break;
        }
        case 'ClearProp': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) break;
          if (op.prop === 'ClassZss') nd.zssClass = '';
          else if (op.prop === 'TextContent') nd.textContent = '';
          else if (op.prop === 'Disabled') nd.disabled = false;
          else if (op.prop === 'Checked') nd.checked = false;
          else if (op.prop === 'Value') nd.value = '';
          break;
        }
        case 'SetChildren': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) throw new Error(`DOM Model SetChildren missing node ${op.node_id}`);
          nd.childrenIds = op.children.slice();
          break;
        }
        case 'BindHandler': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) throw new Error(`DOM Model BindHandler missing node ${op.node_id}`);
          if (op.event === 'Click' || op.event === 'Toggle') {
            nd.clickHandlerId = op.handler_id;
          } else if (op.event === 'Input') {
            nd.inputHandlerId = op.handler_id;
          }
          break;
        }
        default:
          throw new Error(`DOM Model unsupported op "${op.op}"`);
      }
    }

    this.publishedRev = batch.next_rev;
  }

  findNodeByKey(key) {
    for (const nd of this.nodes.values()) {
      if (nd.nodeKey === key) return nd;
    }
    return null;
  }

  renderHtml(nodeId = this.rootNodeId, indent = 0) {
    const nd = this.nodes.get(nodeId);
    if (!nd || nd.hidden) return '';
    const pad = '  '.repeat(indent);
    const attrs = [];
    if (nd.nodeKey) attrs.push(`data-key="${escapeHtml(nd.nodeKey)}"`);
    const extraCls = [];
    if (nodeId === this.rootNodeId) extraCls.push('zui-root');
    if (nd.isSwitch) extraCls.push('zui-switch');
    if (nd.widthPx > 0 || nd.heightPx > 0) extraCls.push('zui-sized');
    if (nd.zssClass) extraCls.push(nd.zssClass);
    const cls = extraCls.join(' ').trim();
    if (cls) attrs.push(`class="${escapeHtml(cls)}"`);
    if (nd.ariaLabel) attrs.push(`aria-label="${escapeHtml(nd.ariaLabel)}"`);
    if (nd.disabled) attrs.push('disabled aria-disabled="true"');

    // Emit real CSS width/height from WidthPx/HeightPx bridge props!
    const styleParts = [];
    if (nd.widthPx > 0) styleParts.push(`width: ${nd.widthPx}px`);
    if (nd.heightPx > 0) styleParts.push(`height: ${nd.heightPx}px`);
    if (styleParts.length > 0) {
      attrs.push(`style="${styleParts.join('; ')};"`);
    }

    if (nd.isInput) {
      attrs.push('type="text"');
      if (nd.placeholder) attrs.push(`placeholder="${escapeHtml(nd.placeholder)}"`);
      attrs.push(`value="${escapeHtml(nd.value)}"`);
      return `${pad}<input ${attrs.join(' ')} />`;
    }

    if (nd.isSwitch) {
      const checkedAttr = nd.checked ? ' checked' : '';
      const disAttr = nd.disabled ? ' disabled' : '';
      return [
        `${pad}<label ${attrs.join(' ')}>`,
        `${pad}  <input type="checkbox" role="switch" aria-checked="${nd.checked}"${checkedAttr}${disAttr} />`,
        `${pad}  <span>${escapeHtml(nd.textContent)}</span>`,
        `${pad}</label>`,
      ].join('\n');
    }

    const attrStr = attrs.length > 0 ? ' ' + attrs.join(' ') : '';
    if (nd.childrenIds.length === 0) {
      return `${pad}<${nd.htmlTag}${attrStr}>${escapeHtml(nd.textContent)}</${nd.htmlTag}>`;
    }
    const inner = nd.childrenIds
      .map((cid) => this.renderHtml(cid, indent + 1))
      .filter(Boolean)
      .join('\n');
    return `${pad}<${nd.htmlTag}${attrStr}>\n${inner}\n${pad}</${nd.htmlTag}>`;
  }

  renderCss() {
    return compileZssStylesheet(this.usedZssTokens);
  }

  // Canonical state & semantics JSON trace matching Real Chrome DOM & Native ZUI Target 1:1.
  snapshotCanonical() {
    const roles = {};
    const labels = {};
    const checked = {};
    const disabled = {};
    const text_values = {};
    let derived_status = '';

    const visit = (nodeId) => {
      const nd = this.nodes.get(nodeId);
      if (!nd || nd.hidden) return;
      const key = nd.nodeKey || `node_${nd.nodeId}`;
      const role = nodeId === this.rootNodeId ? 'root' : nd.role;
      roles[key] = role;

      const label = nd.ariaLabel.length > 0 ? nd.ariaLabel : nd.textContent;
      if (label.length > 0) {
        labels[key] = label;
      }
      if (role === 'checkbox') {
        checked[key] = Boolean(nd.checked);
      }
      if (role === 'checkbox' || role === 'button' || role === 'text_input') {
        disabled[key] = Boolean(nd.disabled);
      }
      if (role === 'text_input') {
        text_values[key] = nd.value;
      }
      if (key === 'status_label') {
        derived_status = label;
      }
      for (const cid of nd.childrenIds) {
        visit(cid);
      }
    };

    visit(this.rootNodeId);
    return {
      published_rev: this.publishedRev,
      roles,
      labels,
      checked,
      disabled,
      text_values,
      derived_status,
    };
  }

  snapshotFocusAndWidths() {
    const focusedNd = this.focusedNodeId ? this.nodes.get(this.focusedNodeId) : null;
    const widths = {};
    const selections = {};
    const preedits = {};
    for (const nd of this.nodes.values()) {
      const key = nd.nodeKey || `node_${nd.nodeId}`;
      if (nd.widthPx > 0) widths[key] = nd.widthPx;
      if (nd.isInput) {
        selections[key] = {
          char_start: Math.min(nd.selectionStart, nd.selectionEnd),
          char_end: Math.max(nd.selectionStart, nd.selectionEnd),
        };
        preedits[key] = {
          active: Boolean(nd.preeditActive),
          text: nd.preeditActive ? String(nd.preeditText) : '',
        };
      }
    }
    return {
      focused_key: focusedNd ? focusedNd.nodeKey : '',
      selections,
      preedits,
      widths,
    };
  }
}

// Backwards-compatible alias
export { InMemoryDomModelTarget as WebDomTarget };

export async function runDomTargetScript(tsComponentPath, steps) {
  const { component, audit } = await loadPortableComponentFile(tsComponentPath);
  const session = createPortableSession(component);
  const dom = new InMemoryDomModelTarget();

  const mountBatch = session.mount();
  dom.commitBatch(mountBatch);

  const trace = [];
  for (const step of steps) {
    let eventResult = { accepted: true, reason: 'ok' };
    if (step.action === 'click' || step.action === 'click_preserve_focus') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd) {
        throw new Error(`DOM Model: node key "${step.key}" not found`);
      }
      if (nd.disabled) {
        eventResult = { accepted: false, reason: 'disabled', key: step.key };
      } else if (nd.clickHandlerId) {
        if (step.action !== 'click_preserve_focus') {
          dom.focusedNodeId = nd.nodeId;
        }
        const nextBatch = session.invokeHandler(nd.clickHandlerId);
        dom.commitBatch(nextBatch);
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      } else {
        eventResult = { accepted: false, reason: 'no_handler', key: step.key };
      }
    } else if (step.action === 'focus') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd || nd.disabled) {
        eventResult = { accepted: false, reason: nd ? 'disabled' : 'not_found', key: step.key };
      } else {
        dom.focusedNodeId = nd.nodeId;
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      }
    } else if (step.action === 'input' || step.action === 'ime_commit') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd) {
        throw new Error(`DOM Model: node key "${step.key}" not found`);
      }
      if (nd.disabled) {
        eventResult = { accepted: false, reason: 'disabled', key: step.key };
      } else if (nd.inputHandlerId) {
        dom.focusedNodeId = nd.nodeId;
        const rawStart = Math.max(0, Math.min(nd.selectionStart, nd.value.length));
        const rawEnd = Math.max(0, Math.min(nd.selectionEnd, nd.value.length));
        const lo = Math.min(rawStart, rawEnd);
        const hi = Math.max(rawStart, rawEnd);
        const nextValue = nd.value.slice(0, lo) + step.text + nd.value.slice(hi);
        const nextCaret = lo + step.text.length;
        nd.value = nextValue;
        nd.selectionStart = nextCaret;
        nd.selectionEnd = nextCaret;
        nd.preeditActive = false;
        nd.preeditText = '';
        dom.editSeq += 1;
        const nextBatch = session.invokeHandler(nd.inputHandlerId, {
          value: nextValue,
          editSeq: dom.editSeq,
        });
        dom.commitBatch(nextBatch);
        eventResult = { accepted: true, reason: 'ok', key: step.key, edit_seq: dom.editSeq };
      } else {
        eventResult = { accepted: false, reason: 'no_handler', key: step.key };
      }
    } else if (step.action === 'set_caret') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd || nd.disabled) {
        eventResult = { accepted: false, reason: nd ? 'disabled' : 'not_found', key: step.key };
      } else {
        nd.selectionStart = step.charIndex;
        nd.selectionEnd = step.charIndex;
        eventResult = { accepted: true, reason: 'ok', key: step.key, char_index: step.charIndex };
      }
    } else if (step.action === 'key_edit') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd || nd.disabled) {
        eventResult = { accepted: false, reason: nd ? 'disabled' : 'not_found', key: step.key };
      } else {
        dom.focusedNodeId = nd.nodeId;
        const repeat = step.repeat || 1;
        const shift = Boolean(step.shift);
        let mutated = false;
        for (let r = 0; r < repeat; r++) {
          const anchor = Math.max(0, Math.min(nd.selectionStart, nd.value.length));
          const active = Math.max(0, Math.min(nd.selectionEnd, nd.value.length));
          const lo = Math.min(anchor, active);
          const hi = Math.max(anchor, active);
          if (step.editKey === 'Home') {
            nd.selectionStart = shift ? anchor : 0;
            nd.selectionEnd = 0;
          } else if (step.editKey === 'End') {
            nd.selectionStart = shift ? anchor : nd.value.length;
            nd.selectionEnd = nd.value.length;
          } else if (step.editKey === 'ArrowLeft') {
            if (shift) {
              nd.selectionStart = anchor;
              nd.selectionEnd = Math.max(0, active - 1);
            } else if (lo !== hi) {
              nd.selectionStart = lo;
              nd.selectionEnd = lo;
            } else {
              const p = Math.max(0, lo - 1);
              nd.selectionStart = p;
              nd.selectionEnd = p;
            }
          } else if (step.editKey === 'ArrowRight') {
            if (shift) {
              nd.selectionStart = anchor;
              nd.selectionEnd = Math.min(nd.value.length, active + 1);
            } else if (lo !== hi) {
              nd.selectionStart = hi;
              nd.selectionEnd = hi;
            } else {
              const nx = Math.min(nd.value.length, hi + 1);
              nd.selectionStart = nx;
              nd.selectionEnd = nx;
            }
          } else if (step.editKey === 'Backspace') {
            let delLo = 0;
            let delHi = 0;
            if (lo < hi) {
              delLo = lo;
              delHi = hi;
            } else if (lo > 0) {
              delLo = lo - 1;
              delHi = lo;
            }
            if (delLo < delHi) {
              nd.value = nd.value.slice(0, delLo) + nd.value.slice(delHi);
              nd.selectionStart = delLo;
              nd.selectionEnd = delLo;
              mutated = true;
            }
          } else if (step.editKey === 'Delete') {
            let delLo = 0;
            let delHi = 0;
            if (lo < hi) {
              delLo = lo;
              delHi = hi;
            } else if (hi < nd.value.length) {
              delLo = hi;
              delHi = hi + 1;
            }
            if (delLo < delHi) {
              nd.value = nd.value.slice(0, delLo) + nd.value.slice(delHi);
              nd.selectionStart = delLo;
              nd.selectionEnd = delLo;
              mutated = true;
            }
          }
        }
        if (mutated && nd.inputHandlerId) {
          dom.editSeq += 1;
          const nextBatch = session.invokeHandler(nd.inputHandlerId, {
            value: nd.value,
            editSeq: dom.editSeq,
          });
          dom.commitBatch(nextBatch);
        }
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      }
    } else if (step.action === 'ime_preedit') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd || nd.disabled) {
        eventResult = { accepted: false, reason: nd ? 'disabled' : 'not_found', key: step.key };
      } else {
        dom.focusedNodeId = nd.nodeId;
        nd.preeditActive = true;
        nd.preeditText = String(step.text || '');
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      }
    } else if (step.action === 'ime_cancel') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd || nd.disabled) {
        eventResult = { accepted: false, reason: nd ? 'disabled' : 'not_found', key: step.key };
      } else {
        nd.preeditActive = false;
        nd.preeditText = '';
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      }
    }

    const aux = dom.snapshotFocusAndWidths();
    trace.push({
      step: step.name,
      action: step.action,
      event_result: eventResult,
      snapshot: dom.snapshotCanonical(),
      focused_key: aux.focused_key,
      selections: aux.selections,
      preedits: aux.preedits,
      widths: aux.widths,
    });
  }

  return {
    target: 'dom_model_in_memory',
    audit,
    html: dom.renderHtml(),
    css: dom.renderCss(),
    trace,
  };
}
