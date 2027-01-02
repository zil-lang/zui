// ZUI Windows Platform Host & D3D12 Backend (strictly isolated leaf package).
// Architectural invariant (v0.6.2 §0.1): Deleting `packages/zui_platform_win32` leaves every
// shared module, Linux host, and core application building and passing with zero changes.
// Win32 / COM / TSF / UIA / D3D12 types NEVER cross out of this module.

import std.env;
import std.string;
import std.utf8;
import zui_abi;
import zui_text;
import zui_2d;
import zui_gfx;
import zui_host;

pub fn package_version() -> u32 { return 602u32; }

// ===== 1. Win32 Per-Monitor V2 DPI, DIB Presenter & Parent-Relative Popup Positioning =====

pub struct Win32Dpi {
    pub dpi_x: u32,
    pub dpi_y: u32,
}

impl Win32Dpi {
    pub fn from_dpi(dpi: u32) -> Win32Dpi {
        let safe = if dpi < 48u32 { 96u32 } else { dpi };
        return Win32Dpi { dpi_x: safe, dpi_y: safe };
    }
    // 96 -> 1.0, 120 -> 1.25, 144 -> 1.5, 192 -> 2.0
    pub fn scale_factor(self^) -> f64 {
        return f64(self.dpi_x) / 96.0;
    }
}

// Top-down 32-bit BGRA DIB header matching Win32 BITMAPINFOHEADER for StretchDIBits.
pub struct Win32BitmapInfoHeader {
    pub bi_size: u32,
    pub bi_width: i32,
    pub bi_height: i32,
    pub bi_planes: u16,
    pub bi_bit_count: u16,
    pub bi_compression: u32,
    pub bi_size_image: u32,
}

pub struct Win32DibPacket {
    pub surface_id: zui_abi.SurfaceId,
    pub env_rev: u64,
    pub width: i64,
    pub height: i64,
    pub scale: f64,
    pub candidate: zui_host.PresentCandidate,
    pub pixel_credential: zui_abi.FrameCredential,
    pub header: Win32BitmapInfoHeader,
    pub bgra_bytes: Vec<u8>,
    pub checksum: u64,
}

pub fn present_software_to_dib_with_candidate(
    surface: zui_2d.SoftwareSurface^,
    cand: zui_host.PresentCandidate,
) -> Win32DibPacket {
    let bgra = surface.to_bgra8();
    let csum = surface.checksum_u64();
    let hdr = Win32BitmapInfoHeader {
        bi_size: 40u32,
        bi_width: i32(surface.width),
        // Negative bi_height selects top-down DIB origin (y=0 at top) matching ZUI coordinates.
        bi_height: 0 - i32(surface.height),
        bi_planes: 1u16,
        bi_bit_count: 32u16,
        bi_compression: 0u32,
        bi_size_image: u32(bgra.len()),
    };
    let bound_env_rev = if surface.env_rev != 0u64 { surface.env_rev } else { cand.env_rev };
    return Win32DibPacket {
        surface_id: cand.surface,
        env_rev: bound_env_rev,
        width: surface.width,
        height: surface.height,
        scale: surface.scale,
        candidate: cand,
        pixel_credential: surface.credential,
        header: hdr,
        bgra_bytes: bgra,
        checksum: csum,
    };
}

pub fn present_software_to_dib(surface: zui_2d.SoftwareSurface^, sid: zui_abi.SurfaceId) -> Win32DibPacket {
    let cand = if surface.credential.valid {
        var c = zui_host.PresentCandidate.from_credential(surface.credential);
        c.surface = sid;
        c
    } else {
        zui_host.PresentCandidate {
            surface: sid,
            device: zui_abi.DeviceId.invalid(),
            env_rev: surface.env_rev,
            output_seq: 0u64,
            covered_layout_rev: 0u64,
            covered_paint_rev: 0u64,
            width_px: surface.width,
            height_px: surface.height,
        }
    };
    return present_software_to_dib_with_candidate(surface, cand);
}

// GM Rule #1: Convert parent-surface-relative PopupAnchor into Win32 monitor work-area screen rect
// ONLY inside the Win32 platform boundary (ClientToScreen + work-area flip/slide/resize).
pub struct Win32PopupPlacement {
    pub screen_rect_px: zui_abi.RectI,
    pub parent_rel_logical: zui_abi.RectF,
    pub overflowed_parent_window: bool,
}

pub fn resolve_win32_popup(
    anchor: zui_abi.PopupAnchor,
    desired_logical: zui_abi.SizeF,
    parent_client_origin_px: zui_abi.PointF,
    monitor_work_area_px: zui_abi.RectI,
    scale: f64,
) -> Win32PopupPlacement {
    let s = if scale > 0.0 { scale } else { 1.0 };
    let anchor_px_x = parent_client_origin_px.x + anchor.anchor_rect_in_parent.x * s;
    let anchor_px_y = parent_client_origin_px.y + anchor.anchor_rect_in_parent.y * s;
    let anchor_px_h = anchor.anchor_rect_in_parent.h * s;
    let pop_w = zui_abi.f64_min(desired_logical.w * s, f64(monitor_work_area_px.w));
    let pop_h = zui_abi.f64_min(desired_logical.h * s, f64(monitor_work_area_px.h));

    var sx = anchor_px_x + anchor.offset_x * s;
    var sy = anchor_px_y + anchor_px_h + anchor.offset_y * s;

    // Flip above anchor if extending past monitor bottom.
    if sy + pop_h > f64(monitor_work_area_px.bottom()) {
        let flipped_y = anchor_px_y - pop_h - anchor.offset_y * s;
        if flipped_y >= f64(monitor_work_area_px.y) {
            sy = flipped_y;
        } else {
            sy = f64(monitor_work_area_px.bottom()) - pop_h;
        }
    }
    // Slide horizontally into monitor work area.
    if sx + pop_w > f64(monitor_work_area_px.right()) {
        sx = f64(monitor_work_area_px.right()) - pop_w;
    }
    if sx < f64(monitor_work_area_px.x) {
        sx = f64(monitor_work_area_px.x);
    }

    let x0 = i64(zui_abi.f64_round(sx));
    let y0 = i64(zui_abi.f64_round(sy));
    let x1 = i64(zui_abi.f64_round(sx + pop_w));
    let y1 = i64(zui_abi.f64_round(sy + pop_h));
    let screen_rect = zui_abi.RectI.new(x0, y0, x1 - x0, y1 - y0);

    let rel_x = (f64(x0) - parent_client_origin_px.x) / s;
    let rel_y = (f64(y0) - parent_client_origin_px.y) / s;
    let rel_w = f64(screen_rect.w) / s;
    let rel_h = f64(screen_rect.h) / s;
    let overflowed = rel_x < 0.0 || rel_y < 0.0;

    return Win32PopupPlacement {
        screen_rect_px: screen_rect,
        parent_rel_logical: zui_abi.RectF.new(rel_x, rel_y, rel_w, rel_h),
        overflowed_parent_window: overflowed,
    };
}

// ===== 2. TSF (ITextStoreACP) Adapter -> Shared zui_host.TextSession (v0.6.2 §5.6) =====

pub enum TsfLockKind {
    None,
    ReadOnly,
    ReadWrite,
}

// HRESULT-style TSF status codes isolated inside Win32 adapter.
pub fn ts_s_ok() -> i32 { return 0; }
pub fn ts_e_nolock() -> i32 { return -2147220992; }     // TS_E_NOLOCK
pub fn ts_e_nolayout() -> i32 { return -2147220990; }   // TS_E_NOLAYOUT
pub fn ts_s_async() -> i32 { return 262912; }           // TS_S_ASYNC
pub fn ts_e_invalidpos() -> i32 { return -2147220991; } // TS_E_INVALIDPOS

pub struct TsfTextStoreAdapter {
    pub session_id: zui_abi.SessionId,
    pub lock_kind: TsfLockKind,
    pub reentrant_lock_rejected: i64,
    pub async_lock_queued: bool,
    pub next_req_seq: u64,
    pub client_origin_px: zui_abi.PointF,
    pub scale: f64,
}

impl TsfTextStoreAdapter {
    pub fn new(session_id: zui_abi.SessionId, origin_px: zui_abi.PointF, scale: f64) -> TsfTextStoreAdapter {
        return TsfTextStoreAdapter {
            session_id: session_id,
            lock_kind: TsfLockKind.None,
            reentrant_lock_rejected: 0,
            async_lock_queued: false,
            next_req_seq: 1u64,
            client_origin_px: origin_px,
            scale: if scale > 0.0 { scale } else { 1.0 },
        };
    }

    // ITextStoreACP::RequestLock — synchronous if unlocked, never re-enters tree callbacks!
    pub fn request_lock(self~, want_write: bool, allow_async: bool) -> i32 {
        let already_locked = self.lock_kind match { TsfLockKind.None => false, _ => true };
        if already_locked {
            self.reentrant_lock_rejected += 1;
            if allow_async {
                self.async_lock_queued = true;
                return ts_s_async();
            }
            return ts_e_nolock();
        }
        self.lock_kind = if want_write { TsfLockKind.ReadWrite } else { TsfLockKind.ReadOnly };
        return ts_s_ok();
    }

    pub fn release_lock(self~) {
        self.lock_kind = TsfLockKind.None;
    }

    // ITextStoreACP::SetSelection (ACP = UTF-16 code-unit offsets!).
    pub fn set_selection_acp(
        self~,
        ts: zui_host.TextSession~,
        acp_start: i64,
        acp_end: i64,
    ) -> i32 {
        let has_write = self.lock_kind match { TsfLockKind.ReadWrite => true, _ => false };
        if !has_write { return ts_e_nolock(); }
        let seq = self.next_req_seq;
        self.next_req_seq += 1u64;
        let st = ts.set_selection(
            self.session_id,
            ts.doc_rev,
            seq,
            zui_host.TextIndexUnit.Utf16CodeUnit,
            acp_start,
            acp_end,
        );
        return st match {
            zui_host.EditStatus.Accepted => ts_s_ok(),
            _ => ts_e_invalidpos(),
        };
    }

    // ITextStoreACP::SetText (UTF-16 ACP range replacement -> shared UTF-8 TextSession).
    pub fn set_text_acp(
        self~,
        ts: zui_host.TextSession~,
        acp_start: i64,
        acp_end: i64,
        utf8_text: [u8]^,
    ) -> i32 {
        let has_write = self.lock_kind match { TsfLockKind.ReadWrite => true, _ => false };
        if !has_write { return ts_e_nolock(); }
        let seq = self.next_req_seq;
        self.next_req_seq += 1u64;
        let st = ts.replace_range(
            self.session_id,
            ts.doc_rev,
            seq,
            zui_host.TextIndexUnit.Utf16CodeUnit,
            acp_start,
            acp_end,
            utf8_text,
        );
        return st match {
            zui_host.EditStatus.Accepted => ts_s_ok(),
            _ => ts_e_invalidpos(),
        };
    }

    // ITextStoreACP::GetTextExt — returns TS_E_NOLAYOUT when surface detached or layout stale (§5.6).
    pub fn get_text_ext(
        self^,
        ts: zui_host.TextSession^,
        expected_env_rev: u64,
    ) -> (i32, zui_abi.RectI) {
        let locked = self.lock_kind match { TsfLockKind.None => false, _ => true };
        if !locked { return (ts_e_nolock(), zui_abi.RectI.zero()); }
        let g = ts.query_caret_geometry(self.session_id, expected_env_rev);
        return g.status match {
            zui_host.GeometryStatus.Valid => {
                let x0 = i64(zui_abi.f64_round(self.client_origin_px.x + g.rect.x * self.scale));
                let y0 = i64(zui_abi.f64_round(self.client_origin_px.y + g.rect.y * self.scale));
                let x1 = i64(zui_abi.f64_round(self.client_origin_px.x + g.rect.right() * self.scale));
                let y1 = i64(zui_abi.f64_round(self.client_origin_px.y + g.rect.bottom() * self.scale));
                (ts_s_ok(), zui_abi.RectI.new(x0, y0, x1 - x0, y1 - y0))
            }
            zui_host.GeometryStatus.LayoutPending => (ts_e_nolayout(), zui_abi.RectI.zero()),
            zui_host.GeometryStatus.Offscreen => (ts_e_nolayout(), zui_abi.RectI.zero()),
            zui_host.GeometryStatus.SessionRevoked => (ts_e_invalidpos(), zui_abi.RectI.zero()),
        };
    }

    // Helper converting UTF-8 byte offset to exact UTF-16 ACP code-unit count (surrogate-pair aware).
    pub fn utf8_byte_to_utf16_acp(bytes: [u8]^, byte_off: i64) -> i64 {
        if byte_off < 0 || byte_off > bytes.len() {
            return -1;
        }
        var at: i64 = 0;
        var acp: i64 = 0;
        while at < byte_off {
            let sc = utf8.decode(bytes, at);
            if sc.status != 1 {
                return -1;
            }
            acp += if sc.value > 65535 { 2 } else { 1 };
            at = sc.next;
        }
        if at != byte_off {
            return -1;
        }
        return acp;
    }

    // ITextStoreACP::GetSelection — returns UTF-16 ACP anchor & active offsets (surrogate-pair safe).
    pub fn get_selection_acp(self^, ts: zui_host.TextSession^) -> (i32, i64, i64) {
        let locked = self.lock_kind match { TsfLockKind.None => false, _ => true };
        if !locked { return (ts_e_nolock(), 0, 0); }
        if !ts.active || !ts.session.eq(self.session_id) {
            return (ts_e_invalidpos(), 0, 0);
        }
        let bytes = ts.committed_bytes();
        let a_acp = TsfTextStoreAdapter.utf8_byte_to_utf16_acp(bytes, ts.sel_anchor_byte);
        let b_acp = TsfTextStoreAdapter.utf8_byte_to_utf16_acp(bytes, ts.sel_active_byte);
        if a_acp < 0 || b_acp < 0 {
            return (ts_e_invalidpos(), 0, 0);
        }
        return (ts_s_ok(), a_acp, b_acp);
    }

    // ITfContextOwnerCompositionSink::OnStartComposition / OnUpdateComposition (UTF-16 cursor -> UTF-8 byte).
    pub fn update_composition(
        self~,
        ts: zui_host.TextSession~,
        preedit_utf8: [u8]^,
        cursor_utf16: i64,
    ) -> i32 {
        let has_write = self.lock_kind match { TsfLockKind.ReadWrite => true, _ => false };
        if !has_write { return ts_e_nolock(); }
        let cur_b = zui_host.utf16_to_utf8_byte(preedit_utf8, cursor_utf16);
        if cur_b < 0 { return ts_e_invalidpos(); }
        let seq = self.next_req_seq;
        self.next_req_seq += 1u64;
        let st = ts.set_preedit(self.session_id, ts.doc_rev, seq, preedit_utf8, cur_b);
        return st match {
            zui_host.EditStatus.Accepted => ts_s_ok(),
            _ => ts_e_invalidpos(),
        };
    }

    // ITfContextOwnerCompositionSink::OnEndComposition (commit single atomic mutation -> doc_rev + 1).
    pub fn end_composition_commit(
        self~,
        ts: zui_host.TextSession~,
        committed_utf8: [u8]^,
    ) -> i32 {
        let has_write = self.lock_kind match { TsfLockKind.ReadWrite => true, _ => false };
        if !has_write { return ts_e_nolock(); }
        let seq = self.next_req_seq;
        self.next_req_seq += 1u64;
        let st = ts.commit_preedit(self.session_id, ts.doc_rev, seq, committed_utf8);
        return st match {
            zui_host.EditStatus.Accepted => ts_s_ok(),
            _ => ts_e_invalidpos(),
        };
    }

    // Cancel active TSF composition without auto-committing preedit bytes.
    pub fn cancel_composition(self~, ts: zui_host.TextSession~) -> i32 {
        let has_write = self.lock_kind match { TsfLockKind.ReadWrite => true, _ => false };
        if !has_write { return ts_e_nolock(); }
        let seq = self.next_req_seq;
        self.next_req_seq += 1u64;
        let st = ts.cancel_preedit(self.session_id, seq);
        return st match {
            zui_host.EditStatus.Accepted => ts_s_ok(),
            _ => ts_e_invalidpos(),
        };
    }
}

// ===== 3. UI Automation (UIA) Provider -> Shared zui_host.SemanticsTree (v0.6.2 §5.7) =====

// Standard Windows UIA ControlType IDs (UIA_*ControlTypeId).
pub fn uia_control_type_id(role: zui_host.SemanticsRole) -> i32 {
    return role match {
        zui_host.SemanticsRole.Root => 50032,      // UIA_WindowControlTypeId
        zui_host.SemanticsRole.Panel => 50033,     // UIA_PaneControlTypeId
        zui_host.SemanticsRole.Button => 50000,    // UIA_ButtonControlTypeId
        zui_host.SemanticsRole.TextInput => 50004, // UIA_EditControlTypeId
        zui_host.SemanticsRole.Checkbox => 50002,  // UIA_CheckBoxControlTypeId
        zui_host.SemanticsRole.List => 50008,      // UIA_ListControlTypeId
        zui_host.SemanticsRole.ListItem => 50007,  // UIA_ListItemControlTypeId
        zui_host.SemanticsRole.TabList => 50018,   // UIA_TabControlTypeId
        zui_host.SemanticsRole.Tab => 50019,       // UIA_TabItemControlTypeId
        zui_host.SemanticsRole.SplitPane => 50026, // UIA_GroupControlTypeId
        zui_host.SemanticsRole.Popup => 50009,     // UIA_MenuControlTypeId
        zui_host.SemanticsRole.Status => 50020,    // UIA_TextControlTypeId
        zui_host.SemanticsRole.Canvas => 50025,    // UIA_CustomControlTypeId
    };
}

pub struct UiaProviderNode {
    pub runtime_id: u64,
    pub binding: zui_abi.BindingId,
    pub control_type_id: i32,
    pub has_invoke_pattern: bool,
    pub has_toggle_pattern: bool,
    pub has_value_pattern: bool,
    pub is_enabled: bool,
    pub is_focused: bool,
    pub is_offscreen: bool,
    pub is_checked: bool,
}

pub struct UiaPropertySnapshot {
    pub runtime_id: u64,
    pub control_type_id: i32,
    pub is_live: bool,
    pub is_enabled: bool,
    pub is_offscreen: bool,
    pub has_keyboard_focus: bool,
    pub is_checked: bool,
    pub has_invoke_pattern: bool,
    pub has_toggle_pattern: bool,
    pub has_value_pattern: bool,
}

pub struct UiaBridge {
    pub root: zui_abi.RootId,
    pub synced_tree_gen: u64,
    pub synced_rev: u64,
    pub nodes: Vec<UiaProviderNode>,
    pub focus_events_raised: i64,
}

impl UiaBridge {
    pub fn new(root: zui_abi.RootId) -> UiaBridge {
        return UiaBridge {
            root: root,
            synced_tree_gen: 0u64,
            synced_rev: 0u64,
            nodes: Vec.new(),
            focus_events_raised: 0,
        };
    }

    pub fn sync_from_semantics(self~, tree: zui_host.SemanticsTree^) {
        let prev_focus = self.find_focused_id();
        self.nodes.truncate(0);
        self.synced_tree_gen = tree.tree_gen;
        self.synced_rev = tree.rev;
        var i: i64 = 0;
        let s = tree.nodes.as_slice();
        while i < s.len() {
            let n = s[i]^;
            self.nodes.push(UiaProviderNode {
                runtime_id: n.node_id,
                binding: n.binding,
                control_type_id: uia_control_type_id(n.role),
                has_invoke_pattern: (n.action_mask & zui_host.act_click()) != 0u32,
                has_toggle_pattern: (n.action_mask & zui_host.act_toggle()) != 0u32,
                has_value_pattern: (n.action_mask & zui_host.act_set_value()) != 0u32,
                is_enabled: n.flags.enabled && !n.flags.incomplete_content,
                is_focused: n.flags.focused,
                is_offscreen: n.flags.hidden || !n.has_bounds,
                is_checked: n.flags.checked,
            });
            i += 1;
        }
        let next_focus = self.find_focused_id();
        if next_focus != 0u64 && next_focus != prev_focus {
            self.focus_events_raised += 1;
        }
    }

    fn find_focused_id(self^) -> u64 {
        var i: i64 = 0;
        let s = self.nodes.as_slice();
        while i < s.len() {
            if s[i].is_focused { return s[i].runtime_id; }
            i += 1;
        }
        return 0u64;
    }

    fn dispatch_pattern_action(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
        action_bit: u32,
    ) -> zui_host.SemanticsActionOutcome {
        let req = zui_host.SemanticsActionRequest {
            root: self.root,
            tree_gen: self.synced_tree_gen,
            node_id: runtime_id,
            binding: binding,
            action_bit: action_bit,
            item_key: zui_abi.ItemKey.invalid(),
        };
        return tree.validate_action(req);
    }

    // IInvokeProvider::Invoke -> dispatches liveness-checked SemanticsActionRequest.
    pub fn invoke_node(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
    ) -> zui_host.SemanticsActionOutcome {
        return self.dispatch_pattern_action(tree, runtime_id, binding, zui_host.act_click());
    }

    // IToggleProvider::Toggle -> dispatches liveness-checked act_toggle().
    pub fn toggle_node(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
    ) -> zui_host.SemanticsActionOutcome {
        return self.dispatch_pattern_action(tree, runtime_id, binding, zui_host.act_toggle());
    }

    // IValueProvider::SetValue -> dispatches liveness-checked act_set_value().
    pub fn set_value_node(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
    ) -> zui_host.SemanticsActionOutcome {
        return self.dispatch_pattern_action(tree, runtime_id, binding, zui_host.act_set_value());
    }

    // IRawElementProviderFragment::SetFocus -> dispatches liveness-checked act_focus().
    pub fn set_focus_node(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
    ) -> zui_host.SemanticsActionOutcome {
        return self.dispatch_pattern_action(tree, runtime_id, binding, zui_host.act_focus());
    }

    // Query live UIA property snapshot verifying tree_gen & BindingId against the live SemanticsTree.
    pub fn query_node_properties(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
    ) -> Option<UiaPropertySnapshot> {
        let s = self.nodes.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].runtime_id == runtime_id {
                let p = s[i];
                var live = false;
                if self.root.eq(tree.root) && self.synced_tree_gen != 0u64 && self.synced_tree_gen == tree.tree_gen {
                    let ts = tree.nodes.as_slice();
                    var j: i64 = 0;
                    while j < ts.len() {
                        if ts[j].node_id == runtime_id && ts[j].binding.eq(p.binding) {
                            live = true;
                            break;
                        }
                        j += 1;
                    }
                }
                return Option.<UiaPropertySnapshot>.Some(UiaPropertySnapshot {
                    runtime_id: p.runtime_id,
                    control_type_id: p.control_type_id,
                    is_live: live,
                    is_enabled: live && p.is_enabled,
                    is_offscreen: !live || p.is_offscreen,
                    has_keyboard_focus: live && p.is_focused,
                    is_checked: p.is_checked,
                    has_invoke_pattern: p.has_invoke_pattern,
                    has_toggle_pattern: p.has_toggle_pattern,
                    has_value_pattern: p.has_value_pattern,
                });
            }
            i += 1;
        }
        return Option.<UiaPropertySnapshot>.None();
    }
}

// ===== 4. Win32 Host + GM Rule #2 Immediate-Receipt Async Clipboard Adapter =====

// Prepare-time bound Win32 software frame: binds PresentCandidate and env-tagged SoftwareSurface
// at prepare time so submission never synthesizes a fresh target identity for stale pixels.
pub struct PreparedWin32SoftwareFrame {
    pub candidate: zui_host.PresentCandidate,
    pub surface: zui_2d.SoftwareSurface,
}

pub struct Win32Host {
    pub driver: zui_host.HostDriver,
    pub dpi: Win32Dpi,
    pub os_clipboard_utf8: string.String,
    pub last_clipboard_read_error: Win32ClipboardDecodeError,
    pub last_clipboard_write_error: Win32ClipboardDecodeError,
    pub last_dib_checksum: u64,
    pub frames_presented: i64,
    pub next_output_seq: u64,
    pub rejected_stale_presents: u64,
}

impl Win32Host {
    pub fn new(root_id: u64, logical_w: f64, logical_h: f64, dpi_val: u32) -> Win32Host {
        let dpi = Win32Dpi.from_dpi(dpi_val);
        let drv = zui_host.HostDriver.new_with_caps(
            root_id,
            logical_w,
            logical_h,
            dpi.scale_factor(),
            zui_abi.HostCapabilities.desktop_win32(),
        );
        return Win32Host {
            driver: drv,
            dpi: dpi,
            os_clipboard_utf8: string.empty(),
            last_clipboard_read_error: Win32ClipboardDecodeError.None,
            last_clipboard_write_error: Win32ClipboardDecodeError.None,
            last_dib_checksum: 0u64,
            frames_presented: 0,
            next_output_seq: 1u64,
            rejected_stale_presents: 0u64,
        };
    }

    // WM_DPICHANGED: updates LayoutEnv.scale atomically with new logical client dimensions
    // and advances layout/paint dirty revisions so pre-DPI candidates cannot clear newer work.
    pub fn on_dpi_changed(self~, new_dpi: u32, new_logical_w: f64, new_logical_h: f64) {
        self.dpi = Win32Dpi.from_dpi(new_dpi);
        self.driver.on_viewport_changed(new_logical_w, new_logical_h, self.dpi.scale_factor());
    }

    pub fn allocate_output_seq(self~) -> u64 {
        let base = if self.driver.last_presented_output_seq >= self.next_output_seq {
            self.driver.last_presented_output_seq + 1u64
        } else {
            self.next_output_seq
        };
        let seq = if base == 0u64 { 1u64 } else { base };
        self.next_output_seq = seq + 1u64;
        return seq;
    }

    pub fn capture_present_candidate(self~) -> zui_host.PresentCandidate {
        let seq = self.allocate_output_seq();
        let cred = self.driver.capture_frame_credential(seq);
        return zui_host.PresentCandidate.from_credential(cred);
    }

    // Prepare-time frame binding (Round 8 UI-3): captures FrameCredential via HostDriver and
    // binds it onto SoftwareSurface via `SoftwareSurface.new_with_credential` so BOTH
    // `frame.candidate` AND `frame.surface.credential` carry exact prepare-time
    // (surface, device, env_rev, scale, output_seq, width_px, height_px, covered_layout_rev, covered_paint_rev).
    pub fn prepare_software_surface(self~, width: i64, height: i64) -> PreparedWin32SoftwareFrame {
        let seq = self.allocate_output_seq();
        let cred = self.driver.capture_frame_credential(seq);
        let w = if width > 0 { width } else { cred.width_px };
        let h = if height > 0 { height } else { cred.height_px };
        let cand = zui_host.PresentCandidate.from_credential(cred);
        let surf = zui_2d.SoftwareSurface.new_with_credential(w, h, cred.scale, cred);
        return PreparedWin32SoftwareFrame {
            candidate: cand,
            surface: surf,
        };
    }

    // GM Rule #2: Win32 fulfills clipboard read via the EXACT same async receipt contract
    // (can fulfill immediately on next micro-step without exposing a blocking read in shared layers!).
    pub fn pump_clipboard_requests(self~) -> i64 {
        var fulfilled: i64 = 0;
        var i: i64 = 0;
        while i < self.driver.services.entries.len() {
            let entry_st = self.driver.services.entries.as_slice()[i].status;
            let entry_kind = self.driver.services.entries.as_slice()[i].kind;
            let ticket = self.driver.services.entries.as_slice()[i].ticket;
            let is_pending = entry_st match { zui_host.ServiceStatus.Pending => true, _ => false };
            if is_pending {
                entry_kind match {
                    zui_host.ServiceKind.ClipboardReadText => {
                        if self.driver.services.fulfill(ticket, string.as_bytes(self.os_clipboard_utf8^), true) {
                            fulfilled += 1;
                        }
                    }
                    zui_host.ServiceKind.ClipboardWriteText => {
                        let raw_bytes = string.as_bytes(self.driver.services.entries.as_slice()[i].payload^);
                        if !win32_clipboard_validate_utf8_budget(raw_bytes) {
                            self.last_clipboard_write_error = Win32ClipboardDecodeError.PayloadTooLarge;
                            let _ = self.driver.services.reject_pending_payload_too_large(ticket);
                        } else {
                            string.clone(
                                self.driver.services.entries.as_slice()[i].payload^,
                                win32_clipboard_max_utf8_bytes(),
                            ) match {
                                .ok(copy) => {
                                    self.last_clipboard_write_error = Win32ClipboardDecodeError.None;
                                    self.os_clipboard_utf8 = copy;
                                    if self.driver.services.fulfill(ticket, "", true) {
                                        fulfilled += 1;
                                    }
                                }
                                .err(_) => {
                                    self.last_clipboard_write_error = Win32ClipboardDecodeError.PayloadTooLarge;
                                    let _ = self.driver.services.reject_pending_payload_too_large(ticket);
                                }
                            };
                        }
                    }
                    _ => {}
                };
            }
            i += 1;
        }
        return fulfilled;
    }

    pub fn apply_dpi_change_event(self~, ev: Win32DpiChangeEvent) {
        self.on_dpi_changed(ev.dpi_y, ev.logical_w, ev.logical_h);
    }

    // Token-guarded Win32 async clipboard read request (GM Rule #2).
    pub fn request_clipboard_read(
        self~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
    ) -> zui_host.ServiceReceipt {
        return self.driver.services.submit_request(
            zui_host.ServiceKind.ClipboardReadText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            "",
        );
    }

    // Token-guarded Win32 async clipboard write request (GM Rule #2).
    // Validates BOTH UTF-8 cap (<= 1 MiB) AND UTF-16LE + 2-byte NUL budget
    // (<= win32_clipboard_max_utf16_bytes() = 2 MiB + 2 = 2,097,154 bytes) BEFORE queueing!
    // Oversized payloads are rejected immediately with `ServiceStatus.PayloadTooLarge` and NEVER
    // enqueued as an empty `""` write. Intentional empty `""` (0 bytes) is valid and succeeds.
    pub fn request_clipboard_write(
        self~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        utf8_text: [u8]^,
    ) -> zui_host.ServiceReceipt {
        if !self.driver.services.caps.has_clipboard_async {
            self.last_clipboard_write_error = Win32ClipboardDecodeError.None;
            return self.driver.services.submit_request(
                zui_host.ServiceKind.ClipboardWriteText,
                gesture,
                owner_gen,
                slot,
                slot_gen,
                "",
            );
        }
        if !gesture.is_valid() || !gesture.root.eq(self.driver.root) {
            self.last_clipboard_write_error = Win32ClipboardDecodeError.None;
            return self.driver.services.submit_request(
                zui_host.ServiceKind.ClipboardWriteText,
                gesture,
                owner_gen,
                slot,
                slot_gen,
                "",
            );
        }
        if !win32_clipboard_validate_utf8_budget(utf8_text) {
            self.last_clipboard_write_error = Win32ClipboardDecodeError.PayloadTooLarge;
            let seq = self.driver.services.next_seq;
            self.driver.services.next_seq += 1u64;
            let ticket = zui_abi.AsyncReqTicket.new(self.driver.root, owner_gen, slot, slot_gen, seq);
            return zui_host.ServiceReceipt {
                ticket: ticket,
                kind: zui_host.ServiceKind.ClipboardWriteText,
                status: zui_host.ServiceStatus.PayloadTooLarge,
                payload: string.empty(),
            };
        }
        let receipt = self.driver.services.submit_request(
            zui_host.ServiceKind.ClipboardWriteText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            utf8_text,
        );
        let is_too_large = receipt.status match {
            zui_host.ServiceStatus.PayloadTooLarge => true,
            _ => false,
        };
        if is_too_large {
            self.last_clipboard_write_error = Win32ClipboardDecodeError.PayloadTooLarge;
        } else {
            self.last_clipboard_write_error = Win32ClipboardDecodeError.None;
        }
        return receipt;
    }

    pub fn revoke_clipboard_owner(self~, owner_gen: u64) {
        self.driver.services.revoke_owner(owner_gen);
    }

    pub fn revoke_clipboard_root(self~, root: zui_abi.RootId) {
        if self.driver.root.eq(root) {
            self.driver.services.revoke_all();
        }
    }

    // Fulfill a pending Win32 clipboard read from raw OS `CF_UNICODETEXT` UTF-16LE bytes with
    // explicit NUL-termination and `GlobalSize` cap validation.
    // Over-cap (> `max_bytes` without an in-bounds UTF-16LE NUL), unterminated, or odd-length
    // buffers are rejected cleanly (failing the ticket, never silently pasting a truncated prefix).
    // Strictly token/liveness guarded: revoked scopes or mismatched RootId receive ZERO delivery.
    pub fn fulfill_clipboard_read_utf16le_checked(
        self~,
        ticket: zui_abi.AsyncReqTicket,
        utf16le_bytes: [u8]^,
        total_global_size: i64,
        max_bytes: i64,
        granted: bool,
    ) -> (bool, Win32ClipboardDecodeError) {
        if !ticket.root.eq(self.driver.root) {
            self.driver.services.discarded_stale_completions += 1;
            return (false, Win32ClipboardDecodeError.None);
        }
        if !granted {
            self.last_clipboard_read_error = Win32ClipboardDecodeError.None;
            let _ = self.driver.services.fulfill(ticket, "", false);
            return (false, Win32ClipboardDecodeError.None);
        }
        let decoded = win32_clipboard_decode_cf_unicodetext_checked(
            utf16le_bytes,
            total_global_size,
            max_bytes,
        );
        if !decoded.is_ok() {
            self.last_clipboard_read_error = decoded.err;
            let _ = self.driver.services.fulfill(ticket, "", false);
            return (false, decoded.err);
        }
        self.last_clipboard_read_error = Win32ClipboardDecodeError.None;
        let ok = self.driver.services.fulfill(ticket, decoded.utf8_bytes.as_slice(), true);
        if ok {
            string.clear(self.os_clipboard_utf8~);
            string.append(self.os_clipboard_utf8~, decoded.utf8_bytes.as_slice(), win32_clipboard_max_utf8_bytes()) match {
                .ok(_) => {}
                .err(_) => {}
            };
        }
        return (ok, Win32ClipboardDecodeError.None);
    }

    // Fulfill a pending Win32 clipboard read from raw OS `CF_UNICODETEXT` UTF-16LE bytes.
    // Validates UTF-16LE NUL termination and 2 MiB + 2-byte NUL cap; rejects unterminated/over-cap payloads.
    pub fn fulfill_clipboard_read_utf16le(
        self~,
        ticket: zui_abi.AsyncReqTicket,
        utf16le_bytes: [u8]^,
        granted: bool,
    ) -> bool {
        if !granted {
            if !ticket.root.eq(self.driver.root) {
                self.driver.services.discarded_stale_completions += 1;
                return false;
            }
            self.last_clipboard_read_error = Win32ClipboardDecodeError.None;
            return self.driver.services.fulfill(ticket, "", false);
        }
        let (ok, _err) = self.fulfill_clipboard_read_utf16le_checked(
            ticket,
            utf16le_bytes,
            utf16le_bytes.len(),
            win32_clipboard_max_utf16_bytes(),
            true,
        );
        return ok;
    }

    // Find the first valid pending ClipboardWriteText entry and encode its UTF-8 payload as
    // NUL-terminated UTF-16LE bytes ready for Win32 `SetClipboardData(CF_UNICODETEXT, ...)`.
    // Validates UTF-8 & UTF-16LE + 2-byte NUL budget before emitting: any over-cap pending
    // entry is rejected immediately with `ServiceStatus.PayloadTooLarge` and NEVER emitted
    // as an empty `[0x00, 0x00]` write!
    pub fn take_pending_clipboard_write_utf16le(self~) -> Option<(zui_abi.AsyncReqTicket, Vec<u8>)> {
        var i: i64 = 0;
        while i < self.driver.services.entries.len() {
            let entry_st = self.driver.services.entries.as_slice()[i].status;
            let entry_kind = self.driver.services.entries.as_slice()[i].kind;
            let is_pending = entry_st match { zui_host.ServiceStatus.Pending => true, _ => false };
            let is_write = entry_kind match { zui_host.ServiceKind.ClipboardWriteText => true, _ => false };
            if is_pending && is_write {
                let ticket = self.driver.services.entries.as_slice()[i].ticket;
                let enc = win32_clipboard_encode_cf_unicodetext_checked(
                    string.as_bytes(self.driver.services.entries.as_slice()[i].payload^),
                );
                if enc.is_ok() {
                    self.last_clipboard_write_error = Win32ClipboardDecodeError.None;
                    return Option.<(zui_abi.AsyncReqTicket, Vec<u8>)>.Some((ticket, enc.wide_nul));
                }
                self.last_clipboard_write_error = enc.err;
                let _ = self.driver.services.reject_pending_payload_too_large(ticket);
            }
            i += 1;
        }
        return Option.<(zui_abi.AsyncReqTicket, Vec<u8>)>.None();
    }

    // Immutable peek: returns the first valid pending ClipboardWriteText encoded as NUL-terminated
    // UTF-16LE within the Win32 UTF-16LE + 2-byte NUL budget; skips any over-cap entry instead of
    // truncating or emitting an empty `[0x00, 0x00]` write.
    pub fn peek_pending_clipboard_write_utf16le(self^) -> Option<(zui_abi.AsyncReqTicket, Vec<u8>)> {
        let es = self.driver.services.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            let is_pending = es[i].status match { zui_host.ServiceStatus.Pending => true, _ => false };
            let is_write = es[i].kind match { zui_host.ServiceKind.ClipboardWriteText => true, _ => false };
            if is_pending && is_write {
                let enc = win32_clipboard_encode_cf_unicodetext_checked(string.as_bytes(es[i].payload^));
                if enc.is_ok() {
                    return Option.<(zui_abi.AsyncReqTicket, Vec<u8>)>.Some((es[i].ticket, enc.wide_nul));
                }
            }
            i += 1;
        }
        return Option.<(zui_abi.AsyncReqTicket, Vec<u8>)>.None();
    }

    pub fn peek_pending_clipboard_read_ticket(self^) -> Option<zui_abi.AsyncReqTicket> {
        let es = self.driver.services.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            let is_pending = es[i].status match { zui_host.ServiceStatus.Pending => true, _ => false };
            let is_read = es[i].kind match { zui_host.ServiceKind.ClipboardReadText => true, _ => false };
            if is_pending && is_read {
                return Option.<zui_abi.AsyncReqTicket>.Some(es[i].ticket);
            }
            i += 1;
        }
        return Option.<zui_abi.AsyncReqTicket>.None();
    }

    // Step 1 (Pure DIB Packaging — IMMUTABLE self^):
    // Validates PresentCandidate, SoftwareSurface surface_id, DPI scale, prepare-time env_rev
    // (when bound), prepare-time FrameCredential coverage (when valid), exact physical pixel
    // dimensions, and monotonic output_seq BEFORE packaging.
    // NEVER mutates `frames_presented`, `last_dib_checksum`, or HostDriver dirty/wake flags!
    pub fn package_dib_checked(
        self^,
        cand: zui_host.PresentCandidate,
        surf: zui_2d.SoftwareSurface^,
    ) -> (zui_host.PresentOutcome, Option<Win32DibPacket>) {
        var outcome = self.driver.validate_present_candidate(cand);

        if outcome.is_accepted() && surf.credential.valid {
            if !surf.credential.device.eq(cand.device) || !surf.credential.device.eq(self.driver.device) {
                outcome = zui_host.PresentOutcome.RejectedDeviceLost;
            } else if !surf.credential.surface.eq(cand.surface) || !surf.credential.surface.eq(self.driver.surface) {
                outcome = zui_host.PresentOutcome.RejectedStaleSurface;
            } else if surf.credential.env_rev != cand.env_rev
                || surf.credential.env_rev != self.driver.env.rev
                || zui_abi.f64_abs(surf.credential.scale - self.driver.env.scale) > 0.0001
                || (surf.credential.output_seq != 0u64 && cand.output_seq != surf.credential.output_seq)
                || (surf.credential.width_px > 0 && (surf.credential.width_px != surf.width || surf.credential.width_px != cand.width_px))
                || (surf.credential.height_px > 0 && (surf.credential.height_px != surf.height || surf.credential.height_px != cand.height_px))
                || cand.covered_layout_rev > surf.credential.covered_layout_rev
                || cand.covered_paint_rev > surf.credential.covered_paint_rev
            {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if outcome.is_accepted() {
            if !surf.surface_id.is_valid()
                || !surf.surface_id.eq(cand.surface)
                || !surf.surface_id.eq(self.driver.surface)
            {
                outcome = zui_host.PresentOutcome.RejectedStaleSurface;
            }
        }

        let expected_w = zui_abi.snap_edge(self.driver.env.viewport.w, self.driver.env.scale);
        let expected_h = zui_abi.snap_edge(self.driver.env.viewport.h, self.driver.env.scale);
        if outcome.is_accepted() {
            let scale_ok = zui_abi.f64_abs(surf.scale - self.driver.env.scale) <= 0.0001;
            let env_rev_ok = if surf.env_rev != 0u64 {
                surf.env_rev == cand.env_rev && surf.env_rev == self.driver.env.rev
            } else {
                true
            };
            if !scale_ok
                || !env_rev_ok
                || surf.width <= 0
                || surf.height <= 0
                || surf.width != cand.width_px
                || surf.height != cand.height_px
                || surf.width != expected_w
                || surf.height != expected_h
                || surf.linear_pixels.len() != surf.width * surf.height * 4
            {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if outcome.is_accepted() {
            let same_presented_target = self.driver.last_presented_surface.eq(self.driver.surface)
                && self.driver.last_presented_device.eq(self.driver.device)
                && self.driver.last_presented_env_rev == self.driver.env.rev;
            if same_presented_target && cand.output_seq <= self.driver.last_presented_output_seq {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if !outcome.is_accepted() {
            return (outcome, Option.<Win32DibPacket>.None());
        }

        // Package top-down BGRA DIB storing the exact validated prepare-time PresentCandidate
        // (NEVER relabeling old pixels or overwriting prepare-time coverage!).
        let pkt = present_software_to_dib_with_candidate(surf, cand);
        let expected_bytes = surf.width * surf.height * 4;
        if pkt.bgra_bytes.len() != expected_bytes
            || pkt.header.bi_width != i32(surf.width)
            || pkt.header.bi_height != (0 - i32(surf.height))
        {
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<Win32DibPacket>.None());
        }

        return (zui_host.PresentOutcome.Accepted, Option.<Win32DibPacket>.Some(pkt));
    }

    // Step 2 (Actual Presentation Commit):
    // Re-validates candidate, packet's embedded prepare-time candidate, pixel_credential, and
    // packaged DIB packet against live HostDriver BEFORE mutating `frames_presented`,
    // `last_dib_checksum`, or confirming via `on_present_receipt`.
    fn present_dib_packet_ref(
        self~,
        cand: zui_host.PresentCandidate,
        pkt: Win32DibPacket^,
    ) -> zui_host.PresentOutcome {
        var outcome = self.driver.validate_present_candidate(cand);

        if outcome.is_accepted() && pkt.pixel_credential.valid {
            if !pkt.pixel_credential.device.eq(cand.device) || !pkt.pixel_credential.device.eq(self.driver.device) {
                outcome = zui_host.PresentOutcome.RejectedDeviceLost;
            } else if !pkt.pixel_credential.surface.eq(cand.surface) || !pkt.pixel_credential.surface.eq(self.driver.surface) {
                outcome = zui_host.PresentOutcome.RejectedStaleSurface;
            } else if pkt.pixel_credential.env_rev != cand.env_rev
                || pkt.pixel_credential.env_rev != self.driver.env.rev
                || zui_abi.f64_abs(pkt.pixel_credential.scale - self.driver.env.scale) > 0.0001
                || (pkt.pixel_credential.output_seq != 0u64 && cand.output_seq != pkt.pixel_credential.output_seq)
                || (pkt.pixel_credential.width_px > 0 && (pkt.pixel_credential.width_px != pkt.width || pkt.pixel_credential.width_px != cand.width_px))
                || (pkt.pixel_credential.height_px > 0 && (pkt.pixel_credential.height_px != pkt.height || pkt.pixel_credential.height_px != cand.height_px))
                || cand.covered_layout_rev > pkt.pixel_credential.covered_layout_rev
                || cand.covered_paint_rev > pkt.pixel_credential.covered_paint_rev
            {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if outcome.is_accepted() {
            if !pkt.candidate.device.eq(cand.device) || !pkt.candidate.device.eq(self.driver.device) {
                outcome = zui_host.PresentOutcome.RejectedDeviceLost;
            } else if !pkt.candidate.surface.eq(cand.surface) || !pkt.candidate.surface.eq(self.driver.surface) {
                outcome = zui_host.PresentOutcome.RejectedStaleSurface;
            } else if pkt.candidate.env_rev != cand.env_rev
                || pkt.candidate.output_seq != cand.output_seq
                || pkt.candidate.width_px != cand.width_px
                || pkt.candidate.height_px != cand.height_px
                || pkt.candidate.covered_layout_rev != cand.covered_layout_rev
                || pkt.candidate.covered_paint_rev != cand.covered_paint_rev
            {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if outcome.is_accepted() {
            if !pkt.surface_id.is_valid()
                || !pkt.surface_id.eq(cand.surface)
                || !pkt.surface_id.eq(self.driver.surface)
            {
                outcome = zui_host.PresentOutcome.RejectedStaleSurface;
            }
        }

        let expected_w = zui_abi.snap_edge(self.driver.env.viewport.w, self.driver.env.scale);
        let expected_h = zui_abi.snap_edge(self.driver.env.viewport.h, self.driver.env.scale);
        if outcome.is_accepted() {
            let scale_ok = zui_abi.f64_abs(pkt.scale - self.driver.env.scale) <= 0.0001;
            let env_rev_ok = if pkt.env_rev != 0u64 {
                pkt.env_rev == cand.env_rev && pkt.env_rev == self.driver.env.rev
            } else {
                true
            };
            let expected_bytes = pkt.width * pkt.height * 4;
            if !scale_ok
                || !env_rev_ok
                || pkt.width <= 0
                || pkt.height <= 0
                || pkt.width != cand.width_px
                || pkt.height != cand.height_px
                || pkt.width != expected_w
                || pkt.height != expected_h
                || pkt.bgra_bytes.len() != expected_bytes
                || pkt.header.bi_width != i32(pkt.width)
                || pkt.header.bi_height != (0 - i32(pkt.height))
            {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if outcome.is_accepted() {
            let same_presented_target = self.driver.last_presented_surface.eq(self.driver.surface)
                && self.driver.last_presented_device.eq(self.driver.device)
                && self.driver.last_presented_env_rev == self.driver.env.rev;
            if same_presented_target && cand.output_seq <= self.driver.last_presented_output_seq {
                outcome = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }

        if !outcome.is_accepted() {
            let _ = self.driver.on_present_receipt(cand.into_receipt(outcome));
            self.rejected_stale_presents += 1u64;
            return outcome;
        }

        if !self.driver.on_present_receipt(cand.into_receipt(zui_host.PresentOutcome.Accepted)) {
            self.rejected_stale_presents += 1u64;
            return zui_host.PresentOutcome.RejectedStaleEnv;
        }

        self.last_dib_checksum = pkt.checksum;
        self.frames_presented += 1;
        if cand.output_seq >= self.next_output_seq {
            self.next_output_seq = cand.output_seq + 1u64;
        }
        return zui_host.PresentOutcome.Accepted;
    }

    pub fn present_dib_packet(
        self~,
        cand: zui_host.PresentCandidate,
        pkt: Win32DibPacket,
    ) -> zui_host.PresentOutcome {
        return self.present_dib_packet_ref(cand, pkt^);
    }

    // Commits a packaged DIB using its own embedded prepare-time candidate.
    pub fn present_packaged_dib(
        self~,
        pkt: Win32DibPacket,
    ) -> zui_host.PresentOutcome {
        return self.present_dib_packet_ref(pkt.candidate, pkt^);
    }

    // Unified pre-submit checked Win32 software presentation:
    // Delegates cleanly to `package_dib_checked` (pure DIB packaging) -> `present_dib_packet` (commit).
    // Rejections deliver a scoped PresentReceipt without clearing or re-dirtying a newer target.
    pub fn present_frame_checked(
        self~,
        cand: zui_host.PresentCandidate,
        surf: zui_2d.SoftwareSurface^,
    ) -> (zui_host.PresentOutcome, Option<Win32DibPacket>) {
        let packaged = self.package_dib_checked(cand, surf);
        if !packaged.0.is_accepted() {
            let _ = self.driver.on_present_receipt(cand.into_receipt(packaged.0));
            self.rejected_stale_presents += 1u64;
            return (packaged.0, Option.<Win32DibPacket>.None());
        }
        let pkt = packaged.1 match {
            Option.Some(p) => p,
            Option.None() => {
                let _ = self.driver.on_present_receipt(cand.into_receipt(zui_host.PresentOutcome.RejectedStaleEnv));
                self.rejected_stale_presents += 1u64;
                return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<Win32DibPacket>.None());
            }
        };
        let out = self.present_dib_packet_ref(cand, pkt^);
        if !out.is_accepted() {
            return (out, Option.<Win32DibPacket>.None());
        }
        return (out, Option.<Win32DibPacket>.Some(pkt));
    }

    // Presents a prepare-time bound software frame carrying its original prepare-time candidate.
    pub fn present_prepared_software_frame(
        self~,
        frame: PreparedWin32SoftwareFrame^,
    ) -> (zui_host.PresentOutcome, Option<Win32DibPacket>) {
        return self.present_frame_checked(frame.candidate, frame.surface^);
    }

    // Hardened simplified Win32 software presentation (Round 8 UI-3):
    // 1. When `surf.credential.valid` is true, delegates directly to `present_frame_checked`
    //    using `PresentCandidate.from_credential(surf.credential)` — NEVER substituting
    //    commit-time `self.driver.layout_dirty_rev` / `self.driver.paint_dirty_rev`!
    // 2. When `surf.credential.valid` is false (uncredentialed surface), preserves all
    //    surface_id, DPI scale (`96x72@96DPI -> 48x36@192DPI`), env_rev, and physical pixel
    //    dimension checks AND uses `covered_layout_rev = 0u64, covered_paint_rev = 0u64`
    //    so `HostDriver.on_present_receipt` NEVER clears newer dirty work!
    pub fn present_frame(self~, surf: zui_2d.SoftwareSurface^) -> Option<Win32DibPacket> {
        if surf.credential.valid {
            var cand = zui_host.PresentCandidate.from_credential(surf.credential);
            if cand.output_seq == 0u64 {
                cand.output_seq = self.allocate_output_seq();
            }
            let res = self.present_frame_checked(cand, surf);
            return res.1;
        }

        let expected_w = zui_abi.snap_edge(self.driver.env.viewport.w, self.driver.env.scale);
        let expected_h = zui_abi.snap_edge(self.driver.env.viewport.h, self.driver.env.scale);
        let scale_ok = zui_abi.f64_abs(surf.scale - self.driver.env.scale) <= 0.0001;
        let env_rev_ok = if surf.env_rev != 0u64 {
            surf.env_rev == self.driver.env.rev
        } else {
            true
        };
        if !self.driver.surface_attached
            || !self.driver.device_ready
            || !surf.surface_id.is_valid()
            || !surf.surface_id.eq(self.driver.surface)
            || !scale_ok
            || !env_rev_ok
            || surf.width <= 0
            || surf.height <= 0
            || surf.width != expected_w
            || surf.height != expected_h
            || surf.linear_pixels.len() != surf.width * surf.height * 4
        {
            self.driver.late_present_receipts += 1u64;
            self.rejected_stale_presents += 1u64;
            return Option.<Win32DibPacket>.None();
        }
        let seq = self.allocate_output_seq();
        let bound_env_rev = if surf.env_rev != 0u64 { surf.env_rev } else { self.driver.env.rev };
        let cand = zui_host.PresentCandidate {
            surface: surf.surface_id,
            device: self.driver.device,
            env_rev: bound_env_rev,
            output_seq: seq,
            covered_layout_rev: 0u64,
            covered_paint_rev: 0u64,
            width_px: surf.width,
            height_px: surf.height,
        };
        let res = self.present_frame_checked(cand, surf);
        return res.1;
    }
}

// ===== 5. D3D12 zgfx Backend (Independent Swapchain + Borrowed ID3D12GraphicsCommandList HUD) =====

// D3D12_RENDER_PASS_BEGINNING_ACCESS_TYPE values.
pub fn d3d12_begin_discard() -> u32 { return 0u32; }
pub fn d3d12_begin_preserve() -> u32 { return 1u32; }
pub fn d3d12_begin_clear() -> u32 { return 2u32; }

// D3D12_RENDER_PASS_ENDING_ACCESS_TYPE values.
pub fn d3d12_end_discard() -> u32 { return 0u32; }
pub fn d3d12_end_preserve() -> u32 { return 1u32; }
pub fn d3d12_end_resolve() -> u32 { return 2u32; }

pub struct D3D12PassAttachmentDesc {
    pub target_id: u64,
    pub begin_access: u32,
    pub end_access: u32,
    pub resolve_target_id: u64,
    pub needs_rtv_barrier_before: bool,
    pub needs_srv_barrier_after: bool,
}

pub enum D3D12RecordMode {
    IndependentSwapChain,
    BorrowedCommandList,
}

pub struct D3D12RecordedPass {
    pub pass_id: u64,
    pub kind: zui_gfx.PassKind,
    pub is_borrowed_host_pass: bool,
    pub attachments: Vec<D3D12PassAttachmentDesc>,
    pub depth_stencil: Option<D3D12PassAttachmentDesc>,
}

pub struct D3D12EncodedPlan {
    pub ticket_id: u64,
    pub device: zui_abi.DeviceId,
    pub surface: zui_abi.SurfaceId,
    pub env_rev: u64,
    pub passes: Vec<D3D12RecordedPass>,
}

pub struct D3D12Backend {
    pub device_state: zui_gfx.DeviceState,
    pub active_surface: zui_abi.SurfaceId,
    pub mode: D3D12RecordMode,
    pub swapchain_buffer_count: u32,
    pub root_signature_bound: bool,
    pub recorded_passes: i64,
    pub recorded_draws: i64,
    pub device_removed_count: i64,
    pub min_env_rev: u64,
    pub last_ticket_id: u64,
    pub rejected_stale_frames: u64,
    pub retired_late_frames: u64,
}

impl D3D12Backend {
    pub fn new_standalone(device_id: u64, surface: zui_abi.SurfaceId) -> D3D12Backend {
        var ds = zui_gfx.DeviceState.new(zui_abi.DeviceId.new(device_id, 1u64));
        if surface.is_valid() {
            ds.attach_surface(surface);
        }
        return D3D12Backend {
            device_state: ds,
            active_surface: if surface.is_valid() { surface } else { zui_abi.SurfaceId.invalid() },
            mode: D3D12RecordMode.IndependentSwapChain,
            swapchain_buffer_count: 2u32,
            root_signature_bound: false,
            recorded_passes: 0,
            recorded_draws: 0,
            device_removed_count: 0,
            min_env_rev: 0u64,
            last_ticket_id: 0u64,
            rejected_stale_frames: 0u64,
            retired_late_frames: 0u64,
        };
    }

    pub fn new_borrowed_hud(device_id: u64, surface: zui_abi.SurfaceId) -> D3D12Backend {
        var ds = zui_gfx.DeviceState.new(zui_abi.DeviceId.new(device_id, 1u64));
        if surface.is_valid() {
            ds.attach_surface(surface);
        }
        return D3D12Backend {
            device_state: ds,
            active_surface: if surface.is_valid() { surface } else { zui_abi.SurfaceId.invalid() },
            mode: D3D12RecordMode.BorrowedCommandList,
            swapchain_buffer_count: 0u32,
            root_signature_bound: false,
            recorded_passes: 0,
            recorded_draws: 0,
            device_removed_count: 0,
            min_env_rev: 0u64,
            last_ticket_id: 0u64,
            rejected_stale_frames: 0u64,
            retired_late_frames: 0u64,
        };
    }

    // Lower validated zui_gfx.RenderPlan attachments to D3D12 RenderPass begin/end access types.
    pub fn lower_attachment(att: zui_gfx.AttachmentAccess) -> D3D12PassAttachmentDesc {
        let begin_acc: u32 = att.load_op match {
            zui_gfx.AttachmentLoadOp.Load => d3d12_begin_preserve(),
            zui_gfx.AttachmentLoadOp.Clear => d3d12_begin_clear(),
            zui_gfx.AttachmentLoadOp.DiscardPrevious => d3d12_begin_discard(),
        };
        var resolve_id: u64 = 0u64;
        var has_resolve = false;
        att.resolve match {
            zui_gfx.ResolveAction.ResolveToTarget(tid) => {
                resolve_id = tid;
                has_resolve = true;
            }
            zui_gfx.ResolveAction.None => {}
        };
        let end_acc: u32 = if has_resolve {
            d3d12_end_resolve()
        } else {
            att.store_op match {
                zui_gfx.AttachmentStoreOp.Store => d3d12_end_preserve(),
                zui_gfx.AttachmentStoreOp.Discard => d3d12_end_discard(),
            }
        };
        return D3D12PassAttachmentDesc {
            target_id: att.target_id,
            begin_access: begin_acc,
            end_access: end_acc,
            resolve_target_id: resolve_id,
            needs_rtv_barrier_before: true,
            needs_srv_barrier_after: att.has_subsequent_reader,
        };
    }

    pub fn on_env_changed(self~, env_rev: u64) {
        if env_rev > self.min_env_rev {
            self.min_env_rev = env_rev;
        }
    }

    // v0.6.2 §6.5: Detach old surface, discarding pending unsubmitted tickets while allowing
    // already-submitted in-flight tickets to retire cleanly as late receipts.
    pub fn detach_surface(self~, surface: zui_abi.SurfaceId) -> i64 {
        let discarded = self.device_state.detach_surface(surface);
        if self.active_surface.eq(surface) {
            self.active_surface = zui_abi.SurfaceId.invalid();
            self.root_signature_bound = false;
        }
        return discarded;
    }

    pub fn attach_surface(self~, surface: zui_abi.SurfaceId) {
        if !surface.is_valid() || !self.device_state.alive {
            return;
        }
        if self.active_surface.is_valid() && !self.active_surface.eq(surface) {
            let _ = self.device_state.detach_surface(self.active_surface);
        }
        self.device_state.attach_surface(surface);
        self.active_surface = surface;
    }

    pub fn attach_surface_with_env(self~, surface: zui_abi.SurfaceId, env_rev: u64) {
        self.attach_surface(surface);
        self.on_env_changed(env_rev);
    }

    // v0.6.2 §6.5: Strictly validate device/surface generation, env_rev, and PassAuthority via
    // DeviceState.begin_plan_ticket BEFORE recording ANY D3D12 command list passes.
    pub fn encode_render_plan(
        self~,
        plan: zui_gfx.RenderPlan^
    ) -> D3D12EncodedPlan!zui_gfx.PlanValidationError {
        self.device_state.validate_render_plan(plan, self.min_env_rev) match {
            .ok(_) => {}
            .err(e) => {
                self.rejected_stale_frames += 1u64;
                return .err(e);
            }
        };
        if !self.active_surface.is_valid() || !plan.surface.eq(self.active_surface) {
            self.rejected_stale_frames += 1u64;
            return .err(zui_gfx.PlanValidationError.SurfaceMismatch);
        }
        let is_borrowed = self.mode match {
            D3D12RecordMode.BorrowedCommandList => true,
            D3D12RecordMode.IndependentSwapChain => false,
        };
        let ps = plan.passes.as_slice();
        if is_borrowed {
            var p_idx: i64 = 0;
            while p_idx < ps.len() {
                if !ps[p_idx].is_borrowed_host_pass {
                    self.rejected_stale_frames += 1u64;
                    return .err(zui_gfx.PlanValidationError.BorrowedPassMutatesAttachmentOps(ps[p_idx].desc.pass_id));
                }
                p_idx += 1;
            }
        }
        let ticket = self.device_state.begin_plan_ticket(plan, self.min_env_rev) match {
            .ok(t) => { t }
            .err(e) => {
                self.rejected_stale_frames += 1u64;
                return .err(e);
            }
        };
        if !self.device_state.submit_ticket(ticket.ticket_id) {
            self.rejected_stale_frames += 1u64;
            return .err(zui_gfx.PlanValidationError.InvalidTicket);
        }

        var recorded: Vec<D3D12RecordedPass> = Vec.new();
        var i: i64 = 0;
        while i < ps.len() {
            let p = ps[i]^;
            var atts: Vec<D3D12PassAttachmentDesc> = Vec.new();
            let ca = p.desc.color_attachments.as_slice();
            var c: i64 = 0;
            while c < ca.len() {
                atts.push(D3D12Backend.lower_attachment(ca[c]));
                c += 1;
            }
            let ds_desc = p.desc.depth_stencil match {
                Option.None() => { Option.<D3D12PassAttachmentDesc>.None() }
                Option.Some(ds) => { Option.<D3D12PassAttachmentDesc>.Some(D3D12Backend.lower_attachment(ds)) }
            };
            recorded.push(D3D12RecordedPass {
                pass_id: p.desc.pass_id,
                kind: p.desc.kind,
                is_borrowed_host_pass: p.is_borrowed_host_pass,
                attachments: atts,
                depth_stencil: ds_desc,
            });
            i += 1;
        }
        self.root_signature_bound = true;
        self.recorded_passes += recorded.len();
        self.last_ticket_id = ticket.ticket_id;
        return D3D12EncodedPlan {
            ticket_id: ticket.ticket_id,
            device: plan.device,
            surface: plan.surface,
            env_rev: plan.env_rev,
            passes: recorded,
        };
    }

    // Record a PreparedFrame honoring PassAuthority and strict Device/Surface/FrameTicket validation.
    pub fn encode_prepared(self~, frame: zui_gfx.PreparedFrame^) -> bool {
        let ready = frame.status match {
            zui_gfx.PreparedStatus.Ready => true,
            _ => false,
        };
        if !ready { return false; }
        let is_borrowed = self.mode match {
            D3D12RecordMode.BorrowedCommandList => true,
            D3D12RecordMode.IndependentSwapChain => false,
        };
        if is_borrowed {
            // In borrowed command list mode, pending uploads cannot run inside an already-open pass.
            if frame.pending_uploads.len() > 0 { return false; }
        }
        if !frame.device.eq(frame.passes.device)
            || !frame.surface.eq(frame.passes.surface)
            || frame.env_rev != frame.passes.env_rev
        {
            self.rejected_stale_frames += 1u64;
            return false;
        }
        self.encode_render_plan(frame.passes^) match {
            .ok(_) => {
                self.recorded_draws += frame.batches.len();
                return true;
            }
            .err(_) => {
                return false;
            }
        };
    }

    // Complete an in-flight submitted ticket: returns true ONLY for live current-surface
    // completion (immediately reclaiming its bounded slot); returns false and increments
    // retired_late_frames for duplicate, stale-generation, late pre-detach, or pre-device-lost
    // receipts without disturbing any active frame reusing that slot (§6.5).
    pub fn complete_submitted_ticket(self~, ticket_id: u64) -> bool {
        if self.device_state.complete_ticket(ticket_id) {
            return true;
        }
        self.retired_late_frames += 1u64;
        return false;
    }

    pub fn active_slot_count(self^) -> i64 {
        return self.device_state.active_slot_count();
    }

    pub fn ticket_table_len(self^) -> i64 {
        return self.device_state.ticket_table_len();
    }

    pub fn in_flight_count(self^) -> i64 {
        return self.device_state.in_flight_count();
    }

    // DXGI_ERROR_DEVICE_REMOVED / DXGI_ERROR_DEVICE_RESET -> immediate DeviceState retirement (§6.5).
    pub fn on_dxgi_device_removed(self~) {
        let _ = self.device_state.on_device_lost(self.device_state.device);
        self.active_surface = zui_abi.SurfaceId.invalid();
        self.root_signature_bound = false;
        self.device_removed_count += 1;
    }

    pub fn on_device_removed(self~) {
        self.on_dxgi_device_removed();
    }

    // Recover from device loss by minting a fresh DeviceId generation and binding a new SurfaceId.
    // Preserves monotonic ticket slot generations so late completions from the lost device never collide.
    pub fn recover_device(self~, new_surface: zui_abi.SurfaceId) -> zui_abi.DeviceId {
        if self.device_state.alive {
            let _ = self.device_state.on_device_lost(self.device_state.device);
        }
        let prev_next_ticket = self.device_state.next_ticket_id;
        let next_dev = zui_abi.DeviceId.new(
            self.device_state.device.id,
            self.device_state.device.gen + 1u64,
        );
        var next_ds = zui_gfx.DeviceState.new(next_dev);
        next_ds.next_ticket_id = prev_next_ticket;
        if new_surface.is_valid() {
            next_ds.attach_surface(new_surface);
        }
        self.device_state = next_ds;
        self.active_surface = if new_surface.is_valid() { new_surface } else { zui_abi.SurfaceId.invalid() };
        self.root_signature_bound = false;
        return next_dev;
    }
}

// ===== 6. Standalone Win32 Live Window Lifecycle Contract & OS-Boundary Driver Interface =====
// Separates the real Windows x64 live HWND lifecycle (CreateWindowExW, WM_DPICHANGED, StretchDIBits
// via `present_frame_checked` + `Win32DibPresentBlitDesc`, OS-TSF `ITextStoreACP`, OS-UIA
// `IRawElementProviderSimple`, and D3D12 SwapChain) from headless protocol verification so
// non-Windows hosts report honestly and never fake a live HWND.

fn make_string(bytes: [u8]^) -> string.String {
    var s = string.empty();
    string.append(s~, bytes, 65536) match { .ok(_) => {} .err(_) => {} };
    return s;
}

pub enum Win32WindowOpenError {
    InvalidViewport,
    UnsupportedNonWindowsHost,
}

pub enum Win32OsWindowStatus {
    NotAvailableOnNonWindowsHost,
    WindowCreated,
    Presented,
    Closed,
}

impl Win32OsWindowStatus {
    pub fn eq(self, other: Win32OsWindowStatus) -> bool {
        let a: i32 = self match {
            Win32OsWindowStatus.NotAvailableOnNonWindowsHost => 0,
            Win32OsWindowStatus.WindowCreated => 1,
            Win32OsWindowStatus.Presented => 2,
            Win32OsWindowStatus.Closed => 3,
        };
        let b: i32 = other match {
            Win32OsWindowStatus.NotAvailableOnNonWindowsHost => 0,
            Win32OsWindowStatus.WindowCreated => 1,
            Win32OsWindowStatus.Presented => 2,
            Win32OsWindowStatus.Closed => 3,
        };
        return a == b;
    }

    pub fn is_live(self) -> bool {
        return self match {
            Win32OsWindowStatus.WindowCreated => true,
            Win32OsWindowStatus.Presented => true,
            _ => false,
        };
    }
}

pub struct Win32StandaloneWindowSpec {
    pub width_logical: f64,
    pub height_logical: f64,
    pub initial_dpi: u32,
    pub wants_tsf: bool,
    pub wants_uia: bool,
    pub wants_d3d12_swapchain: bool,
}

impl Win32StandaloneWindowSpec {
    pub fn desktop_default(width_logical: f64, height_logical: f64) -> Win32StandaloneWindowSpec {
        return Win32StandaloneWindowSpec {
            width_logical: width_logical,
            height_logical: height_logical,
            initial_dpi: 96u32,
            wants_tsf: true,
            wants_uia: true,
            wants_d3d12_swapchain: true,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.width_logical >= 64.0 && self.height_logical >= 48.0 && self.initial_dpi >= 48u32;
    }
}

pub struct Win32NativeWindowConfig {
    pub title: string.String,
    pub width_logical: f64,
    pub height_logical: f64,
    pub initial_dpi: u32,
    pub per_monitor_dpi_v2: bool,
    pub wants_tsf: bool,
    pub wants_uia: bool,
    pub wants_d3d12_swapchain: bool,
}

impl Win32NativeWindowConfig {
    pub fn from_spec(title: [u8]^, spec: Win32StandaloneWindowSpec) -> Win32NativeWindowConfig {
        return Win32NativeWindowConfig {
            title: make_string(title),
            width_logical: spec.width_logical,
            height_logical: spec.height_logical,
            initial_dpi: spec.initial_dpi,
            per_monitor_dpi_v2: true,
            wants_tsf: spec.wants_tsf,
            wants_uia: spec.wants_uia,
            wants_d3d12_swapchain: spec.wants_d3d12_swapchain,
        };
    }

    pub fn desktop_default(title: [u8]^, width_logical: f64, height_logical: f64) -> Win32NativeWindowConfig {
        return Win32NativeWindowConfig.from_spec(
            title,
            Win32StandaloneWindowSpec.desktop_default(width_logical, height_logical),
        );
    }

    pub fn to_spec(self^) -> Win32StandaloneWindowSpec {
        return Win32StandaloneWindowSpec {
            width_logical: self.width_logical,
            height_logical: self.height_logical,
            initial_dpi: self.initial_dpi,
            wants_tsf: self.wants_tsf,
            wants_uia: self.wants_uia,
            wants_d3d12_swapchain: self.wants_d3d12_swapchain,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.width_logical >= 64.0 && self.height_logical >= 48.0 && self.initial_dpi >= 48u32;
    }
}

pub fn win32_dib_rgb_colors() -> u32 { return 0u32; }
pub fn win32_srccopy() -> u32 { return 13369376u32; } // 0x00CC0020 (SRCCOPY)

// StretchDIBits-ready OS-boundary blit descriptor carrying exact BITMAPINFOHEADER,
// BGRA pixel buffer pointer (`bgra_ptr`, valid while the owning `Win32DibPacket` lives),
// byte length, DIB_RGB_COLORS, SRCCOPY, and prepare-time PresentCandidate.
pub struct Win32DibPresentBlitDesc {
    pub header: Win32BitmapInfoHeader,
    pub candidate: zui_host.PresentCandidate,
    pub dst_x: i32,
    pub dst_y: i32,
    pub dst_w: i32,
    pub dst_h: i32,
    pub src_x: i32,
    pub src_y: i32,
    pub src_w: i32,
    pub src_h: i32,
    pub bgra_ptr: c_handle,
    pub bgra_byte_len: i64,
    pub dib_usage: u32,
    pub rop_code: u32,
    pub checksum: u64,
}

impl Win32DibPresentBlitDesc {
    pub fn from_dib_packet(pkt: Win32DibPacket^) -> Win32DibPresentBlitDesc {
        var ptr: c_handle = c_null();
        let bytes = pkt.bgra_bytes.as_slice();
        if bytes.len() > 0 {
            trust {
                var raw = bytes[0].^&;
                ptr = (raw.^&.cast.<c_handle>()).*;
            }
        }
        let w32 = i32(pkt.width);
        let h32 = i32(pkt.height);
        return Win32DibPresentBlitDesc {
            header: pkt.header,
            candidate: pkt.candidate,
            dst_x: 0,
            dst_y: 0,
            dst_w: w32,
            dst_h: h32,
            src_x: 0,
            src_y: 0,
            src_w: w32,
            src_h: h32,
            bgra_ptr: ptr,
            bgra_byte_len: bytes.len(),
            dib_usage: win32_dib_rgb_colors(),
            rop_code: win32_srccopy(),
            checksum: pkt.checksum,
        };
    }

    pub fn is_ready_for_stretch_dibits(self^) -> bool {
        let expected_bytes = i64(self.src_w) * i64(self.src_h) * 4;
        return self.bgra_ptr != c_null()
            && self.src_w > 0
            && self.src_h > 0
            && self.dst_w == self.src_w
            && self.dst_h == self.src_h
            && self.bgra_byte_len == expected_bytes
            && self.header.bi_size == 40u32
            && self.header.bi_width == self.src_w
            && self.header.bi_height == (0 - self.src_h)
            && self.header.bi_planes == 1u16
            && self.header.bi_bit_count == 32u16
            && self.header.bi_compression == 0u32
            && self.header.bi_size_image == u32(expected_bytes)
            && self.dib_usage == win32_dib_rgb_colors()
            && self.rop_code == win32_srccopy();
    }
}

pub struct Win32NativeWindowState {
    pub status: Win32OsWindowStatus,
    pub hwnd: u64,
    pub hdc: u64,
    pub dpi: Win32Dpi,
    pub client_width_px: i64,
    pub client_height_px: i64,
    pub presented_blits: i64,
    pub last_presented_seq: u64,
    pub last_blit_checksum: u64,
    pub diagnostic: string.String,
}

impl Win32NativeWindowState {
    pub fn unavailable_non_windows(config: Win32NativeWindowConfig^) -> Win32NativeWindowState {
        let dpi = Win32Dpi.from_dpi(config.initial_dpi);
        let w_px = zui_abi.snap_edge(config.width_logical, dpi.scale_factor());
        let h_px = zui_abi.snap_edge(config.height_logical, dpi.scale_factor());
        return Win32NativeWindowState {
            status: Win32OsWindowStatus.NotAvailableOnNonWindowsHost,
            hwnd: 0u64,
            hdc: 0u64,
            dpi: dpi,
            client_width_px: w_px,
            client_height_px: h_px,
            presented_blits: 0,
            last_presented_seq: 0u64,
            last_blit_checksum: 0u64,
            diagnostic: make_string("Win32 live HWND unavailable on non-Windows host (requires Windows x64 user32/gdi32 CreateWindowExW + StretchDIBits + TSF/UIA/D3D12)"),
        };
    }

    pub fn is_live_hwnd(self^) -> bool {
        return self.hwnd != 0u64 && self.status.is_live();
    }

    pub fn prepare_stretch_dibits_blit(self^, pkt: Win32DibPacket^) -> Option<Win32DibPresentBlitDesc> {
        let desc = Win32DibPresentBlitDesc.from_dib_packet(pkt);
        if !desc.is_ready_for_stretch_dibits() {
            return Option.<Win32DibPresentBlitDesc>.None();
        }
        return Option.<Win32DibPresentBlitDesc>.Some(desc);
    }
}

pub struct Win32RuntimeAvailability {
    pub available: bool,
    pub status: Win32OsWindowStatus,
    pub diagnostic: string.String,
}

pub struct Win32StandaloneWindowHost {
    pub host: Win32Host,
    pub spec: Win32StandaloneWindowSpec,
    pub config: Win32NativeWindowConfig,
    pub native_state: Win32NativeWindowState,
    pub hwnd_handle: u64,
    pub running: bool,
}

impl Win32StandaloneWindowHost {
    // Honest capability probe: ALWAYS returns `available == false` with
    // `NotAvailableOnNonWindowsHost` and an explicit diagnostic on Linux/non-Windows hosts.
    // Never fakes a Windows HWND!
    pub fn probe_runtime_availability() -> Win32RuntimeAvailability {
        return Win32RuntimeAvailability {
            available: false,
            status: Win32OsWindowStatus.NotAvailableOnNonWindowsHost,
            diagnostic: make_string("Win32 live window runtime not available on non-Windows host (no user32.dll/gdi32.dll CreateWindowExW/StretchDIBits HWND)"),
        };
    }

    // True ONLY when compiled and running with live Windows x64 user32/gdi32/TSF/UIA/D3D12 FFI bindings.
    pub fn live_window_runtime_available() -> bool {
        let probe = Win32StandaloneWindowHost.probe_runtime_availability();
        return probe.available;
    }

    pub fn probe_native_window_state(config: Win32NativeWindowConfig^) -> Win32NativeWindowState {
        return Win32NativeWindowState.unavailable_non_windows(config);
    }

    // Attempts to open a real standalone Win32 HWND (`CreateWindowExW` + `StretchDIBits` / D3D12 / TSF / UIA).
    // On non-Windows hosts (such as Linux), honestly returns `.err(UnsupportedNonWindowsHost)` without
    // faking an HWND or falling back into protocol verification tests.
    pub fn try_open_with_config(
        root_id: u64,
        config: Win32NativeWindowConfig,
    ) -> Win32StandaloneWindowHost!Win32WindowOpenError {
        if !config.is_valid() {
            return .err(Win32WindowOpenError.InvalidViewport);
        }
        let probe = Win32StandaloneWindowHost.probe_runtime_availability();
        if !probe.available {
            return .err(Win32WindowOpenError.UnsupportedNonWindowsHost);
        }
        let spec = config.to_spec();
        let host = Win32Host.new(root_id, spec.width_logical, spec.height_logical, spec.initial_dpi);
        let native_state = Win32NativeWindowState.unavailable_non_windows(config^);
        return Win32StandaloneWindowHost {
            host: host,
            spec: spec,
            config: config,
            native_state: native_state,
            hwnd_handle: 0u64,
            running: true,
        };
    }

    pub fn try_open(
        root_id: u64,
        spec: Win32StandaloneWindowSpec,
    ) -> Win32StandaloneWindowHost!Win32WindowOpenError {
        let config = Win32NativeWindowConfig.from_spec("ZUI Win32 Window", spec);
        return Win32StandaloneWindowHost.try_open_with_config(root_id, config);
    }

    pub fn prepare_dib_blit(self^, pkt: Win32DibPacket^) -> Option<Win32DibPresentBlitDesc> {
        return self.native_state.prepare_stretch_dibits_blit(pkt);
    }
}

// ===== 7. Win32 Host Font Adapter (Zero dlopen / dlsym / dlclose) =====
// Discovers explicit env overrides (`ZUI_LATIN_FONT`, `ZUI_CJK_FONT`) plus standard Windows
// system font paths, and builds a `zui_text.FontRegistry` without any POSIX dynamic-loader calls.

pub fn discover_win32_system_fonts() -> Vec<zui_text.FontCandidateSpec> {
    var specs: Vec<zui_text.FontCandidateSpec> = Vec.new();
    env.get("ZUI_LATIN_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                specs.push(zui_text.FontCandidateSpec.new("ZUI Win32 Latin (env)", p.as_slice(), 400u16, false));
            }
        }
        Option.None() => {}
    };
    env.get("ZUI_CJK_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                specs.push(zui_text.FontCandidateSpec.new("ZUI Win32 CJK (env)", p.as_slice(), 400u16, false));
            }
        }
        Option.None() => {}
    };
    specs.push(zui_text.FontCandidateSpec.new("Segoe UI", "C:\\Windows\\Fonts\\segoeui.ttf", 400u16, false));
    specs.push(zui_text.FontCandidateSpec.new("Microsoft YaHei", "C:\\Windows\\Fonts\\msyh.ttc", 400u16, false));
    specs.push(zui_text.FontCandidateSpec.new("Microsoft YaHei", "C:\\Windows\\Fonts\\msyh.ttf", 400u16, false));
    specs.push(zui_text.FontCandidateSpec.new("SimHei", "C:\\Windows\\Fonts\\simhei.ttf", 400u16, false));
    specs.push(zui_text.FontCandidateSpec.new("Consolas", "C:\\Windows\\Fonts\\consola.ttf", 400u16, false));
    return specs;
}

pub fn create_win32_font_registry_with_libs(libs: zui_text.NativeFontLibTable) -> zui_text.FontRegistry {
    var reg = zui_text.FontRegistry.with_native_libs(true, libs);
    let specs = discover_win32_system_fonts();
    let loaded = reg.register_candidate_specs(specs.as_slice());
    if loaded == 0 {
        let pf = reg.register_procedural_font("ZUI Win32 Procedural", 400u16, false);
        reg.add_fallback(pf);
    }
    return reg;
}

// Pure Win32 host font registry factory: ZERO `dlopen` / `dlsym` / `dlclose`.
// Uses `NativeFontLibTable.empty()` and falls back to procedural glyphs when a Windows
// native font rasterizer table has not been injected yet.
pub fn create_win32_font_registry() -> zui_text.FontRegistry {
    return create_win32_font_registry_with_libs(zui_text.NativeFontLibTable.empty());
}

// ===== 8. Win32 UTF-16LE Encoder (Full Unicode: ASCII, CJK, Supplementary Surrogate Pairs) =====

pub fn encode_utf16_le_nul(utf8_bytes: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve((utf8_bytes.len() + 1) * 2);
    var at: i64 = 0;
    while at < utf8_bytes.len() {
        let sc = utf8.decode(utf8_bytes, at);
        if sc.status == 1 {
            let cp = sc.value;
            if cp >= 0 && cp <= 65535 {
                let u = u32(cp);
                out.push(u8(u & 255u32));
                out.push(u8((u >> 8u32) & 255u32));
            } else if cp >= 65536 && cp <= 1114111 {
                let v = u32(cp - 65536);
                let hi = 55296u32 + (v >> 10u32); // 0xD800 + high 10 bits
                let lo = 56320u32 + (v & 1023u32); // 0xDC00 + low 10 bits
                out.push(u8(hi & 255u32));
                out.push(u8((hi >> 8u32) & 255u32));
                out.push(u8(lo & 255u32));
                out.push(u8((lo >> 8u32) & 255u32));
            } else {
                // U+FFFD replacement character
                out.push(253u8);
                out.push(255u8);
            }
            at = if sc.next > at { sc.next } else { at + 1 };
        } else {
            // Invalid UTF-8 byte -> emit U+FFFD (0xFFFD little-endian = 0xFD, 0xFF)
            out.push(253u8);
            out.push(255u8);
            at += 1;
        }
    }
    // Trailing UTF-16LE NUL terminator (0x0000)
    out.push(0u8);
    out.push(0u8);
    return out;
}

fn push_utf8_scalar(out: Vec<u8>~, cp: u32) {
    if cp <= 127u32 {
        out.push(u8(cp));
    } else if cp <= 2047u32 {
        out.push(u8(192u32 | (cp >> 6u32)));
        out.push(u8(128u32 | (cp & 63u32)));
    } else if cp <= 65535u32 {
        out.push(u8(224u32 | (cp >> 12u32)));
        out.push(u8(128u32 | ((cp >> 6u32) & 63u32)));
        out.push(u8(128u32 | (cp & 63u32)));
    } else if cp <= 1114111u32 {
        out.push(u8(240u32 | (cp >> 18u32)));
        out.push(u8(128u32 | ((cp >> 12u32) & 63u32)));
        out.push(u8(128u32 | ((cp >> 6u32) & 63u32)));
        out.push(u8(128u32 | (cp & 63u32)));
    } else {
        // U+FFFD
        out.push(239u8);
        out.push(191u8);
        out.push(189u8);
    }
}

pub fn decode_utf16_le_units(utf16_bytes: [u8]^, code_units: i64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let max_units = utf16_bytes.len() / 2;
    let limit = if code_units < 0 || code_units > max_units { max_units } else { code_units };
    var idx: i64 = 0;
    while idx < limit {
        let lo = u32(utf16_bytes[idx * 2]);
        let hi = u32(utf16_bytes[idx * 2 + 1]);
        let u = lo | (hi << 8u32);
        if u == 0u32 {
            break;
        }
        if u >= 55296u32 && u <= 56319u32 {
            if idx + 1 < limit {
                let lo2 = u32(utf16_bytes[(idx + 1) * 2]);
                let hi2 = u32(utf16_bytes[(idx + 1) * 2 + 1]);
                let u2 = lo2 | (hi2 << 8u32);
                if u2 >= 56320u32 && u2 <= 57343u32 {
                    let cp = 65536u32 + (((u - 55296u32) << 10u32) | (u2 - 56320u32));
                    push_utf8_scalar(out~, cp);
                    idx += 2;
                    continue;
                }
            }
            push_utf8_scalar(out~, 65533u32);
            idx += 1;
        } else if u >= 56320u32 && u <= 57343u32 {
            push_utf8_scalar(out~, 65533u32);
            idx += 1;
        } else {
            push_utf8_scalar(out~, u);
            idx += 1;
        }
    }
    return out;
}

// ===== 9. OS-Agnostic Win32 Message Translator (100% Linkable on Linux Tests & Win64) =====

pub fn wm_size() -> i32 { return 5; }
pub fn wm_paint() -> i32 { return 15; }
pub fn wm_close() -> i32 { return 16; }
pub fn wm_keydown() -> i32 { return 256; }
pub fn wm_keyup() -> i32 { return 257; }
pub fn wm_char() -> i32 { return 258; }
pub fn wm_mousemove() -> i32 { return 512; }
pub fn wm_lbuttondown() -> i32 { return 513; }
pub fn wm_lbuttonup() -> i32 { return 514; }
pub fn wm_rbuttondown() -> i32 { return 516; }
pub fn wm_rbuttonup() -> i32 { return 517; }
pub fn wm_mousewheel() -> i32 { return 522; }

pub fn win32_lparam_x(lparam: i64) -> i64 {
    let v = lparam & 65535;
    return if v >= 32768 { v - 65536 } else { v };
}

pub fn win32_lparam_y(lparam: i64) -> i64 {
    let v = (lparam >> 16) & 65535;
    return if v >= 32768 { v - 65536 } else { v };
}

pub fn win32_pack_lparam(x: i64, y: i64) -> i64 {
    return ((y & 65535) << 16) | (x & 65535);
}

pub fn win32_wheel_delta(wparam: i64) -> i64 {
    let v = (wparam >> 16) & 65535;
    return if v >= 32768 { v - 65536 } else { v };
}

pub fn win32_size_from_lparam(lparam: i64) -> (i64, i64) {
    return (lparam & 65535, (lparam >> 16) & 65535);
}

pub enum Win32WindowMsg {
    None,
    Resized(i64, i64),
    CloseRequested,
    PaintRequested,
}

pub fn translate_win32_window_msg(message: i32, wparam: i64, lparam: i64) -> Win32WindowMsg {
    let _ = wparam;
    if message == wm_size() {
        let sz = win32_size_from_lparam(lparam);
        return Win32WindowMsg.Resized(sz.0, sz.1);
    }
    if message == wm_close() {
        return Win32WindowMsg.CloseRequested;
    }
    if message == wm_paint() {
        return Win32WindowMsg.PaintRequested;
    }
    return Win32WindowMsg.None;
}

fn modifiers_from_win32_mouse_wparam(wparam: i64) -> zui_abi.Modifiers {
    return zui_abi.Modifiers.new(
        (wparam & 4) != 0, // MK_SHIFT
        (wparam & 8) != 0, // MK_CONTROL
        false,
        false,
    );
}

pub fn translate_win32_mouse_msg(
    message: i32,
    wparam: i64,
    lparam: i64,
    scale: f64,
    env_rev: u64,
    seq_gen: u64,
    timestamp_ns: u64,
) -> Option<zui_abi.PointerEvent> {
    let is_mouse = message == wm_mousemove()
        || message == wm_lbuttondown()
        || message == wm_lbuttonup()
        || message == wm_rbuttondown()
        || message == wm_rbuttonup();
    if !is_mouse {
        return Option.<zui_abi.PointerEvent>.None();
    }

    let s = if scale > 0.0 { scale } else { 1.0 };
    let px = win32_lparam_x(lparam);
    let py = win32_lparam_y(lparam);
    let pos = zui_abi.PointF.new(f64(px) / s, f64(py) / s);

    var buttons: u32 = 0u32;
    if (wparam & 1) != 0 { buttons = buttons | 1u32; }   // MK_LBUTTON
    if (wparam & 2) != 0 { buttons = buttons | 2u32; }   // MK_RBUTTON
    if (wparam & 16) != 0 { buttons = buttons | 4u32; }  // MK_MBUTTON

    var phase = zui_abi.PointerPhase.Move;
    if message == wm_lbuttondown() {
        phase = zui_abi.PointerPhase.Down;
        buttons = buttons | 1u32;
    } else if message == wm_lbuttonup() {
        phase = zui_abi.PointerPhase.Up;
        if (buttons & 1u32) != 0u32 {
            buttons = buttons - 1u32;
        }
    } else if message == wm_rbuttondown() {
        phase = zui_abi.PointerPhase.Down;
        buttons = buttons | 2u32;
    } else if message == wm_rbuttonup() {
        phase = zui_abi.PointerPhase.Up;
        if (buttons & 2u32) != 0u32 {
            buttons = buttons - 2u32;
        }
    }

    var pe = zui_abi.PointerEvent.mouse(phase, pos, env_rev, seq_gen, timestamp_ns, buttons);
    pe.modifiers = modifiers_from_win32_mouse_wparam(wparam);
    return Option.<zui_abi.PointerEvent>.Some(pe);
}

pub fn translate_win32_wheel_msg(
    message: i32,
    wparam: i64,
    lparam: i64,
    scale: f64,
    env_rev: u64,
    timestamp_ns: u64,
) -> Option<zui_abi.WheelEvent> {
    if message != wm_mousewheel() {
        return Option.<zui_abi.WheelEvent>.None();
    }
    let s = if scale > 0.0 { scale } else { 1.0 };
    let px = win32_lparam_x(lparam);
    let py = win32_lparam_y(lparam);
    let raw_delta = win32_wheel_delta(wparam);
    // Win32 positive wheel delta = scroll up (negative scroll_y in ZUI);
    // negative wheel delta (-120 per notch) = scroll down (+60 logical px per notch).
    let dy = (0.0 - (f64(raw_delta) / 120.0)) * 60.0;
    return Option.<zui_abi.WheelEvent>.Some(zui_abi.WheelEvent {
        delta_x: 0.0,
        delta_y: dy,
        unit: zui_abi.WheelUnit.Pixel,
        phase: zui_abi.WheelPhase.Discrete,
        pos: zui_abi.PointF.new(f64(px) / s, f64(py) / s),
        env_rev: env_rev,
        timestamp_ns: timestamp_ns,
        modifiers: modifiers_from_win32_mouse_wparam(wparam),
    });
}

pub struct Win32KeyInput {
    pub key: zui_abi.KeyEvent,
    pub keysym: u64,
    pub text_utf8: Vec<u8>,
}

fn push_unicode_scalar_utf8(cp: u32, out: Vec<u8>~) -> bool {
    if cp <= 127u32 {
        out.push(u8(cp));
        return true;
    }
    if cp <= 2047u32 {
        out.push(u8(192u32 | (cp >> 6u32)));
        out.push(u8(128u32 | (cp & 63u32)));
        return true;
    }
    // Reject lone UTF-16 surrogates (0xD800..0xDFFF).
    if cp >= 55296u32 && cp <= 57343u32 {
        return false;
    }
    if cp <= 65535u32 {
        out.push(u8(224u32 | (cp >> 12u32)));
        out.push(u8(128u32 | ((cp >> 6u32) & 63u32)));
        out.push(u8(128u32 | (cp & 63u32)));
        return true;
    }
    if cp <= 1114111u32 {
        out.push(u8(240u32 | (cp >> 18u32)));
        out.push(u8(128u32 | ((cp >> 12u32) & 63u32)));
        out.push(u8(128u32 | ((cp >> 6u32) & 63u32)));
        out.push(u8(128u32 | (cp & 63u32)));
        return true;
    }
    return false;
}

pub fn translate_win32_key_msg(
    message: i32,
    wparam: i64,
    lparam: i64,
    modifiers: zui_abi.Modifiers,
    timestamp_ns: u64,
) -> Option<Win32KeyInput> {
    let repeat = (lparam & 1073741824) != 0; // bit 30 of lParam: previous key state

    if message == wm_char() {
        // Ignore control chars (< 0x20) and DEL (0x7F); command keys are handled by WM_KEYDOWN.
        if wparam < 32 || wparam == 127 || wparam > 1114111 {
            return Option.<Win32KeyInput>.None();
        }
        let cp = u32(wparam);
        var text: Vec<u8> = Vec.new();
        if !push_unicode_scalar_utf8(cp, text~) {
            return Option.<Win32KeyInput>.None();
        }
        return Option.<Win32KeyInput>.Some(Win32KeyInput {
            key: zui_abi.KeyEvent {
                intent: zui_abi.KeyIntent.None,
                physical_key: cp,
                pressed: true,
                repeat: repeat,
                modifiers: zui_abi.Modifiers.none(),
                timestamp_ns: timestamp_ns,
            },
            keysym: u64(cp),
            text_utf8: text,
        });
    }

    if message != wm_keydown() && message != wm_keyup() {
        return Option.<Win32KeyInput>.None();
    }

    let pressed = message == wm_keydown();
    let vk = wparam;
    var intent = zui_abi.KeyIntent.None;
    var keysym: u64 = if vk >= 0 { u64(vk) } else { 0u64 };

    if modifiers.ctrl || modifiers.meta {
        if vk == 70 { // Ctrl+F
            intent = zui_abi.KeyIntent.Find;
            keysym = 102u64;
        } else if vk == 66 { // Ctrl+B (Swap-B bar)
            intent = zui_abi.KeyIntent.None;
            keysym = 98u64;
        } else if vk == 67 { // Ctrl+C
            intent = zui_abi.KeyIntent.Copy;
            keysym = 99u64;
        } else if vk == 88 { // Ctrl+X
            intent = zui_abi.KeyIntent.Cut;
            keysym = 120u64;
        } else if vk == 86 { // Ctrl+V
            intent = zui_abi.KeyIntent.Paste;
            keysym = 118u64;
        } else if vk == 65 { // Ctrl+A
            intent = zui_abi.KeyIntent.SelectAll;
            keysym = 97u64;
        } else if vk == 90 { // Ctrl+Z
            intent = zui_abi.KeyIntent.Undo;
            keysym = 122u64;
        } else if vk == 89 { // Ctrl+Y
            intent = zui_abi.KeyIntent.Redo;
            keysym = 121u64;
        }
    } else if vk == 27 { // VK_ESCAPE
        intent = zui_abi.KeyIntent.Cancel;
    } else if vk == 13 { // VK_RETURN
        intent = zui_abi.KeyIntent.Confirm;
    } else if vk == 32 { // VK_SPACE
        intent = zui_abi.KeyIntent.Space;
    } else if vk == 8 { // VK_BACK
        intent = zui_abi.KeyIntent.Backspace;
    } else if vk == 46 { // VK_DELETE
        intent = zui_abi.KeyIntent.Delete;
    } else if vk == 9 { // VK_TAB
        intent = if modifiers.shift { zui_abi.KeyIntent.TabPrev } else { zui_abi.KeyIntent.TabNext };
    } else if vk == 38 { // VK_UP
        intent = zui_abi.KeyIntent.ArrowUp;
    } else if vk == 40 { // VK_DOWN
        intent = zui_abi.KeyIntent.ArrowDown;
    } else if vk == 37 { // VK_LEFT
        intent = zui_abi.KeyIntent.ArrowLeft;
    } else if vk == 39 { // VK_RIGHT
        intent = zui_abi.KeyIntent.ArrowRight;
    } else if vk == 33 { // VK_PRIOR (PageUp)
        intent = zui_abi.KeyIntent.PageUp;
    } else if vk == 34 { // VK_NEXT (PageDown)
        intent = zui_abi.KeyIntent.PageDown;
    } else if vk == 36 { // VK_HOME
        intent = zui_abi.KeyIntent.Home;
    } else if vk == 35 { // VK_END
        intent = zui_abi.KeyIntent.End;
    }

    return Option.<Win32KeyInput>.Some(Win32KeyInput {
        key: zui_abi.KeyEvent {
            intent: intent,
            physical_key: if vk >= 0 { u32(vk) } else { 0u32 },
            pressed: pressed,
            repeat: repeat && pressed,
            modifiers: modifiers,
            timestamp_ns: timestamp_ns,
        },
        keysym: keysym,
        text_utf8: Vec.new(),
    });
}

// ===== 10. Win32 Live Desktop Input, UTF-16 IME, WM_DPICHANGED & CF_UNICODETEXT Clipboard =====

pub fn wm_killfocus() -> i32 { return 8; }
pub fn wm_ime_startcomposition() -> i32 { return 269; } // 0x010D
pub fn wm_ime_endcomposition() -> i32 { return 270; }   // 0x010E
pub fn wm_ime_composition() -> i32 { return 271; }      // 0x010F
pub fn wm_dpichanged() -> i32 { return 736; }           // 0x02E0

pub fn gcs_compstr() -> u32 { return 8u32; }            // 0x0008
pub fn gcs_cursorpos() -> u32 { return 128u32; }        // 0x0080
pub fn gcs_resultstr() -> u32 { return 2048u32; }       // 0x0800
pub fn cfs_point() -> u32 { return 2u32; }              // 0x0002
pub fn cfs_force_position() -> u32 { return 32u32; }    // 0x0020
pub fn cf_unicodetext() -> u32 { return 13u32; }        // CF_UNICODETEXT
pub fn gmem_moveable() -> u32 { return 2u32; }          // GMEM_MOVEABLE

// Decode a NUL-terminated UTF-16LE buffer (such as CF_UNICODETEXT) into valid UTF-8,
// assembling valid surrogate pairs (emoji / CJK Extension B U+20000+) and replacing any
// malformed lone high/low surrogate with U+FFFD.
pub fn decode_utf16_le_nul(utf16_bytes: [u8]^) -> Vec<u8> {
    return decode_utf16_le_units(utf16_bytes, utf16_bytes.len() / 2);
}

pub fn win32_clipboard_max_utf8_bytes() -> i64 { return 1048576; }          // 1 MiB UTF-8 cap
pub fn win32_clipboard_max_utf16_payload_bytes() -> i64 { return 2097152; } // 2 MiB UTF-16LE character data cap
pub fn win32_clipboard_utf16_nul_bytes() -> i64 { return 2; }               // 2-byte 0x0000 UTF-16LE NUL terminator
pub fn win32_clipboard_max_utf16_bytes() -> i64 { return 2097154; }         // 2 MiB + 2-byte NUL = 2,097,154 bytes

// Compute exact NUL-terminated UTF-16LE byte length (including trailing 2-byte 0x0000 NUL)
// without allocating a buffer, matching `encode_utf16_le_nul` scalar-for-scalar.
pub fn win32_clipboard_utf16_encoded_len(utf8_bytes: [u8]^) -> i64 {
    var units: i64 = 0;
    var at: i64 = 0;
    while at < utf8_bytes.len() {
        let sc = utf8.decode(utf8_bytes, at);
        if sc.status == 1 {
            let cp = sc.value;
            if cp >= 65536 && cp <= 1114111 {
                units += 2;
            } else {
                units += 1;
            }
            at = if sc.next > at { sc.next } else { at + 1 };
        } else {
            units += 1;
            at += 1;
        }
    }
    return (units + 1) * 2;
}

// Validate BOTH UTF-8 input cap (<= 1 MiB) AND encoded UTF-16LE + 2-byte NUL cap
// (<= 2 MiB + 2 = 2,097,154 bytes) so every accepted write is guaranteed to roundtrip cleanly
// through `win32_clipboard_decode_cf_unicodetext_checked` with exact 2-byte NUL budget.
pub fn win32_clipboard_validate_utf8_budget(utf8_bytes: [u8]^) -> bool {
    if utf8_bytes.len() > win32_clipboard_max_utf8_bytes() {
        return false;
    }
    if utf8_bytes.len() * 2 + win32_clipboard_utf16_nul_bytes() <= win32_clipboard_max_utf16_bytes() {
        return true;
    }
    return win32_clipboard_utf16_encoded_len(utf8_bytes) <= win32_clipboard_max_utf16_bytes();
}

// Encode UTF-8 into NUL-terminated UTF-16LE bounded for Win32 CF_UNICODETEXT (<= 1 MiB UTF-8).
pub fn win32_clipboard_encode_cf_unicodetext(utf8_bytes: [u8]^) -> Vec<u8> {
    let max_utf8 = win32_clipboard_max_utf8_bytes();
    if utf8_bytes.len() > max_utf8 {
        // Bounded safety cap: truncate cleanly at a valid UTF-8 scalar boundary <= 1 MiB.
        var cut: i64 = max_utf8;
        while cut > 0 && (utf8_bytes[cut] & 192u8) == 128u8 {
            cut -= 1;
        }
        return encode_utf16_le_nul(utf8_bytes[0..cut]);
    }
    return encode_utf16_le_nul(utf8_bytes);
}

pub enum Win32ClipboardDecodeError {
    None,
    PayloadTooLarge,
    UnterminatedUtf16,
    OddByteLength,
}

impl Win32ClipboardDecodeError {
    pub fn eq(self, other: Win32ClipboardDecodeError) -> bool {
        let a: i32 = self match {
            Win32ClipboardDecodeError.None => 0,
            Win32ClipboardDecodeError.PayloadTooLarge => 1,
            Win32ClipboardDecodeError.UnterminatedUtf16 => 2,
            Win32ClipboardDecodeError.OddByteLength => 3,
        };
        let b: i32 = other match {
            Win32ClipboardDecodeError.None => 0,
            Win32ClipboardDecodeError.PayloadTooLarge => 1,
            Win32ClipboardDecodeError.UnterminatedUtf16 => 2,
            Win32ClipboardDecodeError.OddByteLength => 3,
        };
        return a == b;
    }

    pub fn is_ok(self) -> bool {
        return self match {
            Win32ClipboardDecodeError.None => true,
            _ => false,
        };
    }
}

pub struct Win32ClipboardEncodeResult {
    pub err: Win32ClipboardDecodeError,
    pub wide_nul: Vec<u8>,
}

impl Win32ClipboardEncodeResult {
    pub fn is_ok(self^) -> bool {
        return self.err.is_ok();
    }
}

// Checked Win32 CF_UNICODETEXT encoder: rejects UTF-8 > 1 MiB OR UTF-16LE + 2-byte NUL
// > win32_clipboard_max_utf16_bytes() (2,097,154 bytes) with `PayloadTooLarge` instead of
// truncating or emitting an empty `[0x00, 0x00]` buffer. Intentional empty `""` succeeds with `[0x00, 0x00]`.
pub fn win32_clipboard_encode_cf_unicodetext_checked(utf8_bytes: [u8]^) -> Win32ClipboardEncodeResult {
    if !win32_clipboard_validate_utf8_budget(utf8_bytes) {
        return Win32ClipboardEncodeResult {
            err: Win32ClipboardDecodeError.PayloadTooLarge,
            wide_nul: Vec.new(),
        };
    }
    let wide = encode_utf16_le_nul(utf8_bytes);
    if wide.len() < 2
        || (wide.len() % 2) != 0
        || wide.len() > win32_clipboard_max_utf16_bytes()
    {
        return Win32ClipboardEncodeResult {
            err: Win32ClipboardDecodeError.PayloadTooLarge,
            wide_nul: Vec.new(),
        };
    }
    return Win32ClipboardEncodeResult {
        err: Win32ClipboardDecodeError.None,
        wide_nul: wide,
    };
}

pub struct Win32ClipboardDecodeResult {
    pub err: Win32ClipboardDecodeError,
    pub utf8_bytes: Vec<u8>,
}

impl Win32ClipboardDecodeResult {
    pub fn is_ok(self^) -> bool {
        return self.err.is_ok();
    }
}

// Checked Win32 CF_UNICODETEXT decoder: verifies 2-byte UTF-16LE alignment, requires an explicit
// 2-byte-aligned 0x0000 NUL terminator within `max_bytes` (default `win32_clipboard_max_utf16_bytes()`
// = 2 MiB + 2-byte NUL = 2,097,154 bytes), and rejects over-cap payloads
// (`total_global_size > max_bytes` without an in-bounds NUL, or decoded UTF-8 > 1 MiB) with
// `PayloadTooLarge` instead of silently pasting a truncated prefix.
pub fn win32_clipboard_decode_cf_unicodetext_checked(
    utf16_bytes: [u8]^,
    total_global_size: i64,
    max_bytes: i64,
) -> Win32ClipboardDecodeResult {
    if max_bytes < 2 {
        return Win32ClipboardDecodeResult {
            err: Win32ClipboardDecodeError.PayloadTooLarge,
            utf8_bytes: Vec.new(),
        };
    }
    if (utf16_bytes.len() % 2) != 0 {
        return Win32ClipboardDecodeResult {
            err: Win32ClipboardDecodeError.OddByteLength,
            utf8_bytes: Vec.new(),
        };
    }
    if total_global_size < 2 || utf16_bytes.len() < 2 {
        return Win32ClipboardDecodeResult {
            err: Win32ClipboardDecodeError.UnterminatedUtf16,
            utf8_bytes: Vec.new(),
        };
    }

    let scan_cap = if utf16_bytes.len() > max_bytes { max_bytes } else { utf16_bytes.len() };
    let scan_units = scan_cap / 2;
    var nul_unit: i64 = -1;
    var idx: i64 = 0;
    while idx < scan_units {
        if utf16_bytes[idx * 2] == 0u8 && utf16_bytes[idx * 2 + 1] == 0u8 {
            nul_unit = idx;
            break;
        }
        idx += 1;
    }

    if nul_unit < 0 {
        if total_global_size > max_bytes || utf16_bytes.len() > max_bytes {
            return Win32ClipboardDecodeResult {
                err: Win32ClipboardDecodeError.PayloadTooLarge,
                utf8_bytes: Vec.new(),
            };
        }
        return Win32ClipboardDecodeResult {
            err: Win32ClipboardDecodeError.UnterminatedUtf16,
            utf8_bytes: Vec.new(),
        };
    }

    let decoded = decode_utf16_le_units(utf16_bytes, nul_unit);
    if decoded.len() > win32_clipboard_max_utf8_bytes() {
        return Win32ClipboardDecodeResult {
            err: Win32ClipboardDecodeError.PayloadTooLarge,
            utf8_bytes: Vec.new(),
        };
    }
    return Win32ClipboardDecodeResult {
        err: Win32ClipboardDecodeError.None,
        utf8_bytes: decoded,
    };
}

// Decode raw Win32 CF_UNICODETEXT UTF-16LE bytes (bounded <= 2 MiB + 2-byte NUL) into valid UTF-8.
pub fn win32_clipboard_decode_cf_unicodetext(utf16le_bytes: [u8]^) -> Vec<u8> {
    let max_bytes = win32_clipboard_max_utf16_bytes();
    let max_units = if utf16le_bytes.len() > max_bytes { max_bytes / 2 } else { utf16le_bytes.len() / 2 };
    return decode_utf16_le_units(utf16le_bytes, max_units);
}

// --- Non-Destructive Win32 Clipboard Write State Machine & Mockable Sequence Executor ---
// Enforces the exact safe Win32 ordering:
//   1. Validate UTF-16LE + 2-byte NUL payload (even length, trailing 0x0000, <= 2,097,154 bytes)
//   2. GlobalAlloc(GMEM_MOVEABLE, byte_len)
//   3. GlobalLock(hmem) -> copy bytes -> GlobalUnlock(hmem)
//   4. ONLY THEN OpenClipboard(hwnd)
//   5. EmptyClipboard() — return value CHECKED (!= 0)!
//   6. SetClipboardData(CF_UNICODETEXT, hmem) — OS takes ownership ONLY on non-null return!
//   7. CloseClipboard()
// Honest preservation guarantee:
//   - Failures BEFORE EmptyClipboard succeeds (`InvalidPayload`, `PayloadTooLarge`, `AllocFailed`,
//     `LockFailed`, `OpenFailed`, `EmptyFailed`) guarantee the previous user clipboard remains
//     100% untouched (`old_clipboard_preserved() == true`).
//   - Failure in `SetClipboardData` AFTER `EmptyClipboard()` succeeded returns `SetDataFailed`,
//     frees `hmem` via `GlobalFree`, and closes the clipboard via `CloseClipboard`, while honestly
//     reporting `old_clipboard_preserved() == false` (Windows has already emptied the old clipboard).

pub enum Win32ClipboardWriteOutcome {
    Success,
    InvalidPayload,
    PayloadTooLarge,
    AllocFailed,
    LockFailed,
    OpenFailed,
    EmptyFailed,
    SetDataFailed,
}

impl Win32ClipboardWriteOutcome {
    pub fn eq(self, other: Win32ClipboardWriteOutcome) -> bool {
        let a: i32 = self match {
            Win32ClipboardWriteOutcome.Success => 0,
            Win32ClipboardWriteOutcome.InvalidPayload => 1,
            Win32ClipboardWriteOutcome.PayloadTooLarge => 2,
            Win32ClipboardWriteOutcome.AllocFailed => 3,
            Win32ClipboardWriteOutcome.LockFailed => 4,
            Win32ClipboardWriteOutcome.OpenFailed => 5,
            Win32ClipboardWriteOutcome.EmptyFailed => 6,
            Win32ClipboardWriteOutcome.SetDataFailed => 7,
        };
        let b: i32 = other match {
            Win32ClipboardWriteOutcome.Success => 0,
            Win32ClipboardWriteOutcome.InvalidPayload => 1,
            Win32ClipboardWriteOutcome.PayloadTooLarge => 2,
            Win32ClipboardWriteOutcome.AllocFailed => 3,
            Win32ClipboardWriteOutcome.LockFailed => 4,
            Win32ClipboardWriteOutcome.OpenFailed => 5,
            Win32ClipboardWriteOutcome.EmptyFailed => 6,
            Win32ClipboardWriteOutcome.SetDataFailed => 7,
        };
        return a == b;
    }

    pub fn is_ok(self) -> bool {
        return self match {
            Win32ClipboardWriteOutcome.Success => true,
            _ => false,
        };
    }

    // Returns true ONLY for outcomes guaranteed to leave the previous OS clipboard untouched
    // (every failure before `EmptyClipboard()` succeeds). `SetDataFailed` happens AFTER
    // `EmptyClipboard()` has already cleared the OS clipboard, so it honestly returns `false`.
    pub fn old_clipboard_preserved(self) -> bool {
        return self match {
            Win32ClipboardWriteOutcome.InvalidPayload => true,
            Win32ClipboardWriteOutcome.PayloadTooLarge => true,
            Win32ClipboardWriteOutcome.AllocFailed => true,
            Win32ClipboardWriteOutcome.LockFailed => true,
            Win32ClipboardWriteOutcome.OpenFailed => true,
            Win32ClipboardWriteOutcome.EmptyFailed => true,
            Win32ClipboardWriteOutcome.SetDataFailed => false,
            Win32ClipboardWriteOutcome.Success => false,
        };
    }
}

pub enum Win32ClipboardWriteStep {
    GlobalAlloc,
    GlobalLock,
    CopyBytes,
    GlobalUnlock,
    OpenClipboard,
    EmptyClipboard,
    SetClipboardData,
    CloseClipboard,
    GlobalFree,
}

impl Win32ClipboardWriteStep {
    pub fn eq(self, other: Win32ClipboardWriteStep) -> bool {
        let a: i32 = self match {
            Win32ClipboardWriteStep.GlobalAlloc => 0,
            Win32ClipboardWriteStep.GlobalLock => 1,
            Win32ClipboardWriteStep.CopyBytes => 2,
            Win32ClipboardWriteStep.GlobalUnlock => 3,
            Win32ClipboardWriteStep.OpenClipboard => 4,
            Win32ClipboardWriteStep.EmptyClipboard => 5,
            Win32ClipboardWriteStep.SetClipboardData => 6,
            Win32ClipboardWriteStep.CloseClipboard => 7,
            Win32ClipboardWriteStep.GlobalFree => 8,
        };
        let b: i32 = other match {
            Win32ClipboardWriteStep.GlobalAlloc => 0,
            Win32ClipboardWriteStep.GlobalLock => 1,
            Win32ClipboardWriteStep.CopyBytes => 2,
            Win32ClipboardWriteStep.GlobalUnlock => 3,
            Win32ClipboardWriteStep.OpenClipboard => 4,
            Win32ClipboardWriteStep.EmptyClipboard => 5,
            Win32ClipboardWriteStep.SetClipboardData => 6,
            Win32ClipboardWriteStep.CloseClipboard => 7,
            Win32ClipboardWriteStep.GlobalFree => 8,
        };
        return a == b;
    }
}

pub enum Win32ClipboardWriteAction {
    Alloc(i64),
    Lock,
    CopyAndUnlock,
    Open,
    Empty,
    SetData,
    FreeHmem,
    Close,
    Done(Win32ClipboardWriteOutcome),
}

// Pure protocol FSM shared between live Win32 FFI (`apps/inspector_win32_live`) and unit tests.
pub struct Win32ClipboardWriteFsm {
    // Phases: 0=Alloc, 1=Lock, 2=CopyAndUnlock, 3=Open, 4=Empty, 5=SetData, 6=FreeHmem, 7=Close, 8=Done
    pub phase: i32,
    pub byte_len: i64,
    pub hmem_owned: bool,
    pub clipboard_open: bool,
    pub old_clipboard_preserved: bool,
    pub final_outcome: Win32ClipboardWriteOutcome,
}

impl Win32ClipboardWriteFsm {
    pub fn new(wide_nul: [u8]^) -> Win32ClipboardWriteFsm {
        let n = wide_nul.len();
        if n > win32_clipboard_max_utf16_bytes() {
            return Win32ClipboardWriteFsm {
                phase: 8,
                byte_len: 0,
                hmem_owned: false,
                clipboard_open: false,
                old_clipboard_preserved: true,
                final_outcome: Win32ClipboardWriteOutcome.PayloadTooLarge,
            };
        }
        let valid_nul = n >= 2
            && (n % 2) == 0
            && wide_nul[n - 2] == 0u8
            && wide_nul[n - 1] == 0u8;
        if !valid_nul {
            return Win32ClipboardWriteFsm {
                phase: 8,
                byte_len: 0,
                hmem_owned: false,
                clipboard_open: false,
                old_clipboard_preserved: true,
                final_outcome: Win32ClipboardWriteOutcome.InvalidPayload,
            };
        }
        return Win32ClipboardWriteFsm {
            phase: 0,
            byte_len: n,
            hmem_owned: false,
            clipboard_open: false,
            old_clipboard_preserved: true,
            final_outcome: Win32ClipboardWriteOutcome.Success,
        };
    }

    pub fn next_action(self^) -> Win32ClipboardWriteAction {
        if self.phase == 0 { return Win32ClipboardWriteAction.Alloc(self.byte_len); }
        if self.phase == 1 { return Win32ClipboardWriteAction.Lock; }
        if self.phase == 2 { return Win32ClipboardWriteAction.CopyAndUnlock; }
        if self.phase == 3 { return Win32ClipboardWriteAction.Open; }
        if self.phase == 4 { return Win32ClipboardWriteAction.Empty; }
        if self.phase == 5 { return Win32ClipboardWriteAction.SetData; }
        if self.phase == 6 { return Win32ClipboardWriteAction.FreeHmem; }
        if self.phase == 7 { return Win32ClipboardWriteAction.Close; }
        return Win32ClipboardWriteAction.Done(self.final_outcome);
    }

    pub fn report_alloc(self~, ok: bool) {
        if !ok {
            self.final_outcome = Win32ClipboardWriteOutcome.AllocFailed;
            self.phase = 8;
            return;
        }
        self.hmem_owned = true;
        self.phase = 1;
    }

    pub fn report_lock(self~, ok: bool) {
        if !ok {
            self.final_outcome = Win32ClipboardWriteOutcome.LockFailed;
            self.phase = 6; // FreeHmem -> Done (clipboard was NEVER opened or emptied!)
            return;
        }
        self.phase = 2;
    }

    pub fn report_copy_and_unlock(self~) {
        self.phase = 3; // ONLY NOW may OpenClipboard be called!
    }

    pub fn report_open(self~, ok: bool) {
        if !ok {
            self.final_outcome = Win32ClipboardWriteOutcome.OpenFailed;
            self.phase = 6; // FreeHmem -> Done (clipboard was NOT opened or emptied!)
            return;
        }
        self.clipboard_open = true;
        self.phase = 4;
    }

    pub fn report_empty(self~, ok: bool) {
        if !ok {
            self.final_outcome = Win32ClipboardWriteOutcome.EmptyFailed;
            self.phase = 6; // FreeHmem -> Close -> Done (EmptyClipboard failed; old clipboard preserved!)
            return;
        }
        // EmptyClipboard succeeded: OS has now cleared the previous clipboard contents.
        self.old_clipboard_preserved = false;
        self.phase = 5;
    }

    pub fn report_set_data(self~, ok: bool) {
        if !ok {
            // Post-EmptyClipboard failure: OS already emptied old clipboard (`old_clipboard_preserved == false`),
            // and OS did NOT take ownership of `hmem` — MUST GlobalFree(hmem) and CloseClipboard()!
            self.final_outcome = Win32ClipboardWriteOutcome.SetDataFailed;
            self.phase = 6; // FreeHmem -> Close -> Done
            return;
        }
        // SetClipboardData succeeded: OS now owns `hmem` — NEVER call GlobalFree!
        self.hmem_owned = false;
        self.final_outcome = Win32ClipboardWriteOutcome.Success;
        self.phase = 7; // Close -> Done
    }

    pub fn report_free_hmem(self~) {
        self.hmem_owned = false;
        self.phase = if self.clipboard_open { 7 } else { 8 };
    }

    pub fn report_close(self~) {
        self.clipboard_open = false;
        self.phase = 8;
    }
}

// Deterministic mock Win32 clipboard/HGLOBAL backend for testing every failure point of Win32ClipboardWriteFsm.
pub struct Win32ClipboardWriteMockOs {
    pub fail_alloc: bool,
    pub fail_lock: bool,
    pub fail_open: bool,
    pub fail_empty: bool,
    pub fail_set_data: bool,
    pub clipboard_bytes: Vec<u8>,
    pub staged_bytes: Vec<u8>,
    pub clipboard_open: bool,
    pub clipboard_emptied: bool,
    pub locked: bool,
    pub open_calls: i64,
    pub empty_calls: i64,
    pub next_handle: u64,
    pub current_handle: u64,
    pub live_handles: i64,
    pub freed_handles: i64,
    pub os_owned_handle: u64,
    pub trace: Vec<Win32ClipboardWriteStep>,
}

impl Win32ClipboardWriteMockOs {
    pub fn with_initial_utf8(initial_utf8: [u8]^) -> Win32ClipboardWriteMockOs {
        return Win32ClipboardWriteMockOs {
            fail_alloc: false,
            fail_lock: false,
            fail_open: false,
            fail_empty: false,
            fail_set_data: false,
            clipboard_bytes: encode_utf16_le_nul(initial_utf8),
            staged_bytes: Vec.new(),
            clipboard_open: false,
            clipboard_emptied: false,
            locked: false,
            open_calls: 0,
            empty_calls: 0,
            next_handle: 1u64,
            current_handle: 0u64,
            live_handles: 0,
            freed_handles: 0,
            os_owned_handle: 0u64,
            trace: Vec.new(),
        };
    }
}

pub fn win32_clipboard_write_utf16le_with_mock(
    os: Win32ClipboardWriteMockOs~,
    wide_nul: [u8]^,
) -> Win32ClipboardWriteOutcome {
    var fsm = Win32ClipboardWriteFsm.new(wide_nul);
    var guard: i32 = 0;
    while guard < 16 {
        guard += 1;
        let act = fsm.next_action();
        act match {
            Win32ClipboardWriteAction.Alloc(n) => {
                os.trace.push(Win32ClipboardWriteStep.GlobalAlloc);
                if os.fail_alloc || n <= 0 {
                    fsm.report_alloc(false);
                } else {
                    os.current_handle = os.next_handle;
                    os.next_handle += 1u64;
                    os.live_handles += 1;
                    os.staged_bytes.clear();
                    fsm.report_alloc(true);
                }
            }
            Win32ClipboardWriteAction.Lock => {
                os.trace.push(Win32ClipboardWriteStep.GlobalLock);
                if os.fail_lock || os.current_handle == 0u64 {
                    fsm.report_lock(false);
                } else {
                    os.locked = true;
                    fsm.report_lock(true);
                }
            }
            Win32ClipboardWriteAction.CopyAndUnlock => {
                os.trace.push(Win32ClipboardWriteStep.CopyBytes);
                os.staged_bytes.clear();
                let _ = os.staged_bytes.reserve(wide_nul.len());
                var k: i64 = 0;
                while k < wide_nul.len() {
                    os.staged_bytes.push(wide_nul[k]);
                    k += 1;
                }
                os.trace.push(Win32ClipboardWriteStep.GlobalUnlock);
                os.locked = false;
                fsm.report_copy_and_unlock();
            }
            Win32ClipboardWriteAction.Open => {
                os.open_calls += 1;
                os.trace.push(Win32ClipboardWriteStep.OpenClipboard);
                if os.fail_open {
                    fsm.report_open(false);
                } else {
                    os.clipboard_open = true;
                    fsm.report_open(true);
                }
            }
            Win32ClipboardWriteAction.Empty => {
                os.empty_calls += 1;
                os.trace.push(Win32ClipboardWriteStep.EmptyClipboard);
                if os.fail_empty || !os.clipboard_open {
                    fsm.report_empty(false);
                } else {
                    os.clipboard_emptied = true;
                    os.clipboard_bytes.clear();
                    fsm.report_empty(true);
                }
            }
            Win32ClipboardWriteAction.SetData => {
                os.trace.push(Win32ClipboardWriteStep.SetClipboardData);
                if os.fail_set_data || !os.clipboard_open || os.current_handle == 0u64 {
                    fsm.report_set_data(false);
                } else {
                    os.clipboard_bytes.clear();
                    let sb = os.staged_bytes.as_slice();
                    let _ = os.clipboard_bytes.reserve(sb.len());
                    var k: i64 = 0;
                    while k < sb.len() {
                        os.clipboard_bytes.push(sb[k]);
                        k += 1;
                    }
                    os.os_owned_handle = os.current_handle;
                    os.current_handle = 0u64;
                    os.live_handles -= 1;
                    fsm.report_set_data(true);
                }
            }
            Win32ClipboardWriteAction.FreeHmem => {
                os.trace.push(Win32ClipboardWriteStep.GlobalFree);
                if os.current_handle != 0u64 {
                    os.current_handle = 0u64;
                    os.live_handles -= 1;
                    os.freed_handles += 1;
                }
                fsm.report_free_hmem();
            }
            Win32ClipboardWriteAction.Close => {
                os.trace.push(Win32ClipboardWriteStep.CloseClipboard);
                os.clipboard_open = false;
                fsm.report_close();
            }
            Win32ClipboardWriteAction.Done(outcome) => {
                return outcome;
            }
        };
    }
    return Win32ClipboardWriteOutcome.InvalidPayload;
}

// Stateful WM_CHAR UTF-16 surrogate-pair accumulator:
// Windows delivers supplementary-plane characters (emoji, CJK Extension B U+20000+) as two
// consecutive WM_CHAR messages: high surrogate (0xD800..0xDBFF) followed by low surrogate (0xDC00..0xDFFF).
pub struct Win32CharSurrogateAccumulator {
    pub pending_high_surrogate: u32,
    pub assembled_pairs_count: u64,
    pub malformed_surrogates_count: u64,
}

impl Win32CharSurrogateAccumulator {
    pub fn new() -> Win32CharSurrogateAccumulator {
        return Win32CharSurrogateAccumulator {
            pending_high_surrogate: 0u32,
            assembled_pairs_count: 0u64,
            malformed_surrogates_count: 0u64,
        };
    }

    pub fn reset(self~) {
        self.pending_high_surrogate = 0u32;
    }

    // Feed a UTF-16 code unit from WM_CHAR `wParam`.
    // - High surrogate (0xD800..0xDBFF): stashed, returns None while awaiting low surrogate.
    // - Low surrogate (0xDC00..0xDFFF): if paired with stashed high surrogate, combines into
    //   single supplementary Unicode scalar (0x10000..0x10FFFF); if orphaned, returns U+FFFD!
    // - BMP scalar: clears any stale unpaired high surrogate (counting it malformed) and returns scalar.
    pub fn push_utf16_unit(self~, unit: u32) -> Option<u32> {
        if unit >= 55296u32 && unit <= 56319u32 {
            if self.pending_high_surrogate != 0u32 {
                self.malformed_surrogates_count += 1u64;
            }
            self.pending_high_surrogate = unit;
            return Option.<u32>.None();
        }
        if unit >= 56320u32 && unit <= 57343u32 {
            if self.pending_high_surrogate != 0u32 {
                let hi = self.pending_high_surrogate;
                self.pending_high_surrogate = 0u32;
                let cp = 65536u32 + (((hi - 55296u32) << 10u32) | (unit - 56320u32));
                self.assembled_pairs_count += 1u64;
                return Option.<u32>.Some(cp);
            }
            self.malformed_surrogates_count += 1u64;
            return Option.<u32>.Some(65533u32); // U+FFFD for orphan low surrogate
        }
        if self.pending_high_surrogate != 0u32 {
            self.pending_high_surrogate = 0u32;
            self.malformed_surrogates_count += 1u64;
        }
        return Option.<u32>.Some(unit);
    }
}

// Stateful Win32 key/char translator that combines WM_CHAR surrogate pairs into a single
// UTF-8 scalar while preserving all WM_KEYDOWN/WM_KEYUP command and shortcut translations.
pub fn translate_win32_key_msg_stateful(
    acc: Win32CharSurrogateAccumulator~,
    message: i32,
    wparam: i64,
    lparam: i64,
    modifiers: zui_abi.Modifiers,
    timestamp_ns: u64,
) -> Option<Win32KeyInput> {
    if message == wm_char() {
        let repeat = (lparam & 1073741824) != 0;
        if wparam < 32 || wparam == 127 || wparam > 1114111 {
            acc.reset();
            return Option.<Win32KeyInput>.None();
        }
        let unit = u32(wparam);
        let cp = acc.push_utf16_unit(unit) match {
            Option.Some(c) => c,
            Option.None() => { return Option.<Win32KeyInput>.None(); }
        };
        var text: Vec<u8> = Vec.new();
        if !push_unicode_scalar_utf8(cp, text~) {
            return Option.<Win32KeyInput>.None();
        }
        return Option.<Win32KeyInput>.Some(Win32KeyInput {
            key: zui_abi.KeyEvent {
                intent: zui_abi.KeyIntent.None,
                physical_key: cp,
                pressed: true,
                repeat: repeat,
                modifiers: zui_abi.Modifiers.none(),
                timestamp_ns: timestamp_ns,
            },
            keysym: u64(cp),
            text_utf8: text,
        });
    }
    if message == wm_keydown() {
        // Non-character navigation/control keys reset any dangling unpaired surrogate.
        if modifiers.ctrl || modifiers.alt || modifiers.meta || wparam == 27 || wparam == 13 || wparam == 8 || wparam == 46 {
            acc.reset();
        }
    }
    return translate_win32_key_msg(message, wparam, lparam, modifiers, timestamp_ns);
}

// --- Win32 WM_IME_STARTCOMPOSITION / WM_IME_COMPOSITION / WM_IME_ENDCOMPOSITION Translator ---

pub enum Win32ImeEventKind {
    None,
    StartComposition,
    UpdatePreedit,
    CommitResult,
    CommitAndPreedit,
    CancelComposition,
    EndComposition,
}

impl Win32ImeEventKind {
    pub fn eq(self, other: Win32ImeEventKind) -> bool {
        let a: i32 = self match {
            Win32ImeEventKind.None => 0,
            Win32ImeEventKind.StartComposition => 1,
            Win32ImeEventKind.UpdatePreedit => 2,
            Win32ImeEventKind.CommitResult => 3,
            Win32ImeEventKind.CommitAndPreedit => 4,
            Win32ImeEventKind.CancelComposition => 5,
            Win32ImeEventKind.EndComposition => 6,
        };
        let b: i32 = other match {
            Win32ImeEventKind.None => 0,
            Win32ImeEventKind.StartComposition => 1,
            Win32ImeEventKind.UpdatePreedit => 2,
            Win32ImeEventKind.CommitResult => 3,
            Win32ImeEventKind.CommitAndPreedit => 4,
            Win32ImeEventKind.CancelComposition => 5,
            Win32ImeEventKind.EndComposition => 6,
        };
        return a == b;
    }
}

pub struct Win32ImeEvent {
    pub kind: Win32ImeEventKind,
    pub preedit_utf8: Vec<u8>,
    pub preedit_cursor_utf16: i64,
    pub preedit_cursor_utf8_byte: i64,
    pub result_utf8: Vec<u8>,
}

impl Win32ImeEvent {
    pub fn none() -> Win32ImeEvent {
        return Win32ImeEvent {
            kind: Win32ImeEventKind.None,
            preedit_utf8: Vec.new(),
            preedit_cursor_utf16: 0,
            preedit_cursor_utf8_byte: 0,
            result_utf8: Vec.new(),
        };
    }
}

fn clamp_utf16_cursor_to_utf8_byte(utf8_bytes: [u8]^, cursor_utf16: i64) -> i64 {
    if utf8_bytes.len() == 0 || cursor_utf16 <= 0 {
        return 0;
    }
    let exact = zui_host.utf16_to_utf8_byte(utf8_bytes, cursor_utf16);
    if exact >= 0 {
        return exact;
    }
    // If IME reports cursor past end or inside surrogate, walk safely to nearest valid scalar boundary.
    var at: i64 = 0;
    var units: i64 = 0;
    while at < utf8_bytes.len() {
        let sc = utf8.decode(utf8_bytes, at);
        if sc.status != 1 {
            break;
        }
        let step: i64 = if sc.value > 65535 { 2 } else { 1 };
        if units + step > cursor_utf16 {
            return at;
        }
        units += step;
        at = sc.next;
    }
    return at;
}

pub struct Win32ImeCompositionState {
    pub composing: bool,
    pub preedit_active: bool,
    pub committed_in_current: bool,
    pub last_cursor_utf16: i64,
    pub commits_count: u64,
    pub cancels_count: u64,
}

impl Win32ImeCompositionState {
    pub fn new() -> Win32ImeCompositionState {
        return Win32ImeCompositionState {
            composing: false,
            preedit_active: false,
            committed_in_current: false,
            last_cursor_utf16: 0,
            commits_count: 0u64,
            cancels_count: 0u64,
        };
    }

    pub fn on_start_composition(self~) -> Win32ImeEvent {
        self.composing = true;
        self.committed_in_current = false;
        self.last_cursor_utf16 = 0;
        return Win32ImeEvent {
            kind: Win32ImeEventKind.StartComposition,
            preedit_utf8: Vec.new(),
            preedit_cursor_utf16: 0,
            preedit_cursor_utf8_byte: 0,
            result_utf8: Vec.new(),
        };
    }

    // Translate WM_IME_COMPOSITION (GCS_COMPSTR / GCS_RESULTSTR / GCS_CURSORPOS) UTF-16LE payloads
    // into a ZUI IME event with exact UTF-8 preedit/commit bytes and UTF-8 cursor byte offset.
    pub fn on_composition_utf16(
        self~,
        lparam_gcs: u32,
        comp_utf16le: [u8]^,
        comp_units: i64,
        cursor_utf16: i64,
        result_utf16le: [u8]^,
        result_units: i64,
    ) -> Win32ImeEvent {
        // lParam == 0 on WM_IME_COMPOSITION signals IME cancelled/cleared the composition string.
        if lparam_gcs == 0u32 {
            let was_pre = self.preedit_active;
            self.preedit_active = false;
            self.last_cursor_utf16 = 0;
            if was_pre {
                self.cancels_count += 1u64;
                return Win32ImeEvent {
                    kind: Win32ImeEventKind.CancelComposition,
                    preedit_utf8: Vec.new(),
                    preedit_cursor_utf16: 0,
                    preedit_cursor_utf8_byte: 0,
                    result_utf8: Vec.new(),
                };
            }
            return Win32ImeEvent.none();
        }

        let has_res = (lparam_gcs & gcs_resultstr()) != 0u32;
        let has_comp = (lparam_gcs & gcs_compstr()) != 0u32;
        let has_cur = (lparam_gcs & gcs_cursorpos()) != 0u32;

        var res_utf8: Vec<u8> = Vec.new();
        if has_res && result_units > 0 {
            res_utf8 = decode_utf16_le_units(result_utf16le, result_units);
        }

        var comp_utf8: Vec<u8> = Vec.new();
        var eff_cur_u16 = self.last_cursor_utf16;
        var eff_cur_byte: i64 = 0;
        if has_comp && comp_units > 0 {
            comp_utf8 = decode_utf16_le_units(comp_utf16le, comp_units);
            eff_cur_u16 = if has_cur && cursor_utf16 >= 0 { cursor_utf16 } else { comp_units };
            eff_cur_byte = clamp_utf16_cursor_to_utf8_byte(comp_utf8.as_slice(), eff_cur_u16);
            self.last_cursor_utf16 = eff_cur_u16;
        } else if has_comp {
            eff_cur_u16 = 0;
            eff_cur_byte = 0;
            self.last_cursor_utf16 = 0;
        }

        if has_res && has_comp && comp_utf8.len() > 0 {
            self.composing = true;
            self.preedit_active = true;
            self.committed_in_current = true;
            self.commits_count += 1u64;
            return Win32ImeEvent {
                kind: Win32ImeEventKind.CommitAndPreedit,
                preedit_utf8: comp_utf8,
                preedit_cursor_utf16: eff_cur_u16,
                preedit_cursor_utf8_byte: eff_cur_byte,
                result_utf8: res_utf8,
            };
        }

        if has_res {
            self.preedit_active = false;
            self.committed_in_current = true;
            self.commits_count += 1u64;
            return Win32ImeEvent {
                kind: Win32ImeEventKind.CommitResult,
                preedit_utf8: Vec.new(),
                preedit_cursor_utf16: 0,
                preedit_cursor_utf8_byte: 0,
                result_utf8: res_utf8,
            };
        }

        if has_comp {
            if comp_utf8.len() == 0 {
                let was_pre = self.preedit_active;
                self.preedit_active = false;
                if was_pre {
                    self.cancels_count += 1u64;
                    return Win32ImeEvent {
                        kind: Win32ImeEventKind.CancelComposition,
                        preedit_utf8: Vec.new(),
                        preedit_cursor_utf16: 0,
                        preedit_cursor_utf8_byte: 0,
                        result_utf8: Vec.new(),
                    };
                }
                return Win32ImeEvent.none();
            }
            self.composing = true;
            self.preedit_active = true;
            return Win32ImeEvent {
                kind: Win32ImeEventKind.UpdatePreedit,
                preedit_utf8: comp_utf8,
                preedit_cursor_utf16: eff_cur_u16,
                preedit_cursor_utf8_byte: eff_cur_byte,
                result_utf8: Vec.new(),
            };
        }

        return Win32ImeEvent.none();
    }

    pub fn on_end_composition(self~) -> Win32ImeEvent {
        let had_uncommitted_preedit = self.preedit_active;
        self.composing = false;
        self.preedit_active = false;
        self.committed_in_current = false;
        self.last_cursor_utf16 = 0;
        if had_uncommitted_preedit {
            self.cancels_count += 1u64;
            return Win32ImeEvent {
                kind: Win32ImeEventKind.CancelComposition,
                preedit_utf8: Vec.new(),
                preedit_cursor_utf16: 0,
                preedit_cursor_utf8_byte: 0,
                result_utf8: Vec.new(),
            };
        }
        return Win32ImeEvent {
            kind: Win32ImeEventKind.EndComposition,
            preedit_utf8: Vec.new(),
            preedit_cursor_utf16: 0,
            preedit_cursor_utf8_byte: 0,
            result_utf8: Vec.new(),
        };
    }

    // Apply a translated Win32ImeEvent directly into a shared zui_host.TextSession.
    pub fn apply_to_text_session(
        self~,
        ts: zui_host.TextSession~,
        session_id: zui_abi.SessionId,
        req_seq: u64~,
        ev: Win32ImeEvent^,
    ) -> zui_host.EditStatus {
        let _ = self;
        return ev.kind match {
            Win32ImeEventKind.UpdatePreedit => {
                let s = req_seq.*;
                req_seq.* = s + 1u64;
                ts.set_preedit(session_id, ts.doc_rev, s, ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte)
            }
            Win32ImeEventKind.CommitResult => {
                let s = req_seq.*;
                req_seq.* = s + 1u64;
                ts.commit_preedit(session_id, ts.doc_rev, s, ev.result_utf8.as_slice())
            }
            Win32ImeEventKind.CommitAndPreedit => {
                let s1 = req_seq.*;
                req_seq.* = s1 + 1u64;
                let st1 = ts.commit_preedit(session_id, ts.doc_rev, s1, ev.result_utf8.as_slice());
                let ok1 = st1 match { zui_host.EditStatus.Accepted => true, _ => false };
                if !ok1 {
                    st1
                } else {
                    let s2 = req_seq.*;
                    req_seq.* = s2 + 1u64;
                    ts.set_preedit(session_id, ts.doc_rev, s2, ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte)
                }
            }
            Win32ImeEventKind.CancelComposition => {
                let s = req_seq.*;
                req_seq.* = s + 1u64;
                ts.cancel_preedit(session_id, s)
            }
            _ => zui_host.EditStatus.Accepted,
        };
    }

    // Consume an immutable QueuedImeEvent that was synchronously extracted & UTF-8-decoded
    // inside WndProc during WM_IME_STARTCOMPOSITION / WM_IME_COMPOSITION / WM_IME_ENDCOMPOSITION.
    pub fn on_queued_event(self~, ev: QueuedImeEvent) -> Win32ImeEvent {
        return ev.kind match {
            QueuedImeEventKind.Start => self.on_start_composition(),
            QueuedImeEventKind.Commit => {
                self.preedit_active = false;
                self.committed_in_current = true;
                self.commits_count += 1u64;
                Win32ImeEvent {
                    kind: Win32ImeEventKind.CommitResult,
                    preedit_utf8: Vec.new(),
                    preedit_cursor_utf16: 0,
                    preedit_cursor_utf8_byte: 0,
                    result_utf8: ev.text_utf8,
                }
            }
            QueuedImeEventKind.Preedit => {
                if ev.text_utf8.len() == 0 {
                    let was_pre = self.preedit_active;
                    self.preedit_active = false;
                    self.last_cursor_utf16 = 0;
                    if was_pre {
                        self.cancels_count += 1u64;
                        Win32ImeEvent {
                            kind: Win32ImeEventKind.CancelComposition,
                            preedit_utf8: Vec.new(),
                            preedit_cursor_utf16: 0,
                            preedit_cursor_utf8_byte: 0,
                            result_utf8: Vec.new(),
                        }
                    } else {
                        Win32ImeEvent.none()
                    }
                } else {
                    self.composing = true;
                    self.preedit_active = true;
                    self.last_cursor_utf16 = ev.cursor_utf16;
                    Win32ImeEvent {
                        kind: Win32ImeEventKind.UpdatePreedit,
                        preedit_utf8: ev.text_utf8,
                        preedit_cursor_utf16: ev.cursor_utf16,
                        preedit_cursor_utf8_byte: ev.cursor_utf8_byte,
                        result_utf8: Vec.new(),
                    }
                }
            }
            QueuedImeEventKind.Cancel => {
                let was_pre = self.preedit_active;
                self.preedit_active = false;
                self.last_cursor_utf16 = 0;
                if was_pre {
                    self.cancels_count += 1u64;
                    Win32ImeEvent {
                        kind: Win32ImeEventKind.CancelComposition,
                        preedit_utf8: Vec.new(),
                        preedit_cursor_utf16: 0,
                        preedit_cursor_utf8_byte: 0,
                        result_utf8: Vec.new(),
                    }
                } else {
                    Win32ImeEvent.none()
                }
            }
            QueuedImeEventKind.End => self.on_end_composition(),
        };
    }
}

// --- Synchronous WndProc IME Event Queue (Ordered Immutable UTF-8 Snapshots) ---
// Win32 IMM32 guarantees the composition buffer matches a WM_IME_COMPOSITION message ONLY during
// synchronous WndProc dispatch. Extracting UTF-16LE and decoding to immutable UTF-8 immediately
// inside WndProc prevents dropped or duplicated characters during rapid compose -> commit -> next-word.

pub enum QueuedImeEventKind {
    Start,
    Commit,
    Preedit,
    Cancel,
    End,
}

impl QueuedImeEventKind {
    pub fn eq(self, other: QueuedImeEventKind) -> bool {
        let a: i32 = self match {
            QueuedImeEventKind.Start => 0,
            QueuedImeEventKind.Commit => 1,
            QueuedImeEventKind.Preedit => 2,
            QueuedImeEventKind.Cancel => 3,
            QueuedImeEventKind.End => 4,
        };
        let b: i32 = other match {
            QueuedImeEventKind.Start => 0,
            QueuedImeEventKind.Commit => 1,
            QueuedImeEventKind.Preedit => 2,
            QueuedImeEventKind.Cancel => 3,
            QueuedImeEventKind.End => 4,
        };
        return a == b;
    }
}

pub struct QueuedImeEvent {
    pub kind: QueuedImeEventKind,
    pub text_utf8: Vec<u8>,
    pub cursor_utf16: i64,
    pub cursor_utf8_byte: i64,
}

impl QueuedImeEvent {
    pub fn start() -> QueuedImeEvent {
        return QueuedImeEvent {
            kind: QueuedImeEventKind.Start,
            text_utf8: Vec.new(),
            cursor_utf16: 0,
            cursor_utf8_byte: 0,
        };
    }

    pub fn commit(utf8_bytes: Vec<u8>) -> QueuedImeEvent {
        return QueuedImeEvent {
            kind: QueuedImeEventKind.Commit,
            text_utf8: utf8_bytes,
            cursor_utf16: 0,
            cursor_utf8_byte: 0,
        };
    }

    pub fn preedit(utf8_bytes: Vec<u8>, cursor_utf16: i64, cursor_utf8_byte: i64) -> QueuedImeEvent {
        return QueuedImeEvent {
            kind: QueuedImeEventKind.Preedit,
            text_utf8: utf8_bytes,
            cursor_utf16: cursor_utf16,
            cursor_utf8_byte: cursor_utf8_byte,
        };
    }

    pub fn cancel() -> QueuedImeEvent {
        return QueuedImeEvent {
            kind: QueuedImeEventKind.Cancel,
            text_utf8: Vec.new(),
            cursor_utf16: 0,
            cursor_utf8_byte: 0,
        };
    }

    pub fn end() -> QueuedImeEvent {
        return QueuedImeEvent {
            kind: QueuedImeEventKind.End,
            text_utf8: Vec.new(),
            cursor_utf16: 0,
            cursor_utf8_byte: 0,
        };
    }
}

// Strict FIFO two-stack queue populated synchronously inside WndProc and drained by the main loop.
pub struct Win32ImeEventQueue {
    pub in_events: Vec<QueuedImeEvent>,
    pub out_events: Vec<QueuedImeEvent>,
    pub total_enqueued: u64,
    pub total_drained: u64,
}

impl Win32ImeEventQueue {
    pub fn new() -> Win32ImeEventQueue {
        return Win32ImeEventQueue {
            in_events: Vec.new(),
            out_events: Vec.new(),
            total_enqueued: 0u64,
            total_drained: 0u64,
        };
    }

    pub fn pending_len(self^) -> i64 {
        return self.in_events.len() + self.out_events.len();
    }

    pub fn is_empty(self^) -> bool {
        return self.in_events.len() == 0 && self.out_events.len() == 0;
    }

    pub fn push(self~, ev: QueuedImeEvent) {
        self.in_events.push(ev);
        self.total_enqueued += 1u64;
    }

    pub fn enqueue_start(self~) {
        self.push(QueuedImeEvent.start());
    }

    pub fn enqueue_end(self~) {
        self.push(QueuedImeEvent.end());
    }

    // Immediately decode UTF-16LE IMM32 snapshots captured inside WndProc into ordered immutable
    // UTF-8 QueuedImeEvent entries:
    // - lparam == 0 -> Cancel
    // - GCS_RESULTSTR -> Commit(utf8) FIRST
    // - GCS_COMPSTR   -> Preedit(utf8, cursor) SECOND (or Cancel if empty without GCS_RESULTSTR)
    // Returns the number of queued events enqueued (0, 1, or 2).
    pub fn enqueue_composition_utf16(
        self~,
        lparam_gcs: u32,
        comp_utf16le: [u8]^,
        comp_units: i64,
        cursor_utf16: i64,
        result_utf16le: [u8]^,
        result_units: i64,
    ) -> i64 {
        if lparam_gcs == 0u32 {
            self.push(QueuedImeEvent.cancel());
            return 1;
        }
        let has_res = (lparam_gcs & gcs_resultstr()) != 0u32;
        let has_comp = (lparam_gcs & gcs_compstr()) != 0u32;
        let has_cur = (lparam_gcs & gcs_cursorpos()) != 0u32;

        var added: i64 = 0;
        if has_res {
            let res_utf8 = if result_units > 0 {
                decode_utf16_le_units(result_utf16le, result_units)
            } else {
                Vec.new()
            };
            self.push(QueuedImeEvent.commit(res_utf8));
            added += 1;
        }
        if has_comp {
            if comp_units > 0 {
                let comp_utf8 = decode_utf16_le_units(comp_utf16le, comp_units);
                if comp_utf8.len() > 0 {
                    let eff_cur_u16 = if has_cur && cursor_utf16 >= 0 { cursor_utf16 } else { comp_units };
                    let eff_cur_byte = clamp_utf16_cursor_to_utf8_byte(comp_utf8.as_slice(), eff_cur_u16);
                    self.push(QueuedImeEvent.preedit(comp_utf8, eff_cur_u16, eff_cur_byte));
                    added += 1;
                } else if !has_res {
                    self.push(QueuedImeEvent.cancel());
                    added += 1;
                }
            } else if !has_res {
                self.push(QueuedImeEvent.cancel());
                added += 1;
            }
        }
        return added;
    }

    pub fn pop_front(self~) -> Option<QueuedImeEvent> {
        if self.out_events.len() == 0 {
            while self.in_events.len() > 0 {
                self.in_events.pop() match {
                    Option.Some(ev) => { self.out_events.push(ev); }
                    Option.None() => {}
                };
            }
        }
        return self.out_events.pop() match {
            Option.Some(ev) => {
                self.total_drained += 1u64;
                Option.<QueuedImeEvent>.Some(ev)
            }
            Option.None() => Option.<QueuedImeEvent>.None(),
        };
    }
}

// --- Win32 WM_DPICHANGED Live Scaling Translator ---

pub struct Win32DpiChangeEvent {
    pub dpi_x: u32,
    pub dpi_y: u32,
    pub scale: f64,
    pub suggested_rect_px: zui_abi.RectI,
    pub logical_w: f64,
    pub logical_h: f64,
}

// Translate Win32 `WM_DPICHANGED` (wParam = MAKELONG(dpi_x, dpi_y), lParam = RECT* suggested_rect).
// HIWORD(wParam) is the new Y-axis DPI; scale = dpi / 96.0 (120 -> 1.25x, 144 -> 1.5x, 192 -> 2.0x).
pub fn translate_win32_dpi_changed(
    wparam: i64,
    suggested_left: i32,
    suggested_top: i32,
    suggested_right: i32,
    suggested_bottom: i32,
) -> Win32DpiChangeEvent {
    let raw_x = u32(wparam & 65535);
    let raw_y = u32((wparam >> 16) & 65535);
    let eff_y = if raw_y >= 48u32 { raw_y } else if raw_x >= 48u32 { raw_x } else { 96u32 };
    let eff_x = if raw_x >= 48u32 { raw_x } else { eff_y };
    let dpi = Win32Dpi.from_dpi(eff_y);
    let scale = dpi.scale_factor();
    let w_px = if suggested_right > suggested_left { i64(suggested_right - suggested_left) } else { 0 };
    let h_px = if suggested_bottom > suggested_top { i64(suggested_bottom - suggested_top) } else { 0 };
    return Win32DpiChangeEvent {
        dpi_x: eff_x,
        dpi_y: eff_y,
        scale: scale,
        suggested_rect_px: zui_abi.RectI.new(i64(suggested_left), i64(suggested_top), w_px, h_px),
        logical_w: if w_px > 0 { f64(w_px) / scale } else { 0.0 },
        logical_h: if h_px > 0 { f64(h_px) / scale } else { 0.0 },
    };
}



