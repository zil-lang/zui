// ZUI Shared Portable Runtime & v0.6.2 §6.4 SupportLevel Checker (`tools/ts_dual_target/portable_runtime.mjs`)
//
// Zero external dependencies. Isomorphic ES module: executes real TypeScript components identically in:
//   1. Real Web Browsers (Google Chrome / Chromium DOM via `browser_dom_adapter.mjs`)
//   2. Node.js 22 in-memory DOM model fast-check (`dom_target.mjs`)
//   3. Native ZUI Desktop Host, ZERO WebView (`apps/ts_native_host` + `native_target.mjs`)

// ============================================================================
// 1. v0.6.2 §6.4 SupportLevel Classification (mirrors packages/zui_ts_bridge/lib.zil)
// ============================================================================

export const SupportLevel = Object.freeze({
  AsIs: 'AsIs',
  Adapted: 'Adapted',
  UnsupportedWebOnly: 'UnsupportedWebOnly',
});

export const PORTABLE_TAG_TABLE = Object.freeze({
  div: { bridgeTag: 'Div', level: SupportLevel.AsIs, role: 'panel' },
  section: { bridgeTag: 'Section', level: SupportLevel.AsIs, role: 'panel' },
  span: { bridgeTag: 'Span', level: SupportLevel.AsIs, role: 'status' },
  button: { bridgeTag: 'Button', level: SupportLevel.AsIs, role: 'button' },
  switch: { bridgeTag: 'Switch', level: SupportLevel.AsIs, role: 'checkbox' },
  input: { bridgeTag: 'Input', level: SupportLevel.AsIs, role: 'text_input' },
  splitter: { bridgeTag: 'Splitter', level: SupportLevel.Adapted, role: 'split_pane' },
  canvas2d: { bridgeTag: 'Canvas2D', level: SupportLevel.Adapted, role: 'canvas' },
  // Explicit UnsupportedWebOnly tags
  iframe: { bridgeTag: 'WebOnlyIframe', level: SupportLevel.UnsupportedWebOnly, role: 'panel' },
  'svg-foreign-object': { bridgeTag: 'WebOnlySvgForeignObject', level: SupportLevel.UnsupportedWebOnly, role: 'panel' },
  'custom-dom': { bridgeTag: 'WebOnlyCustomDom', level: SupportLevel.UnsupportedWebOnly, role: 'panel' },
});

export const PORTABLE_PROP_TABLE = Object.freeze({
  class: { bridgeProp: 'ClassZss', code: 1, kind: 'ZssTokens', level: SupportLevel.AsIs },
  text: { bridgeProp: 'TextContent', code: 2, kind: 'Utf8', level: SupportLevel.AsIs },
  disabled: { bridgeProp: 'Disabled', code: 3, kind: 'Bool', level: SupportLevel.AsIs },
  hidden: { bridgeProp: 'Hidden', code: 4, kind: 'Bool', level: SupportLevel.AsIs },
  ariaExpanded: { bridgeProp: 'AriaExpanded', code: 5, kind: 'Bool', level: SupportLevel.AsIs },
  ariaLabel: { bridgeProp: 'AriaLabel', code: 6, kind: 'Utf8', level: SupportLevel.AsIs },
  value: { bridgeProp: 'Value', code: 7, kind: 'Utf8', level: SupportLevel.AsIs },
  placeholder: { bridgeProp: 'Placeholder', code: 8, kind: 'Utf8', level: SupportLevel.AsIs },
  readOnly: { bridgeProp: 'ReadOnly', code: 9, kind: 'Bool', level: SupportLevel.AsIs },
  splitRatio: { bridgeProp: 'SplitRatio', code: 10, kind: 'F64', level: SupportLevel.Adapted },
  splitMinFirst: { bridgeProp: 'SplitMinFirst', code: 11, kind: 'F64', level: SupportLevel.Adapted },
  splitMaxFirst: { bridgeProp: 'SplitMaxFirst', code: 12, kind: 'F64', level: SupportLevel.Adapted },
  splitMinSecond: { bridgeProp: 'SplitMinSecond', code: 13, kind: 'F64', level: SupportLevel.Adapted },
  splitAxisVertical: { bridgeProp: 'SplitAxisVertical', code: 14, kind: 'Bool', level: SupportLevel.Adapted },
  editSeqAck: { bridgeProp: 'EditSeqAck', code: 15, kind: 'I64', level: SupportLevel.Adapted },
  tabIndex: { bridgeProp: 'TabIndex', code: 16, kind: 'I64', level: SupportLevel.AsIs },
  checked: { bridgeProp: 'Checked', code: 17, kind: 'Bool', level: SupportLevel.AsIs },
  width: { bridgeProp: 'WidthPx', code: 18, kind: 'F64', level: SupportLevel.Adapted },
  height: { bridgeProp: 'HeightPx', code: 19, kind: 'F64', level: SupportLevel.Adapted },
  key: { bridgeProp: 'NodeKey', code: 20, kind: 'Utf8', level: SupportLevel.AsIs },
  // Explicit UnsupportedWebOnly props
  innerHTML: { bridgeProp: 'DomInnerHtml', code: 900, kind: 'Utf8', level: SupportLevel.UnsupportedWebOnly },
  dangerouslySetInnerHTML: { bridgeProp: 'DomInnerHtml', code: 900, kind: 'Utf8', level: SupportLevel.UnsupportedWebOnly },
  style: { bridgeProp: 'DomStyleInlineRaw', code: 901, kind: 'Utf8', level: SupportLevel.UnsupportedWebOnly },
  getBoundingClientRectSync: { bridgeProp: 'DomGetBoundingClientRectSync', code: 902, kind: 'Bool', level: SupportLevel.UnsupportedWebOnly },
});

export const PORTABLE_SUPPORT_AUDIT_TABLE = Object.freeze([
  { name: 'expander:aria-expanded+hidden', level: SupportLevel.AsIs },
  { name: 'input:controlled-edit-seq', level: SupportLevel.AsIs },
  { name: 'switch:controlled-checked+disabled', level: SupportLevel.AsIs },
  { name: 'zss:portable-subset', level: SupportLevel.AsIs },
  { name: 'geom:lastPublishedRect', level: SupportLevel.Adapted },
  { name: 'splitter:pointer-down-frame', level: SupportLevel.Adapted },
  { name: 'layout:explicit-width-height-px', level: SupportLevel.Adapted },
  { name: 'clipboard:async-ticket', level: SupportLevel.Adapted },
  { name: 'dom:sync-forced-layout', level: SupportLevel.UnsupportedWebOnly },
  { name: 'dom:getBoundingClientRect-sync', level: SupportLevel.UnsupportedWebOnly },
  { name: 'dom:innerHTML', level: SupportLevel.UnsupportedWebOnly },
  { name: 'dom:document-querySelector', level: SupportLevel.UnsupportedWebOnly },
  { name: 'dom:window-alert', level: SupportLevel.UnsupportedWebOnly },
  { name: 'css:arbitrary-descendant', level: SupportLevel.UnsupportedWebOnly },
]);

export class PortableSupportError extends Error {
  constructor(message, details = {}) {
    super(message);
    this.name = 'PortableSupportError';
    this.level = details.level || SupportLevel.UnsupportedWebOnly;
    this.code = details.code ?? 0;
    this.reason = details.reason || 'UnsupportedWebOnly';
    this.file = details.file || '<unknown>';
    this.line = details.line ?? 0;
    this.col = details.col ?? 0;
  }
}

// ============================================================================
// 2. Static Source Audit (v0.6.2 §6.4: reject Web-only DOM APIs & target forks)
// ============================================================================

const FORBIDDEN_SOURCE_PATTERNS = [
  {
    regex: /\bdocument\s*\.\s*(querySelector|querySelectorAll|getElementById|getElementsByClassName|createElement|body|documentElement)\b/g,
    code: 900,
    reason: 'UnsupportedWebOnly: direct DOM `document.*` API is forbidden in portable ZUI TS components',
  },
  {
    regex: /\bwindow\s*\.\s*(alert|confirm|prompt|location|document|localStorage|sessionStorage|getComputedStyle)\b/g,
    code: 900,
    reason: 'UnsupportedWebOnly: browser `window.*` API is forbidden in portable ZUI TS components',
  },
  {
    regex: /\b(innerHTML|outerHTML|dangerouslySetInnerHTML)\b/g,
    code: 900,
    reason: 'UnsupportedWebOnly: raw HTML injection (`innerHTML`) is forbidden (PropId 900)',
  },
  {
    regex: /\bgetBoundingClientRect\s*\(/g,
    code: 902,
    reason: 'UnsupportedWebOnly: synchronous `getBoundingClientRect()` is forbidden (PropId 902); use Adapted `lastPublishedRect`',
  },
  {
    regex: /\b(isWeb|isBrowser|isNative|isDesktop|typeof\s+window|typeof\s+document)\b/g,
    code: 903,
    reason: 'UnsupportedTargetFork: same-source component must NOT contain target-specific forks (`isWeb`/`typeof window`)',
  },
];

function stripLineAndBlockComments(sourceText) {
  // Replace comments with spaces preserving line/column positions for accurate diagnostics.
  return sourceText
    .replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '))
    .replace(/\/\/[^\n]*/g, (m) => ' '.repeat(m.length));
}

export function auditPortableSource(sourceText, filePath = '<inline.ts>') {
  const cleaned = stripLineAndBlockComments(sourceText);
  const lines = cleaned.split('\n');
  const diagnostics = [];

  for (let lineIdx = 0; lineIdx < lines.length; lineIdx++) {
    const lineText = lines[lineIdx];
    for (const rule of FORBIDDEN_SOURCE_PATTERNS) {
      rule.regex.lastIndex = 0;
      let match;
      while ((match = rule.regex.exec(lineText)) !== null) {
        diagnostics.push({
          level: SupportLevel.UnsupportedWebOnly,
          code: rule.code,
          reason: rule.reason,
          file: filePath,
          line: lineIdx + 1,
          col: match.index + 1,
          snippet: match[0],
        });
      }
    }
  }

  return {
    ok: diagnostics.length === 0,
    file: filePath,
    diagnostics,
  };
}

export async function loadPortableComponentFile(tsFilePath) {
  const [{ default: fs }, { default: path }, { pathToFileURL }] = await Promise.all([
    import('node:fs'),
    import('node:path'),
    import('node:url'),
  ]);
  const absPath = path.resolve(tsFilePath);
  const src = fs.readFileSync(absPath, 'utf8');
  const audit = auditPortableSource(src, absPath);
  if (!audit.ok) {
    const first = audit.diagnostics[0];
    throw new PortableSupportError(
      `[ZUI TS Portable Audit] Rejected ${absPath}:${first.line}:${first.col} (${first.snippet}): ${first.reason}`,
      first,
    );
  }
  const mod = await import(pathToFileURL(absPath).href);
  if (!mod.default || !mod.default.__zuiPortableComponent) {
    throw new Error(`Expected default export from defineComponent(...) in ${absPath}`);
  }
  return { component: mod.default, audit, sourcePath: absPath };
}

// ============================================================================
// 3. Portable ZSS Token Subset Validator
// ============================================================================

const PORTABLE_ZSS_TOKEN_RE = /^(?:(?:dk|lt|hc|hov|act|foc|dis):)*(?:Panel|Act|Sec|Ctl|TabAct|TabIdle|row|col|wrap|items-center|items-start|items-end|justify-between|justify-center|flex-1|(?:p|px|py|pt|pb|pl|pr|m|mx|my|gap|fs|lh|r|bw|op|w|h)-\d+|(?:bg|tx|bd|tone)-(?:back|fore|main|ink|mut|line|dis|tone)(?:-\d{3})?)$/;

export function zss(...parts) {
  const tokens = [];
  for (const part of parts) {
    if (!part) continue;
    const raw = String(part).trim();
    if (!raw) continue;
    if (/[{}>+~;]|::|\bnth-child\b/.test(raw)) {
      throw new PortableSupportError(
        `[ZSS Audit] Arbitrary CSS selector or inline rule rejected: "${raw}"`,
        { level: SupportLevel.UnsupportedWebOnly, code: 901, reason: 'ArbitraryDescendantSelector' },
      );
    }
    for (const tok of raw.split(/\s+/)) {
      if (!tok) continue;
      if (!PORTABLE_ZSS_TOKEN_RE.test(tok)) {
        throw new PortableSupportError(
          `[ZSS Audit] Token "${tok}" is outside ZUI portable ZSS subset`,
          { level: SupportLevel.UnsupportedWebOnly, code: 901, reason: 'UnsupportedZssToken' },
        );
      }
      tokens.push(tok);
    }
  }
  return tokens.join(' ');
}

// ============================================================================
// 4. Reactive Primitives (`sig`, `calc`) + Portable Element Constructor (`h`)
// ============================================================================

let activeBatchDepth = 0;
let activeObserver = null;
const dirtyListeners = new Set();

export function sig(initialValue) {
  let value = initialValue;
  const subscribers = new Set();
  return {
    __zuiSignal: true,
    get() {
      if (activeObserver) {
        subscribers.add(activeObserver);
      }
      return value;
    },
    set(nextValue) {
      if (Object.is(value, nextValue)) return;
      value = nextValue;
      for (const sub of subscribers) {
        dirtyListeners.add(sub);
      }
      if (activeBatchDepth === 0) {
        flushPendingListeners();
      }
    },
  };
}

export function calc(computeFn) {
  return {
    __zuiCalc: true,
    get() {
      return computeFn();
    },
  };
}

export function batchUpdates(fn) {
  activeBatchDepth += 1;
  try {
    return fn();
  } finally {
    activeBatchDepth -= 1;
    if (activeBatchDepth === 0) {
      flushPendingListeners();
    }
  }
}

function flushPendingListeners() {
  if (dirtyListeners.size === 0) return;
  const snapshot = Array.from(dirtyListeners);
  dirtyListeners.clear();
  for (const fn of snapshot) {
    fn();
  }
}

const EVENT_PROP_MAP = Object.freeze({
  onClick: 'Click',
  onToggle: 'Toggle',
  onInput: 'Input',
  onPointerDown: 'PointerDown',
  onPointerMove: 'PointerMove',
  onPointerUp: 'PointerUp',
  onKeyDown: 'KeyDown',
});

export function h(tag, props = null, ...rawChildren) {
  const tagName = String(tag).toLowerCase();
  const tagEntry = PORTABLE_TAG_TABLE[tagName];
  if (!tagEntry) {
    throw new PortableSupportError(
      `[ZUI PortableTag] Unknown/non-portable tag "<${tagName}>"`,
      { level: SupportLevel.UnsupportedWebOnly, code: 0, reason: 'UnsupportedTag' },
    );
  }
  if (tagEntry.level === SupportLevel.UnsupportedWebOnly) {
    throw new PortableSupportError(
      `[ZUI PortableTag] Tag "<${tagName}>" is classified as UnsupportedWebOnly (${tagEntry.bridgeTag})`,
      { level: SupportLevel.UnsupportedWebOnly, code: 0, reason: 'UnsupportedTag' },
    );
  }

  const normalizedProps = {};
  const handlers = {};
  if (props && typeof props === 'object') {
    for (const [k, v] of Object.entries(props)) {
      if (v === undefined) continue;
      if (k in EVENT_PROP_MAP) {
        if (typeof v !== 'function') {
          throw new Error(`Event prop "${k}" on <${tagName}> must be a function`);
        }
        handlers[EVENT_PROP_MAP[k]] = v;
        continue;
      }
      const propEntry = PORTABLE_PROP_TABLE[k];
      if (!propEntry) {
        throw new PortableSupportError(
          `[ZUI PropId] Unknown/non-portable prop "${k}" on <${tagName}>`,
          { level: SupportLevel.UnsupportedWebOnly, code: 900, reason: 'UnsupportedProp' },
        );
      }
      if (propEntry.level === SupportLevel.UnsupportedWebOnly) {
        throw new PortableSupportError(
          `[ZUI PropId] Prop "${k}" (code ${propEntry.code}) on <${tagName}> is UnsupportedWebOnly`,
          { level: SupportLevel.UnsupportedWebOnly, code: propEntry.code, reason: 'UnsupportedProp' },
        );
      }
      if (k === 'class') {
        normalizedProps[k] = zss(v);
      } else {
        normalizedProps[k] = v;
      }
    }
  }

  const children = [];
  const textParts = [];
  for (const child of rawChildren.flat(Infinity)) {
    if (child === null || child === undefined || typeof child === 'boolean') continue;
    if (typeof child === 'string' || typeof child === 'number') {
      textParts.push(String(child));
    } else if (child && child.__zuiVNode) {
      children.push(child);
    } else {
      throw new Error(`Unsupported child node inside <${tagName}>`);
    }
  }
  if (textParts.length > 0 && normalizedProps.text === undefined) {
    normalizedProps.text = textParts.join('');
  }

  return {
    __zuiVNode: true,
    tag: tagName,
    bridgeTag: tagEntry.bridgeTag,
    role: tagEntry.role,
    supportLevel: tagEntry.level,
    props: normalizedProps,
    handlers,
    children,
  };
}

export function defineComponent(spec) {
  if (!spec || typeof spec.name !== 'string' || typeof spec.setup !== 'function') {
    throw new Error('defineComponent requires { name: string, setup(props) => () => VNode }');
  }
  return Object.freeze({
    __zuiPortableComponent: true,
    name: spec.name,
    setup: spec.setup,
  });
}

// ============================================================================
// 5. Incremental Typed Wire-Batch Compiler (matches zui_ts_bridge.TsCommitBatch)
// ============================================================================

export function createPortableSession(componentDef, initialProps = {}) {
  const renderFn = componentDef.setup(initialProps);
  if (typeof renderFn !== 'function') {
    throw new Error(`Component "${componentDef.name}" setup() must return a render function`);
  }

  let publishedRev = 0;
  let handlerGen = 0;
  let nextNodeId = 1;
  let nextHandlerId = 1;
  const pathToNodeId = new Map();
  const prevNodes = new Map(); // nodeId -> { bridgeTag, props, childrenIds, handlers }
  const handlerTable = new Map(); // handlerId -> { fn, nodeId, event, key }
  const nodeKeyToId = new Map();
  let lastTree = null;

  function renderWithTracking() {
    const prevObs = activeObserver;
    activeObserver = null;
    try {
      return renderFn();
    } finally {
      activeObserver = prevObs;
    }
  }

  function assignIdsAndFlatten(vnode, pathKey, outList) {
    const stableKey = vnode.props.key ? `key:${vnode.props.key}` : pathKey;
    let nodeId = pathToNodeId.get(stableKey);
    if (!nodeId) {
      nodeId = nextNodeId++;
      pathToNodeId.set(stableKey, nodeId);
    }
    const childIds = [];
    for (let i = 0; i < vnode.children.length; i++) {
      const cid = assignIdsAndFlatten(vnode.children[i], `${stableKey}/${i}`, outList);
      childIds.push(cid);
    }
    outList.push({
      nodeId,
      vnode,
      childIds,
    });
    return nodeId;
  }

  function makePropOp(nodeId, propKey, value, lineHint) {
    const entry = PORTABLE_PROP_TABLE[propKey];
    const op = {
      op: 'SetProp',
      node_id: nodeId,
      prop: entry.bridgeProp,
      prop_code: entry.code,
      kind: entry.kind,
      file_id: 1,
      line: lineHint,
      col: 1,
    };
    if (entry.kind === 'Bool') {
      op.b = Boolean(value);
    } else if (entry.kind === 'F64') {
      op.f = Number(value);
    } else if (entry.kind === 'I64') {
      op.i = Math.trunc(Number(value));
    } else {
      op.s = String(value);
    }
    return op;
  }

  function commitRender(extraEditSeqAck = null) {
    const rootVNode = renderWithTracking();
    const flat = [];
    const rootNodeId = assignIdsAndFlatten(rootVNode, 'root', flat);
    // Emit parents before children (top-down order) so parent creation precedes SetChildren cleanly.
    flat.reverse();

    const nextIds = new Set(flat.map((n) => n.nodeId));
    const ops = [];
    let lineHint = 1;

    // 1. Create new nodes
    for (const item of flat) {
      if (!prevNodes.has(item.nodeId)) {
        ops.push({
          op: 'CreateNode',
          node_id: item.nodeId,
          tag: item.vnode.bridgeTag,
          file_id: 1,
          line: lineHint++,
          col: 1,
        });
      }
    }

    // 2. Update changed props & clear removed props
    handlerTable.clear();
    nodeKeyToId.clear();

    for (const item of flat) {
      const prev = prevNodes.get(item.nodeId);
      const nextProps = { ...item.vnode.props };
      if (extraEditSeqAck && item.vnode.props.key === extraEditSeqAck.key) {
        nextProps.editSeqAck = extraEditSeqAck.editSeq;
      }
      if (nextProps.key) {
        nodeKeyToId.set(nextProps.key, item.nodeId);
      }

      const prevProps = prev ? prev.props : {};
      for (const [k, v] of Object.entries(nextProps)) {
        if (!prev || prevProps[k] !== v) {
          ops.push(makePropOp(item.nodeId, k, v, lineHint++));
        }
      }
      if (prev) {
        for (const oldK of Object.keys(prevProps)) {
          if (!(oldK in nextProps) && oldK !== 'editSeqAck') {
            const entry = PORTABLE_PROP_TABLE[oldK];
            ops.push({
              op: 'ClearProp',
              node_id: item.nodeId,
              prop: entry.bridgeProp,
              prop_code: entry.code,
              file_id: 1,
              line: lineHint++,
              col: 1,
            });
          }
        }
      }

      // 3. Bind handlers (new handler_gen per commit)
      const nextHandlers = item.vnode.handlers;
      for (const [eventName, fn] of Object.entries(nextHandlers)) {
        const hid = nextHandlerId++;
        handlerTable.set(hid, {
          fn,
          nodeId: item.nodeId,
          event: eventName,
          key: nextProps.key || '',
        });
        ops.push({
          op: 'BindHandler',
          node_id: item.nodeId,
          event: eventName,
          handler_id: hid,
        });
      }

      // 4. SetChildren when child list changed
      const prevKids = prev ? prev.childIds : [];
      const kidsChanged =
        !prev ||
        prevKids.length !== item.childIds.length ||
        prevKids.some((id, idx) => id !== item.childIds[idx]);
      if (kidsChanged && (item.childIds.length > 0 || prevKids.length > 0)) {
        ops.push({
          op: 'SetChildren',
          node_id: item.nodeId,
          children: item.childIds,
        });
      }

      prevNodes.set(item.nodeId, {
        bridgeTag: item.vnode.bridgeTag,
        props: nextProps,
        childIds: item.childIds.slice(),
      });
    }

    // 5. Remove disappeared nodes
    for (const oldId of Array.from(prevNodes.keys())) {
      if (!nextIds.has(oldId)) {
        ops.push({ op: 'RemoveNode', node_id: oldId });
        prevNodes.delete(oldId);
      }
    }

    const baseRev = publishedRev;
    const nextRev = publishedRev + 1;
    publishedRev = nextRev;
    handlerGen += 1;
    lastTree = { rootNodeId, rootVNode, flat };

    return {
      base_rev: baseRev,
      next_rev: nextRev,
      handler_gen: handlerGen,
      root_node_id: rootNodeId,
      ops,
    };
  }

  function invokeHandler(handlerId, payload = undefined) {
    const entry = handlerTable.get(handlerId);
    if (!entry) {
      throw new Error(`Unknown handler_id ${handlerId}`);
    }
    batchUpdates(() => {
      entry.fn(payload);
    });
    const ack =
      entry.event === 'Input' && payload && typeof payload === 'object' && 'editSeq' in payload
        ? { key: entry.key, editSeq: payload.editSeq }
        : null;
    return commitRender(ack);
  }

  function getLastTree() {
    return lastTree;
  }

  function getNodeIdByKey(key) {
    return nodeKeyToId.get(key) || 0;
  }

  return {
    mount: () => commitRender(),
    invokeHandler,
    getLastTree,
    getNodeIdByKey,
    getPublishedRev: () => publishedRev,
  };
}

export function serializeBatchToNdjsonLines(batch) {
  const lines = [];
  lines.push(
    JSON.stringify({
      cmd: 'BEGIN_BATCH',
      base_rev: batch.base_rev,
      next_rev: batch.next_rev,
      handler_gen: batch.handler_gen,
      root_node_id: batch.root_node_id,
    }),
  );
  for (const op of batch.ops) {
    lines.push(JSON.stringify({ cmd: 'OP', ...op }));
  }
  lines.push(JSON.stringify({ cmd: 'COMMIT_BATCH' }));
  return lines;
}
