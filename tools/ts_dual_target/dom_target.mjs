// Target 1: Real Web DOM Target (`tools/ts_dual_target/dom_target.mjs`)
// Mounts a portable ZUI TypeScript component into a real semantic DOM/HTML tree + compiled ZSS CSS,
// executes an interactive event script, and emits rendered HTML, CSS, and canonical semantics trace.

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

// Compile portable ZSS tokens into real CSS rules for Web DOM output.
const ZSS_CSS_MAP = Object.freeze({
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

const ZSS_DISABLED_CSS_MAP = Object.freeze({
  'dis:bg-dis': 'background: #334155;',
  'dis:tx-dis': 'color: #94a3b8;',
  'dis:bd-dis': 'border-color: #475569;',
});

function cssEscapeClass(tok) {
  return tok.replace(/:/g, '\\:');
}

export function compileZssStylesheet(usedTokens) {
  const lines = [
    '/* Auto-compiled ZSS portable subset CSS (Target 1: Web DOM) */',
    '.zui-root { font-family: system-ui, "Noto Sans CJK SC", sans-serif; box-sizing: border-box; }',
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

class DomNode {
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
  }
}

export class WebDomTarget {
  constructor() {
    this.nodes = new Map();
    this.rootNodeId = 0;
    this.publishedRev = 0;
    this.editSeq = 0;
    this.usedZssTokens = new Set();
  }

  commitBatch(batch) {
    if (batch.base_rev !== this.publishedRev) {
      throw new Error(`DOM Target base_rev mismatch: expected ${this.publishedRev}, got ${batch.base_rev}`);
    }
    this.rootNodeId = batch.root_node_id || this.rootNodeId;

    for (const op of batch.ops) {
      switch (op.op) {
        case 'CreateNode':
          this.nodes.set(op.node_id, new DomNode(op.node_id, op.tag));
          break;
        case 'RemoveNode':
          this.nodes.delete(op.node_id);
          break;
        case 'SetProp': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) throw new Error(`DOM SetProp missing node ${op.node_id}`);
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
            case 'Value':
              nd.value = op.s || '';
              break;
            case 'Placeholder':
              nd.placeholder = op.s || '';
              break;
            case 'Disabled':
              nd.disabled = Boolean(op.b);
              break;
            case 'Hidden':
              nd.hidden = Boolean(op.b);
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
              throw new Error(`DOM SetProp unsupported prop "${op.prop}"`);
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
          if (!nd) throw new Error(`DOM SetChildren missing node ${op.node_id}`);
          nd.childrenIds = op.children.slice();
          break;
        }
        case 'BindHandler': {
          const nd = this.nodes.get(op.node_id);
          if (!nd) throw new Error(`DOM BindHandler missing node ${op.node_id}`);
          if (op.event === 'Click' || op.event === 'Toggle') {
            nd.clickHandlerId = op.handler_id;
          } else if (op.event === 'Input') {
            nd.inputHandlerId = op.handler_id;
          }
          break;
        }
        default:
          throw new Error(`DOM unsupported op "${op.op}"`);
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
    const cls = nodeId === this.rootNodeId ? `zui-root ${nd.zssClass}`.trim() : nd.zssClass;
    if (cls) attrs.push(`class="${escapeHtml(cls)}"`);
    if (nd.ariaLabel) attrs.push(`aria-label="${escapeHtml(nd.ariaLabel)}"`);
    if (nd.disabled) attrs.push('disabled aria-disabled="true"');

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

  // Canonical state & semantics JSON trace matching Native ZUI Target 1:1.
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
}

export async function runDomTargetScript(tsComponentPath, steps) {
  const { component, audit } = await loadPortableComponentFile(tsComponentPath);
  const session = createPortableSession(component);
  const dom = new WebDomTarget();

  const mountBatch = session.mount();
  dom.commitBatch(mountBatch);

  const trace = [];
  for (const step of steps) {
    let eventResult = { accepted: true, reason: 'ok' };
    if (step.action === 'click') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd) {
        throw new Error(`DOM Target: node key "${step.key}" not found`);
      }
      if (nd.disabled) {
        eventResult = { accepted: false, reason: 'disabled', key: step.key };
      } else if (nd.clickHandlerId) {
        const nextBatch = session.invokeHandler(nd.clickHandlerId);
        dom.commitBatch(nextBatch);
        eventResult = { accepted: true, reason: 'ok', key: step.key };
      } else {
        eventResult = { accepted: false, reason: 'no_handler', key: step.key };
      }
    } else if (step.action === 'input') {
      const nd = dom.findNodeByKey(step.key);
      if (!nd) {
        throw new Error(`DOM Target: node key "${step.key}" not found`);
      }
      if (nd.disabled) {
        eventResult = { accepted: false, reason: 'disabled', key: step.key };
      } else if (nd.inputHandlerId) {
        dom.editSeq += 1;
        const nextBatch = session.invokeHandler(nd.inputHandlerId, {
          value: step.text,
          editSeq: dom.editSeq,
        });
        dom.commitBatch(nextBatch);
        eventResult = { accepted: true, reason: 'ok', key: step.key, edit_seq: dom.editSeq };
      } else {
        eventResult = { accepted: false, reason: 'no_handler', key: step.key };
      }
    }

    trace.push({
      step: step.name,
      action: step.action,
      event_result: eventResult,
      snapshot: dom.snapshotCanonical(),
    });
  }

  return {
    target: 'web_dom',
    audit,
    html: dom.renderHtml(),
    css: dom.renderCss(),
    trace,
  };
}
