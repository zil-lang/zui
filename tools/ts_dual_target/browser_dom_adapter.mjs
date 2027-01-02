// Layer 2 (Real Browser DOM Target): Real Browser DOM Adapter (`tools/ts_dual_target/browser_dom_adapter.mjs`)
//
// Runs inside a REAL Web browser (Google Chrome / Chromium) and mounts the EXACT SAME
// `examples/ts_same_source/settings_card.ts` component into real DOM nodes (`<section>`, `<div>`,
// `<span>`, `<button>`, `<label>` + `<input type="checkbox" role="switch">`, `<input type="text">`)
// with real compiled ZSS CSS rules, real `element.style.width` / `element.style.height`,
// incremental in-place DOM patching (ZERO destructive innerHTML/rebuilds), real browser event
// listeners, real `document.activeElement` focus, real `selectionStart`/`selectionEnd` caret,
// and real `getBoundingClientRect()` layout measurement.

import { createPortableSession } from './portable_runtime.mjs';
import { compileZssStylesheet } from './dom_target.mjs';

function bridgeTagSpec(bridgeTag) {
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

export class RealBrowserDomMount {
  constructor(componentDef, containerEl, initialProps = {}) {
    this.componentDef = componentDef;
    this.containerEl = containerEl;
    this.session = createPortableSession(componentDef, initialProps);

    this.nodes = new Map(); // nodeId -> record
    this.rootNodeId = 0;
    this.publishedRev = 0;
    this.editSeq = 0;
    this.usedZssTokens = new Set();
    this.domCreates = 0;
    this.domPatches = 0;
    this.styleEl = null;

    this.ensureStyleSheet();
    const mountBatch = this.session.mount();
    this.commitBatch(mountBatch);
  }

  ensureStyleSheet() {
    let styleEl = document.getElementById('zui-zss-stylesheet');
    if (!styleEl) {
      styleEl = document.createElement('style');
      styleEl.id = 'zui-zss-stylesheet';
      document.head.appendChild(styleEl);
    }
    this.styleEl = styleEl;
  }

  updateStyleSheet() {
    if (this.styleEl) {
      this.styleEl.textContent = compileZssStylesheet(this.usedZssTokens);
    }
  }

  dispatchClick(handlerId) {
    const nextBatch = this.session.invokeHandler(handlerId);
    this.commitBatch(nextBatch);
  }

  createRecord(nodeId, bridgeTag) {
    const spec = bridgeTagSpec(bridgeTag);
    const el = document.createElement(spec.htmlTag);
    this.domCreates += 1;

    let controlEl = el;
    let textEl = el;

    if (spec.isSwitch) {
      const checkbox = document.createElement('input');
      checkbox.type = 'checkbox';
      checkbox.setAttribute('role', 'switch');
      checkbox.setAttribute('aria-checked', 'false');
      const labelSpan = document.createElement('span');
      el.appendChild(checkbox);
      el.appendChild(labelSpan);
      this.domCreates += 2;
      controlEl = checkbox;
      textEl = labelSpan;
    } else if (spec.isInput) {
      el.type = 'text';
    } else if (spec.htmlTag === 'button') {
      el.type = 'button';
    }

    const rec = {
      nodeId,
      bridgeTag,
      role: spec.role,
      isSwitch: Boolean(spec.isSwitch),
      isInput: Boolean(spec.isInput),
      el,
      controlEl,
      textEl,
      nodeKey: '',
      zssClass: '',
      checked: false,
      widthPx: 0,
      heightPx: 0,
      clickHandlerId: 0,
      inputHandlerId: 0,
      childrenIds: [],
      committedValue: '',
      isComposing: false,
      preeditText: '',
      preeditAnchorStart: 0,
      preeditAnchorEnd: 0,
    };

    if (spec.isSwitch) {
      // Attach click listener to real <input type="checkbox" role="switch">.
      // Clicking the enclosing <label> activates the checkbox natively; when disabled,
      // Chrome natively suppresses activation! Avoid preventDefault() because HTML
      // legacy-canceled-activation reverts .checked after synchronous commitBatch.
      controlEl.addEventListener('click', () => {
        if (controlEl.disabled) return;
        if (rec.clickHandlerId) {
          this.dispatchClick(rec.clickHandlerId);
        }
        controlEl.checked = Boolean(rec.checked);
        controlEl.setAttribute('aria-checked', String(Boolean(rec.checked)));
      });
    } else if (spec.htmlTag === 'button') {
      el.addEventListener('click', () => {
        if (el.disabled) return;
        if (rec.clickHandlerId) {
          this.dispatchClick(rec.clickHandlerId);
        }
      });
    } else if (spec.isInput) {
      el.addEventListener('compositionstart', () => {
        rec.isComposing = true;
        rec.preeditText = '';
        rec.preeditAnchorStart = Number(el.selectionStart ?? 0);
        rec.preeditAnchorEnd = Number(el.selectionEnd ?? 0);
      });
      el.addEventListener('compositionupdate', (ev) => {
        rec.isComposing = true;
        rec.preeditText = String(ev.data ?? '');
      });
      el.addEventListener('compositionend', (ev) => {
        rec.isComposing = false;
        rec.preeditText = '';
        if (el.disabled) return;
        const committedData = String(ev.data ?? '');
        if (rec.inputHandlerId && (committedData.length > 0 || el.value !== rec.committedValue)) {
          rec.committedValue = el.value;
          this.editSeq += 1;
          const nextBatch = this.session.invokeHandler(rec.inputHandlerId, {
            value: el.value,
            editSeq: this.editSeq,
          });
          this.commitBatch(nextBatch);
        }
      });
      el.addEventListener('input', (ev) => {
        if (el.disabled) return;
        if (rec.isComposing || ev.isComposing) return;
        if (rec.inputHandlerId) {
          rec.committedValue = el.value;
          this.editSeq += 1;
          const nextBatch = this.session.invokeHandler(rec.inputHandlerId, {
            value: el.value,
            editSeq: this.editSeq,
          });
          this.commitBatch(nextBatch);
        }
      });
    }

    return rec;
  }

  syncElementClass(rec) {
    const parts = [];
    if (rec.nodeId === this.rootNodeId) parts.push('zui-root');
    if (rec.isSwitch) parts.push('zui-switch');
    if (rec.widthPx > 0 || rec.heightPx > 0) parts.push('zui-sized');
    if (rec.zssClass) parts.push(rec.zssClass);
    const nextClass = parts.join(' ').trim();
    if (rec.el.className !== nextClass) {
      rec.el.className = nextClass;
    }
  }

  commitBatch(batch) {
    if (batch.base_rev !== this.publishedRev) {
      throw new Error(`RealBrowserDom base_rev mismatch: expected ${this.publishedRev}, got ${batch.base_rev}`);
    }
    const prevRootId = this.rootNodeId;
    this.rootNodeId = batch.root_node_id || this.rootNodeId;
    let cssDirty = false;

    for (const op of batch.ops) {
      switch (op.op) {
        case 'CreateNode': {
          const rec = this.createRecord(op.node_id, op.tag);
          this.nodes.set(op.node_id, rec);
          break;
        }
        case 'RemoveNode': {
          const old = this.nodes.get(op.node_id);
          if (old && old.el.parentNode) {
            old.el.parentNode.removeChild(old.el);
          }
          this.nodes.delete(op.node_id);
          break;
        }
        case 'SetProp': {
          const rec = this.nodes.get(op.node_id);
          if (!rec) throw new Error(`RealBrowserDom SetProp missing node ${op.node_id}`);
          switch (op.prop) {
            case 'ClassZss': {
              rec.zssClass = op.s || '';
              for (const tok of rec.zssClass.split(/\s+/)) {
                if (tok && !this.usedZssTokens.has(tok)) {
                  this.usedZssTokens.add(tok);
                  cssDirty = true;
                }
              }
              this.syncElementClass(rec);
              break;
            }
            case 'TextContent': {
              const txt = op.s || '';
              if (rec.textEl.textContent !== txt) {
                rec.textEl.textContent = txt;
              }
              break;
            }
            case 'AriaLabel': {
              const lbl = op.s || '';
              rec.el.setAttribute('aria-label', lbl);
              if (rec.controlEl !== rec.el) {
                rec.controlEl.setAttribute('aria-label', lbl);
              }
              break;
            }
            case 'Value': {
              const nextVal = op.s || '';
              rec.committedValue = nextVal;
              // Only mutate .value when not actively composing and changed so real browser caret/selection & IME preedit are preserved!
              if (rec.isInput && !rec.isComposing && rec.controlEl.value !== nextVal) {
                rec.controlEl.value = nextVal;
              }
              break;
            }
            case 'Placeholder': {
              if (rec.isInput) {
                rec.controlEl.placeholder = op.s || '';
              }
              break;
            }
            case 'Disabled': {
              const dis = Boolean(op.b);
              if ('disabled' in rec.controlEl) {
                rec.controlEl.disabled = dis;
              }
              if (dis) {
                rec.el.setAttribute('aria-disabled', 'true');
                if (rec.el === rec.controlEl) {
                  rec.el.setAttribute('disabled', '');
                }
                if (document.activeElement === rec.controlEl || document.activeElement === rec.el) {
                  rec.controlEl.blur();
                }
              } else {
                rec.el.removeAttribute('aria-disabled');
                if (rec.el === rec.controlEl) {
                  rec.el.removeAttribute('disabled');
                }
              }
              break;
            }
            case 'Hidden': {
              const hid = Boolean(op.b);
              rec.el.hidden = hid;
              if (hid && (document.activeElement === rec.controlEl || document.activeElement === rec.el)) {
                rec.controlEl.blur();
              }
              break;
            }
            case 'Checked': {
              const chk = Boolean(op.b);
              rec.checked = chk;
              if (rec.isSwitch) {
                rec.controlEl.checked = chk;
                rec.controlEl.setAttribute('aria-checked', String(chk));
              }
              break;
            }
            case 'AriaExpanded': {
              rec.el.setAttribute('aria-expanded', String(Boolean(op.b)));
              break;
            }
            case 'WidthPx': {
              const w = Number(op.f || 0);
              rec.widthPx = w;
              if (w > 0) {
                rec.el.style.width = `${w}px`;
                rec.el.style.flexShrink = '0';
              } else {
                rec.el.style.width = '';
              }
              this.syncElementClass(rec);
              break;
            }
            case 'HeightPx': {
              const h = Number(op.f || 0);
              rec.heightPx = h;
              if (h > 0) {
                rec.el.style.height = `${h}px`;
              } else {
                rec.el.style.height = '';
              }
              this.syncElementClass(rec);
              break;
            }
            case 'NodeKey': {
              rec.nodeKey = op.s || '';
              rec.el.dataset.key = rec.nodeKey;
              if (rec.controlEl !== rec.el) {
                rec.controlEl.dataset.controlKey = rec.nodeKey;
              }
              break;
            }
            case 'EditSeqAck':
              break;
            default:
              throw new Error(`RealBrowserDom unsupported prop "${op.prop}"`);
          }
          break;
        }
        case 'ClearProp': {
          const rec = this.nodes.get(op.node_id);
          if (!rec) break;
          if (op.prop === 'ClassZss') {
            rec.zssClass = '';
            this.syncElementClass(rec);
          } else if (op.prop === 'TextContent') {
            rec.textEl.textContent = '';
          } else if (op.prop === 'Disabled') {
            if ('disabled' in rec.controlEl) rec.controlEl.disabled = false;
            rec.el.removeAttribute('aria-disabled');
          } else if (op.prop === 'Checked' && rec.isSwitch) {
            rec.controlEl.checked = false;
            rec.controlEl.setAttribute('aria-checked', 'false');
          } else if (op.prop === 'Value' && rec.isInput) {
            rec.controlEl.value = '';
          }
          break;
        }
        case 'SetChildren': {
          const rec = this.nodes.get(op.node_id);
          if (!rec) throw new Error(`RealBrowserDom SetChildren missing node ${op.node_id}`);
          rec.childrenIds = op.children.slice();
          if (!rec.isSwitch) {
            const desired = rec.childrenIds
              .map((cid) => this.nodes.get(cid)?.el)
              .filter(Boolean);
            const current = Array.from(rec.el.children);
            const sameOrder =
              desired.length === current.length &&
              desired.every((node, idx) => node === current[idx]);
            if (!sameOrder) {
              for (const childEl of desired) {
                rec.el.appendChild(childEl);
              }
              for (const existingEl of current) {
                if (!desired.includes(existingEl)) {
                  rec.el.removeChild(existingEl);
                }
              }
            }
          }
          break;
        }
        case 'BindHandler': {
          const rec = this.nodes.get(op.node_id);
          if (!rec) throw new Error(`RealBrowserDom BindHandler missing node ${op.node_id}`);
          if (op.event === 'Click' || op.event === 'Toggle') {
            rec.clickHandlerId = op.handler_id;
          } else if (op.event === 'Input') {
            rec.inputHandlerId = op.handler_id;
          }
          break;
        }
        default:
          throw new Error(`RealBrowserDom unsupported op "${op.op}"`);
      }
    }

    if (cssDirty || this.domPatches === 0) {
      this.updateStyleSheet();
    }

    if (this.rootNodeId && this.rootNodeId !== prevRootId) {
      const rootRec = this.nodes.get(this.rootNodeId);
      if (rootRec) {
        this.syncElementClass(rootRec);
        if (rootRec.el.parentNode !== this.containerEl) {
          this.containerEl.innerHTML = '';
          this.containerEl.appendChild(rootRec.el);
        }
      }
    }

    this.publishedRev = batch.next_rev;
    this.domPatches += 1;
  }

  findByKey(key) {
    for (const rec of this.nodes.values()) {
      if (rec.nodeKey === key) return rec;
    }
    return null;
  }

  getActiveKey() {
    const active = document.activeElement;
    if (!active || active === document.body || active === document.documentElement) {
      return '';
    }
    return active.dataset.key || active.dataset.controlKey || '';
  }

  // Read live canonical state, real getBoundingClientRect() boxes, real activeElement focus,
  // and real selectionStart/selectionEnd DIRECTLY from the live browser DOM!
  snapshotLiveDom() {
    const roles = {};
    const labels = {};
    const checked = {};
    const disabled = {};
    const text_values = {};
    const rects = {};
    const selections = {};
    const preedits = {};
    const raw_dom_values = {};
    let derived_status = '';

    const visit = (nodeId) => {
      const rec = this.nodes.get(nodeId);
      if (!rec || rec.el.hidden) return;
      const key = rec.el.dataset.key || `node_${rec.nodeId}`;
      const role = nodeId === this.rootNodeId ? 'root' : rec.role;
      roles[key] = role;

      const ariaLabel = rec.el.getAttribute('aria-label') || '';
      const textVal = rec.isSwitch
        ? (rec.textEl.textContent || '')
        : (rec.childrenIds.length === 0 ? (rec.el.textContent || '') : '');
      const label = ariaLabel.length > 0 ? ariaLabel : textVal;
      if (label.length > 0) {
        labels[key] = label;
      }

      if (role === 'checkbox') {
        checked[key] = Boolean(rec.controlEl.checked);
      }
      if (role === 'checkbox' || role === 'button' || role === 'text_input') {
        disabled[key] = Boolean(rec.controlEl.disabled);
      }
      if (role === 'text_input') {
        raw_dom_values[key] = String(rec.controlEl.value);
        preedits[key] = {
          active: Boolean(rec.isComposing),
          text: rec.isComposing ? String(rec.preeditText) : '',
        };
        if (rec.isComposing) {
          text_values[key] = String(rec.committedValue);
          selections[key] = {
            char_start: Number(rec.preeditAnchorStart),
            char_end: Number(rec.preeditAnchorEnd),
          };
        } else {
          text_values[key] = String(rec.controlEl.value);
          selections[key] = {
            char_start: Number(rec.controlEl.selectionStart ?? 0),
            char_end: Number(rec.controlEl.selectionEnd ?? 0),
          };
        }
      }
      if (key === 'status_label') {
        derived_status = label;
      }

      const r = rec.el.getBoundingClientRect();
      rects[key] = {
        x: Number(r.x.toFixed(2)),
        y: Number(r.y.toFixed(2)),
        w: Number(r.width.toFixed(2)),
        h: Number(r.height.toFixed(2)),
      };

      for (const cid of rec.childrenIds) {
        visit(cid);
      }
    };

    visit(this.rootNodeId);
    return {
      snapshot: {
        published_rev: this.publishedRev,
        roles,
        labels,
        checked,
        disabled,
        text_values,
        derived_status,
      },
      rects,
      focused_key: this.getActiveKey(),
      selections,
      preedits,
      raw_dom_values,
      dom_creates: this.domCreates,
      dom_patches: this.domPatches,
    };
  }
}

export function mountPortableComponentToRealDom(componentDef, containerEl, initialProps = {}) {
  return new RealBrowserDomMount(componentDef, containerEl, initialProps);
}
