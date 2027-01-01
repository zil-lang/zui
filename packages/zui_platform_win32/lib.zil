// ZUI Windows Platform Host & D3D12 Backend (strictly isolated leaf package).
// Architectural invariant (v0.6.2 §0.1): Deleting `packages/zui_platform_win32` leaves every
// shared module, Linux host, and core application building and passing with zero changes.
// Win32 / COM / TSF / UIA / D3D12 types NEVER cross out of this module.

import std.string;
import zui_abi;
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
    pub header: Win32BitmapInfoHeader,
    pub bgra_bytes: Vec<u8>,
    pub checksum: u64,
}

pub fn present_software_to_dib(surface: zui_2d.SoftwareSurface^, sid: zui_abi.SurfaceId) -> Win32DibPacket {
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
    return Win32DibPacket {
        surface_id: sid,
        env_rev: surface.env_rev,
        width: surface.width,
        height: surface.height,
        scale: surface.scale,
        header: hdr,
        bgra_bytes: bgra,
        checksum: csum,
    };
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

    // IInvokeProvider::Invoke -> dispatches liveness-checked SemanticsActionRequest.
    pub fn invoke_node(
        self^,
        tree: zui_host.SemanticsTree^,
        runtime_id: u64,
        binding: zui_abi.BindingId,
    ) -> zui_host.SemanticsActionOutcome {
        let req = zui_host.SemanticsActionRequest {
            root: self.root,
            tree_gen: self.synced_tree_gen,
            node_id: runtime_id,
            binding: binding,
            action_bit: zui_host.act_click(),
            item_key: zui_abi.ItemKey.invalid(),
        };
        return tree.validate_action(req);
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
        return zui_host.PresentCandidate.capture(self.driver^, seq);
    }

    // Prepare-time frame binding: captures PresentCandidate AND constructs SoftwareSurface
    // bound to the exact prepare-time (surface, scale, env_rev) BEFORE rasterization.
    pub fn prepare_software_surface(self~, width: i64, height: i64) -> PreparedWin32SoftwareFrame {
        let cand = self.capture_present_candidate();
        let w = if width > 0 { width } else { cand.width_px };
        let h = if height > 0 { height } else { cand.height_px };
        let surf = zui_2d.SoftwareSurface.new_for_env(
            w,
            h,
            self.driver.env.scale,
            self.driver.surface,
            self.driver.env.rev,
        );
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
                        string.clear(self.os_clipboard_utf8~);
                        string.append(
                            self.os_clipboard_utf8~,
                            string.as_bytes(self.driver.services.entries.as_slice()[i].payload^),
                            1048576,
                        ) match { .ok(_) => {} .err(_) => {} };
                        if self.driver.services.fulfill(ticket, "", true) {
                            fulfilled += 1;
                        }
                    }
                    _ => {}
                };
            }
            i += 1;
        }
        return fulfilled;
    }

    // Step 1 (Pure DIB Packaging — IMMUTABLE self^):
    // Validates PresentCandidate, SoftwareSurface surface_id, DPI scale, prepare-time env_rev
    // (when bound), exact physical pixel dimensions, and monotonic output_seq BEFORE packaging.
    // NEVER mutates `frames_presented`, `last_dib_checksum`, or HostDriver dirty/wake flags!
    pub fn package_dib_checked(
        self^,
        cand: zui_host.PresentCandidate,
        surf: zui_2d.SoftwareSurface^,
    ) -> (zui_host.PresentOutcome, Option<Win32DibPacket>) {
        var outcome = self.driver.validate_present_candidate(cand);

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

        // Package top-down BGRA DIB using the validated candidate surface identity (NEVER relabeling old pixels!).
        let pkt = present_software_to_dib(surf, cand.surface);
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
    // Re-validates candidate and packaged DIB packet against live HostDriver BEFORE mutating
    // `frames_presented`, `last_dib_checksum`, or confirming via `on_present_receipt`.
    fn present_dib_packet_ref(
        self~,
        cand: zui_host.PresentCandidate,
        pkt: Win32DibPacket^,
    ) -> zui_host.PresentOutcome {
        var outcome = self.driver.validate_present_candidate(cand);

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

    // Hardened simplified Win32 software presentation:
    // NEVER synthesizes a fresh env_rev/scale candidate to excuse stale pixels!
    // Validates surface_id, DPI scale (catching same-physical-size DPI changes like
    // 96x72@96DPI -> 48x36@192DPI even when `surf.env_rev == 0`), prepare-time `env_rev`
    // (when non-zero), and exact physical dimensions BEFORE packaging DIB, incrementing
    // `frames_presented`, or clearing `dirty_layout`/`dirty_paint`/`pending_wake`.
    pub fn present_frame(self~, surf: zui_2d.SoftwareSurface^) -> Option<Win32DibPacket> {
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
            covered_layout_rev: self.driver.layout_dirty_rev,
            covered_paint_rev: self.driver.paint_dirty_rev,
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

// ===== 6. Standalone Win32 Live Window Lifecycle Contract (Isolated from Protocol Verification) =====
// Separates the real Windows x64 live HWND lifecycle (CreateWindowExW, WM_DPICHANGED, StretchDIBits
// via `present_frame_checked`, OS-TSF `ITextStoreACP`, OS-UIA `IRawElementProviderSimple`, and
// D3D12 SwapChain) from headless protocol verification so non-Windows hosts report honestly.

pub enum Win32WindowOpenError {
    InvalidViewport,
    UnsupportedNonWindowsHost,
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

pub struct Win32StandaloneWindowHost {
    pub host: Win32Host,
    pub spec: Win32StandaloneWindowSpec,
    pub hwnd_handle: u64,
    pub running: bool,
}

impl Win32StandaloneWindowHost {
    // True ONLY when compiled and running with live Windows x64 user32/gdi32/TSF/UIA/D3D12 FFI bindings.
    pub fn live_window_runtime_available() -> bool {
        return false;
    }

    // Attempts to open a real standalone Win32 HWND (`CreateWindowExW` + `StretchDIBits` / D3D12 / TSF / UIA).
    // On non-Windows hosts (such as Linux), honestly returns `.err(UnsupportedNonWindowsHost)` without
    // faking an HWND or falling back into protocol verification tests.
    pub fn try_open(
        root_id: u64,
        spec: Win32StandaloneWindowSpec,
    ) -> Win32StandaloneWindowHost!Win32WindowOpenError {
        if !spec.is_valid() {
            return .err(Win32WindowOpenError.InvalidViewport);
        }
        if !Win32StandaloneWindowHost.live_window_runtime_available() {
            return .err(Win32WindowOpenError.UnsupportedNonWindowsHost);
        }
        let host = Win32Host.new(root_id, spec.width_logical, spec.height_logical, spec.initial_dpi);
        return Win32StandaloneWindowHost {
            host: host,
            spec: spec,
            hwnd_handle: 0u64,
            running: true,
        };
    }
}

