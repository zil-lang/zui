// ZUI Standard Reusable Components (`zui_components`)
//
// Architectural Contract:
//   - Dependency direction: consumers (`apps/gallery`, `zui_settings_panel`, etc.)
//     -> `zui_components` -> `zui_controls` / `zui_core` / `zui_style` / `zui_abi` / `zui_text` / `zui_2d` / `zui_host`.
//   - ZERO dependency on Gallery, Inspector, JSONL, Browser, Win32, or Linux platform packages.
//   - 100% safe, OS-agnostic, Win64-pure ZIL (zero FFI, zero platform handles).
//   - Composes ordinary ZIL functions, config structs, `SharedTextEditor`, `ControlTree`,
//     `DeclarativeBinder`, and ZSS semantic tokens/recipes.

import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_host;
import zui_controls;

pub fn components_version() -> u32 {
    return 100u32;
}

// ============================================================================
// Internal Byte / Style / Revocation Helpers
// ============================================================================

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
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

fn edit_status_is_accepted(st: zui_host.EditStatus) -> bool {
    st match {
        zui_host.EditStatus.Accepted => { return true; }
        _ => { return false; }
    };
}

// Revoke a single component node and its declarative bindings without harming sibling
// components that may share the same parent `ScopeHandle`.
fn revoke_node_and_bindings(tree: zui_controls.ControlTree~, node_id: u64) {
    if node_id == 0u64 { return; }

    var any_deactivated = false;
    let bcount = tree.binder.bindings.len();
    var bi: i64 = 0;
    while bi < bcount {
        if tree.binder.bindings.as_slice()[bi].active
            && tree.binder.bindings.as_slice()[bi].node_id == node_id
        {
            if tree.binder.deactivate_binding(bi) {
                any_deactivated = true;
            }
        }
        bi += 1;
    }
    if any_deactivated {
        tree.binder.prune_inactive_buckets();
    }

    let idx = tree.find_index_by_node_id(node_id);
    if idx >= 0 {
        tree.nodes.as_mut_slice()[idx].hidden = true;
        tree.nodes.as_mut_slice()[idx].disabled = true;
        tree.nodes.as_mut_slice()[idx].mounted = false;
        tree.nodes.as_mut_slice()[idx].hovered = false;
        tree.nodes.as_mut_slice()[idx].pressed = false;
        tree.nodes.as_mut_slice()[idx].focused = false;
        tree.nodes.as_mut_slice()[idx].has_caret = false;
        tree.nodes.as_mut_slice()[idx].action_id = 0u32;
        tree.nodes.as_mut_slice()[idx].binding = zui_abi.BindingId.invalid();
        tree.mark_node_style_dirty(idx);
        tree.layout_dirty = true;
    }
}

// ============================================================================
// SECTION 1: Core Primitive Mount Helpers
// ============================================================================

pub fn mount_row(
    tree: zui_controls.ControlTree~,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    zss_rule: [u8]^,
    dyn_params: zui_style.DynamicStyleParams,
) -> u64 {
    return tree.mount_child_node(
        scope,
        parent_id,
        zui_controls.ControlKind.Row,
        zss_rule,
        dyn_params,
        ""[0..0]^,
        ""[0..0]^,
        false,
        false,
        false,
        0u32,
        false,
    );
}

pub fn mount_col(
    tree: zui_controls.ControlTree~,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    zss_rule: [u8]^,
    dyn_params: zui_style.DynamicStyleParams,
) -> u64 {
    return tree.mount_child_node(
        scope,
        parent_id,
        zui_controls.ControlKind.Col,
        zss_rule,
        dyn_params,
        ""[0..0]^,
        ""[0..0]^,
        false,
        false,
        false,
        0u32,
        false,
    );
}

pub fn mount_text(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: zui_controls.TextSource,
    zss_rule: [u8]^,
    dyn_params: zui_style.DynamicStyleParams,
) -> u64 {
    return zui_controls.declare_bound_text(
        tree,
        graph,
        scope,
        parent_id,
        text_src,
        zss_rule,
        zui_controls.ZssBinding.static_params(dyn_params),
    );
}

pub fn mount_button(
    tree: zui_controls.ControlTree~,
    graph: zui_core.ReactiveGraph^,
    scope: zui_core.ScopeHandle,
    parent_id: u64,
    text_src: zui_controls.TextSource,
    disabled_src: zui_controls.BoolSource,
    zss_rule: [u8]^,
    typed_params: zui_controls.ZssBinding,
    action_id: u32,
) -> u64 {
    return zui_controls.declare_bound_button(
        tree,
        graph,
        scope,
        parent_id,
        text_src,
        zui_controls.TextSource.same_as_label(),
        disabled_src,
        zss_rule,
        typed_params,
        action_id,
    );
}

// ============================================================================
// SECTION 2: Reusable `SearchField` Component
// ============================================================================

fn search_container_zss_rule() -> [u8]^ {
    return "row items-center gap-4";
}

fn search_input_zss_rule(error: bool) -> [u8]^ {
    if error {
        return "Ctl px-8 py-6 r-6 bg-back tx-ink bd-err bw-2 foc:bd-err dis:bg-dis dis:tx-dis dis:bd-dis";
    }
    return "Ctl px-8 py-6 r-6 bg-back tx-ink bd-line bw-1 foc:bd-main dis:bg-dis dis:tx-dis dis:bd-dis";
}

fn search_clear_btn_zss_rule() -> [u8]^ {
    return "Sec px-6 py-4 r-6 bg-fore tx-ink bd-line bw-1 hov:bg-line dis:bg-dis dis:tx-dis dis:bd-dis";
}

fn compute_search_input_width(total_width: f64, clear_btn_width: f64, show_clear_button: bool) -> f64 {
    if show_clear_button {
        return zui_abi.f64_max(24.0, total_width - clear_btn_width - 4.0);
    }
    return zui_abi.f64_max(24.0, total_width);
}

pub struct SearchConfig {
    pub placeholder: Vec<u8>,
    pub semantic_name: Vec<u8>,
    pub initial_value: Vec<u8>,
    pub disabled: bool,
    pub error: bool,
    pub show_clear_button: bool,
    pub width: f64,
    pub height: f64,
    pub clear_btn_width: f64,
    pub focus_action_id: u32,
    pub clear_action_id: u32,
    pub disabled_sig: zui_core.SigHandle,
}

impl SearchConfig {
    pub fn new(placeholder: [u8]^, focus_action_id: u32, clear_action_id: u32) -> SearchConfig {
        return SearchConfig {
            placeholder: clone_bytes(placeholder),
            semantic_name: Vec.new(),
            initial_value: Vec.new(),
            disabled: false,
            error: false,
            show_clear_button: true,
            width: 260.0,
            height: 34.0,
            clear_btn_width: 28.0,
            focus_action_id: focus_action_id,
            clear_action_id: clear_action_id,
            disabled_sig: zui_core.SigHandle.invalid(),
        };
    }

    pub fn with_initial_value(self, value: [u8]^) -> SearchConfig {
        var cfg = self;
        cfg.initial_value = clone_bytes(value);
        return cfg;
    }

    pub fn with_semantic_name(self, name: [u8]^) -> SearchConfig {
        var cfg = self;
        cfg.semantic_name = clone_bytes(name);
        return cfg;
    }

    pub fn with_disabled(self, disabled: bool) -> SearchConfig {
        var cfg = self;
        cfg.disabled = disabled;
        return cfg;
    }

    pub fn with_disabled_sig(self, sig: zui_core.SigHandle) -> SearchConfig {
        var cfg = self;
        cfg.disabled_sig = sig;
        return cfg;
    }

    pub fn with_error(self, error: bool) -> SearchConfig {
        var cfg = self;
        cfg.error = error;
        return cfg;
    }

    pub fn with_size(self, width: f64, height: f64) -> SearchConfig {
        var cfg = self;
        cfg.width = zui_abi.f64_max(48.0, width);
        cfg.height = zui_abi.f64_max(24.0, height);
        return cfg;
    }

    pub fn with_clear_button(self, show: bool) -> SearchConfig {
        var cfg = self;
        cfg.show_clear_button = show;
        return cfg;
    }
}

pub struct SearchChange {
    pub handled: bool,
    pub value_changed: bool,
    pub cleared: bool,
    pub needs_redraw: bool,
}

impl SearchChange {
    pub fn ignored() -> SearchChange {
        return SearchChange {
            handled: false,
            value_changed: false,
            cleared: false,
            needs_redraw: false,
        };
    }

    pub fn handled_redraw() -> SearchChange {
        return SearchChange {
            handled: true,
            value_changed: false,
            cleared: false,
            needs_redraw: true,
        };
    }

    pub fn handled_noop() -> SearchChange {
        return SearchChange {
            handled: true,
            value_changed: false,
            cleared: false,
            needs_redraw: false,
        };
    }

    pub fn changed(cleared: bool) -> SearchChange {
        return SearchChange {
            handled: true,
            value_changed: true,
            cleared: cleared,
            needs_redraw: true,
        };
    }
}

pub struct SearchField {
    pub container_node_id: u64,
    pub input_node_id: u64,
    pub clear_btn_node_id: u64,
    pub scope: zui_core.ScopeHandle,
    pub editor: zui_controls.SharedTextEditor,
    pub focus_action_id: u32,
    pub clear_action_id: u32,
    pub placeholder: Vec<u8>,
    pub disabled: bool,
    pub error: bool,
    pub show_clear_button: bool,
    pub change_count: u64,
    pub clear_count: u64,
    pub width: f64,
    pub height: f64,
    pub clear_btn_width: f64,
    pub unmounted: bool,
}

impl SearchField {
    pub fn mount(
        tree: zui_controls.ControlTree~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        parent_id: u64,
        cfg: SearchConfig,
    ) -> SearchField {
        let total_w = zui_abi.f64_max(48.0, cfg.width);
        let total_h = zui_abi.f64_max(24.0, cfg.height);
        let clear_w = zui_abi.f64_max(20.0, cfg.clear_btn_width);
        let input_w = compute_search_input_width(total_w, clear_w, cfg.show_clear_button);

        let container_id = mount_row(
            tree,
            scope,
            parent_id,
            search_container_zss_rule(),
            zui_style.DynamicStyleParams.with_size(total_w, total_h),
        );

        let dis_src = if cfg.disabled_sig.is_valid() {
            zui_controls.BoolSource.signal(cfg.disabled_sig)
        } else {
            zui_controls.BoolSource.constant(cfg.disabled)
        };
        let init_disabled = dis_src.resolve(graph);

        let sem_bytes = if cfg.semantic_name.len() > 0 {
            clone_bytes(cfg.semantic_name.as_slice())
        } else if cfg.placeholder.len() > 0 {
            clone_bytes(cfg.placeholder.as_slice())
        } else {
            clone_bytes("Search")
        };

        let input_id = zui_controls.declare_bound_text_input(
            tree,
            graph,
            scope,
            container_id,
            zui_controls.TextSource.constant(cfg.initial_value.as_slice()),
            zui_controls.TextSource.constant(sem_bytes.as_slice()),
            cfg.placeholder.as_slice(),
            dis_src,
            search_input_zss_rule(cfg.error),
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(input_w, total_h)),
            cfg.focus_action_id,
        );

        var clear_btn_id: u64 = 0u64;
        if cfg.show_clear_button {
            let clear_dis_src = if cfg.disabled_sig.is_valid() {
                zui_controls.BoolSource.signal(cfg.disabled_sig)
            } else {
                zui_controls.BoolSource.constant(cfg.disabled)
            };
            clear_btn_id = zui_controls.declare_bound_button(
                tree,
                graph,
                scope,
                container_id,
                zui_controls.TextSource.constant("×"),
                zui_controls.TextSource.constant("Clear search"),
                clear_dis_src,
                search_clear_btn_zss_rule(),
                zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(clear_w, total_h)),
                cfg.clear_action_id,
            );
        }

        let input_idx = tree.find_index_by_node_id(input_id);
        let binding = if input_idx >= 0 {
            tree.nodes.as_slice()[input_idx].binding
        } else {
            zui_abi.BindingId.invalid()
        };
        let slot = if input_idx >= 0 {
            tree.nodes.as_slice()[input_idx].slot
        } else {
            1u32
        };
        let sess_id = zui_abi.SessionId.new(
            tree.root,
            zui_abi.HostViewId.new(1u64, 1u64),
            slot,
            1u64,
        );
        let editor = zui_controls.SharedTextEditor.open(
            sess_id,
            binding,
            cfg.initial_value.as_slice(),
            false,
        );

        var field = SearchField {
            container_node_id: container_id,
            input_node_id: input_id,
            clear_btn_node_id: clear_btn_id,
            scope: scope,
            editor: editor,
            focus_action_id: cfg.focus_action_id,
            clear_action_id: cfg.clear_action_id,
            placeholder: clone_bytes(cfg.placeholder.as_slice()),
            disabled: init_disabled,
            error: cfg.error,
            show_clear_button: cfg.show_clear_button,
            change_count: 0u64,
            clear_count: 0u64,
            width: total_w,
            height: total_h,
            clear_btn_width: clear_w,
            unmounted: false,
        };
        field.sync_visual_to_tree(tree);
        return field;
    }

    fn is_disabled_in_tree(self^, tree: zui_controls.ControlTree^) -> bool {
        if self.unmounted { return true; }
        let idx = tree.find_index_by_node_id(self.input_node_id);
        if idx < 0 { return self.disabled; }
        return tree.is_effectively_disabled(idx);
    }

    fn sync_clear_button_visibility(self^, tree: zui_controls.ControlTree~) {
        if !self.show_clear_button || self.clear_btn_node_id == 0u64 { return; }
        let should_hide = self.editor.committed_bytes().len() == 0;
        let _ = tree.set_node_hidden(self.clear_btn_node_id, should_hide);
    }

    fn sync_visual_to_tree(self^, tree: zui_controls.ControlTree~) {
        let disp = self.editor.display_text_bytes();
        let _ = tree.set_node_text(self.input_node_id, disp.as_slice());
        tree.set_node_selection(
            self.input_node_id,
            self.editor.sel_anchor(),
            self.editor.caret_byte(),
        );
        tree.queue_text_relayout(self.input_node_id);
        self.sync_clear_button_visibility(tree);
    }

    pub fn value_bytes(self^) -> [u8]^ {
        return self.editor.committed_bytes();
    }

    pub fn display_text_bytes(self^) -> Vec<u8> {
        return self.editor.display_text_bytes();
    }

    pub fn has_preedit(self^) -> bool {
        return self.editor.has_preedit();
    }

    pub fn is_focused(self^, focus: zui_controls.FocusManager^) -> bool {
        if self.unmounted || self.input_node_id == 0u64 { return false; }
        return focus.focused_node_id == self.input_node_id;
    }

    pub fn owns_node(self^, nid: u64) -> bool {
        if nid == 0u64 { return false; }
        if nid == self.container_node_id || nid == self.input_node_id { return true; }
        return self.clear_btn_node_id != 0u64 && nid == self.clear_btn_node_id;
    }

    pub fn handle_text_input(
        self~,
        tree: zui_controls.ControlTree~,
        utf8_bytes: [u8]^,
        ts_ns: u64,
    ) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        if utf8_bytes.len() == 0 {
            return SearchChange.ignored();
        }
        if self.editor.has_preedit() {
            let _ = self.editor.cancel_ime_preedit();
        }
        let before = clone_bytes(self.editor.committed_bytes());
        let st = self.editor.insert_text(utf8_bytes, ts_ns);
        if !edit_status_is_accepted(st) {
            return SearchChange.ignored();
        }
        self.sync_visual_to_tree(tree);
        if !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
            self.change_count += 1u64;
            return SearchChange.changed(false);
        }
        return SearchChange.handled_redraw();
    }

    pub fn handle_ime_preedit(
        self~,
        tree: zui_controls.ControlTree~,
        preedit_utf8: [u8]^,
        cursor_byte: i64,
    ) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        if preedit_utf8.len() == 0 {
            return self.handle_ime_cancel(tree);
        }
        let clamped_cursor = zui_abi.i64_clamp(cursor_byte, 0, preedit_utf8.len());
        let st = self.editor.set_ime_preedit(preedit_utf8, clamped_cursor);
        if !edit_status_is_accepted(st) {
            return SearchChange.ignored();
        }
        // Update visual display ONLY: NEVER early-commit or bump `change_count`!
        self.sync_visual_to_tree(tree);
        return SearchChange.handled_redraw();
    }

    pub fn handle_ime_commit(
        self~,
        tree: zui_controls.ControlTree~,
        commit_utf8: [u8]^,
        ts_ns: u64,
    ) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        let had_preedit = self.editor.has_preedit();
        let before = clone_bytes(self.editor.committed_bytes());
        let st = self.editor.commit_ime_preedit(commit_utf8, ts_ns);
        if !edit_status_is_accepted(st) {
            return SearchChange.ignored();
        }
        self.sync_visual_to_tree(tree);
        if !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
            self.change_count += 1u64;
            return SearchChange.changed(false);
        }
        if had_preedit {
            return SearchChange.handled_redraw();
        }
        return SearchChange.ignored();
    }

    pub fn handle_ime_cancel(self~, tree: zui_controls.ControlTree~) -> SearchChange {
        if self.unmounted || !self.editor.has_preedit() {
            return SearchChange.ignored();
        }
        let st = self.editor.cancel_ime_preedit();
        if !edit_status_is_accepted(st) {
            return SearchChange.ignored();
        }
        self.sync_visual_to_tree(tree);
        return SearchChange.handled_redraw();
    }

    pub fn on_focus_lost(self~, tree: zui_controls.ControlTree~) {
        if self.editor.has_preedit() {
            let _ = self.editor.cancel_ime_preedit();
            self.sync_visual_to_tree(tree);
        }
    }

    pub fn clear(self~, tree: zui_controls.ControlTree~, ts_ns: u64) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        let had_preedit = self.editor.has_preedit();
        let was_non_empty = self.editor.committed_bytes().len() > 0;
        if !was_non_empty && !had_preedit {
            self.sync_clear_button_visibility(tree);
            return SearchChange.ignored();
        }
        if !was_non_empty && had_preedit {
            let _ = self.editor.cancel_ime_preedit();
            self.sync_visual_to_tree(tree);
            return SearchChange.handled_redraw();
        }
        let st = self.editor.set_text(""[0..0]^, ts_ns);
        if !edit_status_is_accepted(st) {
            return SearchChange.ignored();
        }
        self.sync_visual_to_tree(tree);
        self.change_count += 1u64;
        self.clear_count += 1u64;
        return SearchChange.changed(true);
    }

    pub fn handle_key_event(
        self~,
        tree: zui_controls.ControlTree~,
        unicode: zui_text.UnicodeProvider^,
        ke: zui_abi.KeyEvent,
    ) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        if !ke.pressed {
            return SearchChange.ignored();
        }

        ke.intent match {
            zui_abi.KeyIntent.Cancel => {
                if self.editor.has_preedit() {
                    return self.handle_ime_cancel(tree);
                }
                return self.clear(tree, ke.timestamp_ns);
            }
            zui_abi.KeyIntent.Confirm => {
                if self.editor.has_preedit() {
                    let pre = clone_bytes(self.editor.preedit_bytes());
                    return self.handle_ime_commit(tree, pre.as_slice(), ke.timestamp_ns);
                }
                return SearchChange.ignored();
            }
            zui_abi.KeyIntent.Backspace => {
                if self.editor.has_preedit() {
                    return self.handle_ime_cancel(tree);
                }
                let before = clone_bytes(self.editor.committed_bytes());
                let _ = self.editor.backspace_grapheme(unicode, ke.timestamp_ns);
                self.sync_visual_to_tree(tree);
                if !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
                    self.change_count += 1u64;
                    return SearchChange.changed(false);
                }
                return SearchChange.handled_noop();
            }
            zui_abi.KeyIntent.Delete => {
                if self.editor.has_preedit() {
                    return self.handle_ime_cancel(tree);
                }
                let before = clone_bytes(self.editor.committed_bytes());
                let _ = self.editor.delete_grapheme_forward(unicode, ke.timestamp_ns);
                self.sync_visual_to_tree(tree);
                if !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
                    self.change_count += 1u64;
                    return SearchChange.changed(false);
                }
                return SearchChange.handled_noop();
            }
            zui_abi.KeyIntent.ArrowLeft => {
                if !self.editor.has_preedit() {
                    self.editor.move_caret(-1, ke.modifiers.shift, unicode);
                    tree.set_node_selection(self.input_node_id, self.editor.sel_anchor(), self.editor.caret_byte());
                }
                return SearchChange.handled_redraw();
            }
            zui_abi.KeyIntent.ArrowRight => {
                if !self.editor.has_preedit() {
                    self.editor.move_caret(1, ke.modifiers.shift, unicode);
                    tree.set_node_selection(self.input_node_id, self.editor.sel_anchor(), self.editor.caret_byte());
                }
                return SearchChange.handled_redraw();
            }
            zui_abi.KeyIntent.Home => {
                if !self.editor.has_preedit() {
                    self.editor.move_caret_to_edge(false, ke.modifiers.shift);
                    tree.set_node_selection(self.input_node_id, self.editor.sel_anchor(), self.editor.caret_byte());
                }
                return SearchChange.handled_redraw();
            }
            zui_abi.KeyIntent.End => {
                if !self.editor.has_preedit() {
                    self.editor.move_caret_to_edge(true, ke.modifiers.shift);
                    tree.set_node_selection(self.input_node_id, self.editor.sel_anchor(), self.editor.caret_byte());
                }
                return SearchChange.handled_redraw();
            }
            zui_abi.KeyIntent.SelectAll => {
                if !self.editor.has_preedit() {
                    self.editor.select_all();
                    tree.set_node_selection(self.input_node_id, self.editor.sel_anchor(), self.editor.caret_byte());
                }
                return SearchChange.handled_redraw();
            }
            zui_abi.KeyIntent.Undo => {
                let before = clone_bytes(self.editor.committed_bytes());
                let ok = self.editor.undo();
                self.sync_visual_to_tree(tree);
                if ok && !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
                    self.change_count += 1u64;
                    return SearchChange.changed(false);
                }
                return SearchChange.handled_noop();
            }
            zui_abi.KeyIntent.Redo => {
                let before = clone_bytes(self.editor.committed_bytes());
                let ok = self.editor.redo();
                self.sync_visual_to_tree(tree);
                if ok && !bytes_eq(before.as_slice(), self.editor.committed_bytes()) {
                    self.change_count += 1u64;
                    return SearchChange.changed(false);
                }
                return SearchChange.handled_noop();
            }
            _ => {
                return SearchChange.ignored();
            }
        };
    }

    pub fn handle_action(
        self~,
        tree: zui_controls.ControlTree~,
        action_id: u32,
        ts_ns: u64,
    ) -> SearchChange {
        if self.unmounted || self.is_disabled_in_tree(tree.*^) {
            return SearchChange.ignored();
        }
        if action_id != 0u32 && action_id == self.clear_action_id {
            return self.clear(tree, ts_ns);
        }
        if action_id != 0u32 && action_id == self.focus_action_id {
            return SearchChange.handled_redraw();
        }
        return SearchChange.ignored();
    }

    pub fn set_placeholder(self~, tree: zui_controls.ControlTree~, placeholder: [u8]^) {
        if self.unmounted { return; }
        let old_ph = clone_bytes(self.placeholder.as_slice());
        self.placeholder = clone_bytes(placeholder);
        let _ = tree.set_node_placeholder(self.input_node_id, placeholder);
        let idx = tree.find_index_by_node_id(self.input_node_id);
        if idx >= 0 {
            if bytes_eq(tree.nodes.as_slice()[idx].a11y_name.as_slice(), old_ph.as_slice()) && placeholder.len() > 0 {
                let _ = tree.set_node_a11y_name(self.input_node_id, placeholder);
            }
            tree.mark_node_style_dirty(idx);
            tree.queue_text_relayout(self.input_node_id);
        }
    }

    pub fn set_disabled(self~, tree: zui_controls.ControlTree~, disabled: bool) {
        if self.unmounted { return; }
        self.disabled = disabled;
        if disabled && self.editor.has_preedit() {
            let _ = self.editor.cancel_ime_preedit();
            self.sync_visual_to_tree(tree);
        }
        let _ = tree.set_node_disabled(self.input_node_id, disabled);
        if self.clear_btn_node_id != 0u64 {
            let _ = tree.set_node_disabled(self.clear_btn_node_id, disabled);
        }
    }

    pub fn set_error(self~, tree: zui_controls.ControlTree~, error: bool) {
        if self.unmounted { return; }
        self.error = error;
        let _ = tree.set_node_style_tokens(self.input_node_id, search_input_zss_rule(error));
    }

    pub fn set_value(self~, tree: zui_controls.ControlTree~, value: [u8]^, ts_ns: u64) {
        if self.unmounted { return; }
        let _ = self.editor.set_text(value, ts_ns);
        self.sync_visual_to_tree(tree);
    }

    pub fn set_size(self~, tree: zui_controls.ControlTree~, width: f64, height: f64) {
        if self.unmounted { return; }
        self.width = zui_abi.f64_max(48.0, width);
        self.height = zui_abi.f64_max(24.0, height);
        let input_w = compute_search_input_width(self.width, self.clear_btn_width, self.show_clear_button);
        let _ = tree.set_node_dynamic_style(
            self.container_node_id,
            zui_style.DynamicStyleParams.with_size(self.width, self.height),
        );
        let _ = tree.set_node_dynamic_style(
            self.input_node_id,
            zui_style.DynamicStyleParams.with_size(input_w, self.height),
        );
        if self.clear_btn_node_id != 0u64 {
            let _ = tree.set_node_dynamic_style(
                self.clear_btn_node_id,
                zui_style.DynamicStyleParams.with_size(self.clear_btn_width, self.height),
            );
        }
    }

    pub fn unmount(self~, tree: zui_controls.ControlTree~) {
        if self.unmounted { return; }
        self.unmounted = true;
        if self.editor.has_preedit() {
            let _ = self.editor.cancel_ime_preedit();
        }
        self.editor.session.revoke();
        if self.clear_btn_node_id != 0u64 {
            revoke_node_and_bindings(tree, self.clear_btn_node_id);
        }
        revoke_node_and_bindings(tree, self.input_node_id);
        revoke_node_and_bindings(tree, self.container_node_id);
    }
}

// ============================================================================
// SECTION 3: Reusable `SwitchField` Component (Controlled + Uncontrolled)
// ============================================================================

fn switch_default_zss_rule(error: bool) -> [u8]^ {
    if error {
        return "px-8 py-4 r-6 bg-fore tx-ink bd-err bw-2 foc:bd-err dis:bg-dis dis:tx-dis dis:bd-dis";
    }
    return "px-8 py-4 r-6 bg-fore tx-ink bd-line bw-1 foc:bd-main dis:bg-dis dis:tx-dis dis:bd-dis";
}

fn switch_effective_zss_rule(base_rule: [u8]^, has_custom_rule: bool, error: bool) -> Vec<u8> {
    if !has_custom_rule {
        return clone_bytes(switch_default_zss_rule(error));
    }
    var out = clone_bytes(base_rule);
    if error {
        append_bytes(out~, " bd-err bw-2 foc:bd-err dis:bg-dis dis:tx-dis dis:bd-dis");
    }
    return out;
}

pub struct SwitchConfig {
    pub label_src: zui_controls.TextSource,
    pub semantic_src: zui_controls.TextSource,
    pub value_binding: zui_controls.ControlledValue,
    pub disabled_src: zui_controls.BoolSource,
    pub error: bool,
    pub zss_rule: Vec<u8>,
    pub has_custom_zss_rule: bool,
    pub zss_binding: zui_controls.ZssBinding,
}

impl SwitchConfig {
    pub fn controlled(
        label_src: zui_controls.TextSource,
        checked_sig: zui_core.SigHandle,
        on_toggle_action: u32,
    ) -> SwitchConfig {
        return SwitchConfig {
            label_src: label_src,
            semantic_src: zui_controls.TextSource.same_as_label(),
            value_binding: zui_controls.ControlledValue.controlled(checked_sig, on_toggle_action),
            disabled_src: zui_controls.BoolSource.constant(false),
            error: false,
            zss_rule: Vec.new(),
            has_custom_zss_rule: false,
            zss_binding: zui_controls.ZssBinding.none(),
        };
    }

    pub fn uncontrolled(
        label_src: zui_controls.TextSource,
        initial_checked: bool,
        on_toggle_action: u32,
    ) -> SwitchConfig {
        return SwitchConfig {
            label_src: label_src,
            semantic_src: zui_controls.TextSource.same_as_label(),
            value_binding: zui_controls.ControlledValue.uncontrolled(initial_checked, on_toggle_action),
            disabled_src: zui_controls.BoolSource.constant(false),
            error: false,
            zss_rule: Vec.new(),
            has_custom_zss_rule: false,
            zss_binding: zui_controls.ZssBinding.none(),
        };
    }

    pub fn with_semantic(self, semantic_src: zui_controls.TextSource) -> SwitchConfig {
        var cfg = self;
        cfg.semantic_src = semantic_src;
        return cfg;
    }

    pub fn with_disabled(self, disabled_src: zui_controls.BoolSource) -> SwitchConfig {
        var cfg = self;
        cfg.disabled_src = disabled_src;
        return cfg;
    }

    pub fn with_error(self, error: bool) -> SwitchConfig {
        var cfg = self;
        cfg.error = error;
        return cfg;
    }

    pub fn with_zss_rule(self, zss_rule: [u8]^) -> SwitchConfig {
        var cfg = self;
        cfg.zss_rule = clone_bytes(zss_rule);
        cfg.has_custom_zss_rule = true;
        return cfg;
    }

    pub fn with_zss_binding(self, binding: zui_controls.ZssBinding) -> SwitchConfig {
        var cfg = self;
        cfg.zss_binding = binding;
        return cfg;
    }

    pub fn with_size(self, width: f64, height: f64) -> SwitchConfig {
        var cfg = self;
        cfg.zss_binding.base_params.has_width = true;
        cfg.zss_binding.base_params.width = width;
        cfg.zss_binding.base_params.has_height = true;
        cfg.zss_binding.base_params.height = height;
        return cfg;
    }
}

pub struct SwitchToggleResult {
    pub requested: bool,
    pub accepted: bool,
    pub rejected: bool,
    pub next_checked: bool,
    pub current_checked: bool,
    pub action_id: u32,
}

impl SwitchToggleResult {
    pub fn ignored(current_checked: bool, action_id: u32) -> SwitchToggleResult {
        return SwitchToggleResult {
            requested: false,
            accepted: false,
            rejected: false,
            next_checked: current_checked,
            current_checked: current_checked,
            action_id: action_id,
        };
    }
}

pub struct SwitchField {
    pub node_id: u64,
    pub scope: zui_core.ScopeHandle,
    pub action_id: u32,
    pub controlled: bool,
    pub checked_sig: zui_core.SigHandle,
    pub local_checked: bool,
    pub error: bool,
    pub request_count: u64,
    pub accept_count: u64,
    pub reject_count: u64,
    pub unmounted: bool,
    base_zss_rule: Vec<u8>,
    has_custom_zss_rule: bool,
}

impl SwitchField {
    pub fn mount(
        tree: zui_controls.ControlTree~,
        graph: zui_core.ReactiveGraph^,
        scope: zui_core.ScopeHandle,
        parent_id: u64,
        cfg: SwitchConfig,
    ) -> SwitchField {
        let is_ctrl = cfg.value_binding.is_controlled();
        let sig = cfg.value_binding.source_sig;
        let act_id = cfg.value_binding.on_toggle_action;
        let init_checked = cfg.value_binding.resolve(graph);
        let base_rule = clone_bytes(cfg.zss_rule.as_slice());
        let eff_rule = switch_effective_zss_rule(
            base_rule.as_slice(),
            cfg.has_custom_zss_rule,
            cfg.error,
        );

        let nid = zui_controls.declare_controlled_switch(
            tree,
            graph,
            scope,
            parent_id,
            cfg.label_src,
            cfg.semantic_src,
            cfg.value_binding,
            cfg.disabled_src,
            eff_rule.as_slice(),
            cfg.zss_binding,
        );

        return SwitchField {
            node_id: nid,
            scope: scope,
            action_id: act_id,
            controlled: is_ctrl,
            checked_sig: sig,
            local_checked: init_checked,
            error: cfg.error,
            request_count: 0u64,
            accept_count: 0u64,
            reject_count: 0u64,
            unmounted: false,
            base_zss_rule: base_rule,
            has_custom_zss_rule: cfg.has_custom_zss_rule,
        };
    }

    pub fn is_checked(self^, graph: zui_core.ReactiveGraph^) -> bool {
        if self.controlled && self.checked_sig.is_valid() {
            graph.get_bool(self.checked_sig) match {
                .ok(v) => { return v; }
                .err(_) => { return self.local_checked; }
            };
        }
        return self.local_checked;
    }

    pub fn is_disabled(self^, tree: zui_controls.ControlTree^) -> bool {
        if self.unmounted { return true; }
        let idx = tree.find_index_by_node_id(self.node_id);
        if idx < 0 { return true; }
        return tree.is_effectively_disabled(idx);
    }

    pub fn owns_node(self^, nid: u64) -> bool {
        return nid != 0u64 && nid == self.node_id;
    }

    pub fn request_toggle(
        self~,
        tree: zui_controls.ControlTree~,
        graph: zui_core.ReactiveGraph~,
        allow_change: bool,
    ) -> SwitchToggleResult {
        let cur = self.is_checked(graph.*^);
        if self.unmounted || self.is_disabled(tree.*^) {
            return SwitchToggleResult.ignored(cur, self.action_id);
        }

        self.request_count += 1u64;
        let target = !cur;

        if self.controlled {
            if allow_change {
                if self.checked_sig.is_valid() {
                    let _ = graph.set_bool(self.checked_sig, target);
                }
                self.local_checked = target;
                let _ = tree.set_node_checked(self.node_id, target);
                self.accept_count += 1u64;
                return SwitchToggleResult {
                    requested: true,
                    accepted: true,
                    rejected: false,
                    next_checked: target,
                    current_checked: target,
                    action_id: self.action_id,
                };
            }
            // Rejected: leave `checked_sig` untouched and enforce confirmed visual/semantic state!
            self.local_checked = cur;
            self.reject_count += 1u64;
            let _ = tree.set_node_checked(self.node_id, cur);
            return SwitchToggleResult {
                requested: true,
                accepted: false,
                rejected: true,
                next_checked: target,
                current_checked: cur,
                action_id: self.action_id,
            };
        }

        // Uncontrolled mode: toggles local state directly and retains across repaints/syncs.
        self.local_checked = target;
        let _ = tree.set_node_checked(self.node_id, target);
        self.accept_count += 1u64;
        return SwitchToggleResult {
            requested: true,
            accepted: true,
            rejected: false,
            next_checked: target,
            current_checked: target,
            action_id: self.action_id,
        };
    }

    // External model update: updates signal cleanly WITHOUT incrementing `request_count`!
    pub fn set_external_checked(self~, graph: zui_core.ReactiveGraph~, value: bool) {
        if self.unmounted { return; }
        self.local_checked = value;
        if self.controlled && self.checked_sig.is_valid() {
            let _ = graph.set_bool(self.checked_sig, value);
        }
    }

    pub fn set_error(self~, tree: zui_controls.ControlTree~, error: bool) {
        if self.unmounted { return; }
        self.error = error;
        let eff = switch_effective_zss_rule(
            self.base_zss_rule.as_slice(),
            self.has_custom_zss_rule,
            error,
        );
        let _ = tree.set_node_style_tokens(self.node_id, eff.as_slice());
    }

    pub fn set_size(self~, tree: zui_controls.ControlTree~, width: f64, height: f64) {
        if self.unmounted { return; }
        let idx = tree.find_index_by_node_id(self.node_id);
        if idx < 0 { return; }
        var dyn_p = tree.nodes.as_slice()[idx].dynamic_style;
        dyn_p.has_width = true;
        dyn_p.width = width;
        dyn_p.has_height = true;
        dyn_p.height = height;
        let _ = tree.set_node_dynamic_style(self.node_id, dyn_p);

        // Keep binder's base_params aligned so future paint-only signal syncs preserve resized dimensions.
        let bcount = tree.binder.bindings.len();
        var bi: i64 = 0;
        while bi < bcount {
            if tree.binder.bindings.as_slice()[bi].active
                && tree.binder.bindings.as_slice()[bi].node_id == self.node_id
            {
                tree.binder.bindings.as_mut_slice()[bi].zss_binding.base_params.has_width = true;
                tree.binder.bindings.as_mut_slice()[bi].zss_binding.base_params.width = width;
                tree.binder.bindings.as_mut_slice()[bi].zss_binding.base_params.has_height = true;
                tree.binder.bindings.as_mut_slice()[bi].zss_binding.base_params.height = height;
            }
            bi += 1;
        }
    }

    pub fn unmount(self~, tree: zui_controls.ControlTree~) {
        if self.unmounted { return; }
        self.unmounted = true;
        revoke_node_and_bindings(tree, self.node_id);
    }
}
