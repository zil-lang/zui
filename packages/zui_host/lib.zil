// ZUI Platform-Agnostic Host Contract (canonical single-module lib.zil).
// Covers §5.6 TextSession, §5.7 SemanticsUpdate/Action, GM #2 Async Services, GM #1 PopupHost, §6.5 Five Lifecycles.

import std.string;
import std.utf8;
import zui_abi;
import zui_core;

// ===== text_session.zil =====
// ZUI Host Contract: Bidirectional TextSession protocol (v0.6.2 §5.6 & §6.5).
// The editor owns the single writable edit state; platform adapters (TSF / Wayland text-input /
// Android InputConnection / UIKit / Web) exchange versioned snapshots, batches, and geometry queries.


pub enum TextIndexUnit {
    Utf8Byte,
    Utf16CodeUnit,
    UnicodeScalar,
}

pub enum EditStatus {
    Accepted,
    DuplicateIgnored,
    SessionRevoked,
    StaleRevision,
    InvalidRange,
    InvalidUtf8,
    LimitExceeded,
    NoActivePreedit,
}

pub enum GeometryStatus {
    Valid,
    Offscreen,
    LayoutPending,
    SessionRevoked,
}

pub struct CaretGeometryResult {
    pub status: GeometryStatus,
    pub rect: zui_abi.RectF,
    pub doc_rev: u64,
    pub edit_seq: u64,
}

pub struct TextSnapshot {
    pub session: zui_abi.SessionId,
    pub binding: zui_abi.BindingId,
    pub doc_rev: u64,
    pub edit_seq: u64,
    pub committed_byte_len: i64,
    pub sel_anchor_byte: i64,
    pub sel_active_byte: i64,
    pub preedit_active: bool,
    pub preedit_replace_start: i64,
    pub preedit_replace_end: i64,
    pub preedit_cursor_byte: i64,
    pub is_password: bool,
    pub surrounding_text: string.String,
    pub preedit_text: string.String,
}

fn byte_limit_default() -> i64 { return 1048576; }

fn is_valid_utf8_boundary(bytes: [u8]^, off: i64) -> bool {
    if off < 0 || off > bytes.len() { return false; }
    if off == 0 || off == bytes.len() { return true; }
    // Continuation bytes are 10xxxxxx (0x80..0xBF = 128..191).
    let b = bytes[off];
    return b < 128u8 || b >= 192u8;
}

// Convert UTF-8 byte offset -> Unicode scalar index on valid UTF-8 bytes.
pub fn utf8_byte_to_scalar(bytes: [u8]^, byte_off: i64) -> i64 {
    if !is_valid_utf8_boundary(bytes, byte_off) { return -1; }
    var at: i64 = 0;
    var count: i64 = 0;
    while at < byte_off {
        let sc = utf8.decode(bytes, at);
        if sc.status != 1 { return -1; }
        at = sc.next;
        count += 1;
    }
    return count;
}

// Convert UTF-16 code-unit offset -> UTF-8 byte offset on valid UTF-8 bytes.
// Rejects splitting a surrogate pair (returns -1).
pub fn utf16_to_utf8_byte(bytes: [u8]^, utf16_off: i64) -> i64 {
    if utf16_off < 0 { return -1; }
    var at: i64 = 0;
    var u16_pos: i64 = 0;
    while at < bytes.len() {
        if u16_pos == utf16_off { return at; }
        let sc = utf8.decode(bytes, at);
        if sc.status != 1 { return -1; }
        let units: i64 = if sc.value > 65535 { 2 } else { 1 };
        if u16_pos + units > utf16_off {
            // Landed inside a UTF-16 surrogate pair!
            return -1;
        }
        u16_pos += units;
        at = sc.next;
    }
    if u16_pos == utf16_off { return bytes.len(); }
    return -1;
}

// Convert Unicode scalar index -> UTF-8 byte offset.
pub fn scalar_to_utf8_byte(bytes: [u8]^, scalar_off: i64) -> i64 {
    if scalar_off < 0 { return -1; }
    let b = utf8.locate(bytes, scalar_off, scalar_off);
    if b.error >= 0 || b.first < 0 { return -1; }
    return b.first;
}

fn convert_to_utf8_byte(bytes: [u8]^, offset: i64, unit: TextIndexUnit) -> i64 {
    return unit match {
        TextIndexUnit.Utf8Byte => if is_valid_utf8_boundary(bytes, offset) { offset } else { -1 },
        TextIndexUnit.Utf16CodeUnit => utf16_to_utf8_byte(bytes, offset),
        TextIndexUnit.UnicodeScalar => scalar_to_utf8_byte(bytes, offset),
    };
}

// Authoritative single-writer TextSession owned by the ZUI editor instance.
pub struct TextSession {
    pub session: zui_abi.SessionId,
    pub binding: zui_abi.BindingId,
    pub active: bool,
    pub is_password: bool,
    pub doc_rev: u64,
    pub edit_seq: u64,
    pub last_applied_seq: u64,
    pub batch_depth: i32,
    pub pending_notify: bool,
    pub committed: string.String,
    pub sel_anchor_byte: i64,
    pub sel_active_byte: i64,
    pub preedit_active: bool,
    pub preedit_replace_start: i64,
    pub preedit_replace_end: i64,
    pub preedit_cursor_byte: i64,
    pub preedit: string.String,
    pub has_caret_geom: bool,
    pub caret_rect: zui_abi.RectF,
    pub caret_env_rev: u64,
    pub local_candidate_preserved: bool,
}

impl TextSession {
    pub fn open(
        session: zui_abi.SessionId,
        binding: zui_abi.BindingId,
        initial_text: [u8]^,
        doc_rev: u64,
        is_password: bool,
    ) -> TextSession {
        var doc = string.empty();
        string.append(doc~, initial_text, byte_limit_default()) match {
            .ok(_) => {}
            .err(_) => {}
        };
        let end_b = string.byte_len(doc^);
        return TextSession {
            session: session,
            binding: binding,
            active: session.is_valid() && binding.is_valid(),
            is_password: is_password,
            doc_rev: doc_rev,
            edit_seq: 1u64,
            last_applied_seq: 0u64,
            batch_depth: 0,
            pending_notify: false,
            committed: doc,
            sel_anchor_byte: end_b,
            sel_active_byte: end_b,
            preedit_active: false,
            preedit_replace_start: end_b,
            preedit_replace_end: end_b,
            preedit_cursor_byte: 0,
            preedit: string.empty(),
            has_caret_geom: false,
            caret_rect: zui_abi.RectF.zero(),
            caret_env_rev: 0u64,
            local_candidate_preserved: false,
        };
    }

    // Revoke this session immediately (e.g., on host_view swap or edit target unmount).
    // Preserves committed text and marks any unconfirmed preedit as local candidate (NEVER auto-commits!).
    pub fn revoke(self~) {
        self.active = false;
        self.has_caret_geom = false;
        if self.preedit_active {
            self.local_candidate_preserved = true;
            self.preedit_active = false;
        }
    }

    // Rebind surviving committed text & draft onto a new HostView/SessionId (§6.5 recovery).
    pub fn rebind_session(self~, next_session: zui_abi.SessionId) {
        self.session = next_session;
        self.active = next_session.is_valid() && self.binding.is_valid();
        self.has_caret_geom = false;
        self.last_applied_seq = 0u64;
    }

    // Surface detach invalidates spatial caret geometry WITHOUT revoking a valid text session (§6.5).
    pub fn on_surface_detached(self~) {
        self.has_caret_geom = false;
    }

    pub fn update_caret_geometry(self~, rect: zui_abi.RectF, env_rev: u64) {
        self.caret_rect = rect;
        self.caret_env_rev = env_rev;
        self.has_caret_geom = true;
    }

    pub fn query_caret_geometry(self^, caller: zui_abi.SessionId, expected_env_rev: u64) -> CaretGeometryResult {
        if !self.active || !self.session.eq(caller) {
            return CaretGeometryResult {
                status: GeometryStatus.SessionRevoked,
                rect: zui_abi.RectF.zero(),
                doc_rev: self.doc_rev,
                edit_seq: self.edit_seq,
            };
        }
        if !self.has_caret_geom || self.caret_env_rev != expected_env_rev {
            return CaretGeometryResult {
                status: GeometryStatus.LayoutPending,
                rect: zui_abi.RectF.zero(),
                doc_rev: self.doc_rev,
                edit_seq: self.edit_seq,
            };
        }
        return CaretGeometryResult {
            status: GeometryStatus.Valid,
            rect: self.caret_rect,
            doc_rev: self.doc_rev,
            edit_seq: self.edit_seq,
        };
    }

    pub fn begin_batch(self~, caller: zui_abi.SessionId) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        self.batch_depth += 1;
        return EditStatus.Accepted;
    }

    // Returns true if outermost batch closed with pending external notifications.
    pub fn end_batch(self~, caller: zui_abi.SessionId) -> bool {
        if !self.active || !self.session.eq(caller) { return false; }
        if self.batch_depth > 0 {
            self.batch_depth -= 1;
        }
        if self.batch_depth == 0 && self.pending_notify {
            self.pending_notify = false;
            return true;
        }
        return false;
    }

    pub fn snapshot(self^) -> TextSnapshot {
        var surrounding = string.empty();
        var pre = string.empty();
        // Password fields NEVER expose plaintext in snapshots / surrounding queries (§5.6).
        if !self.is_password {
            string.clone(self.committed^, byte_limit_default()) match {
                .ok(s) => { surrounding = s; }
                .err(_) => {}
            };
            string.clone(self.preedit^, byte_limit_default()) match {
                .ok(s) => { pre = s; }
                .err(_) => {}
            };
        }
        return TextSnapshot {
            session: self.session,
            binding: self.binding,
            doc_rev: self.doc_rev,
            edit_seq: self.edit_seq,
            committed_byte_len: string.byte_len(self.committed^),
            sel_anchor_byte: self.sel_anchor_byte,
            sel_active_byte: self.sel_active_byte,
            preedit_active: self.preedit_active,
            preedit_replace_start: self.preedit_replace_start,
            preedit_replace_end: self.preedit_replace_end,
            preedit_cursor_byte: self.preedit_cursor_byte,
            is_password: self.is_password,
            surrounding_text: surrounding,
            preedit_text: pre,
        };
    }

    pub fn set_selection(
        self~,
        caller: zui_abi.SessionId,
        base_doc_rev: u64,
        req_seq: u64,
        unit: TextIndexUnit,
        anchor: i64,
        active: i64,
    ) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        if req_seq != 0u64 && req_seq <= self.last_applied_seq { return EditStatus.DuplicateIgnored; }
        if base_doc_rev != self.doc_rev { return EditStatus.StaleRevision; }
        let bytes = string.as_bytes(self.committed^);
        let a_b = convert_to_utf8_byte(bytes, anchor, unit);
        let b_b = convert_to_utf8_byte(bytes, active, unit);
        if a_b < 0 || b_b < 0 { return EditStatus.InvalidRange; }
        self.sel_anchor_byte = a_b;
        self.sel_active_byte = b_b;
        if req_seq != 0u64 { self.last_applied_seq = req_seq; }
        self.edit_seq += 1u64;
        if self.batch_depth > 0 { self.pending_notify = true; }
        return EditStatus.Accepted;
    }

    // Update IME preedit without mutating committed document (§5.6).
    pub fn set_preedit(
        self~,
        caller: zui_abi.SessionId,
        base_doc_rev: u64,
        req_seq: u64,
        preedit_utf8: [u8]^,
        cursor_byte: i64,
    ) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        if req_seq != 0u64 && req_seq <= self.last_applied_seq { return EditStatus.DuplicateIgnored; }
        if base_doc_rev != self.doc_rev { return EditStatus.StaleRevision; }
        if utf8.locate(preedit_utf8, 0, 0).error >= 0 { return EditStatus.InvalidUtf8; }
        if !is_valid_utf8_boundary(preedit_utf8, cursor_byte) { return EditStatus.InvalidRange; }

        if !self.preedit_active {
            let lo = zui_abi.i64_min(self.sel_anchor_byte, self.sel_active_byte);
            let hi = zui_abi.i64_max(self.sel_anchor_byte, self.sel_active_byte);
            self.preedit_replace_start = lo;
            self.preedit_replace_end = hi;
            self.preedit_active = true;
        }
        string.clear(self.preedit~);
        string.append(self.preedit~, preedit_utf8, byte_limit_default()) match {
            .ok(_) => {}
            .err(_) => { return EditStatus.LimitExceeded; }
        };
        self.preedit_cursor_byte = cursor_byte;
        self.local_candidate_preserved = false;
        if req_seq != 0u64 { self.last_applied_seq = req_seq; }
        self.edit_seq += 1u64;
        if self.batch_depth > 0 { self.pending_notify = true; }
        return EditStatus.Accepted;
    }

    // Commit IME composition once (produces exactly ONE document mutation & doc_rev increment).
    pub fn commit_preedit(
        self~,
        caller: zui_abi.SessionId,
        base_doc_rev: u64,
        req_seq: u64,
        committed_utf8: [u8]^,
    ) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        if req_seq != 0u64 && req_seq <= self.last_applied_seq { return EditStatus.DuplicateIgnored; }
        if base_doc_rev != self.doc_rev { return EditStatus.StaleRevision; }
        if utf8.locate(committed_utf8, 0, 0).error >= 0 { return EditStatus.InvalidUtf8; }

        let start_b = if self.preedit_active {
            self.preedit_replace_start
        } else {
            zui_abi.i64_min(self.sel_anchor_byte, self.sel_active_byte)
        };
        let end_b = if self.preedit_active {
            self.preedit_replace_end
        } else {
            zui_abi.i64_max(self.sel_anchor_byte, self.sel_active_byte)
        };

        let bytes = string.as_bytes(self.committed^);
        let start_sc = utf8_byte_to_scalar(bytes, start_b);
        let end_sc = utf8_byte_to_scalar(bytes, end_b);
        if start_sc < 0 || end_sc < start_sc { return EditStatus.InvalidRange; }

        string.replace(self.committed~, start_sc, end_sc, committed_utf8, byte_limit_default()) match {
            .ok(_) => {}
            .err(_) => { return EditStatus.LimitExceeded; }
        };

        let new_caret = start_b + committed_utf8.len();
        self.sel_anchor_byte = new_caret;
        self.sel_active_byte = new_caret;
        string.clear(self.preedit~);
        self.preedit_active = false;
        self.preedit_cursor_byte = 0;
        self.local_candidate_preserved = false;
        if req_seq != 0u64 { self.last_applied_seq = req_seq; }
        self.doc_rev += 1u64;
        self.edit_seq += 1u64;
        if self.batch_depth > 0 { self.pending_notify = true; }
        return EditStatus.Accepted;
    }

    pub fn cancel_preedit(self~, caller: zui_abi.SessionId, req_seq: u64) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        if req_seq != 0u64 && req_seq <= self.last_applied_seq { return EditStatus.DuplicateIgnored; }
        if !self.preedit_active { return EditStatus.NoActivePreedit; }
        string.clear(self.preedit~);
        self.preedit_active = false;
        self.preedit_cursor_byte = 0;
        if req_seq != 0u64 { self.last_applied_seq = req_seq; }
        self.edit_seq += 1u64;
        if self.batch_depth > 0 { self.pending_notify = true; }
        return EditStatus.Accepted;
    }

    // Replace explicit range in platform units (e.g., UTF-16 for Win32 TSF / Android, UTF-8 for Linux).
    pub fn replace_range(
        self~,
        caller: zui_abi.SessionId,
        base_doc_rev: u64,
        req_seq: u64,
        unit: TextIndexUnit,
        start_off: i64,
        end_off: i64,
        insertion: [u8]^,
    ) -> EditStatus {
        if !self.active || !self.session.eq(caller) { return EditStatus.SessionRevoked; }
        if req_seq != 0u64 && req_seq <= self.last_applied_seq { return EditStatus.DuplicateIgnored; }
        if base_doc_rev != self.doc_rev { return EditStatus.StaleRevision; }
        if utf8.locate(insertion, 0, 0).error >= 0 { return EditStatus.InvalidUtf8; }
        let bytes = string.as_bytes(self.committed^);
        let start_b = convert_to_utf8_byte(bytes, start_off, unit);
        let end_b = convert_to_utf8_byte(bytes, end_off, unit);
        if start_b < 0 || end_b < start_b { return EditStatus.InvalidRange; }
        let start_sc = utf8_byte_to_scalar(bytes, start_b);
        let end_sc = utf8_byte_to_scalar(bytes, end_b);
        if start_sc < 0 || end_sc < start_sc { return EditStatus.InvalidRange; }

        string.replace(self.committed~, start_sc, end_sc, insertion, byte_limit_default()) match {
            .ok(_) => {}
            .err(_) => { return EditStatus.LimitExceeded; }
        };
        let new_caret = start_b + insertion.len();
        self.sel_anchor_byte = new_caret;
        self.sel_active_byte = new_caret;
        if req_seq != 0u64 { self.last_applied_seq = req_seq; }
        self.doc_rev += 1u64;
        self.edit_seq += 1u64;
        if self.batch_depth > 0 { self.pending_notify = true; }
        return EditStatus.Accepted;
    }

    pub fn committed_bytes(self^) -> [u8]^ {
        return string.as_bytes(self.committed^);
    }

    pub fn preedit_bytes(self^) -> [u8]^ {
        return string.as_bytes(self.preedit^);
    }
}

// ===== semantics.zil =====
// ZUI Host Contract: Assistive Technology SemanticsUpdate & SemanticsAction (v0.6.2 §5.7).
// Platform adapters (Windows UIA, Linux AT-SPI, Apple NSAccessibility, Android virtual nodes, Web a11y DOM)
// consume these atomic updates and dispatch liveness-checked SemanticsActions.


pub enum SemanticsRole {
    Root,
    Panel,
    Button,
    TextInput,
    Checkbox,
    List,
    ListItem,
    TabList,
    Tab,
    SplitPane,
    Popup,
    Status,
    Canvas,
}

// Action bitmask constants.
pub fn act_click() -> u32 { return 1u32; }
pub fn act_focus() -> u32 { return 2u32; }
pub fn act_set_value() -> u32 { return 4u32; }
pub fn act_toggle() -> u32 { return 8u32; }
pub fn act_scroll_into_view() -> u32 { return 16u32; }
pub fn act_materialize_key() -> u32 { return 32u32; }
pub fn act_expand() -> u32 { return 64u32; }
pub fn act_collapse() -> u32 { return 128u32; }
pub fn act_cancel() -> u32 { return 256u32; }

pub struct SemanticsFlags {
    pub enabled: bool,
    pub focusable: bool,
    pub focused: bool,
    pub selected: bool,
    pub checked: bool,
    pub expanded: bool,
    pub read_only: bool,
    pub password: bool,
    pub hidden: bool,
    pub modal: bool,
    pub incomplete_content: bool,
}

impl SemanticsFlags {
    pub fn default_flags() -> SemanticsFlags {
        return SemanticsFlags {
            enabled: true,
            focusable: false,
            focused: false,
            selected: false,
            checked: false,
            expanded: false,
            read_only: false,
            password: false,
            hidden: false,
            modal: false,
            incomplete_content: false,
        };
    }
}

pub struct SemanticsNode {
    pub node_id: u64,
    pub binding: zui_abi.BindingId,
    pub role: SemanticsRole,
    pub name: string.String,
    pub value: string.String,
    pub flags: SemanticsFlags,
    pub action_mask: u32,
    pub has_bounds: bool,
    pub bounds: zui_abi.RectF,
    pub parent_id: u64,
    pub item_key: zui_abi.ItemKey,
    pub instance_key: zui_abi.InstanceKey,
}

impl SemanticsNode {
    pub fn new(
        node_id: u64,
        binding: zui_abi.BindingId,
        role: SemanticsRole,
        name_utf8: [u8]^,
        value_utf8: [u8]^,
        flags: SemanticsFlags,
        action_mask: u32,
        parent_id: u64,
    ) -> SemanticsNode {
        var name_s = string.empty();
        string.append(name_s~, name_utf8, 65536) match { .ok(_) => {} .err(_) => {} };
        var val_s = string.empty();
        // Password values MUST NOT leak into accessibility tree (§5.6 / §5.7).
        if !flags.password {
            string.append(val_s~, value_utf8, 65536) match { .ok(_) => {} .err(_) => {} };
        }
        return SemanticsNode {
            node_id: node_id,
            binding: binding,
            role: role,
            name: name_s,
            value: val_s,
            flags: flags,
            action_mask: action_mask,
            has_bounds: false,
            bounds: zui_abi.RectF.zero(),
            parent_id: parent_id,
            item_key: zui_abi.ItemKey.invalid(),
            instance_key: zui_abi.InstanceKey.invalid(),
        };
    }
}

pub enum SemanticsActionOutcome {
    Accepted,
    RejectedStaleTree,
    RejectedRevokedNode,
    RejectedDisabled,
    RejectedIncompleteContent,
    RejectedUnsupportedAction,
}

pub struct SemanticsActionRequest {
    pub root: zui_abi.RootId,
    pub tree_gen: u64,
    pub node_id: u64,
    pub binding: zui_abi.BindingId,
    pub action_bit: u32,
    pub item_key: zui_abi.ItemKey,
}

pub struct SemanticsUpdateSummary {
    pub root: zui_abi.RootId,
    pub tree_gen: u64,
    pub base_rev: u64,
    pub next_rev: u64,
    pub is_full_snapshot: bool,
    pub node_count: i64,
    pub focused_node_id: u64,
    pub needs_full_resync: bool,
}

pub struct SemanticsTree {
    pub root: zui_abi.RootId,
    pub tree_gen: u64,
    pub rev: u64,
    pub subscriber_count: i64,
    pub focused_node_id: u64,
    pub nodes: Vec<SemanticsNode>,
}

impl SemanticsTree {
    pub fn new(root: zui_abi.RootId) -> SemanticsTree {
        return SemanticsTree {
            root: root,
            tree_gen: 1u64,
            rev: 0u64,
            subscriber_count: 0,
            focused_node_id: 0u64,
            nodes: Vec.new(),
        };
    }

    pub fn clear_nodes(self~) {
        self.nodes.truncate(0);
        self.focused_node_id = 0u64;
    }

    // Add or update a node while enforcing single active focus invariant (§5.7).
    pub fn push_node(self~, node: SemanticsNode) {
        var n = node;
        if n.flags.focused {
            if self.focused_node_id != 0u64 && self.focused_node_id != n.node_id {
                // Clear previous focus so two nodes can never both claim active focus.
                var i: i64 = 0;
                while i < self.nodes.len() {
                    if self.nodes.as_slice()[i].node_id == self.focused_node_id {
                        self.nodes.as_mut_slice()[i].flags.focused = false;
                    }
                    i += 1;
                }
            }
            self.focused_node_id = n.node_id;
        }
        self.nodes.push(n);
    }

    pub fn publish_snapshot(self~) -> SemanticsUpdateSummary {
        let base = self.rev;
        self.rev += 1u64;
        return SemanticsUpdateSummary {
            root: self.root,
            tree_gen: self.tree_gen,
            base_rev: base,
            next_rev: self.rev,
            is_full_snapshot: true,
            node_count: self.nodes.len(),
            focused_node_id: self.focused_node_id,
            needs_full_resync: false,
        };
    }

    // Subscriber reconciliation: mismatched base_rev forces full resync instead of dangling delta.
    pub fn subscribe_or_delta(self~, client_base_rev: u64) -> SemanticsUpdateSummary {
        if self.subscriber_count == 0 {
            self.subscriber_count = 1;
            return SemanticsUpdateSummary {
                root: self.root,
                tree_gen: self.tree_gen,
                base_rev: 0u64,
                next_rev: self.rev,
                is_full_snapshot: true,
                node_count: self.nodes.len(),
                focused_node_id: self.focused_node_id,
                needs_full_resync: false,
            };
        }
        let mismatch = client_base_rev != self.rev;
        return SemanticsUpdateSummary {
            root: self.root,
            tree_gen: self.tree_gen,
            base_rev: client_base_rev,
            next_rev: self.rev,
            is_full_snapshot: mismatch,
            node_count: self.nodes.len(),
            focused_node_id: self.focused_node_id,
            needs_full_resync: mismatch,
        };
    }

    // Invalidate spatial bounds when surface detaches (logic & name remain queryable!).
    pub fn invalidate_bounds(self~) {
        var i: i64 = 0;
        while i < self.nodes.len() {
            self.nodes.as_mut_slice()[i].has_bounds = false;
            i += 1;
        }
    }

    // HostView swap rotates tree_gen so stale AT handles from the old view are cleanly rejected.
    pub fn rotate_generation(self~) {
        zui_abi.next_gen(self.tree_gen) match {
            Option.Some(g) => { self.tree_gen = g; }
            Option.None() => { self.tree_gen = 0u64; }
        };
        self.invalidate_bounds();
    }

    // Validate incoming SemanticsAction against live BindingId, flags, and IncompleteContent (§5.7 & §6.1).
    pub fn validate_action(self^, req: SemanticsActionRequest) -> SemanticsActionOutcome {
        if !self.root.eq(req.root) || self.tree_gen == 0u64 || self.tree_gen != req.tree_gen {
            return SemanticsActionOutcome.RejectedStaleTree;
        }
        var i: i64 = 0;
        let s = self.nodes.as_slice();
        while i < s.len() {
            if s[i].node_id == req.node_id {
                if !s[i].binding.eq(req.binding) {
                    return SemanticsActionOutcome.RejectedRevokedNode;
                }
                if !s[i].flags.enabled || s[i].flags.hidden {
                    return SemanticsActionOutcome.RejectedDisabled;
                }
                // §6.1: IncompleteContent disables confirm actions while preserving Cancel.
                if s[i].flags.incomplete_content && (req.action_bit & act_cancel()) == 0u32 {
                    return SemanticsActionOutcome.RejectedIncompleteContent;
                }
                if (s[i].action_mask & req.action_bit) == 0u32 {
                    return SemanticsActionOutcome.RejectedUnsupportedAction;
                }
                return SemanticsActionOutcome.Accepted;
            }
            i += 1;
        }
        return SemanticsActionOutcome.RejectedRevokedNode;
    }
}

// ===== async_services.zil =====
// ZUI Host Contract: GM Rule #2 Async-Only Clipboard, File Picker, and Drag-and-Drop Hub.
// Shared layers MUST NOT call synchronous blocking clipboard reads.
// Every request requires a valid GestureToken and returns a liveness-checked AsyncReqTicket receipt.


pub fn service_max_payload_bytes() -> i64 { return 1048576; } // 1 MiB UTF-8 payload cap

pub enum ServiceKind {
    ClipboardReadText,
    ClipboardWriteText,
    FilePickOpen,
    FilePickSave,
    DragDropReceive,
}

pub enum ServiceStatus {
    Pending,
    Fulfilled,
    DeniedNoGesture,
    DeniedPermission,
    PayloadTooLarge,
    Revoked,
    Cancelled,
    Unsupported,
}

pub struct PendingServiceReq {
    pub ticket: zui_abi.AsyncReqTicket,
    pub kind: ServiceKind,
    pub status: ServiceStatus,
    pub payload: string.String,
}

pub struct ServiceReceipt {
    pub ticket: zui_abi.AsyncReqTicket,
    pub kind: ServiceKind,
    pub status: ServiceStatus,
    pub payload: string.String,
}

pub struct AsyncServiceHub {
    pub root: zui_abi.RootId,
    pub caps: zui_abi.HostCapabilities,
    pub next_seq: u64,
    pub entries: Vec<PendingServiceReq>,
    pub discarded_stale_completions: i64,
}

impl AsyncServiceHub {
    pub fn new(root: zui_abi.RootId, caps: zui_abi.HostCapabilities) -> AsyncServiceHub {
        return AsyncServiceHub {
            root: root,
            caps: caps,
            next_seq: 1u64,
            entries: Vec.new(),
            discarded_stale_completions: 0,
        };
    }

    pub fn pending_count(self^) -> i64 {
        var count: i64 = 0;
        let s = self.entries.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            let is_pending = s[i].status match { ServiceStatus.Pending => true, _ => false };
            if is_pending {
                count += 1;
            }
            i += 1;
        }
        return count;
    }

    fn supports_kind(self^, kind: ServiceKind) -> bool {
        return kind match {
            ServiceKind.ClipboardReadText => self.caps.has_clipboard_async,
            ServiceKind.ClipboardWriteText => self.caps.has_clipboard_async,
            ServiceKind.FilePickOpen => self.caps.has_file_pick_async,
            ServiceKind.FilePickSave => self.caps.has_file_pick_async,
            ServiceKind.DragDropReceive => self.caps.has_dnd_async,
        };
    }

    pub fn submit_request(
        self~,
        kind: ServiceKind,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        write_payload: [u8]^,
    ) -> ServiceReceipt {
        let seq = self.next_seq;
        self.next_seq += 1u64;
        let ticket = zui_abi.AsyncReqTicket.new(self.root, owner_gen, slot, slot_gen, seq);

        if !self.supports_kind(kind) {
            return ServiceReceipt {
                ticket: ticket,
                kind: kind,
                status: ServiceStatus.Unsupported,
                payload: string.empty(),
            };
        }
        if !gesture.is_valid() || !gesture.root.eq(self.root) {
            return ServiceReceipt {
                ticket: ticket,
                kind: kind,
                status: ServiceStatus.DeniedNoGesture,
                payload: string.empty(),
            };
        }
        if write_payload.len() > service_max_payload_bytes() {
            // Over-cap payload MUST be rejected BEFORE queueing — NEVER enqueue an empty `""` write!
            return ServiceReceipt {
                ticket: ticket,
                kind: kind,
                status: ServiceStatus.PayloadTooLarge,
                payload: string.empty(),
            };
        }

        // Intentional empty string (`write_payload.len() == 0`) is valid and enqueues cleanly;
        // any non-empty bounded copy failure is rejected immediately without enqueueing.
        var data = string.empty();
        if write_payload.len() > 0 {
            let copied = string.append(data~, write_payload, service_max_payload_bytes()) match {
                .ok(_) => true,
                .err(_) => false,
            };
            if !copied {
                return ServiceReceipt {
                    ticket: ticket,
                    kind: kind,
                    status: ServiceStatus.PayloadTooLarge,
                    payload: string.empty(),
                };
            }
        }
        self.entries.push(PendingServiceReq {
            ticket: ticket,
            kind: kind,
            status: ServiceStatus.Pending,
            payload: data,
        });
        return ServiceReceipt {
            ticket: ticket,
            kind: kind,
            status: ServiceStatus.Pending,
            payload: string.empty(),
        };
    }

    // Platform adapter rejects a pending request whose payload exceeds platform/service budget
    // without silently converting it to an empty string or leaving it stuck Pending.
    pub fn reject_pending_payload_too_large(self~, ticket: zui_abi.AsyncReqTicket) -> bool {
        var i: i64 = 0;
        while i < self.entries.len() {
            if self.entries.as_slice()[i].ticket.eq(ticket) {
                let st = self.entries.as_slice()[i].status;
                let is_pending = st match { ServiceStatus.Pending => true, _ => false };
                if !is_pending {
                    self.discarded_stale_completions += 1;
                    return false;
                }
                string.clear(self.entries.as_mut_slice()[i].payload~);
                self.entries.as_mut_slice()[i].status = ServiceStatus.PayloadTooLarge;
                return true;
            }
            i += 1;
        }
        self.discarded_stale_completions += 1;
        return false;
    }

    // Platform adapter delivers async completion (Win32 immediate or Wayland/Web/Mobile async).
    // Returns false if ticket was already revoked/cancelled/unknown or result exceeds payload cap.
    pub fn fulfill(self~, ticket: zui_abi.AsyncReqTicket, result_utf8: [u8]^, granted: bool) -> bool {
        var i: i64 = 0;
        while i < self.entries.len() {
            if self.entries.as_slice()[i].ticket.eq(ticket) {
                let st = self.entries.as_slice()[i].status;
                let is_pending = st match { ServiceStatus.Pending => true, _ => false };
                if !is_pending {
                    self.discarded_stale_completions += 1;
                    return false;
                }
                if !granted {
                    self.entries.as_mut_slice()[i].status = ServiceStatus.DeniedPermission;
                    return true;
                }
                if result_utf8.len() > service_max_payload_bytes() {
                    string.clear(self.entries.as_mut_slice()[i].payload~);
                    self.entries.as_mut_slice()[i].status = ServiceStatus.PayloadTooLarge;
                    return false;
                }
                string.clear(self.entries.as_mut_slice()[i].payload~);
                if result_utf8.len() > 0 {
                    let copied = string.append(
                        self.entries.as_mut_slice()[i].payload~,
                        result_utf8,
                        service_max_payload_bytes(),
                    ) match {
                        .ok(_) => true,
                        .err(_) => false,
                    };
                    if !copied {
                        string.clear(self.entries.as_mut_slice()[i].payload~);
                        self.entries.as_mut_slice()[i].status = ServiceStatus.PayloadTooLarge;
                        return false;
                    }
                }
                self.entries.as_mut_slice()[i].status = ServiceStatus.Fulfilled;
                return true;
            }
            i += 1;
        }
        self.discarded_stale_completions += 1;
        return false;
    }

    pub fn revoke_owner(self~, owner_gen: u64) {
        var i: i64 = 0;
        while i < self.entries.len() {
            if self.entries.as_slice()[i].ticket.owner_gen == owner_gen {
                let is_pending = self.entries.as_slice()[i].status match {
                    ServiceStatus.Pending => true,
                    _ => false,
                };
                if is_pending {
                    self.entries.as_mut_slice()[i].status = ServiceStatus.Revoked;
                }
            }
            i += 1;
        }
    }

    pub fn revoke_all(self~) {
        var i: i64 = 0;
        while i < self.entries.len() {
            let is_pending = self.entries.as_slice()[i].status match {
                ServiceStatus.Pending => true,
                _ => false,
            };
            if is_pending {
                self.entries.as_mut_slice()[i].status = ServiceStatus.Revoked;
            }
            i += 1;
        }
    }

    pub fn poll_status(self^, ticket: zui_abi.AsyncReqTicket) -> ServiceStatus {
        var i: i64 = 0;
        let s = self.entries.as_slice();
        while i < s.len() {
            if s[i].ticket.eq(ticket) {
                return s[i].status;
            }
            i += 1;
        }
        return ServiceStatus.Revoked;
    }

    pub fn read_fulfilled_bytes(self^, ticket: zui_abi.AsyncReqTicket) -> Option<string.String> {
        var i: i64 = 0;
        let s = self.entries.as_slice();
        while i < s.len() {
            if s[i].ticket.eq(ticket) {
                let ok = s[i].status match { ServiceStatus.Fulfilled => true, _ => false };
                if ok {
                    string.clone(s[i].payload^, service_max_payload_bytes()) match {
                        .ok(copy) => { return Option.Some(copy); }
                        .err(_) => { return Option.None(); }
                    };
                }
                return Option.None();
            }
            i += 1;
        }
        return Option.None();
    }
}

// ===== lifecycle_host.zil =====
// ZUI Host Contract: Five-Lifecycle Host Driver (§6.5), GM Rule #1 PopupHostContract,
// and first-class Windowless/Headless Consumer Host (Goal Stage 1).


pub enum PresentOutcome {
    Accepted,
    RejectedStaleSurface,
    RejectedDeviceLost,
    DeferredBackpressure,
    RejectedStaleEnv,
}

impl PresentOutcome {
    pub fn is_accepted(self^) -> bool {
        return self.* match {
            PresentOutcome.Accepted => true,
            _ => false,
        };
    }

    fn tag(self^) -> u32 {
        return self.* match {
            PresentOutcome.Accepted => 1u32,
            PresentOutcome.RejectedStaleSurface => 2u32,
            PresentOutcome.RejectedDeviceLost => 3u32,
            PresentOutcome.DeferredBackpressure => 4u32,
            PresentOutcome.RejectedStaleEnv => 5u32,
        };
    }

    pub fn eq(self^, other: PresentOutcome) -> bool {
        return self.tag() == other.tag();
    }
}

pub struct PresentReceipt {
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: u64,
    pub covered_layout_rev: u64,
    pub covered_paint_rev: u64,
    pub outcome: PresentOutcome,
}

impl PresentReceipt {
    pub fn accepted(
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        env_rev: u64,
        output_seq: u64,
        covered_layout_rev: u64,
        covered_paint_rev: u64,
    ) -> PresentReceipt {
        return PresentReceipt {
            surface: surface,
            device: device,
            env_rev: env_rev,
            output_seq: output_seq,
            covered_layout_rev: covered_layout_rev,
            covered_paint_rev: covered_paint_rev,
            outcome: PresentOutcome.Accepted,
        };
    }

    pub fn rejected(
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        env_rev: u64,
        output_seq: u64,
        outcome: PresentOutcome,
    ) -> PresentReceipt {
        return PresentReceipt {
            surface: surface,
            device: device,
            env_rev: env_rev,
            output_seq: output_seq,
            covered_layout_rev: 0u64,
            covered_paint_rev: 0u64,
            outcome: outcome,
        };
    }
}

// Unified presentation candidate metadata shared by ALL Linux/Win32/GPU exits.
// Validated against active target BEFORE touching the platform surface;
// confirmed via `HostDriver.on_present_receipt` ONLY after the real exit accepts.
pub struct PresentCandidate {
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: u64,
    pub covered_layout_rev: u64,
    pub covered_paint_rev: u64,
    pub width_px: i64,
    pub height_px: i64,
}

impl PresentCandidate {
    pub fn capture(driver: HostDriver^, output_seq: u64) -> PresentCandidate {
        let w_px = zui_abi.snap_edge(driver.env.viewport.w, driver.env.scale);
        let h_px = zui_abi.snap_edge(driver.env.viewport.h, driver.env.scale);
        return PresentCandidate {
            surface: driver.surface,
            device: driver.device,
            env_rev: driver.env.rev,
            output_seq: output_seq,
            covered_layout_rev: driver.layout_dirty_rev,
            covered_paint_rev: driver.paint_dirty_rev,
            width_px: w_px,
            height_px: h_px,
        };
    }

    pub fn from_credential(cred: zui_abi.FrameCredential) -> PresentCandidate {
        return PresentCandidate {
            surface: cred.surface,
            device: cred.device,
            env_rev: cred.env_rev,
            output_seq: cred.output_seq,
            covered_layout_rev: cred.covered_layout_rev,
            covered_paint_rev: cred.covered_paint_rev,
            width_px: cred.width_px,
            height_px: cred.height_px,
        };
    }

    pub fn to_credential(self^, scale: f64) -> zui_abi.FrameCredential {
        return zui_abi.FrameCredential.new(
            self.surface,
            self.device,
            self.env_rev,
            scale,
            self.output_seq,
            self.width_px,
            self.height_px,
            self.covered_layout_rev,
            self.covered_paint_rev,
        );
    }

    pub fn into_receipt(self^, outcome: PresentOutcome) -> PresentReceipt {
        if outcome.is_accepted() {
            return PresentReceipt.accepted(
                self.surface,
                self.device,
                self.env_rev,
                self.output_seq,
                self.covered_layout_rev,
                self.covered_paint_rev,
            );
        }
        return PresentReceipt.rejected(
            self.surface,
            self.device,
            self.env_rev,
            self.output_seq,
            outcome,
        );
    }
}

pub struct PopupRequest {
    pub popup_id: u64,
    pub owner_binding: zui_abi.BindingId,
    pub anchor: zui_abi.PopupAnchor,
    pub desired_size: zui_abi.SizeF,
    pub active: bool,
    pub resolved_rect: zui_abi.RectF,
}

pub struct StepOutcome {
    pub needs_frame: bool,
    pub earliest_deadline_ns: u64,
    pub dirty_targets: u32,
    pub remaining_work: i64,
    pub processed_events: i64,
}

// HostDriver manages the five independent lifecycles:
// Root / HostView / InputSession / Surface / Device (§6.5).
pub struct HostDriver {
    pub root: zui_abi.RootId,
    pub host_view: zui_abi.HostViewId,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub surface_attached: bool,
    pub device_ready: bool,
    pub foreground: bool,
    pub closed: bool,
    pub caps: zui_abi.HostCapabilities,
    pub env: zui_abi.LayoutEnv,
    pub active_pointer_surface: zui_abi.SurfaceId,
    pub active_pointer_down: bool,
    pub cancelled_pointer_sequences: i64,
    pub pending_wake: bool,
    pub dirty_paint: bool,
    pub dirty_layout: bool,
    pub layout_dirty_rev: u64,
    pub paint_dirty_rev: u64,
    pub last_presented_surface: zui_abi.SurfaceId,
    pub last_presented_device: zui_abi.DeviceId,
    pub last_presented_env_rev: u64,
    pub last_presented_output_seq: u64,
    pub late_present_receipts: u64,
    pub next_gesture_seq: u64,
    pub next_surface_gen: u64,
    pub next_view_gen: u64,
    pub next_device_gen: u64,
    pub next_session_gen: u64,
    pub next_deadline_id: u64,
    pub scheduler: zui_core.Scheduler,
    pub popups: Vec<PopupRequest>,
    pub services: AsyncServiceHub,
    pub a11y: SemanticsTree,
}

impl HostDriver {
    pub fn new_headless(root_id: u64, width: f64, height: f64, scale: f64) -> HostDriver {
        let root = zui_abi.RootId.new(root_id, 1u64);
        let caps = zui_abi.HostCapabilities.headless();
        return HostDriver {
            root: root,
            host_view: zui_abi.HostViewId.new(1u64, 1u64),
            surface: zui_abi.SurfaceId.new(1u64, 1u64),
            device: zui_abi.DeviceId.new(1u64, 1u64),
            surface_attached: true,
            device_ready: true,
            foreground: true,
            closed: false,
            caps: caps,
            env: zui_abi.LayoutEnv.desktop(width, height, scale, 1u64),
            active_pointer_surface: zui_abi.SurfaceId.invalid(),
            active_pointer_down: false,
            cancelled_pointer_sequences: 0,
            pending_wake: true,
            dirty_paint: true,
            dirty_layout: true,
            layout_dirty_rev: 1u64,
            paint_dirty_rev: 1u64,
            last_presented_surface: zui_abi.SurfaceId.invalid(),
            last_presented_device: zui_abi.DeviceId.invalid(),
            last_presented_env_rev: 0u64,
            last_presented_output_seq: 0u64,
            late_present_receipts: 0u64,
            next_gesture_seq: 1u64,
            next_surface_gen: 2u64,
            next_view_gen: 2u64,
            next_device_gen: 2u64,
            next_session_gen: 1u64,
            next_deadline_id: 1u64,
            scheduler: zui_core.Scheduler.new(),
            popups: Vec.new(),
            services: AsyncServiceHub.new(root, caps),
            a11y: SemanticsTree.new(root),
        };
    }

    pub fn new_with_caps(root_id: u64, width: f64, height: f64, scale: f64, caps: zui_abi.HostCapabilities) -> HostDriver {
        var h = HostDriver.new_headless(root_id, width, height, scale);
        h.caps = caps;
        h.services.caps = caps;
        return h;
    }

    pub fn mint_gesture_token(self~, timestamp_ns: u64) -> zui_abi.GestureToken {
        if self.closed || !self.host_view.is_valid() {
            return zui_abi.GestureToken.none();
        }
        let seq = self.next_gesture_seq;
        self.next_gesture_seq += 1u64;
        return zui_abi.GestureToken.new(self.root, self.host_view, seq, timestamp_ns);
    }

    pub fn mint_text_session_id(self~, slot: u32) -> zui_abi.SessionId {
        let gen = self.next_session_gen;
        self.next_session_gen += 1u64;
        return zui_abi.SessionId.new(self.root, self.host_view, slot, gen);
    }

    pub fn mark_layout_dirty(self~) {
        self.dirty_layout = true;
        self.dirty_paint = true;
        self.pending_wake = true;
        self.layout_dirty_rev += 1u64;
        self.paint_dirty_rev += 1u64;
    }

    pub fn mark_paint_dirty(self~) {
        self.dirty_paint = true;
        self.pending_wake = true;
        self.paint_dirty_rev += 1u64;
    }

    pub fn on_viewport_changed(self~, width: f64, height: f64, scale: f64) {
        self.env.viewport = zui_abi.RectF.new(0.0, 0.0, width, height);
        if scale > 0.0 {
            self.env.scale = scale;
        }
        self.env.rev += 1u64;
        self.dirty_layout = true;
        self.dirty_paint = true;
        self.pending_wake = true;
        self.layout_dirty_rev += 1u64;
        self.paint_dirty_rev += 1u64;
    }

    // §6.5 detach_surface: stop surface rendering, cancel active pointer capture on that surface,
    // invalidate spatial hit/a11y bounds, WITHOUT killing root, drafts, or valid text sessions!
    pub fn detach_surface(self~) {
        if !self.surface_attached { return; }
        self.surface_attached = false;
        self.surface = zui_abi.SurfaceId.invalid();
        self.layout_dirty_rev += 1u64;
        if self.active_pointer_down {
            self.active_pointer_down = false;
            self.active_pointer_surface = zui_abi.SurfaceId.invalid();
            self.cancelled_pointer_sequences += 1;
        }
        self.a11y.invalidate_bounds();
    }

    // §6.5 attach_surface: bind new SurfaceId generation, force full first-frame paint.
    pub fn attach_surface(self~, width: f64, height: f64, scale: f64) -> zui_abi.SurfaceId {
        let gen = self.next_surface_gen;
        self.next_surface_gen += 1u64;
        self.surface = zui_abi.SurfaceId.new(1u64, gen);
        self.surface_attached = true;
        self.env = zui_abi.LayoutEnv.desktop(width, height, scale, self.env.rev + 1u64);
        self.dirty_layout = true;
        self.dirty_paint = true;
        self.pending_wake = true;
        self.layout_dirty_rev += 1u64;
        self.paint_dirty_rev += 1u64;
        return self.surface;
    }

    // §6.5 swap_host_view: revoke input/a11y/service handles for old view, keep Root & committed state!
    pub fn swap_host_view(self~) -> zui_abi.HostViewId {
        let gen = self.next_view_gen;
        self.next_view_gen += 1u64;
        self.host_view = zui_abi.HostViewId.new(1u64, gen);
        if self.active_pointer_down {
            self.active_pointer_down = false;
            self.active_pointer_surface = zui_abi.SurfaceId.invalid();
            self.cancelled_pointer_sequences += 1;
        }
        self.a11y.rotate_generation();
        self.services.revoke_all();
        self.pending_wake = true;
        return self.host_view;
    }

    // §6.5 device_lost: invalidate GPU device & resources while preserving CPU layout & text session!
    pub fn on_device_lost(self~) {
        self.device_ready = false;
        self.device = zui_abi.DeviceId.invalid();
        self.dirty_paint = true;
        self.paint_dirty_rev += 1u64;
    }

    pub fn restore_device(self~) -> zui_abi.DeviceId {
        let gen = self.next_device_gen;
        self.next_device_gen += 1u64;
        self.device = zui_abi.DeviceId.new(1u64, gen);
        self.device_ready = true;
        self.dirty_paint = true;
        self.paint_dirty_rev += 1u64;
        self.pending_wake = true;
        return self.device;
    }

    pub fn set_foreground(self~, fg: bool) {
        self.foreground = fg;
        if fg && (self.dirty_layout || self.dirty_paint) {
            self.pending_wake = true;
        }
    }

    pub fn close_root(self~) {
        self.closed = true;
        self.surface_attached = false;
        self.device_ready = false;
        self.active_pointer_down = false;
        self.services.revoke_all();
        self.a11y.rotate_generation();
        self.popups.truncate(0);
    }

    // Cross-surface pointer guard (§6.5): a PointerUp on a NEW surface can NEVER activate a PointerDown
    // started on an OLD surface, even if document rev is unchanged!
    pub fn record_pointer_phase(self~, phase: zui_abi.PointerPhase) -> bool {
        if !self.surface_attached || self.closed {
            return false;
        }
        return phase match {
            zui_abi.PointerPhase.Down => {
                self.active_pointer_down = true;
                self.active_pointer_surface = self.surface;
                true
            }
            zui_abi.PointerPhase.Up => {
                let valid = self.active_pointer_down && self.active_pointer_surface.eq(self.surface);
                self.active_pointer_down = false;
                self.active_pointer_surface = zui_abi.SurfaceId.invalid();
                valid
            }
            zui_abi.PointerPhase.Cancel => {
                if self.active_pointer_down {
                    self.cancelled_pointer_sequences += 1;
                }
                self.active_pointer_down = false;
                self.active_pointer_surface = zui_abi.SurfaceId.invalid();
                false
            }
            _ => true,
        };
    }

    // GM Rule #1: Open popup using ONLY parent-surface-relative PopupAnchor.
    // Under InSurfaceOverlay, resolves directly inside available_content_rect.
    // Under HostPositionedSubsurface, stores request for Wayland xdg_positioner / Win32 / AppKit to finalize.
    pub fn open_popup(
        self~,
        popup_id: u64,
        owner: zui_abi.BindingId,
        anchor: zui_abi.PopupAnchor,
        desired: zui_abi.SizeF,
    ) -> zui_abi.RectF {
        let avail = self.env.available_content_rect();
        var x = anchor.anchor_rect_in_parent.x + anchor.offset_x;
        var y = anchor.anchor_rect_in_parent.bottom() + anchor.offset_y;

        // Flip above anchor if overflowing bottom in overlay mode.
        if y + desired.h > avail.bottom() && anchor.anchor_rect_in_parent.y - desired.h >= avail.y {
            y = anchor.anchor_rect_in_parent.y - desired.h - anchor.offset_y;
        }
        // Slide horizontally inside available parent surface bounds.
        if x + desired.w > avail.right() {
            x = zui_abi.f64_max(avail.x, avail.right() - desired.w);
        }
        if x < avail.x { x = avail.x; }
        let clamped_w = zui_abi.f64_min(desired.w, avail.w);
        let clamped_h = zui_abi.f64_min(desired.h, avail.h);
        let rect = zui_abi.RectF.new(x, y, clamped_w, clamped_h);

        self.popups.push(PopupRequest {
            popup_id: popup_id,
            owner_binding: owner,
            anchor: anchor,
            desired_size: desired,
            active: true,
            resolved_rect: rect,
        });
        self.dirty_paint = true;
        self.paint_dirty_rev += 1u64;
        self.pending_wake = true;
        return rect;
    }

    // Arm a real scheduler timer/animation wakeup at monotonic timestamp `deadline_ns`.
    pub fn schedule_wake_at(self~, deadline_ns: u64) {
        if self.closed {
            return;
        }
        if deadline_ns == 0u64 {
            self.pending_wake = true;
            self.scheduler.request_wakeup(zui_core.wake_paint());
            return;
        }
        let id = self.next_deadline_id;
        self.next_deadline_id += 1u64;
        self.scheduler.schedule_deadline(
            id,
            deadline_ns,
            0u64,
            zui_core.wake_paint() | zui_core.wake_timer(),
        );
    }

    // Compute OS poll() timeout in ms until the earliest armed scheduler deadline.
    // Returns 0 if immediate work is queued or a deadline is already due,
    // clamps armed future deadlines to [0, default_idle_ms] (when default_idle_ms >= 0),
    // or returns default_idle_ms (e.g. -1 for indefinite kernel poll) when no deadline is armed.
    pub fn next_wake_timeout_ms(self^, now_ns: u64, default_idle_ms: i32) -> i32 {
        if self.closed {
            return 0;
        }
        if self.pending_wake
            || self.scheduler.dirty_target_count() > 0
            || self.scheduler.wakeup_flags() != 0u32
        {
            return 0;
        }
        self.scheduler.earliest_deadline_ns() match {
            Option.None() => {
                return default_idle_ms;
            }
            Option.Some(due_ns) => {
                if due_ns <= now_ns {
                    return 0;
                }
                let delta_ns = due_ns - now_ns;
                var delta_ms_u64 = (delta_ns + 999999u64) / 1000000u64;
                if delta_ms_u64 > 2147483647u64 {
                    delta_ms_u64 = 2147483647u64;
                }
                var wait_ms = i32(delta_ms_u64);
                if default_idle_ms >= 0 && wait_ms > default_idle_ms {
                    wait_ms = default_idle_ms;
                }
                if wait_ms < 0 {
                    wait_ms = 0;
                }
                return wait_ms;
            }
        };
    }

    // Host-driven passive step (§2.5): pumps real zui_core.Scheduler with monotonic now_ns
    // and bounded budget_steps; returns needs_frame == false when idle or background/detached!
    pub fn step(self~, now_ns: u64, budget_steps: i64) -> StepOutcome {
        if self.closed {
            return StepOutcome {
                needs_frame: false,
                earliest_deadline_ns: 0u64,
                dirty_targets: 0u32,
                remaining_work: 0,
                processed_events: 0,
            };
        }

        var processed_events: i64 = 0;
        var fired_deadlines: i64 = 0;
        var processed_targets: i64 = 0;
        var processed_flags: u32 = 0u32;
        var scheduler_needs_frame = false;
        var earliest_ns: u64 = 0u64;

        if budget_steps > 0 {
            self.scheduler.step(now_ns, budget_steps) match {
                .ok(sr) => {
                    processed_events = sr.steps_executed;
                    fired_deadlines = sr.fired_deadlines;
                    processed_targets = sr.processed_targets;
                    processed_flags = sr.processed_flags;
                    scheduler_needs_frame = sr.needs_frame;
                    earliest_ns = sr.next_deadline_ns match {
                        Option.Some(d) => d,
                        Option.None() => 0u64,
                    };
                }
                .err(_) => {
                    earliest_ns = self.scheduler.earliest_deadline_ns() match {
                        Option.Some(d) => d,
                        Option.None() => 0u64,
                    };
                    scheduler_needs_frame = !self.scheduler.is_idle(now_ns);
                }
            };
        } else {
            earliest_ns = self.scheduler.earliest_deadline_ns() match {
                Option.Some(d) => d,
                Option.None() => 0u64,
            };
            scheduler_needs_frame = !self.scheduler.is_idle(now_ns);
        }

        let layout_bits = zui_core.wake_model() | zui_core.wake_projection() | zui_core.wake_layout();
        let paint_bits = zui_core.wake_paint() | zui_core.wake_timer() | zui_core.wake_async();
        if (processed_flags & layout_bits) != 0u32 {
            self.dirty_layout = true;
            self.dirty_paint = true;
            self.layout_dirty_rev += 1u64;
            self.paint_dirty_rev += 1u64;
        } else if (processed_flags & paint_bits) != 0u32 || fired_deadlines > 0 || processed_targets > 0 {
            self.dirty_paint = true;
            self.paint_dirty_rev += 1u64;
        }

        let rem_targets = self.scheduler.dirty_target_count();
        var rem_work: i64 = if rem_targets > 0 {
            rem_targets
        } else if self.scheduler.wakeup_flags() != 0u32 {
            1
        } else {
            0
        };
        if earliest_ns > 0u64 && earliest_ns <= now_ns {
            rem_work += 1;
        }

        let can_present = self.foreground && self.surface_attached && self.device_ready
            && !self.env.viewport.is_empty();
        let scheduler_wants_frame = scheduler_needs_frame
            || fired_deadlines > 0
            || processed_targets > 0
            || processed_flags != 0u32;

        var dirty_mask: u32 = processed_flags;
        if self.dirty_layout {
            dirty_mask = dirty_mask | zui_core.wake_layout();
        }
        if self.dirty_paint {
            dirty_mask = dirty_mask | zui_core.wake_paint();
        }

        let wants_frame = can_present && (self.dirty_layout || self.dirty_paint || scheduler_wants_frame);
        self.pending_wake = rem_work > 0;
        return StepOutcome {
            needs_frame: wants_frame,
            earliest_deadline_ns: earliest_ns,
            dirty_targets: if can_present { dirty_mask } else { 0u32 },
            remaining_work: rem_work,
            processed_events: processed_events,
        };
    }

    // Capture prepare-time FrameCredential binding exact target, scale, output_seq, and
    // currently dirty layout/paint revisions so presentation receipts ONLY confirm covered work.
    pub fn capture_frame_credential(self^, output_seq: u64) -> zui_abi.FrameCredential {
        let w_px = zui_abi.snap_edge(self.env.viewport.w, self.env.scale);
        let h_px = zui_abi.snap_edge(self.env.viewport.h, self.env.scale);
        return zui_abi.FrameCredential.new(
            self.surface,
            self.device,
            self.env.rev,
            self.env.scale,
            output_seq,
            w_px,
            h_px,
            self.layout_dirty_rev,
            self.paint_dirty_rev,
        );
    }

    // Unified pre-submit candidate validation shared by ALL platform presentation exits.
    // Call BEFORE touching any OS surface / DIB / SwapChain!
    pub fn validate_present_candidate(self^, cand: PresentCandidate) -> PresentOutcome {
        if !self.device_ready || !cand.device.eq(self.device) {
            return PresentOutcome.RejectedDeviceLost;
        }
        if !self.surface_attached || !cand.surface.eq(self.surface) {
            return PresentOutcome.RejectedStaleSurface;
        }
        if cand.env_rev != self.env.rev {
            return PresentOutcome.RejectedStaleEnv;
        }
        if cand.width_px > 0 && cand.height_px > 0 {
            let exp_w = zui_abi.snap_edge(self.env.viewport.w, self.env.scale);
            let exp_h = zui_abi.snap_edge(self.env.viewport.h, self.env.scale);
            if cand.width_px != exp_w || cand.height_px != exp_h {
                return PresentOutcome.RejectedStaleEnv;
            }
        }
        return PresentOutcome.Accepted;
    }

    // Coverage-checked, target-scoped, monotonic present receipt (Round 6):
    // 1. Receipts for any old/mismatched (surface, device, env_rev) are strictly stale —
    //    whether Accepted OR Rejected, they increment `late_present_receipts` and NEVER
    //    clear or re-dirty the newer active target!
    // 2. For the active (surface, device, env_rev), `output_seq` MUST be strictly monotonic:
    //    out-of-order or duplicate receipts (`output_seq <= last_presented_output_seq`) are
    //    rejected as late and NEVER regress `last_presented_output_seq` or dirty state!
    // 3. Valid partial coverage clears only covered layout/paint revisions without wiping newer work.
    pub fn on_present_receipt(self~, receipt: PresentReceipt) -> bool {
        let target_matches = self.surface_attached
            && self.device_ready
            && receipt.surface.eq(self.surface)
            && receipt.device.eq(self.device)
            && receipt.env_rev == self.env.rev;

        if !target_matches {
            self.late_present_receipts += 1u64;
            return false;
        }

        let same_presented_target = self.last_presented_surface.eq(self.surface)
            && self.last_presented_device.eq(self.device)
            && self.last_presented_env_rev == self.env.rev;
        if same_presented_target && receipt.output_seq <= self.last_presented_output_seq {
            self.late_present_receipts += 1u64;
            return false;
        }

        if !receipt.outcome.is_accepted() {
            if receipt.outcome.eq(PresentOutcome.RejectedStaleEnv)
                || receipt.outcome.eq(PresentOutcome.RejectedStaleSurface)
            {
                self.late_present_receipts += 1u64;
                return false;
            }
            if receipt.outcome.eq(PresentOutcome.DeferredBackpressure) {
                self.pending_wake = true;
            }
            self.dirty_paint = true;
            return false;
        }

        if receipt.covered_layout_rev >= self.layout_dirty_rev {
            self.dirty_layout = false;
        }
        if receipt.covered_paint_rev >= self.paint_dirty_rev {
            self.dirty_paint = false;
        }
        if !self.dirty_layout && !self.dirty_paint {
            self.pending_wake = false;
        }
        self.last_presented_surface = receipt.surface;
        self.last_presented_device = receipt.device;
        self.last_presented_env_rev = receipt.env_rev;
        self.last_presented_output_seq = receipt.output_seq;
        return true;
    }

    // Contract 3: Explicit present receipt.
    // ONLY clears dirty_layout / dirty_paint / pending_wake on PresentOutcome.Accepted!
    // On any rejection or backpressure, preserves dirty_paint so pending damage is NEVER lost.
    pub fn on_present_result(self~, outcome: PresentOutcome) -> bool {
        outcome match {
            PresentOutcome.Accepted => {
                self.dirty_layout = false;
                self.dirty_paint = false;
                self.pending_wake = false;
                self.last_presented_env_rev = self.env.rev;
                return true;
            }
            PresentOutcome.DeferredBackpressure => {
                self.dirty_paint = true;
                self.pending_wake = true;
                return false;
            }
            PresentOutcome.RejectedStaleSurface => {
                self.dirty_paint = true;
                self.late_present_receipts += 1u64;
                return false;
            }
            PresentOutcome.RejectedStaleEnv => {
                self.dirty_paint = true;
                self.late_present_receipts += 1u64;
                return false;
            }
            PresentOutcome.RejectedDeviceLost => {
                self.dirty_paint = true;
                return false;
            }
        };
    }

    pub fn mark_frame_presented(self~) {
        let _ = self.on_present_result(PresentOutcome.Accepted);
    }
}

pub fn host_contract_version() -> u32 { return 602u32; }
