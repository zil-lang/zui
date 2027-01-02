// ZUI Controls Package (`zui_controls`) — v0.6.2 §1, §5.1, §5.6–5.7.
// Canonical single-module root (`import zui_controls;`).
// 100% cross-platform: ZERO dependency on `zui_platform_win32` or `zui_platform_linux`.
//
// Sections:
//   1. Plain ZIL Author API (`El`, `TabDef`, `UiBuilder`, `ControlTree`, candidate validation)
//   2. FocusManager, ModalBoundary, Esc 1-layer cancel & ActionRouter
//   3. Pointer & Multi-Touch GestureArena (`(device_id, pointer_id, seq_gen)`, zero sticky touch hover)
//   4. SharedTextEditor (Chinese IME preedit/commit, UAX #29 grapheme editing, CmdHistory undo/redo, GM #2 async paste)
//   5. End-to-End `layout_controls`, `paint_controls` (real FreeType/HarfBuzz glyph runs -> `zui_2d`), & `sync_semantics`

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_host;

pub fn controls_version() -> u32 {
    return 602u32;
}

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn append_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn is_ws_byte(b: u8) -> bool {
    return b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8;
}

fn tokens_contain_word(tokens: [u8]^, word: [u8]^) -> bool {
    let wlen = word.len();
    if wlen == 0 || tokens.len() < wlen { return false; }
    var pos: i64 = 0;
    while pos < tokens.len() {
        while pos < tokens.len() && is_ws_byte(tokens[pos]) {
            pos += 1;
        }
        let start = pos;
        while pos < tokens.len() && !is_ws_byte(tokens[pos]) {
            pos += 1;
        }
        if pos - start == wlen {
            var k: i64 = 0;
            var eq = true;
            while k < wlen {
                if tokens[start + k] != word[k] {
                    eq = false;
                    break;
                }
                k += 1;
            }
            if eq { return true; }
        }
    }
    return false;
}

fn replace_token_word(tokens: [u8]^, from_word: [u8]^, to_word: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let flen = from_word.len();
    var pos: i64 = 0;
    while pos < tokens.len() {
        if is_ws_byte(tokens[pos]) {
            out.push(tokens[pos]);
            pos += 1;
        } else {
            let start = pos;
            while pos < tokens.len() && !is_ws_byte(tokens[pos]) {
                pos += 1;
            }
            var eq = (pos - start == flen);
            if eq {
                var k: i64 = 0;
                while k < flen {
                    if tokens[start + k] != from_word[k] {
                        eq = false;
                        break;
                    }
                    k += 1;
                }
            }
            if eq {
                append_bytes(out~, to_word);
            } else {
                var k = start;
                while k < pos {
                    out.push(tokens[k]);
                    k += 1;
                }
            }
        }
    }
    return out;
}

// ============================================================================
// SECTION 1: Plain ZIL Author API (`El`, `TabDef`, `UiBuilder`, `ControlTree`)
// ============================================================================

pub enum ControlKind {
    Col,
    Row,
    Stack,
    Split,
    Text,
    Button,
    Checkbox,
    TextInput,
    ListItem,
    Tabs,
    Popup,
    ConditionalSlot,
}

pub fn control_kind_tag(k: ControlKind) -> i32 {
    k match {
        ControlKind.Col => { return 0; }
        ControlKind.Row => { return 1; }
        ControlKind.Stack => { return 2; }
        ControlKind.Split => { return 3; }
        ControlKind.Text => { return 4; }
        ControlKind.Button => { return 5; }
        ControlKind.Checkbox => { return 6; }
        ControlKind.TextInput => { return 7; }
        ControlKind.ListItem => { return 8; }
        ControlKind.Tabs => { return 9; }
        ControlKind.Popup => { return 10; }
        ControlKind.ConditionalSlot => { return 11; }
    };
}

pub struct El {
    pub root: zui_abi.RootId,
    pub node_id: u64,
    pub slot: u32,
    pub binding: zui_abi.BindingId,
    pub round: u64,
}

impl El {
    pub fn invalid() -> El {
        return El {
            root: zui_abi.RootId.invalid(),
            node_id: 0u64,
            slot: 0u32,
            binding: zui_abi.BindingId.invalid(),
            round: 0u64,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.node_id != 0u64 && self.binding.is_valid();
    }
}

pub struct TabDef {
    pub key: u32,
    pub title: Vec<u8>,
    pub content: El,
}

impl TabDef {
    pub fn new(key: u32, title: [u8]^, content: El) -> TabDef {
        return TabDef {
            key: key,
            title: clone_bytes(title),
            content: content,
        };
    }
}

pub enum BuildError {
    InvalidEl,
    CrossRootEl,
    StaleRoundEl,
    DoubleMountEl,
    CycleDetected,
    DuplicateTabKey,
    InvalidRoot,
}

pub fn build_error_tag(e: BuildError) -> i32 {
    e match {
        BuildError.InvalidEl => { return 1; }
        BuildError.CrossRootEl => { return 2; }
        BuildError.StaleRoundEl => { return 3; }
        BuildError.DoubleMountEl => { return 4; }
        BuildError.CycleDetected => { return 5; }
        BuildError.DuplicateTabKey => { return 6; }
        BuildError.InvalidRoot => { return 7; }
    };
}

// Module-private per-node style cache & invalidation metadata.
// Held in a non-`pub` field on `ControlNode` so external packages cannot construct raw
// `ControlNode` struct literals or corrupt cache/dirty invariants.
struct NodeStyleCache {
    style_dirty: bool,
    style_dirty_queued: bool,
    resolved_style_theme_id: u64,
    resolved_style_theme_rev: u64,
    resolved_style_high_contrast: bool,
    resolved_style_rules_rev: u64,
    resolved_style_registry_stamp: zui_style.StyleRegistryStamp,
    resolved_style_env_sig: u64,
}

impl NodeStyleCache {
    fn initial() -> NodeStyleCache {
        return NodeStyleCache {
            style_dirty: true,
            style_dirty_queued: false,
            resolved_style_theme_id: 0u64,
            resolved_style_theme_rev: 0u64,
            resolved_style_high_contrast: false,
            resolved_style_rules_rev: 0u64,
            resolved_style_registry_stamp: zui_style.StyleRegistryStamp.zero(),
            resolved_style_env_sig: 0u64,
        };
    }
}

pub struct ControlNode {
    pub node_id: u64,
    pub slot: u32,
    pub binding: zui_abi.BindingId,
    pub scope: zui_core.ScopeHandle,
    pub parent_id: u64,
    pub kind: ControlKind,
    pub style_tokens: Vec<u8>,
    pub dynamic_style: zui_style.DynamicStyleParams,
    pub text: Vec<u8>,
    pub placeholder: Vec<u8>,
    pub a11y_name: Vec<u8>,
    pub action_id: u32,
    pub item_key: zui_abi.ItemKey,
    pub instance_key: zui_abi.InstanceKey,
    pub checked: bool,
    pub is_controlled: bool,
    pub selected: bool,
    pub expanded: bool,
    pub disabled: bool,
    pub hidden: bool,
    pub password: bool,
    pub incomplete_content: bool,
    pub modal: bool,
    pub owner_node_id: u64,
    pub popup_anchor: zui_abi.PopupAnchor,
    pub split_ratio: f64,
    pub split_min_a: f64,
    pub split_min_b: f64,
    pub active_tab_key: u32,
    pub is_active_tab: bool,
    pub tab_keys: Vec<u32>,
    pub tab_titles: Vec<Vec<u8>>,
    pub hovered: bool,
    pub pressed: bool,
    pub focused: bool,
    pub focusable: bool,
    pub children: Vec<i64>,
    pub mounted: bool,
    pub rect: zui_abi.RectF,
    pub resolved_style: zui_style.ResolvedStyle,
    // Module-private style-cache & invalidation metadata (intentionally non-`pub`).
    style_cache: NodeStyleCache,
    pub has_caret: bool,
    pub caret_rect: zui_abi.RectF,
    pub sel_start_byte: i64,
    pub sel_end_byte: i64,
}

impl ControlNode {
    // Canonical factory constructor initializing all internal style-cache / invalidation
    // fields cleanly inside `zui_controls` so external consumers never write raw struct literals.
    pub fn new_basic(
        node_id: u64,
        slot: u32,
        binding: zui_abi.BindingId,
        scope: zui_core.ScopeHandle,
        parent_id: u64,
        kind: ControlKind,
        style_tokens: [u8]^,
        dynamic_style: zui_style.DynamicStyleParams,
        text: [u8]^,
        placeholder: [u8]^,
        a11y_name: [u8]^,
        action_id: u32,
        focusable: bool,
    ) -> ControlNode {
        return ControlNode {
            node_id: node_id,
            slot: slot,
            binding: binding,
            scope: scope,
            parent_id: parent_id,
            kind: kind,
            style_tokens: clone_bytes(style_tokens),
            dynamic_style: dynamic_style,
            text: clone_bytes(text),
            placeholder: clone_bytes(placeholder),
            a11y_name: clone_bytes(a11y_name),
            action_id: action_id,
            item_key: zui_abi.ItemKey.invalid(),
            instance_key: zui_abi.InstanceKey.invalid(),
            checked: false,
            is_controlled: false,
            selected: false,
            expanded: false,
            disabled: false,
            hidden: false,
            password: false,
            incomplete_content: false,
            modal: false,
            owner_node_id: 0u64,
            popup_anchor: zui_abi.PopupAnchor.below(zui_abi.RectF.zero()),
            split_ratio: 0.5,
            split_min_a: 0.0,
            split_min_b: 0.0,
            active_tab_key: 0u32,
            is_active_tab: false,
            tab_keys: Vec.new(),
            tab_titles: Vec.new(),
            hovered: false,
            pressed: false,
            focused: false,
            focusable: focusable,
            children: Vec.new(),
            mounted: true,
            rect: zui_abi.RectF.zero(),
            resolved_style: default_resolved_placeholder(),
            style_cache: NodeStyleCache.initial(),
            has_caret: false,
            caret_rect: zui_abi.RectF.zero(),
            sel_start_byte: 0,
            sel_end_byte: 0,
        };
    }

    pub fn is_style_dirty(self^) -> bool {
        return self.style_cache.style_dirty;
    }
}

pub struct NodeParagraph {
    pub node_idx: i64,
    pub origin: zui_abi.PointF,
    pub is_placeholder: bool,
    pub layout: zui_text.ParagraphLayout,
}

pub struct ControlTree {
    pub root: zui_abi.RootId,
    pub round: u64,
    pub root_idx: i64,
    pub next_node_id: u64,
    pub next_slot: u32,
    pub nodes: Vec<ControlNode>,
    pub paragraphs: Vec<NodeParagraph>,
    pub active_popup_idx: i64,
    pub active_modal_idx: i64,
    pub env_rev: u64,
    pub binder: DeclarativeBinder,
    // Fine-grained ZSS style dirty-tracking queue & global invalidation stamp (NO raw cache indices!)
    pub dirty_style_nodes: Vec<i64>,
    pub has_valid_style_pass: bool,
    pub last_style_theme_id: u64,
    pub last_style_theme_rev: u64,
    pub last_style_high_contrast: bool,
    pub last_style_rules_rev: u64,
    pub last_style_registry_stamp: zui_style.StyleRegistryStamp,
    pub last_style_env_sig: u64,
    pub style_evals_total: u64,
    pub last_style_evals: i64,
    pub last_style_token_copies: i64,
    pub last_style_triggered_relayout: bool,
    pub layout_dirty: bool,
    pub pending_text_relayout_ids: Vec<u64>,
}

impl ControlTree {
    pub fn empty(root: zui_abi.RootId) -> ControlTree {
        return ControlTree {
            root: root,
            round: 1u64,
            root_idx: -1,
            next_node_id: 1u64,
            next_slot: 1u32,
            nodes: Vec.new(),
            paragraphs: Vec.new(),
            active_popup_idx: -1,
            active_modal_idx: -1,
            env_rev: 0u64,
            binder: DeclarativeBinder.new(),
            dirty_style_nodes: Vec.new(),
            has_valid_style_pass: false,
            last_style_theme_id: 0u64,
            last_style_theme_rev: 0u64,
            last_style_high_contrast: false,
            last_style_rules_rev: 0u64,
            last_style_registry_stamp: zui_style.StyleRegistryStamp.zero(),
            last_style_env_sig: 0u64,
            style_evals_total: 0u64,
            last_style_evals: 0,
            last_style_token_copies: 0,
            last_style_triggered_relayout: false,
            layout_dirty: true,
            pending_text_relayout_ids: Vec.new(),
        };
    }

    pub fn node_count(self^) -> i64 {
        return self.nodes.len();
    }

    pub fn dirty_style_count(self^) -> i64 {
        return self.dirty_style_nodes.len();
    }

    pub fn node_is_style_dirty(self^, idx: i64) -> bool {
        if idx < 0 || idx >= self.nodes.len() { return false; }
        return self.nodes.as_slice()[idx].style_cache.style_dirty;
    }

    pub fn style_registry_stamp_matches(self^, styles: zui_style.StyleRegistry^) -> bool {
        if !self.has_valid_style_pass { return false; }
        return self.last_style_registry_stamp.eq(styles.identity_stamp());
    }

    pub fn mark_node_style_dirty(self~, idx: i64) {
        if idx < 0 || idx >= self.nodes.len() { return; }
        self.nodes.as_mut_slice()[idx].style_cache.style_dirty = true;
        if !self.nodes.as_slice()[idx].style_cache.style_dirty_queued {
            self.nodes.as_mut_slice()[idx].style_cache.style_dirty_queued = true;
            self.dirty_style_nodes.push(idx);
        }
    }

    pub fn mark_node_style_dirty_by_id(self~, node_id: u64) {
        let idx = self.find_index_by_node_id(node_id);
        if idx >= 0 {
            self.mark_node_style_dirty(idx);
        }
    }

    pub fn mark_subtree_style_dirty(self~, root_idx: i64) {
        if root_idx < 0 || root_idx >= self.nodes.len() { return; }
        var stack: Vec<i64> = Vec.new();
        stack.push(root_idx);
        while stack.len() > 0 {
            let cur = stack.pop() match {
                Option.Some(v) => v,
                Option.None() => { break; }
            };
            if cur < 0 || cur >= self.nodes.len() { continue; }
            self.mark_node_style_dirty(cur);
            let ccount = self.nodes.as_slice()[cur].children.len();
            var ci: i64 = 0;
            while ci < ccount {
                stack.push(self.nodes.as_slice()[cur].children.as_slice()[ci]);
                ci += 1;
            }
        }
    }

    pub fn mark_all_styles_dirty(self~) {
        self.has_valid_style_pass = false;
        self.dirty_style_nodes.clear();
        var i: i64 = 0;
        let n = self.nodes.len();
        while i < n {
            self.nodes.as_mut_slice()[i].style_cache.style_dirty = true;
            self.nodes.as_mut_slice()[i].style_cache.style_dirty_queued = false;
            i += 1;
        }
    }

    pub fn mark_layout_dirty(self~) {
        self.layout_dirty = true;
    }

    pub fn queue_text_relayout(self~, node_id: u64) {
        if node_id == 0u64 { return; }
        let s = self.pending_text_relayout_ids.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i] == node_id { return; }
            i += 1;
        }
        self.pending_text_relayout_ids.push(node_id);
    }

    pub fn flush_pending_text_relayouts(
        self~,
        extra_node_ids: [u64]^,
        env: zui_abi.LayoutEnv^,
        fonts: zui_text.FontRegistry~,
        provider: zui_text.UnicodeProvider^,
    ) -> bool {
        var needs_layout = false;
        var ids: Vec<u64> = Vec.new();
        let ps = self.pending_text_relayout_ids.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            ids.push(ps[i]);
            i += 1;
        }
        self.pending_text_relayout_ids.clear();
        var j: i64 = 0;
        while j < extra_node_ids.len() {
            ids.push(extra_node_ids[j]);
            j += 1;
        }
        var k: i64 = 0;
        while k < ids.len() {
            if relayout_node_paragraph(self, ids.as_slice()[k], env, fonts, provider) {
                needs_layout = true;
            }
            k += 1;
        }
        return needs_layout;
    }

    pub fn binding_subscriptions(self^) -> i64 {
        return self.binder.binding_subscriptions;
    }

    pub fn active_binding_count(self^) -> i64 {
        return self.binder.active_binding_count();
    }

    pub fn find_index_by_node_id(self^, node_id: u64) -> i64 {
        if node_id == 0u64 { return -1; }
        let s = self.nodes.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].node_id == node_id { return i; }
            i += 1;
        }
        return -1;
    }

    pub fn find_index_by_binding(self^, binding: zui_abi.BindingId) -> i64 {
        if !binding.is_valid() { return -1; }
        let s = self.nodes.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].binding.eq(binding) { return i; }
            i += 1;
        }
        return -1;
    }

    pub fn is_descendant_of(self^, node_idx: i64, ancestor_idx: i64) -> bool {
        if node_idx < 0 || ancestor_idx < 0 || node_idx >= self.nodes.len() || ancestor_idx >= self.nodes.len() {
            return false;
        }
        if node_idx == ancestor_idx { return true; }
        let anc_id = self.nodes.as_slice()[ancestor_idx].node_id;
        var cur = node_idx;
        var guard: i64 = 0;
        while cur >= 0 && guard < self.nodes.len() + 2 {
            let pid = self.nodes.as_slice()[cur].parent_id;
            if pid == 0u64 { return false; }
            if pid == anc_id { return true; }
            cur = self.find_index_by_node_id(pid);
            guard += 1;
        }
        return false;
    }

    pub fn is_effectively_hidden(self^, node_idx: i64) -> bool {
        if node_idx < 0 || node_idx >= self.nodes.len() { return true; }
        var cur = node_idx;
        var guard: i64 = 0;
        while cur >= 0 && guard < self.nodes.len() + 2 {
            if self.nodes.as_slice()[cur].hidden { return true; }
            let pid = self.nodes.as_slice()[cur].parent_id;
            if pid == 0u64 { return false; }
            cur = self.find_index_by_node_id(pid);
            guard += 1;
        }
        return false;
    }

    pub fn is_effectively_disabled(self^, node_idx: i64) -> bool {
        if node_idx < 0 || node_idx >= self.nodes.len() { return true; }
        var cur = node_idx;
        var guard: i64 = 0;
        while cur >= 0 && guard < self.nodes.len() + 2 {
            if self.nodes.as_slice()[cur].disabled { return true; }
            let pid = self.nodes.as_slice()[cur].parent_id;
            if pid == 0u64 { return false; }
            cur = self.find_index_by_node_id(pid);
            guard += 1;
        }
        return false;
    }

    // Rotate BindingId generation on a node (e.g., list row recycled / rebound mid-gesture).
    pub fn rebind_node(self~, node_id: u64) -> zui_abi.BindingId {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return zui_abi.BindingId.invalid(); }
        let old_b = self.nodes.as_slice()[idx].binding;
        let next_bgen = zui_abi.next_gen(old_b.binding_gen) match {
            Option.Some(g) => g,
            Option.None() => old_b.binding_gen,
        };
        let nb = zui_abi.BindingId.new(old_b.root, old_b.node_slot, old_b.node_gen, next_bgen);
        self.nodes.as_mut_slice()[idx].binding = nb;
        if self.nodes.as_slice()[idx].pressed {
            self.nodes.as_mut_slice()[idx].pressed = false;
            self.mark_node_style_dirty(idx);
        }
        return nb;
    }

    pub fn find_paragraph_index(self^, node_idx: i64) -> i64 {
        let ps = self.paragraphs.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            if ps[i].node_idx == node_idx { return i; }
            i += 1;
        }
        return -1;
    }

    // --- In-Place Node Updates (preserve node_id, slot, BindingId -> FocusManager & GestureArena stay intact!) ---

    pub fn set_node_text(self~, node_id: u64, text: [u8]^) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if bytes_eq(self.nodes.as_slice()[idx].text.as_slice(), text) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].text = clone_bytes(text);
        if control_kind_tag(self.nodes.as_slice()[idx].kind) == 7 {
            self.mark_node_style_dirty(idx);
        }
        return true;
    }

    // Update `node.text` in-place by `node_id` without ever replacing `node_id`, `slot`,
    // `BindingId`, focus, or selection identity. Returns `false` if missing or unchanged.
    pub fn update_node_text_in_place(self~, node_id: u64, new_text: [u8]^) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if bytes_eq(self.nodes.as_slice()[idx].text.as_slice(), new_text) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].text = clone_bytes(new_text);
        if control_kind_tag(self.nodes.as_slice()[idx].kind) == 7 {
            self.mark_node_style_dirty(idx);
        }
        return true;
    }

    // Atomically align a node's ZSS `style_tokens` and `text` in-place (e.g. Regular <-> Compact
    // density transitions on resize) while preserving exact `node_id`, `slot`, `BindingId`, focus,
    // and selection identity. Returns `true` if either `style_tokens` or `text` changed.
    pub fn sync_node_style_and_text_in_place(
        self~,
        node_id: u64,
        style_tokens: [u8]^,
        new_text: [u8]^,
    ) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let style_changed = self.set_node_style_tokens(node_id, style_tokens);
        let text_changed = self.update_node_text_in_place(node_id, new_text);
        return style_changed || text_changed;
    }

    // Update a single node's label text in-place and re-shape ONLY that node's paragraph via
    // `relayout_node_paragraph` (no full `layout_controls`, no tree rebuild), preserving exact
    // `node_id`, `slot`, `BindingId`, focus, and selection identity.
    // Returns `false` on unknown `node_id` or redundant identical text when `!force_relayout`.
    pub fn sync_node_label_and_relayout(
        self~,
        node_id: u64,
        new_text: [u8]^,
        force_relayout: bool,
        env: zui_abi.LayoutEnv^,
        fonts: zui_text.FontRegistry~,
        unicode: zui_text.UnicodeProvider^,
    ) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let text_changed = self.update_node_text_in_place(node_id, new_text);
        if !text_changed && !force_relayout {
            return false;
        }
        let _ = relayout_node_paragraph(self, node_id, env, fonts, unicode);
        return true;
    }


    pub fn set_node_placeholder(self~, node_id: u64, placeholder: [u8]^) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if bytes_eq(self.nodes.as_slice()[idx].placeholder.as_slice(), placeholder) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].placeholder = clone_bytes(placeholder);
        return true;
    }

    pub fn set_node_checked(self~, node_id: u64, checked: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].checked == checked {
            return false;
        }
        self.nodes.as_mut_slice()[idx].checked = checked;
        self.mark_node_style_dirty(idx);
        if self.nodes.as_slice()[idx].is_controlled {
            self.binder.mark_controlled_switch_dirty_by_node_id(node_id);
        }
        return true;
    }

    pub fn set_node_selected(self~, node_id: u64, selected: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].selected == selected {
            return false;
        }
        self.nodes.as_mut_slice()[idx].selected = selected;
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_hovered(self~, node_id: u64, hovered: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].hovered == hovered {
            return false;
        }
        self.nodes.as_mut_slice()[idx].hovered = hovered;
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_pressed(self~, node_id: u64, pressed: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].pressed == pressed {
            return false;
        }
        self.nodes.as_mut_slice()[idx].pressed = pressed;
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_focused(self~, node_id: u64, focused: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].focused == focused {
            return false;
        }
        self.nodes.as_mut_slice()[idx].focused = focused;
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_expanded(self~, node_id: u64, expanded: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].expanded == expanded {
            return false;
        }
        self.nodes.as_mut_slice()[idx].expanded = expanded;
        return true;
    }

    pub fn set_node_hidden(self~, node_id: u64, hidden: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].hidden == hidden {
            return false;
        }
        self.nodes.as_mut_slice()[idx].hidden = hidden;
        self.layout_dirty = true;
        if hidden {
            self.nodes.as_mut_slice()[idx].has_caret = false;
            self.mark_node_style_dirty(idx);
        } else {
            self.mark_subtree_style_dirty(idx);
        }
        if control_kind_tag(self.nodes.as_slice()[idx].kind) == 10 {
            if !hidden {
                self.active_popup_idx = idx;
                if self.nodes.as_slice()[idx].modal {
                    self.active_modal_idx = idx;
                }
            } else {
                if self.active_popup_idx == idx { self.active_popup_idx = -1; }
                if self.active_modal_idx == idx { self.active_modal_idx = -1; }
            }
        }
        return true;
    }

    pub fn set_node_active_tab(self~, node_id: u64, active: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let old_active = self.nodes.as_slice()[idx].is_active_tab;
        let old_sel = self.nodes.as_slice()[idx].selected;
        var changed = (old_active != active) || (old_sel != active);
        self.nodes.as_mut_slice()[idx].is_active_tab = active;
        self.nodes.as_mut_slice()[idx].selected = active;
        let cur_tok = clone_bytes(self.nodes.as_slice()[idx].style_tokens.as_slice());
        if active && tokens_contain_word(cur_tok.as_slice(), "TabIdle") {
            let next_tok = replace_token_word(cur_tok.as_slice(), "TabIdle", "TabAct");
            if !bytes_eq(cur_tok.as_slice(), next_tok.as_slice()) {
                self.nodes.as_mut_slice()[idx].style_tokens = next_tok;
                changed = true;
            }
        } else if !active && tokens_contain_word(cur_tok.as_slice(), "TabAct") {
            let next_tok = replace_token_word(cur_tok.as_slice(), "TabAct", "TabIdle");
            if !bytes_eq(cur_tok.as_slice(), next_tok.as_slice()) {
                self.nodes.as_mut_slice()[idx].style_tokens = next_tok;
                changed = true;
            }
        }
        if changed {
            self.mark_node_style_dirty(idx);
        }
        return changed;
    }

    pub fn set_node_style_tokens(self~, node_id: u64, tokens: [u8]^) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if bytes_eq(self.nodes.as_slice()[idx].style_tokens.as_slice(), tokens) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].style_tokens = clone_bytes(tokens);
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_disabled(self~, node_id: u64, disabled: bool) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if self.nodes.as_slice()[idx].disabled == disabled {
            return false;
        }
        self.nodes.as_mut_slice()[idx].disabled = disabled;
        if disabled {
            self.nodes.as_mut_slice()[idx].hovered = false;
            self.nodes.as_mut_slice()[idx].pressed = false;
        }
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_a11y_name(self~, node_id: u64, name: [u8]^) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        if bytes_eq(self.nodes.as_slice()[idx].a11y_name.as_slice(), name) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].a11y_name = clone_bytes(name);
        return true;
    }

    pub fn set_node_dynamic_style(self~, node_id: u64, params: zui_style.DynamicStyleParams) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let old_p = self.nodes.as_slice()[idx].dynamic_style;
        if old_p.eq(params) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].dynamic_style = params;
        self.mark_node_style_dirty(idx);
        let w_changed = old_p.has_width != params.has_width
            || (params.has_width && zui_abi.f64_abs(old_p.width - params.width) > 1.0e-6);
        let h_changed = old_p.has_height != params.has_height
            || (params.has_height && zui_abi.f64_abs(old_p.height - params.height) > 1.0e-6);
        if w_changed || h_changed {
            self.layout_dirty = true;
        }
        return true;
    }

    pub fn mount_child_node(
        self~,
        scope: zui_core.ScopeHandle,
        parent_id: u64,
        kind: ControlKind,
        style_tokens: [u8]^,
        dynamic_style: zui_style.DynamicStyleParams,
        text: [u8]^,
        a11y_name: [u8]^,
        disabled: bool,
        checked: bool,
        is_controlled: bool,
        action_id: u32,
        focusable: bool,
    ) -> u64 {
        let pidx = self.find_index_by_node_id(parent_id);
        if pidx < 0 { return 0u64; }
        let nid = self.next_node_id;
        self.next_node_id += 1u64;
        let sl = self.next_slot;
        self.next_slot += 1u32;
        let binding = zui_abi.BindingId.new(self.root, sl, self.round, 1u64);
        let idx = self.nodes.len();
        var node = ControlNode.new_basic(
            nid,
            sl,
            binding,
            scope,
            parent_id,
            kind,
            style_tokens,
            dynamic_style,
            text,
            ""[0..0]^,
            a11y_name,
            action_id,
            focusable,
        );
        node.checked = checked;
        node.is_controlled = is_controlled;
        node.disabled = disabled;
        self.nodes.push(node);
        self.nodes.as_mut_slice()[pidx].children.push(idx);
        self.mark_node_style_dirty(idx);
        self.layout_dirty = true;
        return nid;
    }

    pub fn set_node_split_ratio(self~, node_id: u64, ratio: f64) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let old = self.nodes.as_slice()[idx].split_ratio;
        if zui_abi.f64_abs(old - ratio) <= 1.0e-9 {
            return false;
        }
        self.nodes.as_mut_slice()[idx].split_ratio = ratio;
        self.layout_dirty = true;
        return true;
    }

    pub fn set_node_selection(self~, node_id: u64, sel_start: i64, sel_end: i64) {
        let idx = self.find_index_by_node_id(node_id);
        let _ = self.set_node_selection_at(idx, sel_start, sel_end);
    }

    // --- O(1) By-Index Helpers for Projected Trees (e.g. ts_native_host, zero raw struct literals / zero linear ID re-lookups) ---

    pub fn append_projected_node(
        self~,
        node_id: u64,
        slot: u32,
        binding: zui_abi.BindingId,
        parent_id: u64,
        kind: ControlKind,
        style_tokens: [u8]^,
        dynamic_style: zui_style.DynamicStyleParams,
        text: [u8]^,
        placeholder: [u8]^,
        a11y_name: [u8]^,
        action_id: u32,
        checked: bool,
        expanded: bool,
        disabled: bool,
        hidden: bool,
        focusable: bool,
        split_ratio: f64,
        split_min_a: f64,
        split_min_b: f64,
        sel_start_byte: i64,
        sel_end_byte: i64,
    ) -> i64 {
        var node = ControlNode.new_basic(
            node_id,
            slot,
            binding,
            zui_core.ScopeHandle.invalid(),
            parent_id,
            kind,
            style_tokens,
            dynamic_style,
            text,
            placeholder,
            a11y_name,
            action_id,
            focusable,
        );
        node.checked = checked;
        node.is_controlled = true;
        node.expanded = expanded;
        node.disabled = disabled;
        node.hidden = hidden;
        node.split_ratio = split_ratio;
        node.split_min_a = split_min_a;
        node.split_min_b = split_min_b;
        node.sel_start_byte = sel_start_byte;
        node.sel_end_byte = sel_end_byte;
        let idx = self.nodes.len();
        self.nodes.push(node);
        self.mark_node_style_dirty(idx);
        self.layout_dirty = true;
        return idx;
    }

    pub fn set_node_children_at(self~, idx: i64, children: Vec<i64>) {
        if idx < 0 || idx >= self.nodes.len() { return; }
        self.nodes.as_mut_slice()[idx].children = children;
        self.layout_dirty = true;
    }

    pub fn set_node_hidden_at(self~, idx: i64, hidden: bool) -> bool {
        if idx < 0 || idx >= self.nodes.len() { return false; }
        if self.nodes.as_slice()[idx].hidden == hidden {
            return false;
        }
        self.nodes.as_mut_slice()[idx].hidden = hidden;
        self.layout_dirty = true;
        if hidden {
            self.nodes.as_mut_slice()[idx].has_caret = false;
            self.mark_node_style_dirty(idx);
        } else {
            self.mark_subtree_style_dirty(idx);
        }
        if control_kind_tag(self.nodes.as_slice()[idx].kind) == 10 {
            if !hidden {
                self.active_popup_idx = idx;
                if self.nodes.as_slice()[idx].modal {
                    self.active_modal_idx = idx;
                }
            } else {
                if self.active_popup_idx == idx { self.active_popup_idx = -1; }
                if self.active_modal_idx == idx { self.active_modal_idx = -1; }
            }
        }
        return true;
    }

    pub fn set_node_selection_at(self~, idx: i64, sel_start: i64, sel_end: i64) -> bool {
        if idx < 0 || idx >= self.nodes.len() { return false; }
        if self.nodes.as_slice()[idx].sel_start_byte == sel_start
            && self.nodes.as_slice()[idx].sel_end_byte == sel_end
        {
            return false;
        }
        self.nodes.as_mut_slice()[idx].sel_start_byte = sel_start;
        self.nodes.as_mut_slice()[idx].sel_end_byte = sel_end;
        self.mark_node_style_dirty(idx);
        return true;
    }

    pub fn set_node_text_and_selection_at(
        self~,
        idx: i64,
        text: [u8]^,
        sel_start: i64,
        sel_end: i64,
    ) -> bool {
        if idx < 0 || idx >= self.nodes.len() { return false; }
        var changed = false;
        if !bytes_eq(self.nodes.as_slice()[idx].text.as_slice(), text) {
            self.nodes.as_mut_slice()[idx].text = clone_bytes(text);
            self.layout_dirty = true;
            if control_kind_tag(self.nodes.as_slice()[idx].kind) == 7 {
                self.mark_node_style_dirty(idx);
            }
            changed = true;
        }
        if self.set_node_selection_at(idx, sel_start, sel_end) {
            changed = true;
        }
        return changed;
    }

    // O(1) index-based batch property reconciliation for projected trees:
    // compares old vs new values, mutates ONLY changed properties, and automatically marks
    // style/layout dirty (never clobbering `resolved_style` directly!).
    pub fn update_projected_node_at(
        self~,
        idx: i64,
        binding: zui_abi.BindingId,
        style_tokens: [u8]^,
        dynamic_style: zui_style.DynamicStyleParams,
        text: [u8]^,
        placeholder: [u8]^,
        a11y_name: [u8]^,
        action_id: u32,
        checked: bool,
        expanded: bool,
        disabled: bool,
        hidden: bool,
        split_ratio: f64,
        split_min_a: f64,
        split_min_b: f64,
        sel_start_byte: i64,
        sel_end_byte: i64,
    ) -> bool {
        if idx < 0 || idx >= self.nodes.len() { return false; }
        var any_changed = false;
        var style_changed = false;
        var layout_changed = false;
        var unhid_subtree = false;

        if !self.nodes.as_slice()[idx].binding.eq(binding) {
            self.nodes.as_mut_slice()[idx].binding = binding;
            any_changed = true;
        }
        if !bytes_eq(self.nodes.as_slice()[idx].style_tokens.as_slice(), style_tokens) {
            self.nodes.as_mut_slice()[idx].style_tokens = clone_bytes(style_tokens);
            style_changed = true;
            layout_changed = true;
            any_changed = true;
        }
        let old_dyn = self.nodes.as_slice()[idx].dynamic_style;
        if !old_dyn.eq(dynamic_style) {
            self.nodes.as_mut_slice()[idx].dynamic_style = dynamic_style;
            style_changed = true;
            any_changed = true;
            let w_ch = old_dyn.has_width != dynamic_style.has_width
                || (dynamic_style.has_width && zui_abi.f64_abs(old_dyn.width - dynamic_style.width) > 1.0e-6);
            let h_ch = old_dyn.has_height != dynamic_style.has_height
                || (dynamic_style.has_height && zui_abi.f64_abs(old_dyn.height - dynamic_style.height) > 1.0e-6);
            if w_ch || h_ch {
                layout_changed = true;
            }
        }
        if !bytes_eq(self.nodes.as_slice()[idx].text.as_slice(), text) {
            self.nodes.as_mut_slice()[idx].text = clone_bytes(text);
            layout_changed = true;
            any_changed = true;
            if control_kind_tag(self.nodes.as_slice()[idx].kind) == 7 {
                style_changed = true;
            }
        }
        if self.nodes.as_slice()[idx].sel_start_byte != sel_start_byte
            || self.nodes.as_slice()[idx].sel_end_byte != sel_end_byte
        {
            self.nodes.as_mut_slice()[idx].sel_start_byte = sel_start_byte;
            self.nodes.as_mut_slice()[idx].sel_end_byte = sel_end_byte;
            style_changed = true;
            any_changed = true;
        }
        if !bytes_eq(self.nodes.as_slice()[idx].placeholder.as_slice(), placeholder) {
            self.nodes.as_mut_slice()[idx].placeholder = clone_bytes(placeholder);
            layout_changed = true;
            any_changed = true;
        }
        if !bytes_eq(self.nodes.as_slice()[idx].a11y_name.as_slice(), a11y_name) {
            self.nodes.as_mut_slice()[idx].a11y_name = clone_bytes(a11y_name);
            any_changed = true;
        }
        if self.nodes.as_slice()[idx].action_id != action_id {
            self.nodes.as_mut_slice()[idx].action_id = action_id;
            any_changed = true;
        }
        if self.nodes.as_slice()[idx].checked != checked {
            self.nodes.as_mut_slice()[idx].checked = checked;
            style_changed = true;
            any_changed = true;
        }
        if self.nodes.as_slice()[idx].expanded != expanded {
            self.nodes.as_mut_slice()[idx].expanded = expanded;
            any_changed = true;
        }
        if self.nodes.as_slice()[idx].disabled != disabled {
            self.nodes.as_mut_slice()[idx].disabled = disabled;
            if disabled {
                self.nodes.as_mut_slice()[idx].hovered = false;
                self.nodes.as_mut_slice()[idx].pressed = false;
            }
            style_changed = true;
            any_changed = true;
        }
        if self.nodes.as_slice()[idx].hidden != hidden {
            self.nodes.as_mut_slice()[idx].hidden = hidden;
            layout_changed = true;
            any_changed = true;
            if hidden {
                self.nodes.as_mut_slice()[idx].has_caret = false;
                style_changed = true;
            } else {
                unhid_subtree = true;
            }
        }
        if zui_abi.f64_abs(self.nodes.as_slice()[idx].split_ratio - split_ratio) > 1.0e-9
            || zui_abi.f64_abs(self.nodes.as_slice()[idx].split_min_a - split_min_a) > 1.0e-9
            || zui_abi.f64_abs(self.nodes.as_slice()[idx].split_min_b - split_min_b) > 1.0e-9
        {
            self.nodes.as_mut_slice()[idx].split_ratio = split_ratio;
            self.nodes.as_mut_slice()[idx].split_min_a = split_min_a;
            self.nodes.as_mut_slice()[idx].split_min_b = split_min_b;
            layout_changed = true;
            any_changed = true;
        }

        if unhid_subtree {
            self.mark_subtree_style_dirty(idx);
        } else if style_changed {
            self.mark_node_style_dirty(idx);
        }
        if layout_changed {
            self.layout_dirty = true;
        }
        return any_changed;
    }

    // Recycled list row binding update (v0.6.2 §2.1):
    // If `item_key` changed, bumps `binding_gen` via `rebind_node` so stale captures/actions are rejected.
    // If `item_key` is identical, preserves `binding` untouched.
    pub fn set_node_item_key(self~, node_id: u64, key: zui_abi.ItemKey) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let old = self.nodes.as_slice()[idx].item_key;
        if old.eq(key) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].item_key = key;
        self.nodes.as_mut_slice()[idx].instance_key = zui_abi.InstanceKey.new(0u32, 0u64, key, 0u32);
        let _ = self.rebind_node(node_id);
        return true;
    }

    // Per-instance recycled list row binding update:
    // Updates both `item_key` and `instance_key`, bumping `binding_gen` via `rebind_node` if `!old_inst.eq(inst)`.
    pub fn set_node_instance_key(self~, node_id: u64, inst: zui_abi.InstanceKey) -> bool {
        let idx = self.find_index_by_node_id(node_id);
        if idx < 0 { return false; }
        let old_inst = self.nodes.as_slice()[idx].instance_key;
        if old_inst.eq(inst) {
            return false;
        }
        self.nodes.as_mut_slice()[idx].item_key = inst.item;
        self.nodes.as_mut_slice()[idx].instance_key = inst;
        let _ = self.rebind_node(node_id);
        return true;
    }

    pub fn set_tabs_active_key(self~, tabs_node_id: u64, active_key: u32) -> bool {
        let idx = self.find_index_by_node_id(tabs_node_id);
        if idx < 0 { return false; }
        if control_kind_tag(self.nodes.as_slice()[idx].kind) != 9 {
            return false;
        }
        let old_key = self.nodes.as_slice()[idx].active_tab_key;
        var changed = (old_key != active_key);
        self.nodes.as_mut_slice()[idx].active_tab_key = active_key;

        let kcount = self.nodes.as_slice()[idx].tab_keys.len();
        let ccount = self.nodes.as_slice()[idx].children.len();
        let count = zui_abi.i64_min(kcount, ccount);
        var i: i64 = 0;
        while i < count {
            let k = self.nodes.as_slice()[idx].tab_keys.as_slice()[i];
            let cidx = self.nodes.as_slice()[idx].children.as_slice()[i];
            let want_hidden = (k != active_key);
            if cidx >= 0 && cidx < self.nodes.len() {
                if self.nodes.as_slice()[cidx].hidden != want_hidden {
                    self.nodes.as_mut_slice()[cidx].hidden = want_hidden;
                    self.layout_dirty = true;
                    if want_hidden {
                        self.nodes.as_mut_slice()[cidx].has_caret = false;
                        self.mark_node_style_dirty(cidx);
                    } else {
                        self.mark_subtree_style_dirty(cidx);
                    }
                    changed = true;
                }
            }
            i += 1;
        }
        return changed;
    }

    // Instance-stable virtual list slot reconciliation:
    // Matches mounted slots strictly by `nd.instance_key.eq(desired_instances[k])` (NOT `ItemKey.eq` alone!),
    // so duplicate business keys with distinct occurrences never collide or steal each other's slot.
    // Matching mounted slots keep their exact `node_id` and `BindingId` untouched; unmatched slots are evicted
    // with old `BindingId` recorded in `revoked_bindings` and `binding_gen` bumped via `rebind_node`.
    pub fn reconcile_virtual_list_instances(
        self~,
        parent_node_id: u64,
        slot_node_ids: [u64]^,
        trailing_child_ids: [u64]^,
        desired_instances: [zui_abi.InstanceKey]^,
    ) -> ReconciledListResult {
        var res = ReconciledListResult {
            mounted_node_ids: Vec.new(),
            revoked_bindings: Vec.new(),
            reused_count: 0,
            rebound_count: 0,
        };

        let parent_idx = self.find_index_by_node_id(parent_node_id);
        if parent_idx < 0 {
            return res;
        }

        let scount = slot_node_ids.len();
        var slot_indices: Vec<i64> = Vec.new();
        var slot_used: Vec<bool> = Vec.new();
        var slot_revoked: Vec<bool> = Vec.new();
        var valid_slot_count: i64 = 0;

        var s: i64 = 0;
        while s < scount {
            let sidx = self.find_index_by_node_id(slot_node_ids[s]);
            slot_indices.push(sidx);
            slot_used.push(false);
            slot_revoked.push(false);
            if sidx >= 0 {
                valid_slot_count += 1;
            }
            s += 1;
        }

        let dcount = zui_abi.i64_min(desired_instances.len(), valid_slot_count);
        var desired_slot: Vec<i64> = Vec.new();
        var k: i64 = 0;
        while k < dcount {
            desired_slot.push(-1);
            k += 1;
        }

        // Pass 1: Keep every slot that ALREADY holds a valid InstanceKey present in desired_instances
        // with its exact node_id and exact BindingId untouched (ZERO rebind_node!).
        s = 0;
        while s < scount {
            let sidx = slot_indices.as_slice()[s];
            if sidx >= 0 {
                let cur_inst = self.nodes.as_slice()[sidx].instance_key;
                if cur_inst.is_valid() {
                    k = 0;
                    while k < dcount {
                        if desired_slot.as_slice()[k] < 0 && cur_inst.eq(desired_instances[k]) {
                            desired_slot.as_mut_slice()[k] = s;
                            slot_used.as_mut_slice()[s] = true;
                            if self.nodes.as_slice()[sidx].hidden {
                                self.nodes.as_mut_slice()[sidx].hidden = false;
                                self.mark_subtree_style_dirty(sidx);
                                self.layout_dirty = true;
                            }
                            res.reused_count += 1;
                            break;
                        }
                        k += 1;
                    }
                }
            }
            s += 1;
        }

        // Pass 2: Collect free slots; for any that held a valid InstanceKey or ItemKey before,
        // record old BindingId in revoked_bindings and call rebind_node once!
        var free_slots: Vec<i64> = Vec.new();
        s = 0;
        while s < scount {
            let sidx = slot_indices.as_slice()[s];
            if sidx >= 0 && !slot_used.as_slice()[s] {
                let cur_inst = self.nodes.as_slice()[sidx].instance_key;
                let cur_key = self.nodes.as_slice()[sidx].item_key;
                if cur_inst.is_valid() || cur_key.is_valid() {
                    let old_b = self.nodes.as_slice()[sidx].binding;
                    res.revoked_bindings.push(old_b);
                    let _ = self.rebind_node(slot_node_ids[s]);
                    slot_revoked.as_mut_slice()[s] = true;
                }
                free_slots.push(s);
            }
            s += 1;
        }

        // Pass 3: Assign free slots to newly entering desired_instances[k].
        var free_cursor: i64 = 0;
        k = 0;
        while k < dcount {
            if desired_slot.as_slice()[k] < 0 && free_cursor < free_slots.len() {
                let fs = free_slots.as_slice()[free_cursor];
                free_cursor += 1;
                let sidx = slot_indices.as_slice()[fs];
                let snid = slot_node_ids[fs];
                if !slot_revoked.as_slice()[fs] {
                    let old_b = self.nodes.as_slice()[sidx].binding;
                    res.revoked_bindings.push(old_b);
                    let _ = self.rebind_node(snid);
                    slot_revoked.as_mut_slice()[fs] = true;
                }
                self.nodes.as_mut_slice()[sidx].item_key = desired_instances[k].item;
                self.nodes.as_mut_slice()[sidx].instance_key = desired_instances[k];
                let was_hidden = self.nodes.as_slice()[sidx].hidden;
                let was_selected = self.nodes.as_slice()[sidx].selected;
                self.nodes.as_mut_slice()[sidx].hidden = false;
                self.nodes.as_mut_slice()[sidx].selected = false;
                if was_hidden {
                    self.mark_subtree_style_dirty(sidx);
                } else if was_selected {
                    self.mark_node_style_dirty(sidx);
                }
                self.layout_dirty = true;
                desired_slot.as_mut_slice()[k] = fs;
                slot_used.as_mut_slice()[fs] = true;
                res.rebound_count += 1;
            }
            k += 1;
        }

        // Hide any remaining unused free slots and clear stale item_key/instance_key/selection.
        while free_cursor < free_slots.len() {
            let fs = free_slots.as_slice()[free_cursor];
            free_cursor += 1;
            let sidx = slot_indices.as_slice()[fs];
            let changed_vis = !self.nodes.as_slice()[sidx].hidden
                || self.nodes.as_slice()[sidx].selected
                || self.nodes.as_slice()[sidx].pressed;
            self.nodes.as_mut_slice()[sidx].hidden = true;
            self.nodes.as_mut_slice()[sidx].selected = false;
            self.nodes.as_mut_slice()[sidx].pressed = false;
            self.nodes.as_mut_slice()[sidx].has_caret = false;
            if changed_vis {
                self.mark_node_style_dirty(sidx);
                self.layout_dirty = true;
            }
            self.nodes.as_mut_slice()[sidx].item_key = zui_abi.ItemKey.invalid();
            self.nodes.as_mut_slice()[sidx].instance_key = zui_abi.InstanceKey.invalid();
        }

        // Pass 4: Populate mounted_node_ids aligned 1:1 with desired_instances and reorder parent.children in-place:
        // [mounted_node_ids in desired_instances order ..., hidden unused slot indices ..., trailing_child_ids ...]
        var new_children: Vec<i64> = Vec.new();

        k = 0;
        while k < dcount {
            let fs = desired_slot.as_slice()[k];
            if fs >= 0 {
                res.mounted_node_ids.push(slot_node_ids[fs]);
                let sidx = slot_indices.as_slice()[fs];
                self.nodes.as_mut_slice()[sidx].parent_id = parent_node_id;
                new_children.push(sidx);
            }
            k += 1;
        }

        s = 0;
        while s < scount {
            let sidx = slot_indices.as_slice()[s];
            if sidx >= 0 && !slot_used.as_slice()[s] {
                self.nodes.as_mut_slice()[sidx].parent_id = parent_node_id;
                new_children.push(sidx);
            }
            s += 1;
        }

        var t: i64 = 0;
        while t < trailing_child_ids.len() {
            let tidx = self.find_index_by_node_id(trailing_child_ids[t]);
            if tidx >= 0 {
                var dup = false;
                var ci: i64 = 0;
                while ci < new_children.len() {
                    if new_children.as_slice()[ci] == tidx {
                        dup = true;
                        break;
                    }
                    ci += 1;
                }
                if !dup {
                    self.nodes.as_mut_slice()[tidx].parent_id = parent_node_id;
                    new_children.push(tidx);
                }
            }
            t += 1;
        }

        self.nodes.as_mut_slice()[parent_idx].children = new_children;
        return res;
    }

    // Backwards-compatible key-stable virtual list slot reconciliation:
    // Delegates to `reconcile_virtual_list_instances` with default `(0, 0, key, 0)` InstanceKeys.
    pub fn reconcile_virtual_list_slots(
        self~,
        parent_node_id: u64,
        slot_node_ids: [u64]^,
        trailing_child_ids: [u64]^,
        desired_keys: [zui_abi.ItemKey]^,
    ) -> ReconciledListResult {
        var desired_insts: Vec<zui_abi.InstanceKey> = Vec.new();
        var i: i64 = 0;
        while i < desired_keys.len() {
            desired_insts.push(zui_abi.InstanceKey.new(0u32, 0u64, desired_keys[i], 0u32));
            i += 1;
        }
        return self.reconcile_virtual_list_instances(
            parent_node_id,
            slot_node_ids,
            trailing_child_ids,
            desired_insts.as_slice(),
        );
    }
}

pub struct ReconciledListResult {
    pub mounted_node_ids: Vec<u64>,
    pub revoked_bindings: Vec<zui_abi.BindingId>,
    pub reused_count: i64,
    pub rebound_count: i64,
}

pub struct UiBuilder {
    pub root: zui_abi.RootId,
    pub round: u64,
    next_node_id: u64,
    next_slot: u32,
    nodes: Vec<ControlNode>,
    binder: DeclarativeBinder,
    first_error: Option<BuildError>,
}

fn default_resolved_placeholder() -> zui_style.ResolvedStyle {
    let t = zui_style.Theme.dark();
    return zui_style.ResolvedStyle.defaults(t^, 16.0);
}

impl UiBuilder {
    pub fn begin(root: zui_abi.RootId, round: u64) -> UiBuilder {
        var err: Option<BuildError> = Option.None();
        if !root.is_valid() {
            err = Option.Some(BuildError.InvalidRoot);
        }
        return UiBuilder {
            root: root,
            round: if round == 0u64 { 1u64 } else { round },
            next_node_id: 1u64,
            next_slot: 1u32,
            nodes: Vec.new(),
            binder: DeclarativeBinder.new(),
            first_error: err,
        };
    }

    fn record_error(self~, err: BuildError) {
        self.first_error match {
            Option.None() => { self.first_error = Option.Some(err); }
            Option.Some(_) => {}
        };
    }

    fn alloc_node(
        self~,
        kind: ControlKind,
        style_tokens: [u8]^,
        text: [u8]^,
        placeholder: [u8]^,
        action_id: u32,
        focusable: bool,
    ) -> i64 {
        let nid = self.next_node_id;
        self.next_node_id += 1u64;
        let sl = self.next_slot;
        self.next_slot += 1u32;
        let binding = zui_abi.BindingId.new(self.root, sl, self.round, 1u64);
        let idx = self.nodes.len();
        var node = ControlNode.new_basic(
            nid,
            sl,
            binding,
            zui_core.ScopeHandle.invalid(),
            0u64,
            kind,
            style_tokens,
            zui_style.DynamicStyleParams.none(),
            text,
            placeholder,
            ""[0..0]^,
            action_id,
            focusable,
        );
        node.mounted = false;
        self.nodes.push(node);
        return idx;
    }

    fn el_for_index(self^, idx: i64) -> El {
        let n = self.nodes.as_slice()[idx]^;
        return El {
            root: self.root,
            node_id: n.node_id,
            slot: n.slot,
            binding: n.binding,
            round: self.round,
        };
    }

    fn validate_and_mount_child(self~, parent_idx: i64, child: El) -> i64 {
        if !child.is_valid() {
            self.record_error(BuildError.InvalidEl);
            return -1;
        }
        if !child.root.eq(self.root) {
            self.record_error(BuildError.CrossRootEl);
            return -1;
        }
        if child.round != self.round {
            self.record_error(BuildError.StaleRoundEl);
            return -1;
        }
        // Locate child index
        var cidx: i64 = -1;
        var i: i64 = 0;
        while i < self.nodes.len() {
            if self.nodes.as_slice()[i].node_id == child.node_id {
                cidx = i;
                break;
            }
            i += 1;
        }
        if cidx < 0 {
            self.record_error(BuildError.InvalidEl);
            return -1;
        }
        if cidx == parent_idx {
            self.record_error(BuildError.CycleDetected);
            return -1;
        }
        if self.nodes.as_slice()[cidx].mounted {
            self.record_error(BuildError.DoubleMountEl);
            return -1;
        }
        let pid = self.nodes.as_slice()[parent_idx].node_id;
        self.nodes.as_mut_slice()[cidx].mounted = true;
        self.nodes.as_mut_slice()[cidx].parent_id = pid;
        self.nodes.as_mut_slice()[parent_idx].children.push(cidx);
        return cidx;
    }

    fn find_local_index(self^, el: El) -> i64 {
        if !el.is_valid() || !el.root.eq(self.root) || el.round != self.round { return -1; }
        var i: i64 = 0;
        while i < self.nodes.len() {
            if self.nodes.as_slice()[i].node_id == el.node_id { return i; }
            i += 1;
        }
        return -1;
    }

    // --- Layout containers ---

    pub fn col(self~, style_tokens: [u8]^, kids: [El]^) -> El {
        let idx = self.alloc_node(ControlKind.Col, style_tokens, "", "", 0u32, false);
        var i: i64 = 0;
        while i < kids.len() {
            let _ = self.validate_and_mount_child(idx, kids[i]);
            i += 1;
        }
        return self.el_for_index(idx);
    }

    pub fn col2(self~, style_tokens: [u8]^, a: El, b: El) -> El {
        let arr: [El; 2] = [a, b];
        return self.col(style_tokens, arr[0..2]^);
    }

    pub fn col3(self~, style_tokens: [u8]^, a: El, b: El, c: El) -> El {
        let arr: [El; 3] = [a, b, c];
        return self.col(style_tokens, arr[0..3]^);
    }

    pub fn col4(self~, style_tokens: [u8]^, a: El, b: El, c: El, d: El) -> El {
        let arr: [El; 4] = [a, b, c, d];
        return self.col(style_tokens, arr[0..4]^);
    }

    pub fn col5(self~, style_tokens: [u8]^, a: El, b: El, c: El, d: El, e: El) -> El {
        let arr: [El; 5] = [a, b, c, d, e];
        return self.col(style_tokens, arr[0..5]^);
    }

    pub fn row(self~, style_tokens: [u8]^, kids: [El]^) -> El {
        let idx = self.alloc_node(ControlKind.Row, style_tokens, "", "", 0u32, false);
        var i: i64 = 0;
        while i < kids.len() {
            let _ = self.validate_and_mount_child(idx, kids[i]);
            i += 1;
        }
        return self.el_for_index(idx);
    }

    pub fn row2(self~, style_tokens: [u8]^, a: El, b: El) -> El {
        let arr: [El; 2] = [a, b];
        return self.row(style_tokens, arr[0..2]^);
    }

    pub fn row3(self~, style_tokens: [u8]^, a: El, b: El, c: El) -> El {
        let arr: [El; 3] = [a, b, c];
        return self.row(style_tokens, arr[0..3]^);
    }

    pub fn row4(self~, style_tokens: [u8]^, a: El, b: El, c: El, d: El) -> El {
        let arr: [El; 4] = [a, b, c, d];
        return self.row(style_tokens, arr[0..4]^);
    }

    pub fn stack(self~, style_tokens: [u8]^, kids: [El]^) -> El {
        let idx = self.alloc_node(ControlKind.Stack, style_tokens, "", "", 0u32, false);
        var i: i64 = 0;
        while i < kids.len() {
            let _ = self.validate_and_mount_child(idx, kids[i]);
            i += 1;
        }
        return self.el_for_index(idx);
    }

    pub fn stack2(self~, style_tokens: [u8]^, a: El, b: El) -> El {
        let arr: [El; 2] = [a, b];
        return self.stack(style_tokens, arr[0..2]^);
    }

    pub fn split(self~, style_tokens: [u8]^, ratio: f64, min_a: f64, min_b: f64, left: El, right: El) -> El {
        let idx = self.alloc_node(ControlKind.Split, style_tokens, "", "", 0u32, false);
        self.nodes.as_mut_slice()[idx].split_ratio = ratio;
        self.nodes.as_mut_slice()[idx].split_min_a = min_a;
        self.nodes.as_mut_slice()[idx].split_min_b = min_b;
        let _ = self.validate_and_mount_child(idx, left);
        let _ = self.validate_and_mount_child(idx, right);
        return self.el_for_index(idx);
    }

    // --- Standard Controls ---

    pub fn txt(self~, style_tokens: [u8]^, text: [u8]^) -> El {
        let idx = self.alloc_node(ControlKind.Text, style_tokens, text, "", 0u32, false);
        return self.el_for_index(idx);
    }

    pub fn btn(self~, style_tokens: [u8]^, label: [u8]^, action_id: u32) -> El {
        let idx = self.alloc_node(ControlKind.Button, style_tokens, label, "", action_id, true);
        return self.el_for_index(idx);
    }

    // Tab button with distinct active (`TabAct` + 3px bottom accent underline) vs inactive (`TabIdle`) styling.
    pub fn tab_btn(self~, style_tokens: [u8]^, label: [u8]^, active: bool, action_id: u32) -> El {
        var full_tokens: Vec<u8> = Vec.new();
        let has_tab_recipe = tokens_contain_word(style_tokens, "TabAct") || tokens_contain_word(style_tokens, "TabIdle");
        if !has_tab_recipe {
            if active {
                append_bytes(full_tokens~, "TabAct");
            } else {
                append_bytes(full_tokens~, "TabIdle");
            }
            if style_tokens.len() > 0 {
                full_tokens.push(32u8);
            }
        }
        append_bytes(full_tokens~, style_tokens);
        let idx = self.alloc_node(ControlKind.Button, full_tokens.as_slice(), label, "", action_id, true);
        self.nodes.as_mut_slice()[idx].is_active_tab = active;
        self.nodes.as_mut_slice()[idx].selected = active;
        return self.el_for_index(idx);
    }

    pub fn check(self~, style_tokens: [u8]^, label: [u8]^, checked: bool, action_id: u32) -> El {
        let idx = self.alloc_node(ControlKind.Checkbox, style_tokens, label, "", action_id, true);
        self.nodes.as_mut_slice()[idx].checked = checked;
        return self.el_for_index(idx);
    }

    pub fn inp(self~, style_tokens: [u8]^, text: [u8]^, placeholder: [u8]^, action_id: u32) -> El {
        let idx = self.alloc_node(ControlKind.TextInput, style_tokens, text, placeholder, action_id, true);
        return self.el_for_index(idx);
    }

    pub fn list_item(self~, style_tokens: [u8]^, key: zui_abi.ItemKey, selected: bool, label: [u8]^, activate_action: u32) -> El {
        let idx = self.alloc_node(ControlKind.ListItem, style_tokens, label, "", activate_action, true);
        self.nodes.as_mut_slice()[idx].item_key = key;
        self.nodes.as_mut_slice()[idx].instance_key = zui_abi.InstanceKey.new(0u32, 0u64, key, 0u32);
        self.nodes.as_mut_slice()[idx].selected = selected;
        return self.el_for_index(idx);
    }

    pub fn list_item_instance(self~, style_tokens: [u8]^, inst: zui_abi.InstanceKey, selected: bool, label: [u8]^, activate_action: u32) -> El {
        let idx = self.alloc_node(ControlKind.ListItem, style_tokens, label, "", activate_action, true);
        self.nodes.as_mut_slice()[idx].item_key = inst.item;
        self.nodes.as_mut_slice()[idx].instance_key = inst;
        self.nodes.as_mut_slice()[idx].selected = selected;
        return self.el_for_index(idx);
    }

    pub fn tabs(self~, style_tokens: [u8]^, active_tab_key: u32, tabs_in: [TabDef]^) -> El {
        let idx = self.alloc_node(ControlKind.Tabs, style_tokens, "", "", 0u32, false);
        self.nodes.as_mut_slice()[idx].active_tab_key = active_tab_key;

        // Validate unique TabDef keys (author-api.md rule: duplicate tab keys rejected on candidate commit!)
        var i: i64 = 0;
        while i < tabs_in.len() {
            let k = tabs_in[i].key;
            var j: i64 = 0;
            while j < i {
                if tabs_in[j].key == k {
                    self.record_error(BuildError.DuplicateTabKey);
                    break;
                }
                j += 1;
            }
            self.nodes.as_mut_slice()[idx].tab_keys.push(k);
            self.nodes.as_mut_slice()[idx].tab_titles.push(clone_bytes(tabs_in[i].title.as_slice()));
            let cidx = self.validate_and_mount_child(idx, tabs_in[i].content);
            if cidx >= 0 {
                // Hide inactive tab content panels so only active tab receives input/focus/a11y
                self.nodes.as_mut_slice()[cidx].hidden = (k != active_tab_key);
            }
            i += 1;
        }
        return self.el_for_index(idx);
    }

    // GM Rule #1: parent-surface-relative Popup (zero global screen coordinates).
    pub fn popup(self~, style_tokens: [u8]^, owner_node: u64, anchor: zui_abi.PopupAnchor, modal: bool, content: El) -> El {
        let idx = self.alloc_node(ControlKind.Popup, style_tokens, "", "", 0u32, false);
        self.nodes.as_mut_slice()[idx].owner_node_id = owner_node;
        self.nodes.as_mut_slice()[idx].popup_anchor = anchor;
        self.nodes.as_mut_slice()[idx].modal = modal;
        let _ = self.validate_and_mount_child(idx, content);
        return self.el_for_index(idx);
    }

    // Conditional helpers: `when` mounts only when true; `show`/`keep` pause input/focus/a11y when hidden.
    pub fn when(self~, cond: bool, branch: El) -> El {
        let idx = self.alloc_node(ControlKind.ConditionalSlot, "", "", "", 0u32, false);
        if cond {
            let _ = self.validate_and_mount_child(idx, branch);
        } else {
            self.nodes.as_mut_slice()[idx].hidden = true;
        }
        return self.el_for_index(idx);
    }

    pub fn show(self~, cond: bool, child: El) -> El {
        let idx = self.alloc_node(ControlKind.ConditionalSlot, "", "", "", 0u32, false);
        self.nodes.as_mut_slice()[idx].hidden = !cond;
        let cidx = self.validate_and_mount_child(idx, child);
        if cidx >= 0 && !cond {
            self.nodes.as_mut_slice()[cidx].hidden = true;
        }
        return self.el_for_index(idx);
    }

    pub fn keep(self~, cond: bool, child: El) -> El {
        return self.show(cond, child);
    }

    // --- Fluent Control Attribute Modifiers (plain ZIL explicit `u.` methods) ---

    pub fn disabled(self~, el: El, v: bool) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 { self.nodes.as_mut_slice()[idx].disabled = v; }
        return el;
    }

    pub fn expanded(self~, el: El, v: bool) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 { self.nodes.as_mut_slice()[idx].expanded = v; }
        return el;
    }

    pub fn name(self~, el: El, name_utf8: [u8]^) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 { self.nodes.as_mut_slice()[idx].a11y_name = clone_bytes(name_utf8); }
        return el;
    }

    pub fn incomplete_content(self~, el: El, v: bool) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 { self.nodes.as_mut_slice()[idx].incomplete_content = v; }
        return el;
    }

    pub fn password(self~, el: El, v: bool) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 { self.nodes.as_mut_slice()[idx].password = v; }
        return el;
    }

    pub fn set_selection(self~, el: El, start_byte: i64, end_byte: i64) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 {
            self.nodes.as_mut_slice()[idx].sel_start_byte = start_byte;
            self.nodes.as_mut_slice()[idx].sel_end_byte = end_byte;
        }
        return el;
    }

    pub fn with_scope(self~, el: El, scope: zui_core.ScopeHandle) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 {
            self.nodes.as_mut_slice()[idx].scope = scope;
        }
        return el;
    }

    pub fn with_dynamic_style(self~, el: El, params: zui_style.DynamicStyleParams) -> El {
        let idx = self.find_local_index(el);
        if idx >= 0 {
            self.nodes.as_mut_slice()[idx].dynamic_style = params;
        }
        return el;
    }

    // Single-declaration declarative button inside UiBuilder (static fast path creates 0 subscriptions!).
    pub fn bound_btn(
        self~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        text_src: TextSource,
        semantic_src: TextSource,
        disabled_src: BoolSource,
        zss_rule: [u8]^,
        typed_params: ZssBinding,
        action_id: u32,
    ) -> El {
        let init_text = text_src.resolve(graph);
        let init_sem = resolve_semantic_source(semantic_src^, init_text.as_slice(), graph);
        let init_dis = disabled_src.resolve(graph);
        let init_dyn = typed_params.resolve(graph);

        let idx = self.alloc_node(ControlKind.Button, zss_rule, init_text.as_slice(), "", action_id, true);
        let nid = self.nodes.as_slice()[idx].node_id;
        self.nodes.as_mut_slice()[idx].scope = scope;
        self.nodes.as_mut_slice()[idx].a11y_name = init_sem;
        self.nodes.as_mut_slice()[idx].disabled = init_dis;
        self.nodes.as_mut_slice()[idx].dynamic_style = init_dyn;

        self.binder.register_binding(
            graph,
            scope,
            nid,
            idx,
            action_id,
            text_src,
            semantic_src,
            disabled_src,
            false,
            ControlledValue.uncontrolled(false, action_id),
            typed_params,
            false,
        );
        return self.el_for_index(idx);
    }

    // Single-declaration controlled/uncontrolled switch inside UiBuilder!
    pub fn controlled_switch(
        self~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        text_src: TextSource,
        semantic_src: TextSource,
        value_binding: ControlledValue,
        disabled_src: BoolSource,
        zss_rule: [u8]^,
        typed_params: ZssBinding,
    ) -> El {
        let init_text = text_src.resolve(graph);
        let init_sem = resolve_semantic_source(semantic_src^, init_text.as_slice(), graph);
        let init_dis = disabled_src.resolve(graph);
        let init_checked = value_binding.resolve(graph);
        let init_dyn = typed_params.resolve(graph);
        let act_id = value_binding.on_toggle_action;
        let is_ctrl = value_binding.is_controlled();

        let idx = self.alloc_node(ControlKind.Checkbox, zss_rule, init_text.as_slice(), "", act_id, true);
        let nid = self.nodes.as_slice()[idx].node_id;
        self.nodes.as_mut_slice()[idx].scope = scope;
        self.nodes.as_mut_slice()[idx].a11y_name = init_sem;
        self.nodes.as_mut_slice()[idx].disabled = init_dis;
        self.nodes.as_mut_slice()[idx].checked = init_checked;
        self.nodes.as_mut_slice()[idx].is_controlled = is_ctrl;
        self.nodes.as_mut_slice()[idx].dynamic_style = init_dyn;

        self.binder.register_binding(
            graph,
            scope,
            nid,
            idx,
            act_id,
            text_src,
            semantic_src,
            disabled_src,
            true,
            value_binding,
            typed_params,
            init_checked,
        );
        return self.el_for_index(idx);
    }

    // Single-declaration bound text/panel node inside UiBuilder!
    pub fn bound_txt(
        self~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        text_src: TextSource,
        zss_rule: [u8]^,
        typed_params: ZssBinding,
    ) -> El {
        let init_text = text_src.resolve(graph);
        let init_dyn = typed_params.resolve(graph);

        let idx = self.alloc_node(ControlKind.Text, zss_rule, init_text.as_slice(), "", 0u32, false);
        let nid = self.nodes.as_slice()[idx].node_id;
        self.nodes.as_mut_slice()[idx].scope = scope;
        self.nodes.as_mut_slice()[idx].a11y_name = clone_bytes(init_text.as_slice());
        self.nodes.as_mut_slice()[idx].dynamic_style = init_dyn;

        self.binder.register_binding(
            graph,
            scope,
            nid,
            idx,
            0u32,
            text_src,
            TextSource.same_as_label(),
            BoolSource.constant(false),
            false,
            ControlledValue.uncontrolled(false, 0u32),
            typed_params,
            false,
        );
        return self.el_for_index(idx);
    }

    // Candidate commit & strict validation (rejects cross-root, stale-round, double-mount, duplicate tab key, cycle).
    pub fn finish_build(self, root_el: El) -> ControlTree!BuildError {
        self.first_error match {
            Option.Some(err) => { return .err(err); }
            Option.None() => {}
        };
        if !root_el.is_valid() { return .err(BuildError.InvalidEl); }
        if !root_el.root.eq(self.root) { return .err(BuildError.CrossRootEl); }
        if root_el.round != self.round { return .err(BuildError.StaleRoundEl); }

        var ridx: i64 = -1;
        var i: i64 = 0;
        while i < self.nodes.len() {
            if self.nodes.as_slice()[i].node_id == root_el.node_id {
                ridx = i;
                break;
            }
            i += 1;
        }
        if ridx < 0 { return .err(BuildError.InvalidEl); }
        if self.nodes.as_slice()[ridx].mounted { return .err(BuildError.DoubleMountEl); }

        // Cycle check via iterative DFS coloring (0=unvisited, 1=visiting, 2=done)
        var color: Vec<u8> = Vec.new();
        i = 0;
        while i < self.nodes.len() {
            color.push(0u8);
            i += 1;
        }
        var stack_n: Vec<i64> = Vec.new();
        var stack_ci: Vec<i64> = Vec.new();
        stack_n.push(ridx);
        stack_ci.push(0);
        color.as_mut_slice()[ridx] = 1u8;

        var popup_idx: i64 = -1;
        var modal_idx: i64 = -1;

        while stack_n.len() > 0 {
            let top = stack_n.len() - 1;
            let cur = stack_n.as_slice()[top];
            let ci = stack_ci.as_slice()[top];

            if ci == 0 {
                let n = self.nodes.as_slice()[cur]^;
                if control_kind_tag(n.kind) == 10 && !n.hidden {
                    popup_idx = cur;
                    if n.modal { modal_idx = cur; }
                }
            }

            let child_len = self.nodes.as_slice()[cur].children.len();
            if ci < child_len {
                let ch = self.nodes.as_slice()[cur].children.as_slice()[ci];
                stack_ci.as_mut_slice()[top] = ci + 1;
                if ch < 0 || ch >= self.nodes.len() {
                    return .err(BuildError.InvalidEl);
                }
                let col_ch = color.as_slice()[ch];
                if col_ch == 1u8 {
                    return .err(BuildError.CycleDetected);
                }
                if col_ch == 0u8 {
                    color.as_mut_slice()[ch] = 1u8;
                    stack_n.push(ch);
                    stack_ci.push(0);
                }
            } else {
                color.as_mut_slice()[cur] = 2u8;
                let _ = stack_n.pop();
                let _ = stack_ci.pop();
            }
        }

        return ControlTree {
            root: self.root,
            round: self.round,
            root_idx: ridx,
            next_node_id: self.next_node_id,
            next_slot: self.next_slot,
            nodes: self.nodes,
            paragraphs: Vec.new(),
            active_popup_idx: popup_idx,
            active_modal_idx: modal_idx,
            env_rev: 0u64,
            binder: self.binder,
            dirty_style_nodes: Vec.new(),
            has_valid_style_pass: false,
            last_style_theme_id: 0u64,
            last_style_theme_rev: 0u64,
            last_style_high_contrast: false,
            last_style_rules_rev: 0u64,
            last_style_registry_stamp: zui_style.StyleRegistryStamp.zero(),
            last_style_env_sig: 0u64,
            style_evals_total: 0u64,
            last_style_evals: 0,
            last_style_token_copies: 0,
            last_style_triggered_relayout: false,
            layout_dirty: true,
            pending_text_relayout_ids: Vec.new(),
        };
    }
}

// ============================================================================
// SECTION 2: FocusManager, ModalBoundary, Esc 1-Layer & ActionRouter (§5.1)
// ============================================================================

pub enum ActionSource {
    Pointer,
    Keyboard,
    Touch,
    Accessibility,
    Shortcut,
}

pub enum ActionStatus {
    Dispatched,
    RejectedStaleBinding,
    RejectedDisabled,
    RejectedHidden,
    RejectedBlockedByModal,
    RejectedIncompleteContent,
    RejectedNotFound,
}

pub fn action_status_is_ok(s: ActionStatus) -> bool {
    s match { ActionStatus.Dispatched => { return true; } _ => { return false; } };
}

pub struct DispatchedAction {
    pub status: ActionStatus,
    pub source: ActionSource,
    pub action_id: u32,
    pub node_id: u64,
    pub binding: zui_abi.BindingId,
    pub item_key: zui_abi.ItemKey,
    pub instance_key: zui_abi.InstanceKey,
    pub seen_bool: bool,
    pub desired_bool: bool,
    pub optimistic_op_seq: u64,
    pub payload_tag: u32,
}

impl DispatchedAction {
    pub fn rejected(status: ActionStatus, source: ActionSource) -> DispatchedAction {
        return DispatchedAction {
            status: status,
            source: source,
            action_id: 0u32,
            node_id: 0u64,
            binding: zui_abi.BindingId.invalid(),
            item_key: zui_abi.ItemKey.invalid(),
            instance_key: zui_abi.InstanceKey.invalid(),
            seen_bool: false,
            desired_bool: false,
            optimistic_op_seq: 0u64,
            payload_tag: 0u32,
        };
    }
}

pub struct ModalEntry {
    pub modal_node_id: u64,
    pub restore_focus_node_id: u64,
    pub restore_focus_binding: zui_abi.BindingId,
    pub restore_focus_item_key: zui_abi.ItemKey,
    pub restore_focus_instance_key: zui_abi.InstanceKey,
}

pub struct FocusManager {
    pub focused_node_id: u64,
    pub focused_binding: zui_abi.BindingId,
    pub focused_item_key: zui_abi.ItemKey,
    pub focused_instance_key: zui_abi.InstanceKey,
    pub modal_stack: Vec<ModalEntry>,
}

impl FocusManager {
    pub fn new() -> FocusManager {
        return FocusManager {
            focused_node_id: 0u64,
            focused_binding: zui_abi.BindingId.invalid(),
            focused_item_key: zui_abi.ItemKey.invalid(),
            focused_instance_key: zui_abi.InstanceKey.invalid(),
            modal_stack: Vec.new(),
        };
    }

    pub fn has_active_modal(self^) -> bool {
        return self.modal_stack.len() > 0;
    }

    pub fn active_modal_node_id(self^) -> u64 {
        if self.modal_stack.len() == 0 { return 0u64; }
        return self.modal_stack.as_slice()[self.modal_stack.len() - 1].modal_node_id;
    }

    pub fn is_within_active_modal(self^, tree: ControlTree^, node_idx: i64) -> bool {
        if self.modal_stack.len() == 0 {
            // Also respect tree's active_modal_idx if a modal popup is mounted
            if tree.active_modal_idx >= 0 {
                return tree.is_descendant_of(node_idx, tree.active_modal_idx);
            }
            return true;
        }
        let modal_id = self.active_modal_node_id();
        let midx = tree.find_index_by_node_id(modal_id);
        if midx < 0 { return true; }
        return tree.is_descendant_of(node_idx, midx);
    }

    pub fn can_focus(self^, tree: ControlTree^, node_idx: i64) -> bool {
        if node_idx < 0 || node_idx >= tree.nodes.len() { return false; }
        let n = tree.nodes.as_slice()[node_idx]^;
        if node_idx != tree.root_idx && !n.mounted { return false; }
        if !n.focusable { return false; }
        if tree.is_effectively_hidden(node_idx) { return false; }
        if tree.is_effectively_disabled(node_idx) { return false; }
        if !self.is_within_active_modal(tree, node_idx) { return false; }
        return true;
    }

    fn apply_focus_flags(self^, tree: ControlTree~) {
        var i: i64 = 0;
        let n = tree.nodes.len();
        while i < n {
            let is_f = self.focused_node_id != 0u64 && tree.nodes.as_slice()[i].node_id == self.focused_node_id;
            if tree.nodes.as_slice()[i].focused != is_f {
                tree.nodes.as_mut_slice()[i].focused = is_f;
                tree.mark_node_style_dirty(i);
            }
            i += 1;
        }
    }

    pub fn clear_focus(self~, tree: ControlTree~) {
        self.focused_node_id = 0u64;
        self.focused_binding = zui_abi.BindingId.invalid();
        self.focused_item_key = zui_abi.ItemKey.invalid();
        self.focused_instance_key = zui_abi.InstanceKey.invalid();
        self.apply_focus_flags(tree);
    }

    pub fn focus_node(self~, tree: ControlTree~, node_id: u64) -> bool {
        let idx = tree.find_index_by_node_id(node_id);
        if !self.can_focus(tree.*^, idx) {
            return false;
        }
        self.focused_node_id = node_id;
        self.focused_binding = tree.nodes.as_slice()[idx].binding;
        self.focused_item_key = tree.nodes.as_slice()[idx].item_key;
        self.focused_instance_key = tree.nodes.as_slice()[idx].instance_key;
        self.apply_focus_flags(tree);
        return true;
    }

    pub fn focus_by_item_key(self~, tree: ControlTree~, key: zui_abi.ItemKey) -> bool {
        if !key.is_valid() { return false; }
        let ncount = tree.nodes.len();
        var i: i64 = 0;
        while i < ncount {
            if tree.nodes.as_slice()[i].item_key.eq(key) && self.can_focus(tree.*^, i) {
                let nid = tree.nodes.as_slice()[i].node_id;
                return self.focus_node(tree, nid);
            }
            i += 1;
        }
        return false;
    }

    pub fn focus_by_instance_key(self~, tree: ControlTree~, inst: zui_abi.InstanceKey) -> bool {
        if !inst.is_valid() { return false; }
        let ncount = tree.nodes.len();
        var i: i64 = 0;
        while i < ncount {
            if tree.nodes.as_slice()[i].instance_key.eq(inst) && self.can_focus(tree.*^, i) {
                let nid = tree.nodes.as_slice()[i].node_id;
                return self.focus_node(tree, nid);
            }
            i += 1;
        }
        return false;
    }

    fn collect_focusable_order(self^, tree: ControlTree^, root_idx: i64, out: Vec<i64>~) {
        if root_idx < 0 || root_idx >= tree.nodes.len() { return; }
        if tree.nodes.as_slice()[root_idx].hidden { return; }
        if self.can_focus(tree, root_idx) {
            out.push(root_idx);
        }
        let child_count = tree.nodes.as_slice()[root_idx].children.len();
        var i: i64 = 0;
        while i < child_count {
            let ch = tree.nodes.as_slice()[root_idx].children.as_slice()[i];
            self.collect_focusable_order(tree, ch, out);
            i += 1;
        }
    }

    pub fn move_focus(self~, tree: ControlTree~, forward: bool) -> u64 {
        var order: Vec<i64> = Vec.new();
        var scope_root = tree.root_idx;
        if self.modal_stack.len() > 0 {
            let midx = tree.find_index_by_node_id(self.active_modal_node_id());
            if midx >= 0 { scope_root = midx; }
        } else if tree.active_modal_idx >= 0 {
            scope_root = tree.active_modal_idx;
        }
        self.collect_focusable_order(tree.*^, scope_root, order~);
        if order.len() == 0 {
            self.clear_focus(tree);
            return 0u64;
        }

        let os = order.as_slice();
        var cur_pos: i64 = -1;
        var i: i64 = 0;
        while i < os.len() {
            if tree.nodes.as_slice()[os[i]].node_id == self.focused_node_id {
                cur_pos = i;
                break;
            }
            i += 1;
        }

        var next_pos: i64 = 0;
        if cur_pos < 0 {
            next_pos = if forward { 0 } else { os.len() - 1 };
        } else if forward {
            next_pos = (cur_pos + 1) % os.len();
        } else {
            next_pos = if cur_pos == 0 { os.len() - 1 } else { cur_pos - 1 };
        }

        let target_idx = os[next_pos];
        let target_id = tree.nodes.as_slice()[target_idx].node_id;
        self.focused_node_id = target_id;
        self.focused_binding = tree.nodes.as_slice()[target_idx].binding;
        self.focused_item_key = tree.nodes.as_slice()[target_idx].item_key;
        self.focused_instance_key = tree.nodes.as_slice()[target_idx].instance_key;
        self.apply_focus_flags(tree);
        return target_id;
    }

    // Open modal boundary: records current focused trigger and traps focus inside modal subtree.
    pub fn push_modal(self~, tree: ControlTree~, modal_node_id: u64) {
        self.modal_stack.push(ModalEntry {
            modal_node_id: modal_node_id,
            restore_focus_node_id: self.focused_node_id,
            restore_focus_binding: self.focused_binding,
            restore_focus_item_key: self.focused_item_key,
            restore_focus_instance_key: self.focused_instance_key,
        });
        let midx = tree.find_index_by_node_id(modal_node_id);
        if midx >= 0 {
            tree.active_modal_idx = midx;
            if tree.nodes.as_slice()[midx].hidden {
                tree.nodes.as_mut_slice()[midx].hidden = false;
                tree.mark_subtree_style_dirty(midx);
                tree.layout_dirty = true;
            }
        }
        // Move focus inside the modal immediately
        self.focused_node_id = 0u64;
        self.focused_binding = zui_abi.BindingId.invalid();
        self.focused_item_key = zui_abi.ItemKey.invalid();
        self.focused_instance_key = zui_abi.InstanceKey.invalid();
        let _ = self.move_focus(tree, true);
    }

    // Close active modal: hides modal node, restores focus to surviving trigger (or next live fallback).
    pub fn pop_modal(self~, tree: ControlTree~) -> bool {
        let entry = self.modal_stack.pop() match {
            Option.Some(e) => e,
            Option.None() => {
                if tree.active_modal_idx >= 0 {
                    let am = tree.active_modal_idx;
                    if !tree.nodes.as_slice()[am].hidden {
                        tree.nodes.as_mut_slice()[am].hidden = true;
                        tree.nodes.as_mut_slice()[am].has_caret = false;
                        tree.mark_node_style_dirty(am);
                        tree.layout_dirty = true;
                    }
                    tree.active_modal_idx = -1;
                    let _ = self.move_focus(tree, true);
                    return true;
                }
                return false;
            }
        };

        let midx = tree.find_index_by_node_id(entry.modal_node_id);
        if midx >= 0 && !tree.nodes.as_slice()[midx].hidden {
            tree.nodes.as_mut_slice()[midx].hidden = true;
            tree.nodes.as_mut_slice()[midx].has_caret = false;
            tree.mark_node_style_dirty(midx);
            tree.layout_dirty = true;
        }
        if self.modal_stack.len() > 0 {
            tree.active_modal_idx = tree.find_index_by_node_id(self.active_modal_node_id());
        } else {
            tree.active_modal_idx = -1;
        }

        // Restore focus to still-live trigger node (verifying live BindingId and InstanceKey/ItemKey!)
        if entry.restore_focus_instance_key.is_valid() {
            if entry.restore_focus_node_id != 0u64 {
                let tidx = tree.find_index_by_node_id(entry.restore_focus_node_id);
                if tidx >= 0
                    && tree.nodes.as_slice()[tidx].binding.eq(entry.restore_focus_binding)
                    && tree.nodes.as_slice()[tidx].instance_key.eq(entry.restore_focus_instance_key)
                    && self.can_focus(tree.*^, tidx)
                {
                    let _ = self.focus_node(tree, entry.restore_focus_node_id);
                    return true;
                }
            }
            if self.focus_by_instance_key(tree, entry.restore_focus_instance_key) {
                return true;
            }
        } else if entry.restore_focus_item_key.is_valid() {
            if entry.restore_focus_node_id != 0u64 {
                let tidx = tree.find_index_by_node_id(entry.restore_focus_node_id);
                if tidx >= 0
                    && tree.nodes.as_slice()[tidx].binding.eq(entry.restore_focus_binding)
                    && tree.nodes.as_slice()[tidx].item_key.eq(entry.restore_focus_item_key)
                    && self.can_focus(tree.*^, tidx)
                {
                    let _ = self.focus_node(tree, entry.restore_focus_node_id);
                    return true;
                }
            }
            if self.focus_by_item_key(tree, entry.restore_focus_item_key) {
                return true;
            }
        } else if entry.restore_focus_node_id != 0u64 {
            let tidx = tree.find_index_by_node_id(entry.restore_focus_node_id);
            if tidx >= 0
                && tree.nodes.as_slice()[tidx].binding.eq(entry.restore_focus_binding)
                && !tree.nodes.as_slice()[tidx].item_key.is_valid()
                && !tree.nodes.as_slice()[tidx].instance_key.is_valid()
                && self.can_focus(tree.*^, tidx)
            {
                let _ = self.focus_node(tree, entry.restore_focus_node_id);
                return true;
            }
        }
        // Trigger disappeared or became disabled -> focus next live fallback
        let _ = self.move_focus(tree, true);
        return true;
    }

    pub fn reconcile_after_rebuild(self~, tree: ControlTree~) {
        if self.focused_instance_key.is_valid() {
            // Preserve focus strictly by InstanceKey identity; NEVER adopt another row/occurrence occupying the old node_id!
            var found_idx: i64 = -1;
            if self.focused_node_id != 0u64 {
                let cur_idx = tree.find_index_by_node_id(self.focused_node_id);
                if cur_idx >= 0
                    && tree.nodes.as_slice()[cur_idx].instance_key.eq(self.focused_instance_key)
                    && self.can_focus(tree.*^, cur_idx)
                {
                    found_idx = cur_idx;
                }
            }
            if found_idx < 0 {
                let ncount = tree.nodes.len();
                var i: i64 = 0;
                while i < ncount {
                    if tree.nodes.as_slice()[i].instance_key.eq(self.focused_instance_key)
                        && self.can_focus(tree.*^, i)
                    {
                        found_idx = i;
                        break;
                    }
                    i += 1;
                }
            }
            if found_idx >= 0 {
                self.focused_node_id = tree.nodes.as_slice()[found_idx].node_id;
                self.focused_binding = tree.nodes.as_slice()[found_idx].binding;
                self.focused_item_key = tree.nodes.as_slice()[found_idx].item_key;
                self.focused_instance_key = tree.nodes.as_slice()[found_idx].instance_key;
            } else {
                self.focused_node_id = 0u64;
                self.focused_binding = zui_abi.BindingId.invalid();
                self.focused_item_key = zui_abi.ItemKey.invalid();
                self.focused_instance_key = zui_abi.InstanceKey.invalid();
            }
        } else if self.focused_item_key.is_valid() {
            // Preserve focus strictly by ItemKey identity; NEVER adopt an unrelated item reusing the old slot!
            var found_idx: i64 = -1;
            if self.focused_node_id != 0u64 {
                let cur_idx = tree.find_index_by_node_id(self.focused_node_id);
                if cur_idx >= 0
                    && tree.nodes.as_slice()[cur_idx].item_key.eq(self.focused_item_key)
                    && self.can_focus(tree.*^, cur_idx)
                {
                    found_idx = cur_idx;
                }
            }
            if found_idx < 0 {
                let ncount = tree.nodes.len();
                var i: i64 = 0;
                while i < ncount {
                    if tree.nodes.as_slice()[i].item_key.eq(self.focused_item_key)
                        && self.can_focus(tree.*^, i)
                    {
                        found_idx = i;
                        break;
                    }
                    i += 1;
                }
            }
            if found_idx >= 0 {
                self.focused_node_id = tree.nodes.as_slice()[found_idx].node_id;
                self.focused_binding = tree.nodes.as_slice()[found_idx].binding;
                self.focused_instance_key = tree.nodes.as_slice()[found_idx].instance_key;
            } else {
                self.focused_node_id = 0u64;
                self.focused_binding = zui_abi.BindingId.invalid();
                self.focused_item_key = zui_abi.ItemKey.invalid();
                self.focused_instance_key = zui_abi.InstanceKey.invalid();
            }
        } else if self.focused_node_id != 0u64 {
            let idx = tree.find_index_by_node_id(self.focused_node_id);
            if idx < 0
                || !self.can_focus(tree.*^, idx)
                || !tree.nodes.as_slice()[idx].binding.eq(self.focused_binding)
            {
                self.focused_node_id = 0u64;
                self.focused_binding = zui_abi.BindingId.invalid();
                self.focused_item_key = zui_abi.ItemKey.invalid();
                self.focused_instance_key = zui_abi.InstanceKey.invalid();
            }
        }
        self.apply_focus_flags(tree);
    }

    // Safe checked focus restoration for dynamic list instances vs static controls:
    // - Dynamic row (`is_dynamic == true`): tries `target_instance` -> `fallback_selected_instance`
    //   -> first mounted visible focusable `ListItem` -> `fallback_static_node_id`.
    //   NEVER tries `static_node_id` so a recycled slot rebound to a different row can NEVER hijack focus!
    // - Static control (`is_dynamic == false`): restores `static_node_id` ONLY if live, focusable,
    //   and `nd.binding.eq(static_binding)`; otherwise falls back to `fallback_static_node_id`.
    pub fn restore_focus_checked(
        self~,
        tree: ControlTree~,
        is_dynamic: bool,
        target_instance: zui_abi.InstanceKey,
        fallback_selected_instance: zui_abi.InstanceKey,
        static_node_id: u64,
        static_binding: zui_abi.BindingId,
        fallback_static_node_id: u64,
    ) -> bool {
        if is_dynamic {
            if self.focus_by_instance_key(tree, target_instance) {
                return true;
            }
            if self.focus_by_instance_key(tree, fallback_selected_instance) {
                return true;
            }
            // Find first mounted, non-hidden, non-disabled, focusable ListItem in live tree order
            var order: Vec<i64> = Vec.new();
            var scope_root = tree.root_idx;
            if self.modal_stack.len() > 0 {
                let midx = tree.find_index_by_node_id(self.active_modal_node_id());
                if midx >= 0 { scope_root = midx; }
            } else if tree.active_modal_idx >= 0 {
                scope_root = tree.active_modal_idx;
            }
            self.collect_focusable_order(tree.*^, scope_root, order~);
            var i: i64 = 0;
            while i < order.len() {
                let nidx = order.as_slice()[i];
                if control_kind_tag(tree.nodes.as_slice()[nidx].kind) == 8 {
                    let nid = tree.nodes.as_slice()[nidx].node_id;
                    if self.focus_node(tree, nid) {
                        return true;
                    }
                }
                i += 1;
            }
            if fallback_static_node_id != 0u64 {
                return self.focus_node(tree, fallback_static_node_id);
            }
            return false;
        }

        if static_node_id != 0u64 && static_binding.is_valid() {
            let tidx = tree.find_index_by_node_id(static_node_id);
            if tidx >= 0
                && tree.nodes.as_slice()[tidx].binding.eq(static_binding)
                && self.can_focus(tree.*^, tidx)
            {
                return self.focus_node(tree, static_node_id);
            }
        }
        if fallback_static_node_id != 0u64 {
            return self.focus_node(tree, fallback_static_node_id);
        }
        return false;
    }
}

pub enum EscLayer {
    None,
    ImePreedit,
    ModalOrPopup,
    SelectionOrFocus,
}

pub fn esc_layer_tag(e: EscLayer) -> i32 {
    e match {
        EscLayer.None => { return 0; }
        EscLayer.ImePreedit => { return 1; }
        EscLayer.ModalOrPopup => { return 2; }
        EscLayer.SelectionOrFocus => { return 3; }
    };
}

pub struct ActionRouter {
    pub dispatched: Vec<DispatchedAction>,
    pub optimistic: zui_core.OptimisticTracker,
    pub find_action_id: u32,
    pub confirm_action_id: u32,
    pub cancel_action_id: u32,
    pub last_esc_layer: EscLayer,
}

impl ActionRouter {
    pub fn new() -> ActionRouter {
        return ActionRouter {
            dispatched: Vec.new(),
            optimistic: zui_core.OptimisticTracker.new(),
            find_action_id: 1001u32,
            confirm_action_id: 1002u32,
            cancel_action_id: 1003u32,
            last_esc_layer: EscLayer.None,
        };
    }

    pub fn dispatched_count(self^) -> i64 {
        return self.dispatched.len();
    }

    pub fn dispatch_control_activation(
        self~,
        tree: ControlTree^,
        focus: FocusManager^,
        node_id: u64,
        binding: zui_abi.BindingId,
        source: ActionSource,
    ) -> DispatchedAction {
        let idx = tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return DispatchedAction.rejected(ActionStatus.RejectedNotFound, source);
        }
        let n = tree.nodes.as_slice()[idx]^;
        if !binding.is_valid() || !n.binding.is_valid() || !n.binding.eq(binding) {
            return DispatchedAction.rejected(ActionStatus.RejectedStaleBinding, source);
        }
        if tree.is_effectively_hidden(idx) {
            return DispatchedAction.rejected(ActionStatus.RejectedHidden, source);
        }
        if tree.is_effectively_disabled(idx) {
            return DispatchedAction.rejected(ActionStatus.RejectedDisabled, source);
        }
        if !focus.is_within_active_modal(tree, idx) {
            return DispatchedAction.rejected(ActionStatus.RejectedBlockedByModal, source);
        }
        if n.incomplete_content {
            return DispatchedAction.rejected(ActionStatus.RejectedIncompleteContent, source);
        }

        var seen_b = n.checked;
        var desired_b = n.checked;
        var opt_seq: u64 = 0u64;
        if control_kind_tag(n.kind) == 6 {
            // 2-state controlled Checkbox: carries visible `seen_checked` proof -> Set(desired = !seen_checked)
            desired_b = !seen_b;
            opt_seq = self.optimistic.enqueue_set_bool(binding, desired_b);
        }

        let act = DispatchedAction {
            status: ActionStatus.Dispatched,
            source: source,
            action_id: n.action_id,
            node_id: n.node_id,
            binding: n.binding,
            item_key: n.item_key,
            instance_key: n.instance_key,
            seen_bool: seen_b,
            desired_bool: desired_b,
            optimistic_op_seq: opt_seq,
            payload_tag: u32(control_kind_tag(n.kind)),
        };
        self.dispatched.push(act);
        return act;
    }

    // Esc cancels strictly ONE layer per keypress:
    //   1. Active IME preedit
    //   2. Active modal / open popup
    //   3. Active selection / focus
    pub fn handle_esc_one_layer(
        self~,
        tree: ControlTree~,
        focus: FocusManager~,
        has_ime_preedit: bool,
    ) -> EscLayer {
        if has_ime_preedit {
            self.last_esc_layer = EscLayer.ImePreedit;
            return EscLayer.ImePreedit;
        }
        if focus.has_active_modal() || tree.active_modal_idx >= 0 {
            let _ = focus.pop_modal(tree);
            self.last_esc_layer = EscLayer.ModalOrPopup;
            return EscLayer.ModalOrPopup;
        }
        if tree.active_popup_idx >= 0 && !tree.nodes.as_slice()[tree.active_popup_idx].hidden {
            let pidx = tree.active_popup_idx;
            tree.nodes.as_mut_slice()[pidx].hidden = true;
            tree.nodes.as_mut_slice()[pidx].has_caret = false;
            tree.mark_node_style_dirty(pidx);
            tree.layout_dirty = true;
            tree.active_popup_idx = -1;
            self.last_esc_layer = EscLayer.ModalOrPopup;
            return EscLayer.ModalOrPopup;
        }
        if focus.focused_node_id != 0u64 {
            focus.clear_focus(tree);
            self.last_esc_layer = EscLayer.SelectionOrFocus;
            return EscLayer.SelectionOrFocus;
        }
        self.last_esc_layer = EscLayer.None;
        return EscLayer.None;
    }

    pub fn dispatch_key_event(
        self~,
        tree: ControlTree~,
        focus: FocusManager~,
        key: zui_abi.KeyEvent,
        has_active_ime_preedit: bool,
    ) -> DispatchedAction {
        if !key.pressed {
            return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
        }

        key.intent match {
            zui_abi.KeyIntent.TabNext => {
                let _ = focus.move_focus(tree, true);
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
            zui_abi.KeyIntent.TabPrev => {
                let _ = focus.move_focus(tree, false);
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
            zui_abi.KeyIntent.Cancel => {
                let _ = self.handle_esc_one_layer(tree, focus, has_active_ime_preedit);
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
            zui_abi.KeyIntent.Find => {
                let act = DispatchedAction {
                    status: ActionStatus.Dispatched,
                    source: ActionSource.Shortcut,
                    action_id: self.find_action_id,
                    node_id: focus.focused_node_id,
                    binding: focus.focused_binding,
                    item_key: zui_abi.ItemKey.invalid(),
                    instance_key: zui_abi.InstanceKey.invalid(),
                    seen_bool: false,
                    desired_bool: false,
                    optimistic_op_seq: 0u64,
                    payload_tag: 100u32,
                };
                self.dispatched.push(act);
                return act;
            }
            zui_abi.KeyIntent.Space => {
                if focus.focused_node_id != 0u64 {
                    let fidx = tree.find_index_by_node_id(focus.focused_node_id);
                    if fidx >= 0 {
                        let ktag = control_kind_tag(tree.nodes.as_slice()[fidx].kind);
                        // Button, Checkbox, ListItem activate on Space
                        if ktag == 5 || ktag == 6 || ktag == 8 {
                            return self.dispatch_control_activation(
                                tree.*^, focus.*^, focus.focused_node_id, focus.focused_binding, ActionSource.Keyboard
                            );
                        }
                    }
                }
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
            zui_abi.KeyIntent.Confirm => {
                if has_active_ime_preedit {
                    // Enter during Chinese IME preedit MUST NOT submit enclosing form or activate button!
                    return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
                }
                if focus.focused_node_id != 0u64 {
                    let fidx = tree.find_index_by_node_id(focus.focused_node_id);
                    if fidx >= 0 {
                        let ktag = control_kind_tag(tree.nodes.as_slice()[fidx].kind);
                        if ktag == 5 || ktag == 6 || ktag == 7 || ktag == 8 {
                            return self.dispatch_control_activation(
                                tree.*^, focus.*^, focus.focused_node_id, focus.focused_binding, ActionSource.Keyboard
                            );
                        }
                    }
                }
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
            _ => {
                return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Keyboard);
            }
        };
    }

    // Route Assistive Technology `SemanticsActionRequest` through the exact same ActionRouter & liveness checks!
    pub fn dispatch_semantics_action(
        self~,
        tree: ControlTree~,
        focus: FocusManager~,
        a11y: zui_host.SemanticsTree^,
        req: zui_host.SemanticsActionRequest,
    ) -> DispatchedAction {
        let outcome = a11y.validate_action(req);
        outcome match {
            zui_host.SemanticsActionOutcome.Accepted => {}
            zui_host.SemanticsActionOutcome.RejectedDisabled => {
                return DispatchedAction.rejected(ActionStatus.RejectedDisabled, ActionSource.Accessibility);
            }
            zui_host.SemanticsActionOutcome.RejectedIncompleteContent => {
                return DispatchedAction.rejected(ActionStatus.RejectedIncompleteContent, ActionSource.Accessibility);
            }
            _ => {
                return DispatchedAction.rejected(ActionStatus.RejectedStaleBinding, ActionSource.Accessibility);
            }
        };

        if (req.action_bit & zui_host.act_focus()) != 0u32 {
            let _ = focus.focus_node(tree, req.node_id);
        }
        if (req.action_bit & (zui_host.act_click() | zui_host.act_toggle() | zui_host.act_set_value())) != 0u32 {
            return self.dispatch_control_activation(tree.*^, focus.*^, req.node_id, req.binding, ActionSource.Accessibility);
        }
        if (req.action_bit & zui_host.act_cancel()) != 0u32 {
            let _ = self.handle_esc_one_layer(tree, focus, false);
        }
        return DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Accessibility);
    }
}

// ============================================================================
// SECTION 3: Pointer & Multi-Touch Gesture Arena (v0.6.2 §5.1)
// Tracks active pointers strictly by `(device_id, pointer_id, seq_gen)`.
// Touch NEVER leaves sticky `hov:` state; drag beyond slop cancels tap;
// rebind or surface detach cancels capture with ZERO ghost click!
// ============================================================================

pub struct PointerKey {
    pub device_id: u64,
    pub pointer_id: u64,
    pub seq_gen: u64,
}

impl PointerKey {
    pub fn from_event(ev: zui_abi.PointerEvent) -> PointerKey {
        return PointerKey {
            device_id: ev.device_id,
            pointer_id: ev.pointer_id,
            seq_gen: ev.seq_gen,
        };
    }

    pub fn eq(self^, other: PointerKey) -> bool {
        return self.device_id == other.device_id
            && self.pointer_id == other.pointer_id
            && self.seq_gen == other.seq_gen;
    }
}

pub enum GestureState {
    TapCandidate,
    DragCaptured,
    Cancelled,
}

pub struct ActivePointer {
    pub key: PointerKey,
    pub source: zui_abi.PointerSource,
    pub can_hover: bool,
    pub down_pos: zui_abi.PointF,
    pub last_pos: zui_abi.PointF,
    pub target_node_id: u64,
    pub target_binding: zui_abi.BindingId,
    pub state: GestureState,
}

pub struct PointerOutcome {
    pub activated: bool,
    pub drag_started: bool,
    pub drag_dx: f64,
    pub drag_dy: f64,
    pub cancelled: bool,
    pub action: DispatchedAction,
}

impl PointerOutcome {
    pub fn none() -> PointerOutcome {
        return PointerOutcome {
            activated: false,
            drag_started: false,
            drag_dx: 0.0,
            drag_dy: 0.0,
            cancelled: false,
            action: DispatchedAction.rejected(ActionStatus.RejectedNotFound, ActionSource.Pointer),
        };
    }
}

pub struct GestureArena {
    pub drag_slop_px: f64,
    pub hovered_node_id: u64,
    pub pointers: Vec<ActivePointer>,
}

fn hit_test_subtree(tree: ControlTree^, node_idx: i64, pos: zui_abi.PointF) -> i64 {
    if node_idx < 0 || node_idx >= tree.nodes.len() { return -1; }
    let n = tree.nodes.as_slice()[node_idx]^;
    if n.hidden { return -1; }

    // Check children in reverse paint order (top-most first)
    let child_len = n.children.len();
    var i = child_len - 1;
    while i >= 0 {
        let ch = n.children.as_slice()[i];
        let hit = hit_test_subtree(tree, ch, pos);
        if hit >= 0 { return hit; }
        i -= 1;
    }

    if n.rect.contains(pos) {
        return node_idx;
    }
    return -1;
}

pub fn hit_test_tree(tree: ControlTree^, focus: FocusManager^, pos: zui_abi.PointF) -> i64 {
    // Active modal restricts hit-testing strictly to the modal subtree!
    if focus.has_active_modal() {
        let midx = tree.find_index_by_node_id(focus.active_modal_node_id());
        if midx >= 0 {
            return hit_test_subtree(tree, midx, pos);
        }
    }
    if tree.active_modal_idx >= 0 && !tree.nodes.as_slice()[tree.active_modal_idx].hidden {
        return hit_test_subtree(tree, tree.active_modal_idx, pos);
    }
    // Check non-modal popup first if visible
    if tree.active_popup_idx >= 0 && !tree.nodes.as_slice()[tree.active_popup_idx].hidden {
        let phit = hit_test_subtree(tree, tree.active_popup_idx, pos);
        if phit >= 0 { return phit; }
    }
    return hit_test_subtree(tree, tree.root_idx, pos);
}

fn pointer_source_to_action_source(src: zui_abi.PointerSource) -> ActionSource {
    src match {
        zui_abi.PointerSource.Touch => { return ActionSource.Touch; }
        _ => { return ActionSource.Pointer; }
    };
}

impl GestureArena {
    pub fn new() -> GestureArena {
        return GestureArena {
            drag_slop_px: 8.0,
            hovered_node_id: 0u64,
            pointers: Vec.new(),
        };
    }

    pub fn active_pointer_count(self^) -> i64 {
        return self.pointers.len();
    }

    fn find_pointer(self^, key: PointerKey) -> i64 {
        let s = self.pointers.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].key.eq(key) { return i; }
            i += 1;
        }
        return -1;
    }

    fn remove_pointer_at(self~, idx: i64) {
        if idx < 0 || idx >= self.pointers.len() { return; }
        let last = self.pointers.len() - 1;
        if idx != last {
            let tail = self.pointers.as_slice()[last];
            self.pointers.as_mut_slice()[idx] = tail;
        }
        let _ = self.pointers.pop();
    }

    fn apply_hover_flag(self^, tree: ControlTree~) {
        var i: i64 = 0;
        while i < tree.nodes.len() {
            let nid = tree.nodes.as_slice()[i].node_id;
            let dis = tree.is_effectively_disabled(i);
            let want_hov = !dis && self.hovered_node_id != 0u64 && nid == self.hovered_node_id;
            if tree.nodes.as_slice()[i].hovered != want_hov {
                tree.nodes.as_mut_slice()[i].hovered = want_hov;
                tree.mark_node_style_dirty(i);
            }
            i += 1;
        }
    }

    fn clear_pressed_for(self^, tree: ControlTree~, node_id: u64) {
        let idx = tree.find_index_by_node_id(node_id);
        if idx >= 0 && tree.nodes.as_slice()[idx].pressed {
            tree.nodes.as_mut_slice()[idx].pressed = false;
            tree.mark_node_style_dirty(idx);
        }
    }

    // Surface detach cancels all active captures and clears hover/pressed with ZERO ghost clicks.
    pub fn on_surface_detached(self~, tree: ControlTree~) {
        self.pointers.clear();
        self.hovered_node_id = 0u64;
        var i: i64 = 0;
        while i < tree.nodes.len() {
            if tree.nodes.as_slice()[i].hovered || tree.nodes.as_slice()[i].pressed {
                tree.nodes.as_mut_slice()[i].hovered = false;
                tree.nodes.as_mut_slice()[i].pressed = false;
                tree.mark_node_style_dirty(i);
            }
            i += 1;
        }
    }

    // Node rebind cancels any capture holding `old_binding` so release produces ZERO ghost click.
    pub fn on_node_rebound(self~, tree: ControlTree~, old_binding: zui_abi.BindingId) {
        var i: i64 = 0;
        while i < self.pointers.len() {
            if self.pointers.as_slice()[i].target_binding.eq(old_binding) {
                let nid = self.pointers.as_slice()[i].target_node_id;
                self.pointers.as_mut_slice()[i].state = GestureState.Cancelled;
                self.clear_pressed_for(tree, nid);
            }
            i += 1;
        }
    }

    // Batch-cancel captures for every revoked BindingId returned by `reconcile_virtual_list_slots`.
    pub fn cancel_revoked_bindings(self~, tree: ControlTree~, revoked: [zui_abi.BindingId]^) {
        var i: i64 = 0;
        while i < revoked.len() {
            self.on_node_rebound(tree, revoked[i]);
            i += 1;
        }
    }

    pub fn process_pointer_event(
        self~,
        tree: ControlTree~,
        focus: FocusManager~,
        router: ActionRouter~,
        ev: zui_abi.PointerEvent,
    ) -> PointerOutcome {
        let key = PointerKey.from_event(ev);
        let p_idx = self.find_pointer(key);

        ev.phase match {
            zui_abi.PointerPhase.HoverEnter => {
                if ev.can_hover {
                    let hit = hit_test_tree(tree.*^, focus.*^, ev.pos);
                    self.hovered_node_id = if hit >= 0 { tree.nodes.as_slice()[hit].node_id } else { 0u64 };
                    self.apply_hover_flag(tree);
                }
                return PointerOutcome.none();
            }
            zui_abi.PointerPhase.HoverLeave => {
                if ev.can_hover {
                    self.hovered_node_id = 0u64;
                    self.apply_hover_flag(tree);
                }
                return PointerOutcome.none();
            }
            zui_abi.PointerPhase.Down => {
                let hit = hit_test_tree(tree.*^, focus.*^, ev.pos);
                if ev.can_hover {
                    self.hovered_node_id = if hit >= 0 { tree.nodes.as_slice()[hit].node_id } else { 0u64 };
                    self.apply_hover_flag(tree);
                }
                if hit < 0 {
                    return PointerOutcome.none();
                }
                let target_id = tree.nodes.as_slice()[hit].node_id;
                let target_b = tree.nodes.as_slice()[hit].binding;
                let is_dis = tree.is_effectively_disabled(hit);

                if !is_dis {
                    if !tree.nodes.as_slice()[hit].pressed {
                        tree.nodes.as_mut_slice()[hit].pressed = true;
                        tree.mark_node_style_dirty(hit);
                    }
                    if focus.can_focus(tree.*^, hit) {
                        let _ = focus.focus_node(tree, target_id);
                    }
                }

                let ap = ActivePointer {
                    key: key,
                    source: ev.source,
                    can_hover: ev.can_hover,
                    down_pos: ev.pos,
                    last_pos: ev.pos,
                    target_node_id: target_id,
                    target_binding: target_b,
                    state: if is_dis { GestureState.Cancelled } else { GestureState.TapCandidate },
                };
                if p_idx >= 0 {
                    self.pointers.as_mut_slice()[p_idx] = ap;
                } else {
                    self.pointers.push(ap);
                }
                return PointerOutcome.none();
            }
            zui_abi.PointerPhase.Move => {
                // Non-pressed hover move for hover-capable devices only (NEVER touch!)
                if p_idx < 0 {
                    if ev.can_hover {
                        let hit = hit_test_tree(tree.*^, focus.*^, ev.pos);
                        self.hovered_node_id = if hit >= 0 { tree.nodes.as_slice()[hit].node_id } else { 0u64 };
                        self.apply_hover_flag(tree);
                    }
                    return PointerOutcome.none();
                }

                let ap = self.pointers.as_slice()[p_idx];
                let prev_pos = ap.last_pos;
                self.pointers.as_mut_slice()[p_idx].last_pos = ev.pos;

                // Check if target was rebound/unmounted during capture!
                let live_idx = tree.find_index_by_binding(ap.target_binding);
                if live_idx < 0 {
                    self.pointers.as_mut_slice()[p_idx].state = GestureState.Cancelled;
                    self.clear_pressed_for(tree, ap.target_node_id);
                    var out = PointerOutcome.none();
                    out.cancelled = true;
                    return out;
                }

                let dx = ev.pos.x - prev_pos.x;
                let dy = ev.pos.y - prev_pos.y;
                let dist_sq = ap.down_pos.dist_sq(ev.pos);
                let slop_sq = self.drag_slop_px * self.drag_slop_px;

                let is_tap_cand = ap.state match { GestureState.TapCandidate => true, _ => false };
                let is_drag = ap.state match { GestureState.DragCaptured => true, _ => false };

                if is_tap_cand && dist_sq > slop_sq {
                    // Drag beyond slop cancels tap and wins drag/scroll capture!
                    self.pointers.as_mut_slice()[p_idx].state = GestureState.DragCaptured;
                    self.clear_pressed_for(tree, ap.target_node_id);
                    return PointerOutcome {
                        activated: false,
                        drag_started: true,
                        drag_dx: dx,
                        drag_dy: dy,
                        cancelled: false,
                        action: DispatchedAction.rejected(ActionStatus.RejectedNotFound, pointer_source_to_action_source(ev.source)),
                    };
                }
                if is_drag {
                    return PointerOutcome {
                        activated: false,
                        drag_started: false,
                        drag_dx: dx,
                        drag_dy: dy,
                        cancelled: false,
                        action: DispatchedAction.rejected(ActionStatus.RejectedNotFound, pointer_source_to_action_source(ev.source)),
                    };
                }
                return PointerOutcome.none();
            }
            zui_abi.PointerPhase.Up => {
                if p_idx < 0 {
                    return PointerOutcome.none();
                }
                let ap = self.pointers.as_slice()[p_idx];
                self.remove_pointer_at(p_idx);
                self.clear_pressed_for(tree, ap.target_node_id);

                // Touch NEVER leaves sticky hover state!
                if !ap.can_hover {
                    let tidx = tree.find_index_by_node_id(ap.target_node_id);
                    if tidx >= 0 && self.hovered_node_id != ap.target_node_id && tree.nodes.as_slice()[tidx].hovered {
                        tree.nodes.as_mut_slice()[tidx].hovered = false;
                        tree.mark_node_style_dirty(tidx);
                    }
                } else {
                    let hit = hit_test_tree(tree.*^, focus.*^, ev.pos);
                    self.hovered_node_id = if hit >= 0 { tree.nodes.as_slice()[hit].node_id } else { 0u64 };
                    self.apply_hover_flag(tree);
                }

                let is_tap = ap.state match { GestureState.TapCandidate => true, _ => false };
                if !is_tap {
                    var out = PointerOutcome.none();
                    out.cancelled = true;
                    return out;
                }

                // Verify release is still on the EXACT same live node & BindingId (ZERO ghost click on rebind!)
                let hit_up = hit_test_tree(tree.*^, focus.*^, ev.pos);
                if hit_up < 0 {
                    return PointerOutcome.none();
                }
                let up_node = tree.nodes.as_slice()[hit_up]^;
                if up_node.node_id != ap.target_node_id || !up_node.binding.eq(ap.target_binding) {
                    var out = PointerOutcome.none();
                    out.cancelled = true;
                    return out;
                }

                let src = pointer_source_to_action_source(ap.source);
                let act = router.dispatch_control_activation(tree.*^, focus.*^, ap.target_node_id, ap.target_binding, src);
                return PointerOutcome {
                    activated: action_status_is_ok(act.status),
                    drag_started: false,
                    drag_dx: 0.0,
                    drag_dy: 0.0,
                    cancelled: false,
                    action: act,
                };
            }
            zui_abi.PointerPhase.Cancel => {
                if p_idx >= 0 {
                    let ap = self.pointers.as_slice()[p_idx];
                    self.remove_pointer_at(p_idx);
                    self.clear_pressed_for(tree, ap.target_node_id);
                    if !ap.can_hover {
                        let tidx = tree.find_index_by_node_id(ap.target_node_id);
                        if tidx >= 0 && self.hovered_node_id != ap.target_node_id && tree.nodes.as_slice()[tidx].hovered {
                            tree.nodes.as_mut_slice()[tidx].hovered = false;
                            tree.mark_node_style_dirty(tidx);
                        }
                    }
                }
                var out = PointerOutcome.none();
                out.cancelled = true;
                return out;
            }
        };
    }
}

// ============================================================================
// SECTION 4: Shared Chinese Text Editor (`SharedTextEditor` — v0.6.2 §5.6)
// Integrates `zui_host.TextSession` + `zui_text.ParagraphLayout` +
// `zui_text.move_caret_grapheme` + `zui_core.CmdHistory` (undo/redo) +
// `zui_host.AsyncServiceHub` (GM Rule #2 async clipboard paste).
// ============================================================================

pub enum EditorKeyOutcome {
    Ignored,
    Handled,
    ImePreeditCommitted,
    SubmitRequested,
    PasteRequested(zui_abi.AsyncReqTicket),
    CancelHandled,
}

fn make_std_string(bytes: [u8]^) -> string.String {
    var s = string.empty();
    string.append(s~, bytes, 1048576) match {
        .ok(_) => {}
        .err(_) => {}
    };
    return s;
}

pub struct SharedTextEditor {
    pub session: zui_host.TextSession,
    pub graph: zui_core.ReactiveGraph,
    pub text_sig: zui_core.SigHandle,
    pub history: zui_core.CmdHistory,
    pub next_req_seq: u64,
    pub has_layout: bool,
    pub last_layout: zui_text.ParagraphLayout,
    pub pending_paste: bool,
    pub pending_paste_ticket: zui_abi.AsyncReqTicket,
}

fn empty_paragraph_placeholder() -> zui_text.ParagraphLayout {
    return zui_text.ParagraphLayout {
        doc_rev: 0u64,
        font_rev: 0u64,
        text_byte_len: 0,
        base_dir: zui_abi.TextDirection.Ltr,
        style: zui_abi.TextStyle.default_body(),
        max_width: 0.0,
        lines: Vec.new(),
        glyphs: Vec.new(),
        glyph_is_rtl: Vec.new(),
        metrics: zui_abi.TextMetrics.zero(),
        missing_glyph_count: 0,
    };
}

impl SharedTextEditor {
    pub fn open(
        session_id: zui_abi.SessionId,
        binding: zui_abi.BindingId,
        initial_text: [u8]^,
        is_password: bool,
    ) -> SharedTextEditor {
        let sess = zui_host.TextSession.open(session_id, binding, initial_text, 1u64, is_password);
        var g = zui_core.ReactiveGraph.new(1u64);
        let sig = g.create_sig_str(make_std_string(initial_text)) match {
            .ok(h) => h,
            .err(_) => zui_core.SigHandle.invalid(),
        };
        let hist = zui_core.CmdHistory.new(0u64, 128);
        return SharedTextEditor {
            session: sess,
            graph: g,
            text_sig: sig,
            history: hist,
            next_req_seq: 1u64,
            has_layout: false,
            last_layout: empty_paragraph_placeholder(),
            pending_paste: false,
            pending_paste_ticket: zui_abi.AsyncReqTicket.new(zui_abi.RootId.invalid(), 0u64, 0u32, 0u64, 0u64),
        };
    }

    pub fn committed_bytes(self^) -> [u8]^ {
        return self.session.committed_bytes();
    }

    pub fn preedit_bytes(self^) -> [u8]^ {
        return self.session.preedit_bytes();
    }

    pub fn has_preedit(self^) -> bool {
        return self.session.preedit_active;
    }

    pub fn caret_byte(self^) -> i64 {
        return self.session.sel_active_byte;
    }

    pub fn sel_anchor(self^) -> i64 {
        return self.session.sel_anchor_byte;
    }

    pub fn can_undo(self^) -> bool { return self.history.can_undo(); }
    pub fn can_redo(self^) -> bool { return self.history.can_redo(); }

    // Compose visual display text (committed with inline IME preedit if active).
    pub fn display_text_bytes(self^) -> Vec<u8> {
        let comm = self.session.committed_bytes();
        if !self.session.preedit_active {
            return clone_bytes(comm);
        }
        let pre = self.session.preedit_bytes();
        let rs = zui_abi.i64_clamp(self.session.preedit_replace_start, 0, comm.len());
        let re = zui_abi.i64_clamp(self.session.preedit_replace_end, rs, comm.len());
        var out: Vec<u8> = Vec.new();
        var i: i64 = 0;
        while i < rs { out.push(comm[i]); i += 1; }
        i = 0;
        while i < pre.len() { out.push(pre[i]); i += 1; }
        i = re;
        while i < comm.len() { out.push(comm[i]); i += 1; }
        return out;
    }

    fn alloc_seq(self~) -> u64 {
        let s = self.next_req_seq;
        self.next_req_seq += 1u64;
        return s;
    }

    fn record_history_snapshot(self~, timestamp_ns: u64, merge_key: u64) {
        let snap = make_std_string(self.session.committed_bytes());
        let _ = self.history.execute_set_str(self.graph~, self.text_sig, snap, merge_key, timestamp_ns);
    }

    pub fn set_ime_preedit(self~, preedit_utf8: [u8]^, cursor_byte: i64) -> zui_host.EditStatus {
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        return self.session.set_preedit(sid, rev, seq, preedit_utf8, cursor_byte);
    }

    // Commit Chinese/IME composition in a single atomic document mutation + single undoable CmdHistory entry!
    pub fn commit_ime_preedit(self~, committed_utf8: [u8]^, timestamp_ns: u64) -> zui_host.EditStatus {
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let st = self.session.commit_preedit(sid, rev, seq, committed_utf8);
        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
        if ok {
            self.record_history_snapshot(timestamp_ns, 0u64);
        }
        return st;
    }

    pub fn cancel_ime_preedit(self~) -> zui_host.EditStatus {
        let seq = self.alloc_seq();
        let sid = self.session.session;
        return self.session.cancel_preedit(sid, seq);
    }

    pub fn set_text(self~, text_utf8: [u8]^, timestamp_ns: u64) -> zui_host.EditStatus {
        if self.session.preedit_active {
            let _ = self.cancel_ime_preedit();
        }
        let cur_len = self.session.committed_bytes().len();
        if bytes_eq(self.session.committed_bytes(), text_utf8) {
            self.move_caret_to_edge(true, false);
            return zui_host.EditStatus.Accepted;
        }
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let st = self.session.replace_range(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, 0, cur_len, text_utf8);
        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
        if ok {
            self.record_history_snapshot(timestamp_ns, 0u64);
        }
        return st;
    }

    pub fn insert_text(self~, text_utf8: [u8]^, timestamp_ns: u64) -> zui_host.EditStatus {
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let lo = zui_abi.i64_min(self.session.sel_anchor_byte, self.session.sel_active_byte);
        let hi = zui_abi.i64_max(self.session.sel_anchor_byte, self.session.sel_active_byte);
        let st = self.session.replace_range(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, lo, hi, text_utf8);
        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
        if ok {
            self.record_history_snapshot(timestamp_ns, 0u64);
        }
        return st;
    }

    // Backspace deletes active selection OR exactly one UAX #29 grapheme cluster backward!
    pub fn backspace_grapheme(self~, provider: zui_text.UnicodeProvider^, timestamp_ns: u64) -> zui_host.EditStatus {
        let lo = zui_abi.i64_min(self.session.sel_anchor_byte, self.session.sel_active_byte);
        let hi = zui_abi.i64_max(self.session.sel_anchor_byte, self.session.sel_active_byte);
        var del_lo = lo;
        let del_hi = hi;
        if lo == hi {
            if lo <= 0 { return zui_host.EditStatus.Accepted; }
            del_lo = zui_text.move_caret_grapheme(self.session.committed_bytes(), lo, -1, provider);
        }
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let st = self.session.replace_range(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, del_lo, del_hi, "");
        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
        if ok {
            self.record_history_snapshot(timestamp_ns, 0u64);
        }
        return st;
    }

    // Delete deletes active selection OR exactly one UAX #29 grapheme cluster forward!
    pub fn delete_grapheme_forward(self~, provider: zui_text.UnicodeProvider^, timestamp_ns: u64) -> zui_host.EditStatus {
        let lo = zui_abi.i64_min(self.session.sel_anchor_byte, self.session.sel_active_byte);
        let hi = zui_abi.i64_max(self.session.sel_anchor_byte, self.session.sel_active_byte);
        let del_lo = lo;
        var del_hi = hi;
        if lo == hi {
            let total_len = self.session.committed_bytes().len();
            if hi >= total_len { return zui_host.EditStatus.Accepted; }
            del_hi = zui_text.move_caret_grapheme(self.session.committed_bytes(), hi, 1, provider);
            if del_hi <= del_lo { return zui_host.EditStatus.Accepted; }
        }
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let st = self.session.replace_range(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, del_lo, del_hi, "");
        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
        if ok {
            self.record_history_snapshot(timestamp_ns, 0u64);
        }
        return st;
    }

    // Move caret by `delta_graphemes` UAX #29 grapheme clusters (optionally extending selection).
    pub fn move_caret(self~, delta_graphemes: i64, extend_selection: bool, provider: zui_text.UnicodeProvider^) {
        let cur = self.session.sel_active_byte;
        let next = zui_text.move_caret_grapheme(self.session.committed_bytes(), cur, delta_graphemes, provider);
        let anchor = if extend_selection { self.session.sel_anchor_byte } else { next };
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let _ = self.session.set_selection(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, anchor, next);
    }

    // Move caret to start (`to_end == false`) or end (`to_end == true`), optionally extending selection.
    pub fn move_caret_to_edge(self~, to_end: bool, extend_selection: bool) {
        let next = if to_end { self.session.committed_bytes().len() } else { 0 };
        let anchor = if extend_selection { self.session.sel_anchor_byte } else { next };
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let _ = self.session.set_selection(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, anchor, next);
    }

    pub fn select_all(self~) {
        let end_b = self.session.committed_bytes().len();
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let _ = self.session.set_selection(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, 0, end_b);
    }

    fn sync_session_from_signal(self~) -> bool {
        let sv = self.graph.get_sig_val(self.text_sig) match {
            .ok(v) => v,
            .err(_) => { return false; }
        };
        let target_str = sv match {
            zui_core.SigVal.Str(s) => s,
            _ => { return false; }
        };
        let target_bytes = string.as_bytes(target_str^);
        let cur_len = self.session.committed_bytes().len();
        let seq = self.alloc_seq();
        let rev = self.session.doc_rev;
        let sid = self.session.session;
        let st = self.session.replace_range(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, 0, cur_len, target_bytes);
        return st match { zui_host.EditStatus.Accepted => true, _ => false };
    }

    pub fn undo(self~) -> bool {
        let ok = self.history.undo(self.graph~) match {
            .ok(_) => true,
            .err(_) => false,
        };
        if !ok { return false; }
        return self.sync_session_from_signal();
    }

    pub fn redo(self~) -> bool {
        let ok = self.history.redo(self.graph~) match {
            .ok(_) => true,
            .err(_) => false,
        };
        if !ok { return false; }
        return self.sync_session_from_signal();
    }

    // GM Rule #2: Initiate async clipboard paste via `zui_host.AsyncServiceHub` (NEVER blocking!).
    pub fn request_async_paste(
        self~,
        gesture: zui_abi.GestureToken,
        hub: zui_host.AsyncServiceHub~,
    ) -> zui_host.ServiceReceipt {
        let b = self.session.binding;
        let rec = hub.submit_request(
            zui_host.ServiceKind.ClipboardReadText,
            gesture,
            b.node_gen,
            b.node_slot,
            b.binding_gen,
            "",
        );
        let is_pending = rec.status match { zui_host.ServiceStatus.Pending => true, _ => false };
        if is_pending {
            self.pending_paste = true;
            self.pending_paste_ticket = rec.ticket;
        }
        return rec;
    }

    pub fn apply_paste_completion(
        self~,
        hub: zui_host.AsyncServiceHub^,
        ticket: zui_abi.AsyncReqTicket,
        timestamp_ns: u64,
    ) -> bool {
        if !self.pending_paste || !self.pending_paste_ticket.eq(ticket) {
            return false;
        }
        let data = hub.read_fulfilled_bytes(ticket) match {
            Option.Some(s) => s,
            Option.None() => { return false; }
        };
        self.pending_paste = false;
        let st = self.insert_text(string.as_bytes(data^), timestamp_ns);
        return st match { zui_host.EditStatus.Accepted => true, _ => false };
    }

    // Keyboard command handler (respects Chinese IME confirmation Enter != form submit!).
    pub fn handle_key_event(
        self~,
        key: zui_abi.KeyEvent,
        gesture: zui_abi.GestureToken,
        hub: zui_host.AsyncServiceHub~,
        provider: zui_text.UnicodeProvider^,
    ) -> EditorKeyOutcome {
        if !key.pressed { return EditorKeyOutcome.Ignored; }

        key.intent match {
            zui_abi.KeyIntent.Confirm => {
                if self.session.preedit_active {
                    // Confirming Chinese IME preedit commits composition and MUST NOT submit enclosing form!
                    let pre = clone_bytes(self.session.preedit_bytes());
                    let _ = self.commit_ime_preedit(pre.as_slice(), key.timestamp_ns);
                    return EditorKeyOutcome.ImePreeditCommitted;
                }
                return EditorKeyOutcome.SubmitRequested;
            }
            zui_abi.KeyIntent.Cancel => {
                if self.session.preedit_active {
                    let _ = self.cancel_ime_preedit();
                    return EditorKeyOutcome.CancelHandled;
                }
                if self.session.sel_anchor_byte != self.session.sel_active_byte {
                    let cur = self.session.sel_active_byte;
                    let seq = self.alloc_seq();
                    let rev = self.session.doc_rev;
                    let sid = self.session.session;
                    let _ = self.session.set_selection(sid, rev, seq, zui_host.TextIndexUnit.Utf8Byte, cur, cur);
                    return EditorKeyOutcome.CancelHandled;
                }
                return EditorKeyOutcome.Ignored;
            }
            zui_abi.KeyIntent.ArrowLeft => {
                if !self.session.preedit_active {
                    self.move_caret(-1, key.modifiers.shift, provider);
                    return EditorKeyOutcome.Handled;
                }
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.ArrowRight => {
                if !self.session.preedit_active {
                    self.move_caret(1, key.modifiers.shift, provider);
                    return EditorKeyOutcome.Handled;
                }
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Home => {
                if !self.session.preedit_active {
                    self.move_caret_to_edge(false, key.modifiers.shift);
                }
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.End => {
                if !self.session.preedit_active {
                    self.move_caret_to_edge(true, key.modifiers.shift);
                }
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Backspace => {
                if self.session.preedit_active {
                    let _ = self.cancel_ime_preedit();
                    return EditorKeyOutcome.Handled;
                }
                let _ = self.backspace_grapheme(provider, key.timestamp_ns);
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Delete => {
                if self.session.preedit_active {
                    let _ = self.cancel_ime_preedit();
                    return EditorKeyOutcome.Handled;
                }
                let _ = self.delete_grapheme_forward(provider, key.timestamp_ns);
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Undo => {
                let _ = self.undo();
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Redo => {
                let _ = self.redo();
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.SelectAll => {
                self.select_all();
                return EditorKeyOutcome.Handled;
            }
            zui_abi.KeyIntent.Paste => {
                let rec = self.request_async_paste(gesture, hub);
                let ok = rec.status match { zui_host.ServiceStatus.Pending => true, _ => false };
                if ok {
                    return EditorKeyOutcome.PasteRequested(rec.ticket);
                }
                return EditorKeyOutcome.Ignored;
            }
            _ => {
                return EditorKeyOutcome.Ignored;
            }
        };
    }

    pub fn update_layout_and_caret(
        self~,
        style: zui_abi.TextStyle,
        max_width: f64,
        env_rev: u64,
        fonts: zui_text.FontRegistry~,
        provider: zui_text.UnicodeProvider^,
    ) -> zui_abi.RectF {
        let disp = self.display_text_bytes();
        let lay = zui_text.layout_paragraph(
            disp.as_slice(),
            self.session.doc_rev,
            style,
            max_width,
            zui_abi.TextDirection.Ltr,
            fonts,
            provider,
        );
        let caret_off = if self.session.preedit_active {
            self.session.preedit_replace_start + self.session.preedit_cursor_byte
        } else {
            self.session.sel_active_byte
        };
        let crect = zui_text.caret_rect(lay^, caret_off, false);
        self.session.update_caret_geometry(crect, env_rev);
        self.last_layout = lay;
        self.has_layout = true;
        return crect;
    }

    pub fn selection_rects(self^) -> Vec<zui_abi.RectF> {
        if !self.has_layout { return Vec.new(); }
        return zui_text.selection_rects(self.last_layout^, self.session.sel_anchor_byte, self.session.sel_active_byte);
    }
}

// ============================================================================
// SECTION 5: End-to-End Layout, Real Paint (`zui_2d` + `zui_text`), & Semantics
// ============================================================================

fn apply_control_default_style(kind: ControlKind, rs: zui_style.ResolvedStyle, theme: zui_style.Theme^, hovered: bool, pressed: bool, selected: bool, disabled: bool) -> zui_style.ResolvedStyle {
    var out = rs;
    let ktag = control_kind_tag(kind);
    let has_bg = out.has_bg_color || out.bg_color.a > 0.001f32;
    let has_fg = out.has_text_color;
    let has_pad = out.padding.horizontal() > 0.0 || out.padding.vertical() > 0.0;

    if ktag == 5 {
        // Button defaults: honor ResolvedStyle bg/border/text from ZSS recipes (`Act`, `Sec`, `TabAct`, `TabIdle`).
        // Fallback when no background/border is specified uses subtle secondary surface (`fore` + `line` border)
        // rather than hardcoding bright blue on every button, or semantic selection tokens when `selected`.
        if !has_pad { out.padding = zui_abi.EdgeInsetsF.symmetric(12.0, 6.0); }
        if !has_bg && out.border_width <= 0.0 {
            if selected && !disabled {
                out.bg_color = theme.selected_bg_color();
                if !has_fg {
                    out.text_color = theme.selected_fg_color();
                }
                out.border_width = 1.0;
                out.border_color = theme.main.default_shade();
            } else {
                if pressed && !disabled {
                    out.bg_color = theme.line.active_shade();
                } else if hovered && !disabled {
                    out.bg_color = theme.line.default_shade();
                } else {
                    out.bg_color = theme.fore.default_shade();
                }
                out.border_width = 1.0;
                out.border_color = theme.line.default_shade();
            }
        } else if !has_fg && out.bg_color.a > 0.001f32 && zui_abi.contrast_ratio(out.text_color, out.bg_color) < 4.5 {
            out.text_color = theme.contrast_fg_for(out.bg_color);
        }
        if out.radius.is_zero() { out.radius = zui_abi.CornerRadiiF.all(6.0); }
        if !out.has_min_h && zui_style.size_mode_id(out.height_mode) == 0u16 {
            out.has_min_h = true;
            out.min_h = 32.0;
        }
    } else if ktag == 6 {
        // Checkbox defaults
        if !has_pad { out.padding = zui_abi.EdgeInsetsF.symmetric(8.0, 6.0); }
        if !out.has_min_h && zui_style.size_mode_id(out.height_mode) == 0u16 {
            out.has_min_h = true;
            out.min_h = 28.0;
        }
    } else if ktag == 7 {
        // TextInput defaults
        if !has_pad { out.padding = zui_abi.EdgeInsetsF.symmetric(10.0, 6.0); }
        if !has_bg { out.bg_color = theme.fore.default_shade(); }
        if out.border_width <= 0.0 {
            out.border_width = 1.0;
            out.border_color = theme.line.default_shade();
        }
        if out.radius.is_zero() { out.radius = zui_abi.CornerRadiiF.all(4.0); }
        if !out.has_min_h && zui_style.size_mode_id(out.height_mode) == 0u16 {
            out.has_min_h = true;
            out.min_h = 34.0;
        }
        if !out.has_min_w && zui_style.size_mode_id(out.width_mode) == 0u16 {
            out.has_min_w = true;
            out.min_w = 140.0;
        }
    } else if ktag == 8 {
        // ListItem defaults: selected rows use semantic selection surface + contrasting foreground
        // so both light and dark themes exceed WCAG AA (>= 4.5:1) when caller did not override `tx-*`.
        if !has_pad { out.padding = zui_abi.EdgeInsetsF.symmetric(10.0, 6.0); }
        if !has_bg && selected {
            out.bg_color = theme.selected_bg_color();
            if !has_fg {
                out.text_color = theme.selected_fg_color();
            }
        } else if !has_bg && hovered && !disabled {
            out.bg_color = theme.fore.hover_shade();
        } else if !has_fg && out.bg_color.a > 0.001f32 && zui_abi.contrast_ratio(out.text_color, out.bg_color) < 4.5 {
            out.text_color = theme.contrast_fg_for(out.bg_color);
        }
        if !out.has_min_h { out.has_min_h = true; out.min_h = 28.0; }
    } else if ktag == 10 {
        // Popup defaults
        if !has_pad { out.padding = zui_abi.EdgeInsetsF.all(10.0); }
        if !has_bg { out.bg_color = theme.fore.default_shade(); }
        if out.border_width <= 0.0 {
            out.border_width = 1.0;
            out.border_color = theme.line.default_shade();
        }
        if out.radius.is_zero() { out.radius = zui_abi.CornerRadiiF.all(8.0); }
    } else if ktag == 0 || ktag == 9 {
        // Col / Tabs
        out.direction = zui_style.FlexDirection.Col;
    } else if ktag == 1 {
        // Row
        out.direction = zui_style.FlexDirection.Row;
    }

    if disabled {
        out.opacity = zui_abi.f64_min(out.opacity, 0.55);
    }
    return out;
}

fn node_text_left_inset(kind: ControlKind) -> f64 {
    let ktag = control_kind_tag(kind);
    if ktag == 6 { return 24.0; } // Checkbox indicator box + gap
    return 0.0;
}

fn mix_u64(h: u64, v: u64) -> u64 {
    return (h |^ v) *% 1099511628211u64;
}

fn compute_style_env_sig(env: zui_abi.LayoutEnv^, theme: zui_style.Theme^) -> u64 {
    let eff_root = if env.root_font_px > 0.0 { env.root_font_px } else { theme.root_font_px };
    let root_q = u64(i64(zui_abi.f64_round(zui_abi.f64_clamp(eff_root, 0.0, 100000.0) * 1000.0)));
    let tscale_q = u64(i64(zui_abi.f64_round(zui_abi.f64_clamp(env.text_scale, 0.0, 100000.0) * 1000.0)));
    let radius_q = u64(i64(zui_abi.f64_round(zui_abi.f64_clamp(theme.default_radius, 0.0, 100000.0) * 1000.0)));
    let dark_bit: u64 = if theme.is_dark() { 1u64 } else { 0u64 };
    let hc_bit: u64 = if zui_style.high_contrast_is_forced(theme.high_contrast)
        || zui_style.high_contrast_is_forced(env.high_contrast)
    {
        2u64
    } else {
        0u64
    };
    let rm_bit: u64 = env.reduced_motion match {
        zui_abi.ReducedMotion.Reduced => 4u64,
        zui_abi.ReducedMotion.Standard => 0u64,
    };
    var h: u64 = 14695981039346656037u64;
    h = mix_u64(h, root_q);
    h = mix_u64(h, tscale_q);
    h = mix_u64(h, radius_q);
    h = mix_u64(h, dark_bit | hc_bit | rm_bit);
    return h;
}

struct StyleGlobalContext {
    theme_id: u64,
    theme_rev: u64,
    eff_hc: bool,
    registry_stamp: zui_style.StyleRegistryStamp,
    env_sig: u64,
}

fn compute_style_global_context(
    theme: zui_style.Theme^,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry^,
) -> StyleGlobalContext {
    let eff_hc = zui_style.high_contrast_is_forced(theme.high_contrast)
        || zui_style.high_contrast_is_forced(env.high_contrast);
    return StyleGlobalContext {
        theme_id: theme.id,
        theme_rev: theme.rev,
        eff_hc: eff_hc,
        registry_stamp: styles.identity_stamp(),
        env_sig: compute_style_env_sig(env, theme),
    };
}

// Single authoritative global style context check shared by BOTH `update_styles_for_paint`
// and `layout_controls` (including full `StyleRegistryStamp`: registry_id + rules_rev + rules_fingerprint!).
fn style_global_context_matches(
    tree: ControlTree^,
    theme: zui_style.Theme^,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry^,
) -> bool {
    if !tree.has_valid_style_pass {
        return false;
    }
    let ctx = compute_style_global_context(theme, env, styles);
    return ctx.theme_id == tree.last_style_theme_id
        && ctx.theme_rev == tree.last_style_theme_rev
        && ctx.eff_hc == tree.last_style_high_contrast
        && tree.last_style_registry_stamp.eq(ctx.registry_stamp)
        && ctx.env_sig == tree.last_style_env_sig;
}

fn record_tree_style_global_context(tree: ControlTree~, ctx: StyleGlobalContext) {
    tree.has_valid_style_pass = true;
    tree.last_style_theme_id = ctx.theme_id;
    tree.last_style_theme_rev = ctx.theme_rev;
    tree.last_style_high_contrast = ctx.eff_hc;
    tree.last_style_rules_rev = ctx.registry_stamp.rules_rev;
    tree.last_style_registry_stamp = ctx.registry_stamp;
    tree.last_style_env_sig = ctx.env_sig;
}

fn record_node_style_stamp(tree: ControlTree~, idx: i64, ctx: StyleGlobalContext) {
    tree.nodes.as_mut_slice()[idx].style_cache.style_dirty = false;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_theme_id = ctx.theme_id;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_theme_rev = ctx.theme_rev;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_high_contrast = ctx.eff_hc;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_rules_rev = ctx.registry_stamp.rules_rev;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_registry_stamp = ctx.registry_stamp;
    tree.nodes.as_mut_slice()[idx].style_cache.resolved_style_env_sig = ctx.env_sig;
}

fn node_style_stamp_matches(
    n: ControlNode^,
    ctx: StyleGlobalContext,
) -> bool {
    return n.style_cache.resolved_style_theme_id == ctx.theme_id
        && n.style_cache.resolved_style_theme_rev == ctx.theme_rev
        && n.style_cache.resolved_style_high_contrast == ctx.eff_hc
        && n.style_cache.resolved_style_registry_stamp.eq(ctx.registry_stamp)
        && n.style_cache.resolved_style_env_sig == ctx.env_sig;
}

fn update_node_caret_from_paragraph(tree: ControlTree~, i: i64) {
    let ktag = control_kind_tag(tree.nodes.as_slice()[i].kind);
    if ktag == 7 && tree.nodes.as_slice()[i].focused {
        let pidx = tree.find_paragraph_index(i);
        if pidx >= 0 {
            let has_val = tree.nodes.as_slice()[i].text.len() > 0;
            let caret_off = if has_val { tree.nodes.as_slice()[i].sel_end_byte } else { 0 };
            let np = tree.paragraphs.as_slice()[pidx]^;
            let cr = zui_text.caret_rect(np.layout^, caret_off, false).translate(np.origin.x, np.origin.y);
            tree.nodes.as_mut_slice()[i].caret_rect = cr;
            tree.nodes.as_mut_slice()[i].has_caret = true;
        } else {
            tree.nodes.as_mut_slice()[i].has_caret = false;
        }
    } else {
        tree.nodes.as_mut_slice()[i].has_caret = false;
    }
}

fn resolve_node_style(
    tree: ControlTree^,
    ctrl_idx: i64,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry~,
    theme: zui_style.Theme^,
) -> zui_style.ResolvedStyle {
    let n = tree.nodes.as_slice()[ctrl_idx]^;
    var state = zui_style.StyleState.from_env(theme, env);
    state.hovered = n.hovered;
    state.active = n.pressed;
    state.focused = n.focused;
    state.disabled = n.disabled;

    let dyn_params = n.dynamic_style;
    let base_rs = styles.resolve_tokens_with_params(n.style_tokens.as_slice(), theme, env.root_font_px, state, dyn_params^);
    return apply_control_default_style(n.kind, base_rs, theme, state.hovered, state.active, n.selected, state.disabled);
}

fn build_layout_subtree(
    tree: ControlTree~,
    ctrl_idx: i64,
    lt: zui_style.LayoutTree~,
    ctrl_to_lt: Vec<i64>~,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry~,
    theme: zui_style.Theme^,
    fonts: zui_text.FontRegistry~,
    provider: zui_text.UnicodeProvider^,
    global_changed: bool,
    ctx: StyleGlobalContext,
    evals: i64~,
) -> i64 {
    if ctrl_idx < 0 || ctrl_idx >= tree.nodes.len() { return -1; }
    let n_hidden = tree.nodes.as_slice()[ctrl_idx].hidden;
    if n_hidden {
        return -1;
    }

    let kind = tree.nodes.as_slice()[ctrl_idx].kind;
    let need_resolve = global_changed
        || tree.nodes.as_slice()[ctrl_idx].style_cache.style_dirty
        || !node_style_stamp_matches(tree.nodes.as_slice()[ctrl_idx]^, ctx);
    var rs = tree.nodes.as_slice()[ctrl_idx].resolved_style;
    if need_resolve {
        rs = resolve_node_style(tree.*^, ctrl_idx, env, styles, theme);
        tree.nodes.as_mut_slice()[ctrl_idx].resolved_style = rs;
        record_node_style_stamp(tree, ctrl_idx, ctx);
        evals.* += 1;
    }

    let ktag = control_kind_tag(kind);
    var lt_id: i64 = -1;

    if ktag == 0 || ktag == 9 || ktag == 11 {
        // Col / Tabs / ConditionalSlot
        lt_id = lt.add_node(zui_style.LayoutKind.Col, rs);
    } else if ktag == 1 {
        // Row
        lt_id = lt.add_node(zui_style.LayoutKind.Row, rs);
    } else if ktag == 2 {
        // Stack
        lt_id = lt.add_node(zui_style.LayoutKind.Stack, rs);
    } else if ktag == 3 {
        // Split
        var scfg = zui_style.SplitConfig.horizontal(tree.nodes.as_slice()[ctrl_idx].split_ratio);
        scfg.first_min = tree.nodes.as_slice()[ctrl_idx].split_min_a;
        scfg.second_min = tree.nodes.as_slice()[ctrl_idx].split_min_b;
        scfg.divider_thickness = 2.0;
        lt_id = lt.add_split(rs, scfg);
    } else if ktag == 10 {
        // Popup (GM Rule #1 parent-surface-relative!)
        let anchor = tree.nodes.as_slice()[ctrl_idx].popup_anchor;
        let pop_w = if rs.has_min_w { rs.min_w } else { 220.0 };
        let pop_h = if rs.has_min_h { rs.min_h } else { 120.0 };
        lt_id = lt.add_popup(rs, anchor, zui_abi.SizeF.new(pop_w, pop_h));
    } else {
        // Leaf / Text-bearing control: measure real text via `zui_text.layout_paragraph`!
        let text_bytes = if tree.nodes.as_slice()[ctrl_idx].text.len() > 0 {
            clone_bytes(tree.nodes.as_slice()[ctrl_idx].text.as_slice())
        } else {
            clone_bytes(tree.nodes.as_slice()[ctrl_idx].placeholder.as_slice())
        };
        let ts = rs.to_text_style();
        let probe = zui_text.layout_paragraph(
            text_bytes.as_slice(),
            tree.round,
            ts,
            1.0e18,
            env.direction,
            fonts,
            provider,
        );
        let extra_left = node_text_left_inset(kind);
        let intr_w = probe.metrics.width + extra_left;
        let intr_h = zui_abi.f64_max(probe.metrics.height, ts.line_height);
        if ktag == 4 {
            lt_id = lt.add_text(rs, intr_w, intr_h, probe.metrics.first_baseline);
        } else {
            lt_id = lt.add_leaf(rs, zui_abi.SizeF.new(intr_w, intr_h), probe.metrics.first_baseline);
        }
    }

    ctrl_to_lt.as_mut_slice()[ctrl_idx] = lt_id;

    // Recurse into children
    var child_ids: Vec<i64> = Vec.new();
    let cs = tree.nodes.as_slice()[ctrl_idx].children.as_slice();
    var ci: i64 = 0;
    while ci < cs.len() {
        child_ids.push(cs[ci]);
        ci += 1;
    }

    ci = 0;
    while ci < child_ids.len() {
        let ch_lt = build_layout_subtree(
            tree,
            child_ids.as_slice()[ci],
            lt,
            ctrl_to_lt,
            env,
            styles,
            theme,
            fonts,
            provider,
            global_changed,
            ctx,
            evals,
        );
        if ch_lt >= 0 {
            lt.append_child(lt_id, ch_lt);
        }
        ci += 1;
    }

    return lt_id;
}

// Compute floating-point layout rects, hit regions, shaped text ParagraphLayouts, and caret rects!
pub fn layout_controls(
    tree: ControlTree~,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry~,
    theme: zui_style.Theme^,
    fonts: zui_text.FontRegistry~,
    provider: zui_text.UnicodeProvider^,
) {
    tree.paragraphs.clear();
    tree.env_rev = env.rev;

    let ncount = tree.nodes.len();
    if ncount == 0 || tree.root_idx < 0 {
        tree.layout_dirty = false;
        tree.pending_text_relayout_ids.clear();
        tree.last_style_evals = 0;
        tree.last_style_token_copies = 0;
        return;
    }

    let ctx = compute_style_global_context(theme, env, styles.*^);
    let global_changed = !style_global_context_matches(tree.*^, theme, env, styles.*^);

    tree.dirty_style_nodes.clear();
    var ctrl_to_lt: Vec<i64> = Vec.new();
    var i: i64 = 0;
    while i < ncount {
        ctrl_to_lt.push(-1);
        tree.nodes.as_mut_slice()[i].rect = zui_abi.RectF.zero();
        tree.nodes.as_mut_slice()[i].has_caret = false;
        tree.nodes.as_mut_slice()[i].style_cache.style_dirty_queued = false;
        if global_changed {
            tree.nodes.as_mut_slice()[i].style_cache.style_dirty = true;
        }
        i += 1;
    }

    var evals: i64 = 0;
    var lt = zui_style.LayoutTree.new();
    let root_lt = build_layout_subtree(
        tree,
        tree.root_idx,
        lt~,
        ctrl_to_lt~,
        env,
        styles,
        theme,
        fonts,
        provider,
        global_changed,
        ctx,
        evals~,
    );
    if root_lt < 0 {
        tree.last_style_evals = evals;
        tree.last_style_token_copies = 0;
        return;
    }

    record_tree_style_global_context(tree, ctx);
    tree.style_evals_total += u64(evals);
    tree.last_style_evals = evals;
    tree.last_style_token_copies = 0;
    tree.layout_dirty = false;
    tree.pending_text_relayout_ids.clear();

    let _ = zui_style.layout_tree(lt~, root_lt, env);

    // Copy computed floating-point rects back and shape final ParagraphLayouts at exact inner width!
    i = 0;
    while i < ncount {
        let ltid = ctrl_to_lt.as_slice()[i];
        if ltid >= 0 {
            let res = lt.result_of(ltid);
            tree.nodes.as_mut_slice()[i].rect = res.rect;

            let kind = tree.nodes.as_slice()[i].kind;
            let ktag = control_kind_tag(kind);
            if ktag == 4 || ktag == 5 || ktag == 6 || ktag == 7 || ktag == 8 {
                let rs = tree.nodes.as_slice()[i].resolved_style;
                let pad = rs.padding;
                let extra_left = node_text_left_inset(kind);
                let inner_x = res.rect.x + pad.left + rs.border_width + extra_left;
                let inner_w = zui_abi.f64_max(16.0, res.rect.w - pad.horizontal() - rs.border_width * 2.0 - extra_left);

                let has_val = tree.nodes.as_slice()[i].text.len() > 0;
                let is_ph = !has_val && tree.nodes.as_slice()[i].placeholder.len() > 0;
                let txt_bytes = if has_val {
                    clone_bytes(tree.nodes.as_slice()[i].text.as_slice())
                } else {
                    clone_bytes(tree.nodes.as_slice()[i].placeholder.as_slice())
                };

                var ts = rs.to_text_style();
                if ktag == 5 || ktag == 6 || ktag == 7 || ktag == 8 {
                    ts.wrap = zui_abi.TextWrap.NoWrap;
                }
                let para = zui_text.layout_paragraph(
                    txt_bytes.as_slice(),
                    tree.round,
                    ts,
                    inner_w,
                    env.direction,
                    fonts,
                    provider,
                );

                // Vertically center single-line controls cleanly inside their padded box,
                // and horizontally center button/tab labels inside their inner width.
                let inner_h = zui_abi.f64_max(0.0, res.rect.h - pad.vertical() - rs.border_width * 2.0);
                let v_off = if ktag == 4 { 0.0 } else { zui_abi.f64_max(0.0, (inner_h - para.metrics.height) * 0.5) };
                let h_off = if ktag == 5 { zui_abi.f64_max(0.0, (inner_w - para.metrics.width) * 0.5) } else { 0.0 };
                let text_x = inner_x + h_off;
                let inner_y = res.rect.y + pad.top + rs.border_width + v_off;

                if ktag == 7 && tree.nodes.as_slice()[i].focused {
                    let caret_off = if has_val { tree.nodes.as_slice()[i].sel_end_byte } else { 0 };
                    let cr = zui_text.caret_rect(para^, caret_off, false).translate(text_x, inner_y);
                    tree.nodes.as_mut_slice()[i].caret_rect = cr;
                    tree.nodes.as_mut_slice()[i].has_caret = true;
                }

                tree.paragraphs.push(NodeParagraph {
                    node_idx: i,
                    origin: zui_abi.PointF.new(text_x, inner_y),
                    is_placeholder: is_ph,
                    layout: para,
                });
            }
        }
        i += 1;
    }
}

// Targeted single-node paragraph relayout: re-shapes ONLY `node_id`'s text/placeholder into
// `tree.paragraphs` using its existing `rect` and `resolved_style` (matching `layout_controls` centering/caret logic).
// Updates `caret_rect` / `has_caret` on focused `TextInput`.
// Returns `true` ONLY if intrinsic content exceeds existing auto-sized inner box (signaling parent relayout needed),
// `false` if it fit cleanly in-place with ZERO full `layout_controls` run!
pub fn relayout_node_paragraph(
    tree: ControlTree~,
    node_id: u64,
    env: zui_abi.LayoutEnv^,
    fonts: zui_text.FontRegistry~,
    provider: zui_text.UnicodeProvider^,
) -> bool {
    let node_idx = tree.find_index_by_node_id(node_id);
    if node_idx < 0 || tree.is_effectively_hidden(node_idx) {
        return false;
    }
    let rect = tree.nodes.as_slice()[node_idx].rect;
    if rect.is_empty() {
        return false;
    }
    let kind = tree.nodes.as_slice()[node_idx].kind;
    let ktag = control_kind_tag(kind);
    if ktag != 4 && ktag != 5 && ktag != 6 && ktag != 7 && ktag != 8 {
        return false;
    }

    let rs = tree.nodes.as_slice()[node_idx].resolved_style;
    let pad = rs.padding;
    let extra_left = node_text_left_inset(kind);
    let raw_inner_w = rect.w - pad.horizontal() - rs.border_width * 2.0 - extra_left;
    let inner_x = rect.x + pad.left + rs.border_width + extra_left;
    let inner_w = zui_abi.f64_max(16.0, raw_inner_w);
    let inner_h = zui_abi.f64_max(0.0, rect.h - pad.vertical() - rs.border_width * 2.0);

    let has_val = tree.nodes.as_slice()[node_idx].text.len() > 0;
    let is_ph = !has_val && tree.nodes.as_slice()[node_idx].placeholder.len() > 0;
    let txt_bytes = if has_val {
        clone_bytes(tree.nodes.as_slice()[node_idx].text.as_slice())
    } else {
        clone_bytes(tree.nodes.as_slice()[node_idx].placeholder.as_slice())
    };

    var ts = rs.to_text_style();
    if ktag == 5 || ktag == 6 || ktag == 7 || ktag == 8 {
        ts.wrap = zui_abi.TextWrap.NoWrap;
    }
    let para = zui_text.layout_paragraph(
        txt_bytes.as_slice(),
        tree.round,
        ts,
        inner_w,
        env.direction,
        fonts,
        provider,
    );

    let v_off = if ktag == 4 { 0.0 } else { zui_abi.f64_max(0.0, (inner_h - para.metrics.height) * 0.5) };
    let h_off = if ktag == 5 { zui_abi.f64_max(0.0, (inner_w - para.metrics.width) * 0.5) } else { 0.0 };
    let text_x = inner_x + h_off;
    let inner_y = rect.y + pad.top + rs.border_width + v_off;

    if ktag == 7 && tree.nodes.as_slice()[node_idx].focused {
        let caret_off = if has_val { tree.nodes.as_slice()[node_idx].sel_end_byte } else { 0 };
        let cr = zui_text.caret_rect(para^, caret_off, false).translate(text_x, inner_y);
        tree.nodes.as_mut_slice()[node_idx].caret_rect = cr;
        tree.nodes.as_mut_slice()[node_idx].has_caret = true;
    } else {
        tree.nodes.as_mut_slice()[node_idx].has_caret = false;
    }

    let auto_w = zui_style.size_mode_id(rs.width_mode) == 0u16;
    let auto_h = zui_style.size_mode_id(rs.height_mode) == 0u16;
    let avail_w = zui_abi.f64_max(0.0, raw_inner_w);
    let needs_parent_relayout = (auto_w && para.metrics.width > avail_w + 0.5)
        || (auto_h && para.metrics.height > inner_h + 0.5);

    let np = NodeParagraph {
        node_idx: node_idx,
        origin: zui_abi.PointF.new(text_x, inner_y),
        is_placeholder: is_ph,
        layout: para,
    };
    let pidx = tree.find_paragraph_index(node_idx);
    if pidx >= 0 {
        tree.paragraphs.as_mut_slice()[pidx] = np;
    } else {
        tree.paragraphs.push(np);
    }

    return needs_parent_relayout;
}

// Fine-grained in-place style refresh WITHOUT rebuilding `ControlTree` or re-running `LayoutTree`:
//   1. O(1) static fast-path (`!global_changed && dirty_style_nodes.len() == 0`): 0 nodes visited, 0 cache hits!
//   2. O(dirty_nodes) incremental dirty path: re-evaluates ONLY nodes in `tree.dirty_style_nodes`!
//   3. Global invalidation path (first pass or theme/HC/rules_rev/env_sig/registry_stamp change): refreshes all
//      visible nodes and keeps hidden nodes marked `style_dirty = true` until unhidden.
//   4. Diffs `old_rs` vs `new_rs` via `zui_style.diff_resolved_style`: if any visible node experiences a
//      `Layout` or `Full` invalidation, marks `tree.layout_dirty = true` (and `last_style_triggered_relayout = true`
//      when transitioning from a previously valid pass). Pure `PaintOnly` diffs leave `tree.layout_dirty` untouched!
// Also updates `caret_rect` / `has_caret` on focused `TextInput` nodes using existing `tree.paragraphs` if present.
pub fn update_styles_for_paint(
    tree: ControlTree~,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry~,
    theme: zui_style.Theme^,
) {
    tree.last_style_triggered_relayout = false;
    let was_valid_pass = tree.has_valid_style_pass;
    let ctx = compute_style_global_context(theme, env, styles.*^);
    let global_changed = !style_global_context_matches(tree.*^, theme, env, styles.*^);

    if !global_changed && tree.dirty_style_nodes.len() == 0 {
        tree.last_style_evals = 0;
        tree.last_style_token_copies = 0;
        return;
    }

    var evals: i64 = 0;
    var layout_affected = false;
    let ncount = tree.nodes.len();

    if !global_changed {
        let dcount = tree.dirty_style_nodes.len();
        var di: i64 = 0;
        while di < dcount {
            let i = tree.dirty_style_nodes.as_slice()[di];
            if i >= 0 && i < ncount {
                tree.nodes.as_mut_slice()[i].style_cache.style_dirty_queued = false;
                if tree.is_effectively_hidden(i) {
                    tree.nodes.as_mut_slice()[i].has_caret = false;
                    tree.nodes.as_mut_slice()[i].style_cache.style_dirty = true;
                } else {
                    let old_rs = tree.nodes.as_slice()[i].resolved_style;
                    let rs = resolve_node_style(tree.*^, i, env, styles, theme);
                    let diff = zui_style.diff_resolved_style(old_rs^, rs^);
                    if zui_style.invalidation_requires_layout(diff) {
                        layout_affected = true;
                    }
                    tree.nodes.as_mut_slice()[i].resolved_style = rs;
                    record_node_style_stamp(tree, i, ctx);
                    update_node_caret_from_paragraph(tree, i);
                    evals += 1;
                }
            }
            di += 1;
        }
        tree.dirty_style_nodes.clear();
    } else {
        tree.dirty_style_nodes.clear();
        var i: i64 = 0;
        while i < ncount {
            tree.nodes.as_mut_slice()[i].style_cache.style_dirty_queued = false;
            if tree.is_effectively_hidden(i) {
                tree.nodes.as_mut_slice()[i].has_caret = false;
                tree.nodes.as_mut_slice()[i].style_cache.style_dirty = true;
            } else {
                let old_rs = tree.nodes.as_slice()[i].resolved_style;
                let rs = resolve_node_style(tree.*^, i, env, styles, theme);
                let diff = zui_style.diff_resolved_style(old_rs^, rs^);
                if zui_style.invalidation_requires_layout(diff) {
                    layout_affected = true;
                }
                tree.nodes.as_mut_slice()[i].resolved_style = rs;
                record_node_style_stamp(tree, i, ctx);
                update_node_caret_from_paragraph(tree, i);
                evals += 1;
            }
            i += 1;
        }
        record_tree_style_global_context(tree, ctx);
    }

    if layout_affected {
        tree.layout_dirty = true;
        if was_valid_pass {
            tree.last_style_triggered_relayout = true;
        }
    }

    tree.style_evals_total += u64(evals);
    tree.last_style_evals = evals;
    tree.last_style_token_copies = 0;
}

pub struct PaintPrepareReport {
    pub style_evals: i64,
    pub style_triggered_relayout: bool,
    pub did_layout: bool,
}

// Canonical unified paint-preparation entry point for ControlTree consumers:
//   1. Runs `update_styles_for_paint` FIRST (O(1) 0-eval/0-cache-hit when unchanged).
//      Any layout-affecting `ResolvedStyle` diff (`Layout` / `Full` via `zui_style.diff_resolved_style`)
//      automatically sets `tree.layout_dirty = true` and `tree.last_style_triggered_relayout = true`,
//      while `PaintOnly` diffs leave `tree.layout_dirty == false` (0 extra layout runs!).
//   2. If `tree.layout_dirty` is true (structural/prop mutations OR style-triggered relayout),
//      runs ONE single `layout_controls` pass reusing the freshly-stamped `resolved_style`s
//      with ZERO double style evaluations!
pub fn prepare_styles_and_layout_for_paint(
    tree: ControlTree~,
    env: zui_abi.LayoutEnv^,
    styles: zui_style.StyleRegistry~,
    theme: zui_style.Theme^,
    fonts: zui_text.FontRegistry~,
    provider: zui_text.UnicodeProvider^,
) -> PaintPrepareReport {
    update_styles_for_paint(tree, env, styles, theme);
    let style_evals = tree.last_style_evals;
    let style_triggered = tree.last_style_triggered_relayout;
    var did_layout = false;
    var layout_evals: i64 = 0;
    if tree.layout_dirty {
        layout_controls(tree, env, styles, theme, fonts, provider);
        layout_evals = tree.last_style_evals;
        did_layout = true;
    }
    let total_evals = style_evals + layout_evals;
    tree.last_style_evals = total_evals;
    tree.last_style_triggered_relayout = style_triggered;
    return PaintPrepareReport {
        style_evals: total_evals,
        style_triggered_relayout: style_triggered,
        did_layout: did_layout,
    };
}

fn should_clip_node(ktag: i32, style_tokens: [u8]^, rs: zui_style.ResolvedStyle) -> bool {
    // Split, Text, Button, Checkbox, TextInput, ListItem, and Popup clip their content to their own bounds.
    if ktag == 3 || ktag == 4 || ktag == 5 || ktag == 6 || ktag == 7 || ktag == 8 || ktag == 10 {
        return true;
    }
    // Col / Row clip when styled as a Panel or having a visible background or border.
    if ktag == 0 || ktag == 1 {
        let has_bg = rs.bg_color.a > 0.001f32;
        let has_border = rs.border_width > 0.0 && rs.border_color.a > 0.001f32;
        if has_bg || has_border || tokens_contain_word(style_tokens, "Panel") {
            return true;
        }
    }
    return false;
}

fn paint_node_recursive(
    tree: ControlTree^,
    node_idx: i64,
    paint_popups_only: bool,
    theme: zui_style.Theme^,
    draw_list: zui_2d.DrawList~,
) {
    if node_idx < 0 || node_idx >= tree.nodes.len() { return; }
    let n = tree.nodes.as_slice()[node_idx]^;
    if n.hidden { return; }

    let ktag = control_kind_tag(n.kind);
    let is_popup = (ktag == 10);
    if is_popup && !paint_popups_only {
        // Defer popups to top overlay pass
        return;
    }

    let r = n.rect;
    let rs = n.resolved_style;
    let pushed_clip = !r.is_empty() && should_clip_node(ktag, n.style_tokens.as_slice(), rs);

    if !r.is_empty() {
        // 1. Background fill (honors ResolvedStyle.bg_color from ZSS recipes: Act / Sec / TabAct / TabIdle)
        if rs.bg_color.a > 0.001f32 {
            draw_list.fill_rect(r, rs.radius, rs.bg_color);
        }

        // 2. Border (honors ResolvedStyle.border_width & border_color)
        if rs.border_width > 0.0 && rs.border_color.a > 0.001f32 {
            draw_list.stroke_rect(r, rs.radius, rs.border_width, rs.border_color);
        }

        if pushed_clip {
            draw_list.push_clip(r, rs.radius);
        }

        // 2b. Active tab indicator: crisp 3px bottom accent underline in `theme.main`
        // so active tabs (`TabAct` or `u.tab_btn(..., true, ...)`) are unmistakably distinct from action buttons.
        if ktag == 5 {
            let is_tab_act_style = n.is_active_tab
                || (rs.border_width >= 1.99
                    && zui_style.linear_rgba_approx_eq(rs.border_color, theme.main.default_shade(), 0.02));
            if is_tab_act_style {
                let ul_h = 3.0;
                let ul_inset = zui_abi.f64_min(2.0, r.w * 0.05);
                let ul_w = zui_abi.f64_max(0.0, r.w - ul_inset * 2.0);
                let ul_rect = zui_abi.RectF.new(r.x + ul_inset, r.bottom() - ul_h, ul_w, ul_h);
                draw_list.fill_rect(ul_rect, zui_abi.CornerRadiiF.all(1.5), theme.main.default_shade());
            }
        }

        // 3. Checkbox indicator box + checked fill
        if ktag == 6 {
            let box_sz = 16.0;
            let bx = r.x + rs.padding.left;
            let by = r.y + zui_abi.f64_max(0.0, (r.h - box_sz) * 0.5);
            let brect = zui_abi.RectF.new(bx, by, box_sz, box_sz);
            let bradii = zui_abi.CornerRadiiF.all(3.0);
            if n.checked {
                draw_list.fill_rect(brect, bradii, theme.main.default_shade());
                let inner_mark = zui_abi.RectF.new(bx + 4.0, by + 4.0, 8.0, 8.0);
                draw_list.fill_rect(inner_mark, zui_abi.CornerRadiiF.all(1.5), theme.accent_fg_color());
            } else {
                draw_list.fill_rect(brect, bradii, theme.fore.default_shade());
                draw_list.stroke_rect(brect, bradii, 1.5, theme.line.default_shade());
            }
        }

        // 4. Text selection highlight + logical shaped GlyphRun + caret bar
        //    (physical GlyphMasks are prepared centrally at target `surface_scale` via `prepare_draw_list_glyphs`!)
        let pidx = tree.find_paragraph_index(node_idx);
        if pidx >= 0 {
            let np = tree.paragraphs.as_slice()[pidx]^;
            let origin = np.origin;

            // Selection rects for TextInput
            if ktag == 7 && n.sel_start_byte != n.sel_end_byte {
                let srects = zui_text.selection_rects(np.layout^, n.sel_start_byte, n.sel_end_byte);
                var si: i64 = 0;
                let sel_c = theme.selected_bg_color();
                while si < srects.len() {
                    draw_list.fill_rect(srects.as_slice()[si].translate(origin.x, origin.y), zui_abi.CornerRadiiF.zero(), sel_c);
                    si += 1;
                }
            }

            let gs = np.layout.glyphs.as_slice();
            let text_col = if np.is_placeholder { theme.muted.default_shade() } else { rs.text_color };
            if gs.len() > 0 {
                draw_list.append_glyph_run(origin, gs, text_col);
            }

            if n.has_caret {
                draw_list.fill_rect(n.caret_rect, zui_abi.CornerRadiiF.zero(), theme.ink.default_shade());
            }
        }
    }

    // Recurse into children (strictly inside clip if `pushed_clip` is true!)
    let cs = n.children.as_slice();
    var ci: i64 = 0;
    while ci < cs.len() {
        paint_node_recursive(tree, cs[ci], false, theme, draw_list);
        ci += 1;
    }

    if pushed_clip {
        draw_list.pop_clip();
    }

    // 5. Outer focus ring painted AFTER pop_clip so the 1.5px outset ring is never cut off!
    if !r.is_empty() && n.focused {
        let ring_r = zui_abi.RectF.new(r.x - 1.5, r.y - 1.5, r.w + 3.0, r.h + 3.0);
        draw_list.stroke_rect(ring_r, rs.radius, 2.0, theme.main.hover_shade());
    }
}

// Shared physical-size glyph mask preparation for any logical `DrawList` at `surface_scale`
// (honoring both `surface_scale` and any nested `PushTransform` scaling ops).
pub fn prepare_draw_list_glyphs(
    dl: zui_2d.DrawList~,
    surface_scale: f64,
    fonts: zui_text.FontRegistry~,
    raster_cache: zui_text.GlyphRasterCache~,
) -> i64 {
    let demands = zui_2d.collect_glyph_raster_demands(dl.*^, surface_scale);
    if demands.len() == 0 {
        return 0;
    }
    let masks = zui_text.rasterize_glyph_demands(demands.as_slice(), fonts, raster_cache);
    dl.append_masks(masks.as_slice());
    return masks.len();
}

// Paint control tree in purely logical coordinates WITHOUT premature 1.0x glyph rasterization.
// Callers invoke `prepare_draw_list_glyphs(dl~, scale, fonts~, raster_cache~)` once after
// all scene/overlay ops are recorded into `dl`.
pub fn paint_controls_logical(
    tree: ControlTree^,
    styles: zui_style.StyleRegistry^,
    theme: zui_style.Theme^,
    draw_list: zui_2d.DrawList~,
) {
    let _ = styles;
    if tree.root_idx < 0 || tree.nodes.len() == 0 { return; }

    // Pass 1: main tree (excluding popups)
    paint_node_recursive(tree, tree.root_idx, false, theme, draw_list);

    // Pass 2: visible popups painted on top
    var i: i64 = 0;
    while i < tree.nodes.len() {
        let n = tree.nodes.as_slice()[i]^;
        if control_kind_tag(n.kind) == 10 && !n.hidden {
            paint_node_recursive(tree, i, true, theme, draw_list);
        }
        i += 1;
    }
}

// Emit real `zui_2d.DrawList` commands (fills, rounded borders, focus rings, selection highlights,
// AND real `zui_text` shaped Chinese/Latin `PlacedGlyph` + `GlyphMask` runs at 1.0x scale).
pub fn paint_controls(
    tree: ControlTree^,
    styles: zui_style.StyleRegistry^,
    theme: zui_style.Theme^,
    fonts: zui_text.FontRegistry~,
    raster_cache: zui_text.GlyphRasterCache~,
    draw_list: zui_2d.DrawList~,
) {
    paint_controls_logical(tree, styles, theme, draw_list);
    let _ = prepare_draw_list_glyphs(draw_list, 1.0, fonts, raster_cache);
}

fn control_kind_to_semantics_role(k: ControlKind) -> zui_host.SemanticsRole {
    k match {
        ControlKind.Col => { return zui_host.SemanticsRole.Panel; }
        ControlKind.Row => { return zui_host.SemanticsRole.Panel; }
        ControlKind.Stack => { return zui_host.SemanticsRole.Panel; }
        ControlKind.Split => { return zui_host.SemanticsRole.SplitPane; }
        ControlKind.Text => { return zui_host.SemanticsRole.Status; }
        ControlKind.Button => { return zui_host.SemanticsRole.Button; }
        ControlKind.Checkbox => { return zui_host.SemanticsRole.Checkbox; }
        ControlKind.TextInput => { return zui_host.SemanticsRole.TextInput; }
        ControlKind.ListItem => { return zui_host.SemanticsRole.ListItem; }
        ControlKind.Tabs => { return zui_host.SemanticsRole.TabList; }
        ControlKind.Popup => { return zui_host.SemanticsRole.Popup; }
        ControlKind.ConditionalSlot => { return zui_host.SemanticsRole.Panel; }
    };
}

fn control_action_mask(k: ControlKind, modal: bool) -> u32 {
    var mask: u32 = 0u32;
    let ktag = control_kind_tag(k);
    if ktag == 5 {
        mask = zui_host.act_click() | zui_host.act_focus();
    } else if ktag == 6 {
        mask = zui_host.act_click() | zui_host.act_toggle() | zui_host.act_focus();
    } else if ktag == 7 {
        mask = zui_host.act_focus() | zui_host.act_set_value();
    } else if ktag == 8 {
        mask = zui_host.act_click() | zui_host.act_focus() | zui_host.act_scroll_into_view();
    } else if ktag == 10 && modal {
        mask = zui_host.act_cancel();
    }
    return mask;
}

fn sync_semantics_recursive(tree: ControlTree^, node_idx: i64, a11y_tree: zui_host.SemanticsTree~) {
    if node_idx < 0 || node_idx >= tree.nodes.len() { return; }
    let n = tree.nodes.as_slice()[node_idx]^;
    // Hidden / paused subtrees (`show(false)` / `keep(false)`) are excluded from live a11y projection!
    if n.hidden { return; }

    let role = if node_idx == tree.root_idx {
        zui_host.SemanticsRole.Root
    } else {
        control_kind_to_semantics_role(n.kind)
    };

    var flags = zui_host.SemanticsFlags.default_flags();
    flags.enabled = !tree.is_effectively_disabled(node_idx);
    flags.focusable = n.focusable && flags.enabled;
    flags.focused = n.focused;
    flags.selected = n.selected;
    flags.checked = n.checked;
    flags.expanded = n.expanded;
    flags.password = n.password;
    flags.hidden = n.hidden;
    flags.modal = n.modal;
    flags.incomplete_content = n.incomplete_content;

    let name_slice = if n.a11y_name.len() > 0 { n.a11y_name.as_slice() } else { n.text.as_slice() };
    let val_slice = if control_kind_tag(n.kind) == 7 { n.text.as_slice() } else { "" };
    let mask = control_action_mask(n.kind, n.modal);

    var snode = zui_host.SemanticsNode.new(
        n.node_id,
        n.binding,
        role,
        name_slice,
        val_slice,
        flags,
        mask,
        n.parent_id,
    );
    snode.bounds = n.rect;
    snode.has_bounds = !n.rect.is_empty();
    snode.item_key = n.item_key;
    snode.instance_key = n.instance_key;

    a11y_tree.push_node(snode);

    let cs = n.children.as_slice();
    var ci: i64 = 0;
    while ci < cs.len() {
        sync_semantics_recursive(tree, cs[ci], a11y_tree);
        ci += 1;
    }
}

// Publish live `zui_host.SemanticsTree` with accurate roles, names, bounds, focus,
// `expanded`/`checked`/`selected`, and `BindingId`.
pub fn sync_semantics(tree: ControlTree^, a11y_tree: zui_host.SemanticsTree~) -> zui_host.SemanticsUpdateSummary {
    a11y_tree.clear_nodes();
    if tree.root_idx >= 0 && tree.nodes.len() > 0 {
        sync_semantics_recursive(tree, tree.root_idx, a11y_tree);
    }
    return a11y_tree.publish_snapshot();
}

// Live semantics sync callable independently of `layout_controls` whenever focus, text, or
// control states change (prevents a11y focus lag on shortcuts like Ctrl+F or in-place label updates).
pub fn sync_semantics_live(tree: ControlTree^, a11y_tree: zui_host.SemanticsTree~) -> zui_host.SemanticsUpdateSummary {
    return sync_semantics(tree, a11y_tree);
}

// ============================================================================
// SECTION 6: Declarative ZIT/ZSS Binding Engine (Workstream W1)
// Plain-ZIL single-declaration bindings, static fast path (0 subscriptions),
// typed continuous DynamicStyleParams (0 ZSS re-parse), controlled switch
// rejection rollback, minimal invalidation sync, and scope unmount revocation.
// ============================================================================

fn read_sig_as_i64(graph: zui_core.ReactiveGraph^, sig: zui_core.SigHandle) -> i64 {
    if !sig.is_valid() { return 0; }
    graph.get_sig_val(sig) match {
        .ok(v) => {
            v match {
                zui_core.SigVal.Bool(b) => { return if b { 1 } else { 0 }; }
                zui_core.SigVal.I64(n) => { return n; }
                zui_core.SigVal.F64(f) => { return i64(zui_abi.f64_round(f)); }
                zui_core.SigVal.Str(_) => { return 0; }
            };
        }
        .err(_) => { return 0; }
    };
}

fn read_sig_as_bool(graph: zui_core.ReactiveGraph^, sig: zui_core.SigHandle) -> bool {
    if !sig.is_valid() { return false; }
    graph.get_sig_val(sig) match {
        .ok(v) => {
            v match {
                zui_core.SigVal.Bool(b) => { return b; }
                zui_core.SigVal.I64(n) => { return n != 0; }
                zui_core.SigVal.F64(f) => { return f != 0.0; }
                zui_core.SigVal.Str(_) => { return false; }
            };
        }
        .err(_) => { return false; }
    };
}

fn read_sig_as_f64(graph: zui_core.ReactiveGraph^, sig: zui_core.SigHandle) -> f64 {
    if !sig.is_valid() { return 0.0; }
    graph.get_sig_val(sig) match {
        .ok(v) => {
            v match {
                zui_core.SigVal.F64(f) => { return f; }
                zui_core.SigVal.I64(n) => { return f64(n); }
                zui_core.SigVal.Bool(b) => { return if b { 1.0 } else { 0.0 }; }
                zui_core.SigVal.Str(_) => { return 0.0; }
            };
        }
        .err(_) => { return 0.0; }
    };
}

fn read_sig_rev(graph: zui_core.ReactiveGraph^, sig: zui_core.SigHandle) -> u64 {
    if !sig.is_valid() { return 0u64; }
    graph.sig_rev(sig) match {
        .ok(r) => { return r; }
        .err(_) => { return 0u64; }
    };
}

// Pack/unpack sRGB8 RGBA color into a single i64 signal value (0 means "no dynamic override").
pub fn pack_srgb8_i64(r: u8, g: u8, b: u8, a: u8) -> i64 {
    let ru = i64(r);
    let gu = i64(g);
    let bu = i64(b);
    let au = i64(a);
    return (ru * 16777216) + (gu * 65536) + (bu * 256) + au;
}

pub fn unpack_srgb8_i64(packed: i64) -> zui_abi.LinearRgba {
    if packed <= 0 {
        return zui_abi.LinearRgba.transparent();
    }
    let r = u8((packed / 16777216) % 256);
    let g = u8((packed / 65536) % 256);
    let b = u8((packed / 256) % 256);
    let a = u8(packed % 256);
    return zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(r, g, b, a));
}

// Approximate display width units (ASCII = 1, multi-byte/CJK = 2) to distinguish
// same-width text swaps (paint-only) from width-changing label updates (localized layout).
fn approx_text_display_units(s: [u8]^) -> i64 {
    var units: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        let b = s[i];
        if b < 128u8 {
            units += 1;
            i += 1;
        } else if (b & 224u8) == 192u8 {
            units += 1;
            i += 2;
        } else if (b & 240u8) == 224u8 {
            units += 2;
            i += 3;
        } else if (b & 248u8) == 240u8 {
            units += 2;
            i += 4;
        } else {
            i += 1;
        }
    }
    return units;
}

fn default_text_resolver(a: i64, b: i64) -> [u8]^ {
    let _ = a;
    let _ = b;
    return "";
}

pub enum TextSourceKind {
    SameAsLabel,
    Const,
    Derived2,
    SignalStr,
}

fn text_source_kind_tag(k: TextSourceKind) -> i32 {
    k match {
        TextSourceKind.SameAsLabel => { return 0; }
        TextSourceKind.Const => { return 1; }
        TextSourceKind.Derived2 => { return 2; }
        TextSourceKind.SignalStr => { return 3; }
    };
}

pub struct TextSource {
    pub kind: TextSourceKind,
    pub const_bytes: Vec<u8>,
    pub sig_a: zui_core.SigHandle,
    pub sig_b: zui_core.SigHandle,
    pub resolver: fn(i64, i64) -> [u8]^,
}

impl TextSource {
    pub fn same_as_label() -> TextSource {
        return TextSource {
            kind: TextSourceKind.SameAsLabel,
            const_bytes: Vec.new(),
            sig_a: zui_core.SigHandle.invalid(),
            sig_b: zui_core.SigHandle.invalid(),
            resolver: default_text_resolver,
        };
    }

    pub fn constant(s: [u8]^) -> TextSource {
        return TextSource {
            kind: TextSourceKind.Const,
            const_bytes: clone_bytes(s),
            sig_a: zui_core.SigHandle.invalid(),
            sig_b: zui_core.SigHandle.invalid(),
            resolver: default_text_resolver,
        };
    }

    pub fn derived1(sig: zui_core.SigHandle, resolver: fn(i64, i64) -> [u8]^) -> TextSource {
        return TextSource {
            kind: TextSourceKind.Derived2,
            const_bytes: Vec.new(),
            sig_a: sig,
            sig_b: zui_core.SigHandle.invalid(),
            resolver: resolver,
        };
    }

    pub fn derived2(
        sig_a: zui_core.SigHandle,
        sig_b: zui_core.SigHandle,
        resolver: fn(i64, i64) -> [u8]^,
    ) -> TextSource {
        return TextSource {
            kind: TextSourceKind.Derived2,
            const_bytes: Vec.new(),
            sig_a: sig_a,
            sig_b: sig_b,
            resolver: resolver,
        };
    }

    pub fn from_str_sig(sig: zui_core.SigHandle) -> TextSource {
        return TextSource {
            kind: TextSourceKind.SignalStr,
            const_bytes: Vec.new(),
            sig_a: sig,
            sig_b: zui_core.SigHandle.invalid(),
            resolver: default_text_resolver,
        };
    }

    pub fn is_same_as_label(self^) -> bool {
        return text_source_kind_tag(self.kind) == 0;
    }

    pub fn subscription_count(self^) -> i64 {
        let kt = text_source_kind_tag(self.kind);
        if kt == 0 || kt == 1 { return 0; }
        if kt == 3 { return if self.sig_a.is_valid() { 1 } else { 0 }; }
        var c: i64 = 0;
        if self.sig_a.is_valid() { c += 1; }
        if self.sig_b.is_valid() { c += 1; }
        return c;
    }

    pub fn resolve(self^, graph: zui_core.ReactiveGraph^) -> Vec<u8> {
        let kt = text_source_kind_tag(self.kind);
        if kt == 1 {
            return clone_bytes(self.const_bytes.as_slice());
        }
        if kt == 2 {
            let va = read_sig_as_i64(graph, self.sig_a);
            let vb = read_sig_as_i64(graph, self.sig_b);
            let rfn = self.resolver;
            return clone_bytes(rfn(va, vb));
        }
        if kt == 3 {
            if !self.sig_a.is_valid() { return Vec.new(); }
            graph.get_str(self.sig_a) match {
                .ok(s) => { return clone_bytes(string.as_bytes(s^)); }
                .err(_) => { return Vec.new(); }
            };
        }
        return Vec.new();
    }
}

fn resolve_semantic_source(sem_src: TextSource^, label_bytes: [u8]^, graph: zui_core.ReactiveGraph^) -> Vec<u8> {
    if sem_src.is_same_as_label() {
        return clone_bytes(label_bytes);
    }
    return sem_src.resolve(graph);
}

pub enum BoolSourceKind {
    Const,
    Signal,
}

fn bool_source_kind_tag(k: BoolSourceKind) -> i32 {
    k match {
        BoolSourceKind.Const => { return 0; }
        BoolSourceKind.Signal => { return 1; }
    };
}

pub struct BoolSource {
    pub kind: BoolSourceKind,
    pub const_val: bool,
    pub sig: zui_core.SigHandle,
}

impl BoolSource {
    pub fn constant(v: bool) -> BoolSource {
        return BoolSource {
            kind: BoolSourceKind.Const,
            const_val: v,
            sig: zui_core.SigHandle.invalid(),
        };
    }

    pub fn signal(sig: zui_core.SigHandle) -> BoolSource {
        return BoolSource {
            kind: BoolSourceKind.Signal,
            const_val: false,
            sig: sig,
        };
    }

    pub fn subscription_count(self^) -> i64 {
        if bool_source_kind_tag(self.kind) == 1 && self.sig.is_valid() {
            return 1;
        }
        return 0;
    }

    pub fn resolve(self^, graph: zui_core.ReactiveGraph^) -> bool {
        if bool_source_kind_tag(self.kind) == 1 {
            return read_sig_as_bool(graph, self.sig);
        }
        return self.const_val;
    }
}

pub enum ControlledValueKind {
    Uncontrolled,
    Controlled,
}

fn controlled_value_kind_tag(k: ControlledValueKind) -> i32 {
    k match {
        ControlledValueKind.Uncontrolled => { return 0; }
        ControlledValueKind.Controlled => { return 1; }
    };
}

pub struct ControlledValue {
    pub kind: ControlledValueKind,
    pub initial: bool,
    pub source_sig: zui_core.SigHandle,
    pub on_toggle_action: u32,
}

impl ControlledValue {
    pub fn uncontrolled(initial: bool, on_toggle_action: u32) -> ControlledValue {
        return ControlledValue {
            kind: ControlledValueKind.Uncontrolled,
            initial: initial,
            source_sig: zui_core.SigHandle.invalid(),
            on_toggle_action: on_toggle_action,
        };
    }

    pub fn controlled(source_sig: zui_core.SigHandle, on_toggle_action: u32) -> ControlledValue {
        return ControlledValue {
            kind: ControlledValueKind.Controlled,
            initial: false,
            source_sig: source_sig,
            on_toggle_action: on_toggle_action,
        };
    }

    pub fn is_controlled(self^) -> bool {
        return controlled_value_kind_tag(self.kind) == 1;
    }

    pub fn subscription_count(self^) -> i64 {
        if self.is_controlled() && self.source_sig.is_valid() {
            return 1;
        }
        return 0;
    }

    pub fn resolve(self^, graph: zui_core.ReactiveGraph^) -> bool {
        if self.is_controlled() {
            return read_sig_as_bool(graph, self.source_sig);
        }
        return self.initial;
    }
}

// Single ZSS rule + optional typed reactive continuous parameters (width/height/bg/fg/opacity).
// Changing any of these signals updates ONLY `ControlNode.dynamic_style` with ZERO ZSS string re-parsing!
pub struct ZssBinding {
    pub base_params: zui_style.DynamicStyleParams,
    pub width_sig: zui_core.SigHandle,
    pub height_sig: zui_core.SigHandle,
    pub bg_rgba_sig: zui_core.SigHandle,
    pub fg_rgba_sig: zui_core.SigHandle,
    pub opacity_sig: zui_core.SigHandle,
}

impl ZssBinding {
    pub fn none() -> ZssBinding {
        return ZssBinding {
            base_params: zui_style.DynamicStyleParams.none(),
            width_sig: zui_core.SigHandle.invalid(),
            height_sig: zui_core.SigHandle.invalid(),
            bg_rgba_sig: zui_core.SigHandle.invalid(),
            fg_rgba_sig: zui_core.SigHandle.invalid(),
            opacity_sig: zui_core.SigHandle.invalid(),
        };
    }

    pub fn static_params(params: zui_style.DynamicStyleParams) -> ZssBinding {
        return ZssBinding {
            base_params: params,
            width_sig: zui_core.SigHandle.invalid(),
            height_sig: zui_core.SigHandle.invalid(),
            bg_rgba_sig: zui_core.SigHandle.invalid(),
            fg_rgba_sig: zui_core.SigHandle.invalid(),
            opacity_sig: zui_core.SigHandle.invalid(),
        };
    }

    pub fn with_size_sigs(
        base: zui_style.DynamicStyleParams,
        width_sig: zui_core.SigHandle,
        height_sig: zui_core.SigHandle,
    ) -> ZssBinding {
        return ZssBinding {
            base_params: base,
            width_sig: width_sig,
            height_sig: height_sig,
            bg_rgba_sig: zui_core.SigHandle.invalid(),
            fg_rgba_sig: zui_core.SigHandle.invalid(),
            opacity_sig: zui_core.SigHandle.invalid(),
        };
    }

    pub fn with_color_sigs(
        base: zui_style.DynamicStyleParams,
        bg_rgba_sig: zui_core.SigHandle,
        fg_rgba_sig: zui_core.SigHandle,
        opacity_sig: zui_core.SigHandle,
    ) -> ZssBinding {
        return ZssBinding {
            base_params: base,
            width_sig: zui_core.SigHandle.invalid(),
            height_sig: zui_core.SigHandle.invalid(),
            bg_rgba_sig: bg_rgba_sig,
            fg_rgba_sig: fg_rgba_sig,
            opacity_sig: opacity_sig,
        };
    }

    pub fn subscription_count(self^) -> i64 {
        var c: i64 = 0;
        if self.width_sig.is_valid() { c += 1; }
        if self.height_sig.is_valid() { c += 1; }
        if self.bg_rgba_sig.is_valid() { c += 1; }
        if self.fg_rgba_sig.is_valid() { c += 1; }
        if self.opacity_sig.is_valid() { c += 1; }
        return c;
    }

    pub fn resolve(self^, graph: zui_core.ReactiveGraph^) -> zui_style.DynamicStyleParams {
        var out = self.base_params;
        if self.width_sig.is_valid() {
            out.has_width = true;
            out.width = read_sig_as_f64(graph, self.width_sig);
        }
        if self.height_sig.is_valid() {
            out.has_height = true;
            out.height = read_sig_as_f64(graph, self.height_sig);
        }
        if self.bg_rgba_sig.is_valid() {
            let packed = read_sig_as_i64(graph, self.bg_rgba_sig);
            if packed > 0 {
                out.has_bg_override = true;
                out.bg_override = unpack_srgb8_i64(packed);
            } else {
                out.has_bg_override = false;
            }
        }
        if self.fg_rgba_sig.is_valid() {
            let packed = read_sig_as_i64(graph, self.fg_rgba_sig);
            if packed > 0 {
                out.has_fg_override = true;
                out.fg_override = unpack_srgb8_i64(packed);
            } else {
                out.has_fg_override = false;
            }
        }
        if self.opacity_sig.is_valid() {
            out.has_opacity = true;
            out.opacity = f32(zui_abi.f64_clamp(read_sig_as_f64(graph, self.opacity_sig), 0.0, 1.0));
        }
        return out;
    }
}

pub struct NodeBinding {
    pub active: bool,
    pub scope: zui_core.ScopeHandle,
    pub node_id: u64,
    pub node_slot: i64,
    pub action_id: u32,
    pub text_src: TextSource,
    pub semantic_src: TextSource,
    pub disabled_src: BoolSource,
    pub is_switch: bool,
    pub value_binding: ControlledValue,
    pub zss_binding: ZssBinding,
    pub subscription_count: i64,
    pub last_text_a_rev: u64,
    pub last_text_b_rev: u64,
    pub last_sem_a_rev: u64,
    pub last_sem_b_rev: u64,
    pub last_dis_rev: u64,
    pub last_val_rev: u64,
    pub last_confirmed_checked: bool,
    pub last_w_rev: u64,
    pub last_h_rev: u64,
    pub last_bg_rev: u64,
    pub last_fg_rev: u64,
    pub last_op_rev: u64,
}

pub struct SignalBindingBucket {
    pub sig: zui_core.SigHandle,
    pub last_rev: u64,
    pub binding_indices: Vec<i64>,
    pub next_same_slot: i64,
}

pub struct DeclarativeBinder {
    pub bindings: Vec<NodeBinding>,
    pub signal_buckets: Vec<SignalBindingBucket>,
    pub sig_slot_to_bucket: Vec<i64>,
    pub dirty_bucket_queue: Vec<i64>,
    pub dirty_bucket_marks: Vec<u64>,
    pub dirty_bucket_epoch: u64,
    pub controlled_switch_bindings: Vec<i64>,
    pub dirty_switch_queue: Vec<i64>,
    pub visit_marks: Vec<u64>,
    pub visit_epoch: u64,
    pub binding_subscriptions: i64,
    pub live_binding_count: i64,
    pub last_theme_rev: u64,
    pub last_theme_obj_rev: u64,
    pub theme_rev_initialized: bool,
    // Automatic ReactiveGraph dirty-log cursor tracking (W1)
    pub has_initial_sync: bool,
    pub last_synced_graph_cursor: u64,
    pub last_synced_graph_tag: zui_abi.StoreTag,
    pub last_synced_theme_id: u64,
    pub bindings_dirty: bool,
}

impl DeclarativeBinder {
    pub fn new() -> DeclarativeBinder {
        return DeclarativeBinder {
            bindings: Vec.new(),
            signal_buckets: Vec.new(),
            sig_slot_to_bucket: Vec.new(),
            dirty_bucket_queue: Vec.new(),
            dirty_bucket_marks: Vec.new(),
            dirty_bucket_epoch: 1u64,
            controlled_switch_bindings: Vec.new(),
            dirty_switch_queue: Vec.new(),
            visit_marks: Vec.new(),
            visit_epoch: 0u64,
            binding_subscriptions: 0,
            live_binding_count: 0,
            last_theme_rev: 0u64,
            last_theme_obj_rev: 0u64,
            theme_rev_initialized: false,
            has_initial_sync: false,
            last_synced_graph_cursor: 0u64,
            last_synced_graph_tag: zui_abi.StoreTag.invalid(),
            last_synced_theme_id: 0u64,
            bindings_dirty: false,
        };
    }

    pub fn active_binding_count(self^) -> i64 {
        return self.live_binding_count;
    }

    pub fn deactivate_binding(self~, bi: i64) -> bool {
        if bi < 0 || bi >= self.bindings.len() { return false; }
        if !self.bindings.as_slice()[bi].active { return false; }
        let sc = self.bindings.as_slice()[bi].subscription_count;
        self.bindings.as_mut_slice()[bi].active = false;
        self.bindings.as_mut_slice()[bi].subscription_count = 0;
        self.binding_subscriptions -= sc;
        if self.binding_subscriptions < 0 {
            self.binding_subscriptions = 0;
        }
        if self.live_binding_count > 0 {
            self.live_binding_count -= 1;
        }
        return true;
    }

    pub fn reset(self~) {
        self.bindings.clear();
        self.signal_buckets.clear();
        self.sig_slot_to_bucket.clear();
        self.dirty_bucket_queue.clear();
        self.dirty_bucket_marks.clear();
        self.dirty_bucket_epoch = 1u64;
        self.controlled_switch_bindings.clear();
        self.dirty_switch_queue.clear();
        self.visit_marks.clear();
        self.visit_epoch = 0u64;
        self.binding_subscriptions = 0;
        self.live_binding_count = 0;
        self.last_theme_rev = 0u64;
        self.last_theme_obj_rev = 0u64;
        self.theme_rev_initialized = false;
        self.has_initial_sync = false;
        self.last_synced_graph_cursor = 0u64;
        self.last_synced_graph_tag = zui_abi.StoreTag.invalid();
        self.last_synced_theme_id = 0u64;
        self.bindings_dirty = false;
    }

    // Strict O(1) lookup on BOTH hits and unsubscribed misses via dense slot index + same-slot chain.
    // Never falls back to an O(B) scan over `signal_buckets`!
    fn find_bucket_for_sig(self^, sig: zui_core.SigHandle) -> i64 {
        if !sig.is_valid() { return -1; }
        let slot = i64(sig.handle.slot);
        if slot < 0 || slot >= self.sig_slot_to_bucket.len() {
            return -1;
        }
        var bk = self.sig_slot_to_bucket.as_slice()[slot];
        while bk >= 0 && bk < self.signal_buckets.len() {
            if self.signal_buckets.as_slice()[bk].sig.eq(sig) {
                return bk;
            }
            bk = self.signal_buckets.as_slice()[bk].next_same_slot;
        }
        return -1;
    }

    // Deliver an explicit dirty-signal hint in O(1) so incremental sync checks ONLY
    // the mutated signal bucket(s) instead of polling all buckets!
    pub fn mark_signal_dirty(self~, sig: zui_core.SigHandle) {
        let bk = self.find_bucket_for_sig(sig);
        if bk < 0 { return; }
        if self.signal_buckets.as_slice()[bk].binding_indices.len() == 0 {
            return;
        }
        if self.dirty_bucket_marks.as_slice()[bk] != self.dirty_bucket_epoch {
            self.dirty_bucket_marks.as_mut_slice()[bk] = self.dirty_bucket_epoch;
            self.dirty_bucket_queue.push(bk);
        }
    }

    // Deliver an explicit dirty controlled-switch hint for tentative local divergence checks.
    pub fn mark_controlled_switch_dirty(self~, binding_idx: i64) {
        if binding_idx < 0 || binding_idx >= self.bindings.len() { return; }
        if !self.bindings.as_slice()[binding_idx].active { return; }
        var i: i64 = 0;
        while i < self.dirty_switch_queue.len() {
            if self.dirty_switch_queue.as_slice()[i] == binding_idx { return; }
            i += 1;
        }
        self.dirty_switch_queue.push(binding_idx);
    }

    pub fn mark_controlled_switch_dirty_by_node_id(self~, node_id: u64) {
        if node_id == 0u64 { return; }
        var i: i64 = 0;
        let n = self.controlled_switch_bindings.len();
        while i < n {
            let bi = self.controlled_switch_bindings.as_slice()[i];
            if bi >= 0 && bi < self.bindings.len()
                && self.bindings.as_slice()[bi].active
                && self.bindings.as_slice()[bi].node_id == node_id
            {
                self.mark_controlled_switch_dirty(bi);
                return;
            }
            i += 1;
        }
    }

    pub fn clear_dirty_hints(self~) {
        self.dirty_bucket_queue.clear();
        self.dirty_switch_queue.clear();
        self.dirty_bucket_epoch += 1u64;
    }

    fn subscribe_signal_to_binding(self~, graph: zui_core.ReactiveGraph^, sig: zui_core.SigHandle, bi: i64) {
        if !sig.is_valid() { return; }
        let existing = self.find_bucket_for_sig(sig);
        if existing >= 0 {
            // Avoid duplicate binding index in the same signal bucket
            let bs = self.signal_buckets.as_slice()[existing].binding_indices.as_slice();
            var j: i64 = 0;
            while j < bs.len() {
                if bs[j] == bi { return; }
                j += 1;
            }
            self.signal_buckets.as_mut_slice()[existing].binding_indices.push(bi);
            return;
        }
        var idxs: Vec<i64> = Vec.new();
        idxs.push(bi);
        let new_bk = self.signal_buckets.len();
        let slot = i64(sig.handle.slot);
        var prev_head: i64 = -1;
        if slot >= 0 {
            while self.sig_slot_to_bucket.len() <= slot {
                self.sig_slot_to_bucket.push(-1);
            }
            prev_head = self.sig_slot_to_bucket.as_slice()[slot];
            self.sig_slot_to_bucket.as_mut_slice()[slot] = new_bk;
        }
        self.signal_buckets.push(SignalBindingBucket {
            sig: sig,
            last_rev: read_sig_rev(graph, sig),
            binding_indices: idxs,
            next_same_slot: prev_head,
        });
        self.dirty_bucket_marks.push(0u64);
    }

    pub fn register_binding(
        self~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        node_id: u64,
        node_slot: i64,
        action_id: u32,
        text_src: TextSource,
        semantic_src: TextSource,
        disabled_src: BoolSource,
        is_switch: bool,
        value_binding: ControlledValue,
        zss_binding: ZssBinding,
        init_checked: bool,
    ) {
        let subs = text_src.subscription_count()
            + semantic_src.subscription_count()
            + disabled_src.subscription_count()
            + value_binding.subscription_count()
            + zss_binding.subscription_count();

        // Static Fast Path: constant text, constant disabled, constant style, uncontrolled -> ZERO subscriptions!
        if subs == 0 && !(is_switch && value_binding.is_controlled()) {
            return;
        }

        let ta_sig = text_src.sig_a;
        let tb_sig = text_src.sig_b;
        let sa_sig = semantic_src.sig_a;
        let sb_sig = semantic_src.sig_b;
        let dis_sig = disabled_src.sig;
        let val_sig = value_binding.source_sig;
        let w_sig = zss_binding.width_sig;
        let h_sig = zss_binding.height_sig;
        let bg_sig = zss_binding.bg_rgba_sig;
        let fg_sig = zss_binding.fg_rgba_sig;
        let op_sig = zss_binding.opacity_sig;

        let ta_rev = read_sig_rev(graph, ta_sig);
        let tb_rev = read_sig_rev(graph, tb_sig);
        let sa_rev = read_sig_rev(graph, sa_sig);
        let sb_rev = read_sig_rev(graph, sb_sig);
        let dis_rev = read_sig_rev(graph, dis_sig);
        let val_rev = read_sig_rev(graph, val_sig);
        let w_rev = read_sig_rev(graph, w_sig);
        let h_rev = read_sig_rev(graph, h_sig);
        let bg_rev = read_sig_rev(graph, bg_sig);
        let fg_rev = read_sig_rev(graph, fg_sig);
        let op_rev = read_sig_rev(graph, op_sig);
        let is_ctrl_sw = is_switch && value_binding.is_controlled();

        let bi = self.bindings.len();
        self.binding_subscriptions += subs;
        self.live_binding_count += 1;
        self.bindings.push(NodeBinding {
            active: true,
            scope: scope,
            node_id: node_id,
            node_slot: node_slot,
            action_id: action_id,
            text_src: text_src,
            semantic_src: semantic_src,
            disabled_src: disabled_src,
            is_switch: is_switch,
            value_binding: value_binding,
            zss_binding: zss_binding,
            subscription_count: subs,
            last_text_a_rev: ta_rev,
            last_text_b_rev: tb_rev,
            last_sem_a_rev: sa_rev,
            last_sem_b_rev: sb_rev,
            last_dis_rev: dis_rev,
            last_val_rev: val_rev,
            last_confirmed_checked: init_checked,
            last_w_rev: w_rev,
            last_h_rev: h_rev,
            last_bg_rev: bg_rev,
            last_fg_rev: fg_rev,
            last_op_rev: op_rev,
        });
        self.visit_marks.push(0u64);

        // Populate reverse signal -> binding adjacency index for O(dirty_readers) sync!
        self.subscribe_signal_to_binding(graph, ta_sig, bi);
        self.subscribe_signal_to_binding(graph, tb_sig, bi);
        self.subscribe_signal_to_binding(graph, sa_sig, bi);
        self.subscribe_signal_to_binding(graph, sb_sig, bi);
        self.subscribe_signal_to_binding(graph, dis_sig, bi);
        self.subscribe_signal_to_binding(graph, val_sig, bi);
        self.subscribe_signal_to_binding(graph, w_sig, bi);
        self.subscribe_signal_to_binding(graph, h_sig, bi);
        self.subscribe_signal_to_binding(graph, bg_sig, bi);
        self.subscribe_signal_to_binding(graph, fg_sig, bi);
        self.subscribe_signal_to_binding(graph, op_sig, bi);
        if is_ctrl_sw {
            self.controlled_switch_bindings.push(bi);
        }
    }

    pub fn prune_inactive_buckets(self~) {
        var s: i64 = 0;
        while s < self.sig_slot_to_bucket.len() {
            self.sig_slot_to_bucket.as_mut_slice()[s] = -1;
            s += 1;
        }
        let bcount = self.signal_buckets.len();
        var i: i64 = 0;
        while i < bcount {
            var kept: Vec<i64> = Vec.new();
            let bs = self.signal_buckets.as_slice()[i].binding_indices.as_slice();
            var j: i64 = 0;
            while j < bs.len() {
                let bi = bs[j];
                if bi >= 0 && bi < self.bindings.len() && self.bindings.as_slice()[bi].active {
                    kept.push(bi);
                }
                j += 1;
            }
            let has_live = kept.len() > 0;
            self.signal_buckets.as_mut_slice()[i].binding_indices = kept;
            if has_live {
                let slot = i64(self.signal_buckets.as_slice()[i].sig.handle.slot);
                if slot >= 0 {
                    while self.sig_slot_to_bucket.len() <= slot {
                        self.sig_slot_to_bucket.push(-1);
                    }
                    let prev_head = self.sig_slot_to_bucket.as_slice()[slot];
                    self.signal_buckets.as_mut_slice()[i].next_same_slot = prev_head;
                    self.sig_slot_to_bucket.as_mut_slice()[slot] = i;
                } else {
                    self.signal_buckets.as_mut_slice()[i].next_same_slot = -1;
                }
            } else {
                self.signal_buckets.as_mut_slice()[i].next_same_slot = -1;
            }
            i += 1;
        }
        var kept_sw: Vec<i64> = Vec.new();
        var k: i64 = 0;
        while k < self.controlled_switch_bindings.len() {
            let bi = self.controlled_switch_bindings.as_slice()[k];
            if bi >= 0 && bi < self.bindings.len() && self.bindings.as_slice()[bi].active {
                kept_sw.push(bi);
            }
            k += 1;
        }
        self.controlled_switch_bindings = kept_sw;

        var kept_dirty_sw: Vec<i64> = Vec.new();
        var d: i64 = 0;
        while d < self.dirty_switch_queue.len() {
            let bi = self.dirty_switch_queue.as_slice()[d];
            if bi >= 0 && bi < self.bindings.len() && self.bindings.as_slice()[bi].active {
                kept_dirty_sw.push(bi);
            }
            d += 1;
        }
        self.dirty_switch_queue = kept_dirty_sw;
    }
}

pub struct BindingSyncReport {
    pub buckets_scanned: i64,
    pub controlled_switches_scanned: i64,
    pub bindings_scanned: i64,
    pub bindings_visited: i64,
    pub bindings_evaluated: i64,
    pub dirty_signals_count: i64,
    pub total_registered_bindings: i64,
    pub used_incremental_dirty_path: bool,
    pub linear_node_scans: i64,
    pub paint_only_updates: i64,
    pub paint_updates: i64,
    pub layout_updates: i64,
    pub semantics_updates: i64,
    pub zss_reparses: i64,
    pub needs_paint: bool,
    pub needs_layout: bool,
    pub needs_tree_rebuild: bool,
    pub text_changed_node_ids: Vec<u64>,
    pub size_changed_node_ids: Vec<u64>,
}

impl BindingSyncReport {
    pub fn empty() -> BindingSyncReport {
        return BindingSyncReport {
            buckets_scanned: 0,
            controlled_switches_scanned: 0,
            bindings_scanned: 0,
            bindings_visited: 0,
            bindings_evaluated: 0,
            dirty_signals_count: 0,
            total_registered_bindings: 0,
            used_incremental_dirty_path: false,
            linear_node_scans: 0,
            paint_only_updates: 0,
            paint_updates: 0,
            layout_updates: 0,
            semantics_updates: 0,
            zss_reparses: 0,
            needs_paint: false,
            needs_layout: false,
            needs_tree_rebuild: false,
            text_changed_node_ids: Vec.new(),
            size_changed_node_ids: Vec.new(),
        };
    }
}

// O(1) verified direct node-slot lookup with fallback ONLY if `tree.nodes` was compacted/reordered.
fn resolve_binding_node_slot(tree: ControlTree~, bi: i64, linear_scans: i64~) -> i64 {
    let nid = tree.binder.bindings.as_slice()[bi].node_id;
    let cached = tree.binder.bindings.as_slice()[bi].node_slot;
    if cached >= 0 && cached < tree.nodes.len() && tree.nodes.as_slice()[cached].node_id == nid {
        return cached;
    }
    linear_scans.* += 1;
    let found = tree.find_index_by_node_id(nid);
    tree.binder.bindings.as_mut_slice()[bi].node_slot = found;
    if found < 0 {
        let _ = tree.binder.deactivate_binding(bi);
    }
    return found;
}

// Single-declaration button mounted directly under `parent_id` on an existing `ControlTree`.
// Caller declares label, semantic name, disabled state, ZSS rule, typed style params, and single action ONCE!
pub fn declare_bound_button(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: TextSource,
    semantic_src: TextSource,
    disabled_src: BoolSource,
    zss_rule: [u8]^,
    typed_params: ZssBinding,
    action_id: u32,
) -> u64 {
    let init_text = text_src.resolve(graph);
    let init_sem = resolve_semantic_source(semantic_src^, init_text.as_slice(), graph);
    let init_dis = disabled_src.resolve(graph);
    let init_dyn = typed_params.resolve(graph);

    let nid = tree.mount_child_node(
        scope,
        parent_id,
        ControlKind.Button,
        zss_rule,
        init_dyn,
        init_text.as_slice(),
        init_sem.as_slice(),
        init_dis,
        false,
        false,
        action_id,
        true,
    );
    if nid == 0u64 { return 0u64; }
    let nslot = tree.nodes.len() - 1;

    tree.binder.register_binding(
        graph,
        scope,
        nid,
        nslot,
        action_id,
        text_src,
        semantic_src,
        disabled_src,
        false,
        ControlledValue.uncontrolled(false, action_id),
        typed_params,
        false,
    );
    return nid;
}

// Single-declaration controlled/uncontrolled switch mounted directly under `parent_id` on `ControlTree`.
pub fn declare_controlled_switch(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: TextSource,
    semantic_src: TextSource,
    value_binding: ControlledValue,
    disabled_src: BoolSource,
    zss_rule: [u8]^,
    typed_params: ZssBinding,
) -> u64 {
    let init_text = text_src.resolve(graph);
    let init_sem = resolve_semantic_source(semantic_src^, init_text.as_slice(), graph);
    let init_dis = disabled_src.resolve(graph);
    let init_checked = value_binding.resolve(graph);
    let init_dyn = typed_params.resolve(graph);
    let act_id = value_binding.on_toggle_action;
    let is_ctrl = value_binding.is_controlled();

    let nid = tree.mount_child_node(
        scope,
        parent_id,
        ControlKind.Checkbox,
        zss_rule,
        init_dyn,
        init_text.as_slice(),
        init_sem.as_slice(),
        init_dis,
        init_checked,
        is_ctrl,
        act_id,
        true,
    );
    if nid == 0u64 { return 0u64; }
    let nslot = tree.nodes.len() - 1;

    tree.binder.register_binding(
        graph,
        scope,
        nid,
        nslot,
        act_id,
        text_src,
        semantic_src,
        disabled_src,
        true,
        value_binding,
        typed_params,
        init_checked,
    );
    return nid;
}

// Single-declaration bound text/bar node mounted directly under `parent_id` on `ControlTree`.
pub fn declare_bound_text(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: TextSource,
    zss_rule: [u8]^,
    typed_params: ZssBinding,
) -> u64 {
    let init_text = text_src.resolve(graph);
    let init_dyn = typed_params.resolve(graph);

    let nid = tree.mount_child_node(
        scope,
        parent_id,
        ControlKind.Text,
        zss_rule,
        init_dyn,
        init_text.as_slice(),
        init_text.as_slice(),
        false,
        false,
        false,
        0u32,
        false,
    );
    if nid == 0u64 { return 0u64; }
    let nslot = tree.nodes.len() - 1;

    tree.binder.register_binding(
        graph,
        scope,
        nid,
        nslot,
        0u32,
        text_src,
        TextSource.same_as_label(),
        BoolSource.constant(false),
        false,
        ControlledValue.uncontrolled(false, 0u32),
        typed_params,
        false,
    );
    return nid;
}

// Single-declaration editable TextInput node mounted directly under `parent_id` on `ControlTree`.
pub fn declare_bound_text_input(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: TextSource,
    semantic_src: TextSource,
    placeholder_utf8: [u8]^,
    disabled_src: BoolSource,
    zss_rule: [u8]^,
    typed_params: ZssBinding,
    action_id: u32,
) -> u64 {
    let init_text = text_src.resolve(graph);
    let init_sem = resolve_semantic_source(semantic_src^, init_text.as_slice(), graph);
    let init_dis = disabled_src.resolve(graph);
    let init_dyn = typed_params.resolve(graph);

    let nid = tree.mount_child_node(
        scope,
        parent_id,
        ControlKind.TextInput,
        zss_rule,
        init_dyn,
        init_text.as_slice(),
        init_sem.as_slice(),
        init_dis,
        false,
        false,
        action_id,
        true,
    );
    if nid == 0u64 { return 0u64; }
    let nslot = tree.nodes.len() - 1;
    tree.nodes.as_mut_slice()[nslot].placeholder = clone_bytes(placeholder_utf8);
    tree.nodes.as_mut_slice()[nslot].sel_start_byte = init_text.len();
    tree.nodes.as_mut_slice()[nslot].sel_end_byte = init_text.len();

    tree.binder.register_binding(
        graph,
        scope,
        nid,
        nslot,
        action_id,
        text_src,
        semantic_src,
        disabled_src,
        false,
        ControlledValue.uncontrolled(false, action_id),
        typed_params,
        false,
    );
    return nid;
}

fn update_theme_sync_state(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
    report: BindingSyncReport~,
) -> bool {
    let cur_theme_rev = read_sig_rev(graph, theme_sig);
    if !tree.binder.theme_rev_initialized {
        tree.binder.last_theme_rev = cur_theme_rev;
        tree.binder.last_theme_obj_rev = active_theme.rev;
        tree.binder.last_synced_theme_id = active_theme.id;
        tree.binder.theme_rev_initialized = true;
        return false;
    }
    let sig_changed = theme_sig.is_valid() && cur_theme_rev != tree.binder.last_theme_rev;
    let obj_changed = active_theme.rev != tree.binder.last_theme_obj_rev
        || active_theme.id != tree.binder.last_synced_theme_id;
    if sig_changed || obj_changed {
        tree.binder.last_theme_rev = cur_theme_rev;
        tree.binder.last_theme_obj_rev = active_theme.rev;
        tree.binder.last_synced_theme_id = active_theme.id;
        report.paint_only_updates += 1;
        report.paint_updates += 1;
        report.needs_paint = true;
        return true;
    }
    return false;
}

fn collect_bucket_dirty_bindings(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    bk: i64,
    epoch: u64,
    dirty_bindings: Vec<i64>~,
    report: BindingSyncReport~,
) -> bool {
    if bk < 0 || bk >= tree.binder.signal_buckets.len() { return false; }
    if tree.binder.signal_buckets.as_slice()[bk].binding_indices.len() == 0 {
        return false;
    }
    report.buckets_scanned += 1;
    let sig = tree.binder.signal_buckets.as_slice()[bk].sig;
    let cur_rev = read_sig_rev(graph, sig);
    if cur_rev != tree.binder.signal_buckets.as_slice()[bk].last_rev {
        tree.binder.signal_buckets.as_mut_slice()[bk].last_rev = cur_rev;
        let b_len = tree.binder.signal_buckets.as_slice()[bk].binding_indices.len();
        var rj: i64 = 0;
        while rj < b_len {
            let bi = tree.binder.signal_buckets.as_slice()[bk].binding_indices.as_slice()[rj];
            if bi >= 0
                && bi < tree.binder.bindings.len()
                && tree.binder.bindings.as_slice()[bi].active
                && tree.binder.visit_marks.as_slice()[bi] != epoch
            {
                tree.binder.visit_marks.as_mut_slice()[bi] = epoch;
                dirty_bindings.push(bi);
            }
            rj += 1;
        }
        return true;
    }
    return false;
}

fn collect_switch_dirty_binding(
    tree: ControlTree~,
    bi: i64,
    epoch: u64,
    dirty_bindings: Vec<i64>~,
    report: BindingSyncReport~,
) {
    report.controlled_switches_scanned += 1;
    if bi >= 0
        && bi < tree.binder.bindings.len()
        && tree.binder.bindings.as_slice()[bi].active
        && tree.binder.visit_marks.as_slice()[bi] != epoch
    {
        let nidx = resolve_binding_node_slot(tree, bi, report.linear_node_scans~);
        if nidx >= 0
            && tree.nodes.as_slice()[nidx].checked != tree.binder.bindings.as_slice()[bi].last_confirmed_checked
        {
            tree.binder.visit_marks.as_mut_slice()[bi] = epoch;
            dirty_bindings.push(bi);
        } else {
            report.bindings_scanned += 1;
        }
    }
}

fn evaluate_dirty_bindings(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    dirty_bindings: [i64]^,
    report: BindingSyncReport~,
) {
    let dcount = dirty_bindings.len();
    report.bindings_visited = dcount;
    report.bindings_scanned += dcount;
    var di: i64 = 0;
    while di < dcount {
        let i = dirty_bindings[di];
        if !tree.binder.bindings.as_slice()[i].active {
            di += 1;
            continue;
        }

        let nid = tree.binder.bindings.as_slice()[i].node_id;
        let nidx = resolve_binding_node_slot(tree, i, report.linear_node_scans~);
        if nidx < 0 {
            di += 1;
            continue;
        }

        let cur_ta = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].text_src.sig_a);
        let cur_tb = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].text_src.sig_b);
        let cur_sa = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].semantic_src.sig_a);
        let cur_sb = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].semantic_src.sig_b);
        let cur_dis = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].disabled_src.sig);
        let cur_val = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].value_binding.source_sig);
        let cur_w = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].zss_binding.width_sig);
        let cur_h = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].zss_binding.height_sig);
        let cur_bg = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].zss_binding.bg_rgba_sig);
        let cur_fg = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].zss_binding.fg_rgba_sig);
        let cur_op = read_sig_rev(graph, tree.binder.bindings.as_slice()[i].zss_binding.opacity_sig);

        let text_dirty = cur_ta != tree.binder.bindings.as_slice()[i].last_text_a_rev
            || cur_tb != tree.binder.bindings.as_slice()[i].last_text_b_rev;
        let sem_dirty = cur_sa != tree.binder.bindings.as_slice()[i].last_sem_a_rev
            || cur_sb != tree.binder.bindings.as_slice()[i].last_sem_b_rev;
        let dis_dirty = cur_dis != tree.binder.bindings.as_slice()[i].last_dis_rev;
        let is_ctrl_sw = tree.binder.bindings.as_slice()[i].is_switch
            && tree.binder.bindings.as_slice()[i].value_binding.is_controlled();
        let checked_diverged = is_ctrl_sw
            && tree.nodes.as_slice()[nidx].checked != tree.binder.bindings.as_slice()[i].last_confirmed_checked;
        let val_dirty = is_ctrl_sw
            && (cur_val != tree.binder.bindings.as_slice()[i].last_val_rev || checked_diverged);
        let size_dirty = cur_w != tree.binder.bindings.as_slice()[i].last_w_rev
            || cur_h != tree.binder.bindings.as_slice()[i].last_h_rev;
        let paint_param_dirty = cur_bg != tree.binder.bindings.as_slice()[i].last_bg_rev
            || cur_fg != tree.binder.bindings.as_slice()[i].last_fg_rev
            || cur_op != tree.binder.bindings.as_slice()[i].last_op_rev;

        if !text_dirty && !sem_dirty && !dis_dirty && !val_dirty && !size_dirty && !paint_param_dirty {
            di += 1;
            continue;
        }

        report.bindings_evaluated += 1;
        var layout_changed = false;
        var paint_changed = false;
        var sem_changed = false;

        // 1. Text + SameAsLabel semantic binding
        if text_dirty {
            tree.binder.bindings.as_mut_slice()[i].last_text_a_rev = cur_ta;
            tree.binder.bindings.as_mut_slice()[i].last_text_b_rev = cur_tb;
            let new_text = tree.binder.bindings.as_slice()[i].text_src.resolve(graph);
            let old_text = clone_bytes(tree.nodes.as_slice()[nidx].text.as_slice());
            if !bytes_eq(old_text.as_slice(), new_text.as_slice()) {
                let old_units = approx_text_display_units(old_text.as_slice());
                let new_units = approx_text_display_units(new_text.as_slice());
                let has_fixed_w = tree.nodes.as_slice()[nidx].dynamic_style.has_width
                    || zui_style.size_mode_id(tree.nodes.as_slice()[nidx].resolved_style.width_mode) == 1u16;
                if has_fixed_w && new_units <= old_units {
                    paint_changed = true;
                } else if old_units == new_units {
                    paint_changed = true;
                } else {
                    layout_changed = true;
                }
                let new_len = new_text.len();
                tree.nodes.as_mut_slice()[nidx].text = clone_bytes(new_text.as_slice());
                if control_kind_tag(tree.nodes.as_slice()[nidx].kind) == 7 {
                    tree.nodes.as_mut_slice()[nidx].sel_start_byte = new_len;
                    tree.nodes.as_mut_slice()[nidx].sel_end_byte = new_len;
                    tree.mark_node_style_dirty(nidx);
                    sem_changed = true;
                }
                report.text_changed_node_ids.push(nid);
                if tree.binder.bindings.as_slice()[i].semantic_src.is_same_as_label() {
                    tree.nodes.as_mut_slice()[nidx].a11y_name = new_text;
                    sem_changed = true;
                } else if tree.nodes.as_slice()[nidx].a11y_name.len() == 0 {
                    sem_changed = true;
                }
            }
        }

        // 2. Explicit separate semantic name binding
        if sem_dirty && !tree.binder.bindings.as_slice()[i].semantic_src.is_same_as_label() {
            tree.binder.bindings.as_mut_slice()[i].last_sem_a_rev = cur_sa;
            tree.binder.bindings.as_mut_slice()[i].last_sem_b_rev = cur_sb;
            let new_sem = tree.binder.bindings.as_slice()[i].semantic_src.resolve(graph);
            if !bytes_eq(tree.nodes.as_slice()[nidx].a11y_name.as_slice(), new_sem.as_slice()) {
                tree.nodes.as_mut_slice()[nidx].a11y_name = new_sem;
                sem_changed = true;
            }
        }

        // 3. Disabled binding
        if dis_dirty {
            tree.binder.bindings.as_mut_slice()[i].last_dis_rev = cur_dis;
            let new_dis = tree.binder.bindings.as_slice()[i].disabled_src.resolve(graph);
            if tree.nodes.as_slice()[nidx].disabled != new_dis {
                tree.nodes.as_mut_slice()[nidx].disabled = new_dis;
                if new_dis {
                    tree.nodes.as_mut_slice()[nidx].hovered = false;
                    tree.nodes.as_mut_slice()[nidx].pressed = false;
                }
                tree.mark_node_style_dirty(nidx);
                paint_changed = true;
                sem_changed = true;
            }
        }

        // 4. Controlled switch value binding (with guaranteed rejection rollback!)
        if val_dirty {
            tree.binder.bindings.as_mut_slice()[i].last_val_rev = cur_val;
            let confirmed = tree.binder.bindings.as_slice()[i].value_binding.resolve(graph);
            tree.binder.bindings.as_mut_slice()[i].last_confirmed_checked = confirmed;
            if tree.nodes.as_slice()[nidx].checked != confirmed {
                tree.nodes.as_mut_slice()[nidx].checked = confirmed;
                tree.mark_node_style_dirty(nidx);
                paint_changed = true;
                sem_changed = true;
            }
        }

        // 5. Typed continuous DynamicStyleParams (ZERO ZSS string re-parse!)
        if size_dirty || paint_param_dirty {
            tree.binder.bindings.as_mut_slice()[i].last_w_rev = cur_w;
            tree.binder.bindings.as_mut_slice()[i].last_h_rev = cur_h;
            tree.binder.bindings.as_mut_slice()[i].last_bg_rev = cur_bg;
            tree.binder.bindings.as_mut_slice()[i].last_fg_rev = cur_fg;
            tree.binder.bindings.as_mut_slice()[i].last_op_rev = cur_op;

            let old_p = tree.nodes.as_slice()[nidx].dynamic_style;
            let new_p = tree.binder.bindings.as_slice()[i].zss_binding.resolve(graph);
            let w_changed = old_p.has_width != new_p.has_width
                || (new_p.has_width && zui_abi.f64_abs(old_p.width - new_p.width) > 1.0e-6);
            let h_changed = old_p.has_height != new_p.has_height
                || (new_p.has_height && zui_abi.f64_abs(old_p.height - new_p.height) > 1.0e-6);
            if w_changed || h_changed {
                layout_changed = true;
                report.size_changed_node_ids.push(nid);
            }
            if !old_p.eq(new_p) {
                tree.nodes.as_mut_slice()[nidx].dynamic_style = new_p;
                tree.mark_node_style_dirty(nidx);
                if !w_changed && !h_changed {
                    paint_changed = true;
                }
            }
        }

        if layout_changed {
            tree.layout_dirty = true;
            report.layout_updates += 1;
            report.paint_updates += 1;
            report.needs_layout = true;
            report.needs_paint = true;
        } else if paint_changed {
            report.paint_only_updates += 1;
            report.paint_updates += 1;
            report.needs_paint = true;
        }
        if sem_changed {
            report.semantics_updates += 1;
        }

        di += 1;
    }
}

// Automatic cursor-driven O(dirty_signals + dirty_readers) declarative binding sync (W1):
//   - On initial sync (`!has_initial_sync`) or if `ReactiveGraph`'s bounded dirty log compacted past
//     `last_synced_graph_cursor` (`full_resync_required`): safely falls back to scanning active
//     signal buckets & controlled switches (`used_incremental_dirty_path == false`) and latches the
//     current graph cursor.
//   - On idle subsequent calls (cursor unchanged, no pending controlled-switch divergence):
//     immediate O(1) return with `bindings_scanned == 0`, `buckets_scanned == 0`, 0 allocations!
//   - On incremental subsequent calls when `K` signals committed in a batch/action/tx/undo/redo:
//     automatically collects ONLY those `K` deduplicated dirty `SigHandle`s from `ReactiveGraph`
//     and visits ONLY the `O(dirty_readers)` bindings subscribed to those `K` signals (zero manual
//     `mark_signal_dirty` hints required!).
pub fn sync_declarative_bindings_incremental(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
) -> BindingSyncReport {
    var report = BindingSyncReport.empty();
    report.total_registered_bindings = tree.active_binding_count();
    let _ = update_theme_sync_state(tree, graph, theme_sig, active_theme, report~);

    let same_graph = tree.binder.has_initial_sync
        && tree.binder.last_synced_graph_tag.eq(graph.graph_tag());

    if same_graph && !tree.binder.bindings_dirty {
        // O(1) idle early return when graph cursor is unchanged and no controlled switches diverged!
        if graph.dirty_log_cursor() == tree.binder.last_synced_graph_cursor
            && tree.binder.dirty_bucket_queue.len() == 0
            && tree.binder.dirty_switch_queue.len() == 0
        {
            report.used_incremental_dirty_path = true;
            report.dirty_signals_count = 0;
            return report;
        }

        let batch = graph.collect_dirty_signals_since(tree.binder.last_synced_graph_cursor);
        if !batch.full_resync_required {
            report.used_incremental_dirty_path = true;
            report.dirty_signals_count = batch.signals.len();
            tree.binder.last_synced_graph_cursor = batch.next_cursor;

            // Merge automatic dirty signals into O(1) deduplicated dirty bucket queue
            var si: i64 = 0;
            while si < batch.signals.len() {
                tree.binder.mark_signal_dirty(batch.signals.at(si).*);
                si += 1;
            }

            if tree.binder.dirty_bucket_queue.len() == 0
                && tree.binder.dirty_switch_queue.len() == 0
            {
                return report;
            }

            var queued_buckets: Vec<i64> = Vec.new();
            var qi: i64 = 0;
            while qi < tree.binder.dirty_bucket_queue.len() {
                queued_buckets.push(tree.binder.dirty_bucket_queue.as_slice()[qi]);
                qi += 1;
            }
            var queued_switches: Vec<i64> = Vec.new();
            var qj: i64 = 0;
            while qj < tree.binder.dirty_switch_queue.len() {
                queued_switches.push(tree.binder.dirty_switch_queue.as_slice()[qj]);
                qj += 1;
            }
            tree.binder.clear_dirty_hints();

            tree.binder.visit_epoch += 1u64;
            let epoch = tree.binder.visit_epoch;
            var dirty_bindings: Vec<i64> = Vec.new();

            var bi_idx: i64 = 0;
            while bi_idx < queued_buckets.len() {
                let _ = collect_bucket_dirty_bindings(
                    tree,
                    graph,
                    queued_buckets.as_slice()[bi_idx],
                    epoch,
                    dirty_bindings~,
                    report~,
                );
                bi_idx += 1;
            }

            var sw_idx: i64 = 0;
            while sw_idx < queued_switches.len() {
                collect_switch_dirty_binding(
                    tree,
                    queued_switches.as_slice()[sw_idx],
                    epoch,
                    dirty_bindings~,
                    report~,
                );
                sw_idx += 1;
            }

            evaluate_dirty_bindings(tree, graph, dirty_bindings.as_slice(), report~);
            return report;
        }
    }

    // Initial mount or bounded dirty-log compaction fallback: full bucket & controlled-switch sync.
    report.used_incremental_dirty_path = false;
    tree.binder.clear_dirty_hints();
    tree.binder.visit_epoch += 1u64;
    let epoch = tree.binder.visit_epoch;
    var dirty_bindings: Vec<i64> = Vec.new();

    let bucket_count = tree.binder.signal_buckets.len();
    var bk: i64 = 0;
    while bk < bucket_count {
        if collect_bucket_dirty_bindings(tree, graph, bk, epoch, dirty_bindings~, report~) {
            report.dirty_signals_count += 1;
        }
        bk += 1;
    }

    let sw_count = tree.binder.controlled_switch_bindings.len();
    var sk: i64 = 0;
    while sk < sw_count {
        let bi = tree.binder.controlled_switch_bindings.as_slice()[sk];
        collect_switch_dirty_binding(tree, bi, epoch, dirty_bindings~, report~);
        sk += 1;
    }

    evaluate_dirty_bindings(tree, graph, dirty_bindings.as_slice(), report~);
    tree.binder.has_initial_sync = true;
    tree.binder.last_synced_graph_tag = graph.graph_tag();
    tree.binder.last_synced_graph_cursor = graph.dirty_log_cursor();
    tree.binder.last_synced_theme_id = active_theme.id;
    tree.binder.bindings_dirty = false;
    return report;
}

// Canonical declarative binding sync (delegates to `sync_declarative_bindings_incremental`):
//   - Automatically collects committed dirty signals from `ReactiveGraph` with O(dirty_readers)
//     scaling and O(1) idle early return, falling back seamlessly on initial mount or log compaction!
//   - Uses O(1) verified direct `node_slot` lookup (`linear_node_scans == 0` in steady state)!
//   - Never mutates ZSS rule strings -> ZERO ZSS re-parses during drag/theme/color changes!
pub fn sync_declarative_bindings(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
) -> BindingSyncReport {
    return sync_declarative_bindings_incremental(tree, graph, theme_sig, active_theme);
}

// Explicit dirty-hint fast path (`O(dirty_signals + dirty_readers)`):
// When mutation sources call `tree.binder.mark_signal_dirty(sig)` / `mark_controlled_switch_dirty(bi)`,
// checks ONLY the marked signal buckets (`buckets_scanned == dirty_signals`) and marked switches
// (`controlled_switches_scanned == dirty_switches`) without scanning untouched buckets!
pub fn sync_dirty_signals_only(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
) -> BindingSyncReport {
    var report = BindingSyncReport.empty();
    report.total_registered_bindings = tree.active_binding_count();
    report.used_incremental_dirty_path = true;
    let _ = update_theme_sync_state(tree, graph, theme_sig, active_theme, report~);

    var queued_buckets: Vec<i64> = Vec.new();
    var qi: i64 = 0;
    while qi < tree.binder.dirty_bucket_queue.len() {
        queued_buckets.push(tree.binder.dirty_bucket_queue.as_slice()[qi]);
        qi += 1;
    }
    var queued_switches: Vec<i64> = Vec.new();
    var qj: i64 = 0;
    while qj < tree.binder.dirty_switch_queue.len() {
        queued_switches.push(tree.binder.dirty_switch_queue.as_slice()[qj]);
        qj += 1;
    }
    tree.binder.clear_dirty_hints();
    report.dirty_signals_count = queued_buckets.len();

    tree.binder.visit_epoch += 1u64;
    let epoch = tree.binder.visit_epoch;
    var dirty_bindings: Vec<i64> = Vec.new();

    var bi_idx: i64 = 0;
    while bi_idx < queued_buckets.len() {
        let _ = collect_bucket_dirty_bindings(tree, graph, queued_buckets.as_slice()[bi_idx], epoch, dirty_bindings~, report~);
        bi_idx += 1;
    }

    var sw_idx: i64 = 0;
    while sw_idx < queued_switches.len() {
        collect_switch_dirty_binding(tree, queued_switches.as_slice()[sw_idx], epoch, dirty_bindings~, report~);
        sw_idx += 1;
    }

    evaluate_dirty_bindings(tree, graph, dirty_bindings.as_slice(), report~);
    return report;
}

// Lightweight post-action incremental sync:
// Runs immediately after ANY state-mutating action BEFORE the next event in the same input batch!
// Propagates dirty `checked`, `disabled`, `text`, and `a11y_name` (plus live SemanticsTree) in O(dirty_readers)
// WITHOUT forcing a full paint, layout, or tree rebuild!
pub fn sync_bindings_post_action(
    tree: ControlTree~,
    focus: FocusManager~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
    a11y_tree: zui_host.SemanticsTree~,
) -> BindingSyncReport {
    let report = sync_declarative_bindings(tree, graph, theme_sig, active_theme);
    if report.semantics_updates > 0 {
        if focus.focused_node_id != 0u64 {
            let fidx = tree.find_index_by_node_id(focus.focused_node_id);
            if fidx >= 0 && !focus.can_focus(tree.*^, fidx) {
                focus.reconcile_after_rebuild(tree);
            }
        }
        let _ = sync_semantics_live(tree.*^, a11y_tree);
    }
    return report;
}

// Convenience wrapper that also re-resolves paint styles in-place when only paint changed,
// reporting exact `zss_reparses` observed on `styles` (strictly 0 on cached rules!).
pub fn sync_declarative_bindings_styled(
    tree: ControlTree~,
    graph: zui_core.ReactiveGraph^,
    theme_sig: zui_core.SigHandle,
    active_theme: zui_style.Theme^,
    styles: zui_style.StyleRegistry~,
    env: zui_abi.LayoutEnv^,
) -> BindingSyncReport {
    let parses_before = styles.zss_parse_count();
    var report = sync_declarative_bindings(tree, graph, theme_sig, active_theme);
    if report.needs_paint && !report.needs_layout {
        update_styles_for_paint(tree, env, styles, active_theme);
        if tree.last_style_triggered_relayout {
            report.needs_layout = true;
        }
    }
    report.zss_reparses = i64(styles.zss_parse_count() - parses_before);
    return report;
}

// Unmount / Scope Revocation:
// Immediately revokes all declarative bindings AND all control node actions/bindings in `scope`.
// Subsequent signal mutations produce 0 binding updates, and dispatching actions on unmounted nodes is rejected (0 invocations).
pub fn unmount_scope(tree: ControlTree~, scope: zui_core.ScopeHandle) -> i64 {
    if !scope.is_valid() { return 0; }
    var revoked: i64 = 0;

    let bcount = tree.binder.bindings.len();
    var bi: i64 = 0;
    while bi < bcount {
        if tree.binder.bindings.as_slice()[bi].active
            && tree.binder.bindings.as_slice()[bi].scope.eq(scope)
        {
            if tree.binder.deactivate_binding(bi) {
                revoked += 1;
            }
        }
        bi += 1;
    }
    tree.binder.prune_inactive_buckets();

    // Collect every node index belonging to `scope` (and any of its descendants)
    let ncount = tree.nodes.len();
    var revoke_flags: Vec<bool> = Vec.new();
    var ni: i64 = 0;
    while ni < ncount {
        let owns_scope = tree.nodes.as_slice()[ni].scope.eq(scope);
        revoke_flags.push(owns_scope);
        ni += 1;
    }
    // Propagate revocation to descendants of scoped subtrees
    var changed = true;
    while changed {
        changed = false;
        ni = 0;
        while ni < ncount {
            if !revoke_flags.as_slice()[ni] {
                let pid = tree.nodes.as_slice()[ni].parent_id;
                if pid != 0u64 {
                    let pidx = tree.find_index_by_node_id(pid);
                    if pidx >= 0 && revoke_flags.as_slice()[pidx] {
                        revoke_flags.as_mut_slice()[ni] = true;
                        changed = true;
                    }
                }
            }
            ni += 1;
        }
    }

    ni = 0;
    while ni < ncount {
        if revoke_flags.as_slice()[ni] {
            tree.nodes.as_mut_slice()[ni].hidden = true;
            tree.nodes.as_mut_slice()[ni].disabled = true;
            tree.nodes.as_mut_slice()[ni].mounted = false;
            tree.nodes.as_mut_slice()[ni].hovered = false;
            tree.nodes.as_mut_slice()[ni].pressed = false;
            tree.nodes.as_mut_slice()[ni].focused = false;
            tree.nodes.as_mut_slice()[ni].has_caret = false;
            tree.nodes.as_mut_slice()[ni].action_id = 0u32;
            tree.nodes.as_mut_slice()[ni].binding = zui_abi.BindingId.invalid();
            tree.mark_node_style_dirty(ni);
            tree.layout_dirty = true;
            revoked += 1;
        }
        ni += 1;
    }

    return revoked;
}
