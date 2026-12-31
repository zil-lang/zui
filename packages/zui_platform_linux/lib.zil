// ZUI Linux Platform Host & Vulkan Backend (`zui_platform_linux`):
// Production-grade Linux integration covering:
// - Dynamic libc dlopen/dlsym probing of libwayland-client.so.0, libvulkan.so.1, and system fonts
// - WaylandHost: xdg_positioner (GM #1), wl_data_offer async clipboard (GM #2),
//   wp-fractional-scale-v1 (GM #4), zwp_text_input_v3 IME (§5.6), wl_shm BGRA8888 presenter
// - AT-SPI Accessibility Bridge (§5.7) with DBus object paths and BindingId liveness checks
// - Vulkan zgfx Backend (§5.4, §6.5): RenderPlan validation & lowering, transient tile memory,
//   VK_ERROR_DEVICE_LOST and VK_ERROR_OUT_OF_DATE_KHR lifecycle handling.
//
// All public types and functions are exported from canonical `lib.zil` (ZIL-MOD-DEDUP).

import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import std.env as env;
import std.fs as fs;
import std.int as std_int;
import std.string as string;

extern "C" fn dlopen(filename: u8^&, flags: i32) -> c_handle;
extern "C" fn dlsym(handle: c_handle, symbol: u8^&) -> c_handle;
extern "C" fn dlclose(handle: c_handle) -> i32;

pub fn package_version() -> u32 {
    return 602u32;
}

// ============================================================================
// Part 1: Dynamic Linux System Probing (libwayland-client, libvulkan, Fonts)
// ============================================================================

fn call_vk_enum_instance_version(sym: c_handle, out_ver: u32~) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(u32~&) -> i32>()).*;
        return f(out_ver.*.~&);
    }
}

fn call_wl_display_connect(sym: c_handle, name: c_handle) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> c_handle>()).*;
        return f(name);
    }
}

fn call_wl_display_disconnect(sym: c_handle, display: c_handle) {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> ()>()).*;
        f(display);
    }
}

fn probe_vulkan_packed() -> u64 {
    let lib_name = "libvulkan.so.1\0";
    let sym_name = "vkEnumerateInstanceVersion\0";
    var handle = c_null();
    // RTLD_LAZY = 1
    trust { handle = dlopen(lib_name[0].^&, 1); }
    if handle == c_null() {
        return 0u64;
    }

    var sym = c_null();
    trust { sym = dlsym(handle, sym_name[0].^&); }

    var api_ver: u32 = 0u32;
    if sym != c_null() {
        var v: u32 = 0u32;
        if call_vk_enum_instance_version(sym, v~) == 0 {
            api_ver = v;
        }
    } else {
        // Vulkan 1.0 loaders may omit vkEnumerateInstanceVersion -> 1.0.0 (1 << 22).
        api_ver = 4194304u32;
    }

    trust { let _ = dlclose(handle); }
    return (1u64 << 32u64) | u64(api_ver);
}

fn probe_wayland_mask(try_connect: bool) -> u32 {
    let lib_name = "libwayland-client.so.0\0";
    let sym_conn = "wl_display_connect\0";
    let sym_disc = "wl_display_disconnect\0";

    var handle = c_null();
    trust { handle = dlopen(lib_name[0].^&, 1); }
    if handle == c_null() {
        return 0u32;
    }

    var mask: u32 = 1u32;
    var p_conn = c_null();
    var p_disc = c_null();
    trust {
        p_conn = dlsym(handle, sym_conn[0].^&);
        p_disc = dlsym(handle, sym_disc[0].^&);
    }
    if p_conn != c_null() { mask = mask | 2u32; }
    if p_disc != c_null() { mask = mask | 4u32; }

    if try_connect && p_conn != c_null() && p_disc != c_null() {
        let disp = call_wl_display_connect(p_conn, c_null());
        if disp != c_null() {
            mask = mask | 8u32;
            call_wl_display_disconnect(p_disc, disp);
        }
    }

    trust { let _ = dlclose(handle); }
    return mask;
}

pub fn vk_version_major(ver: u32) -> u32 {
    return (ver >> 22u32) & 127u32;
}

pub fn vk_version_minor(ver: u32) -> u32 {
    return (ver >> 12u32) & 1023u32;
}

pub fn vk_version_patch(ver: u32) -> u32 {
    return ver & 4095u32;
}

pub fn vk_make_api_version(variant: u32, major: u32, minor: u32, patch: u32) -> u32 {
    return ((variant & 7u32) << 29u32)
        | ((major & 127u32) << 22u32)
        | ((minor & 1023u32) << 12u32)
        | (patch & 4095u32);
}

pub struct LinuxRuntimeProbe {
    pub wayland_lib_loaded: bool,
    pub wayland_has_connect: bool,
    pub wayland_has_disconnect: bool,
    pub wayland_display_env_set: bool,
    pub wayland_connected: bool,
    pub vulkan_lib_loaded: bool,
    pub vulkan_api_version: u32,
    pub font_count: i64,
    pub font_paths: Vec<string.String>,
}

fn ascii_lower(b: u8) -> u8 {
    if b >= 65u8 && b <= 90u8 {
        return b + 32u8;
    }
    return b;
}

fn has_font_extension(name: [u8]^) -> bool {
    let n = name.len();
    if n < 5 { return false; }
    if name[n - 4] != 46u8 { return false; } // '.'
    let c1 = ascii_lower(name[n - 3]);
    let c2 = ascii_lower(name[n - 2]);
    let c3 = ascii_lower(name[n - 1]);
    // .ttf, .otf, .ttc, .otc
    let is_ttf = c1 == 116u8 && c2 == 116u8 && c3 == 102u8;
    let is_otf = c1 == 111u8 && c2 == 116u8 && c3 == 102u8;
    let is_ttc = c1 == 116u8 && c2 == 116u8 && c3 == 99u8;
    let is_otc = c1 == 111u8 && c2 == 116u8 && c3 == 99u8;
    return is_ttf || is_otf || is_ttc || is_otc;
}

fn join_path_bytes(dir: [u8]^, child: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(dir.len() + 1 + child.len());
    var i: i64 = 0;
    while i < dir.len() {
        out.push(dir[i]);
        i += 1;
    }
    if dir.len() > 0 && dir[dir.len() - 1] != 47u8 {
        out.push(47u8); // '/'
    }
    var j: i64 = 0;
    while j < child.len() {
        out.push(child[j]);
        j += 1;
    }
    return out;
}

fn scan_font_dir(dir: [u8]^, depth: i32, max_fonts: i64, out_paths: Vec<string.String>~, total_count: i64~) {
    if depth <= 0 || !fs.is_dir(dir) {
        return;
    }
    fs.read_dir(dir) match {
        .err(_) => { return; }
        .ok(entries) => {
            let es = entries.as_slice();
            var i: i64 = 0;
            while i < es.len() {
                let entry_bytes = es[i].as_slice();
                let full = join_path_bytes(dir, entry_bytes);
                let full_slice = full.as_slice();
                if fs.is_dir(full_slice) {
                    scan_font_dir(full_slice, depth - 1, max_fonts, out_paths, total_count);
                } else if has_font_extension(entry_bytes) {
                    total_count.* = total_count.* + 1;
                    if out_paths.len() < max_fonts {
                        string.from_utf8(full_slice, 4096) match {
                            .ok(s) => { out_paths.push(s); }
                            .err(_) => {}
                        };
                    }
                }
                i += 1;
            }
        }
    };
}

pub fn probe_linux_runtime() -> LinuxRuntimeProbe {
    let wl_env_set = env.get("WAYLAND_DISPLAY") match {
        Option.Some(v) => { v.len() > 0 }
        Option.None() => { false }
    };

    let wl_mask = probe_wayland_mask(wl_env_set);
    let wl_loaded = (wl_mask & 1u32) != 0u32;
    let wl_has_conn = (wl_mask & 2u32) != 0u32;
    let wl_has_disc = (wl_mask & 4u32) != 0u32;
    let wl_connected = (wl_mask & 8u32) != 0u32;

    let vk_packed = probe_vulkan_packed();
    let vk_loaded = (vk_packed >> 32u64) != 0u64;
    let vk_ver = u32(vk_packed & 4294967295u64);

    var font_paths: Vec<string.String> = Vec.new();
    var font_count: i64 = 0;
    scan_font_dir("/usr/share/fonts", 4, 64, font_paths~, font_count~);
    scan_font_dir("/usr/local/share/fonts", 4, 64, font_paths~, font_count~);

    return LinuxRuntimeProbe {
        wayland_lib_loaded: wl_loaded,
        wayland_has_connect: wl_has_conn,
        wayland_has_disconnect: wl_has_disc,
        wayland_display_env_set: wl_env_set,
        wayland_connected: wl_connected,
        vulkan_lib_loaded: vk_loaded,
        vulkan_api_version: vk_ver,
        font_count: font_count,
        font_paths: font_paths,
    };
}

// ============================================================================
// Part 2: Wayland Host Adapter (xdg_positioner, fractional-scale-v1,
//         wl_data_offer clipboard, zwp_text_input_v3 IME, wl_shm presenter)
// ============================================================================

// --- GM Rule #1: xdg_positioner lowering (ZERO global screen coordinates) ---

pub enum XdgAnchorEdge {
    None,
    Top,
    Bottom,
    Left,
    Right,
    TopLeft,
    BottomLeft,
    TopRight,
    BottomRight,
}

pub fn xdg_anchor_code(a: XdgAnchorEdge) -> u32 {
    a match {
        XdgAnchorEdge.None => { return 0u32; }
        XdgAnchorEdge.Top => { return 1u32; }
        XdgAnchorEdge.Bottom => { return 2u32; }
        XdgAnchorEdge.Left => { return 3u32; }
        XdgAnchorEdge.Right => { return 4u32; }
        XdgAnchorEdge.TopLeft => { return 5u32; }
        XdgAnchorEdge.BottomLeft => { return 6u32; }
        XdgAnchorEdge.TopRight => { return 7u32; }
        XdgAnchorEdge.BottomRight => { return 8u32; }
    };
}

pub enum XdgGravity {
    None,
    Top,
    Bottom,
    Left,
    Right,
    TopLeft,
    BottomLeft,
    TopRight,
    BottomRight,
}

pub fn xdg_gravity_code(g: XdgGravity) -> u32 {
    g match {
        XdgGravity.None => { return 0u32; }
        XdgGravity.Top => { return 1u32; }
        XdgGravity.Bottom => { return 2u32; }
        XdgGravity.Left => { return 3u32; }
        XdgGravity.Right => { return 4u32; }
        XdgGravity.TopLeft => { return 5u32; }
        XdgGravity.BottomLeft => { return 6u32; }
        XdgGravity.TopRight => { return 7u32; }
        XdgGravity.BottomRight => { return 8u32; }
    };
}

// Exact xdg_positioner_constraint_adjustment bitmask values from Wayland xdg-shell.xml.
pub fn xdg_constraint_none() -> u32 { return 0u32; }
pub fn xdg_constraint_slide_x() -> u32 { return 1u32; }
pub fn xdg_constraint_slide_y() -> u32 { return 2u32; }
pub fn xdg_constraint_flip_x() -> u32 { return 4u32; }
pub fn xdg_constraint_flip_y() -> u32 { return 8u32; }
pub fn xdg_constraint_resize_x() -> u32 { return 16u32; }
pub fn xdg_constraint_resize_y() -> u32 { return 32u32; }

pub struct XdgPositionerSpec {
    pub popup_id: u64,
    pub anchor_rect_in_parent: zui_abi.RectF,
    pub width: i32,
    pub height: i32,
    pub offset_x: i32,
    pub offset_y: i32,
    pub anchor: XdgAnchorEdge,
    pub gravity: XdgGravity,
    pub constraint_adjustment: u32,
    pub has_global_coords: bool,
}

pub fn lower_popup_anchor_to_xdg_positioner(
    popup_id: u64,
    anchor: zui_abi.PopupAnchor,
    desired_size: zui_abi.SizeF
) -> XdgPositionerSpec {
    let xdg_anchor = anchor.preferred_edge match {
        zui_abi.PopupEdge.Bottom => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgAnchorEdge.BottomLeft }
                zui_abi.PopupAlign.Center => { XdgAnchorEdge.Bottom }
                zui_abi.PopupAlign.End => { XdgAnchorEdge.BottomRight }
            }
        }
        zui_abi.PopupEdge.Top => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgAnchorEdge.TopLeft }
                zui_abi.PopupAlign.Center => { XdgAnchorEdge.Top }
                zui_abi.PopupAlign.End => { XdgAnchorEdge.TopRight }
            }
        }
        zui_abi.PopupEdge.Left => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgAnchorEdge.TopLeft }
                zui_abi.PopupAlign.Center => { XdgAnchorEdge.Left }
                zui_abi.PopupAlign.End => { XdgAnchorEdge.BottomLeft }
            }
        }
        zui_abi.PopupEdge.Right => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgAnchorEdge.TopRight }
                zui_abi.PopupAlign.Center => { XdgAnchorEdge.Right }
                zui_abi.PopupAlign.End => { XdgAnchorEdge.BottomRight }
            }
        }
    };

    let xdg_gravity = anchor.preferred_edge match {
        zui_abi.PopupEdge.Bottom => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgGravity.BottomRight }
                zui_abi.PopupAlign.Center => { XdgGravity.Bottom }
                zui_abi.PopupAlign.End => { XdgGravity.BottomLeft }
            }
        }
        zui_abi.PopupEdge.Top => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgGravity.TopRight }
                zui_abi.PopupAlign.Center => { XdgGravity.Top }
                zui_abi.PopupAlign.End => { XdgGravity.TopLeft }
            }
        }
        zui_abi.PopupEdge.Left => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgGravity.BottomLeft }
                zui_abi.PopupAlign.Center => { XdgGravity.Left }
                zui_abi.PopupAlign.End => { XdgGravity.TopLeft }
            }
        }
        zui_abi.PopupEdge.Right => {
            anchor.align match {
                zui_abi.PopupAlign.Start => { XdgGravity.BottomRight }
                zui_abi.PopupAlign.Center => { XdgGravity.Right }
                zui_abi.PopupAlign.End => { XdgGravity.TopRight }
            }
        }
    };

    let constraints = anchor.fallback match {
        zui_abi.PopupFallback.Flip => {
            xdg_constraint_flip_x() | xdg_constraint_flip_y()
        }
        zui_abi.PopupFallback.Slide => {
            xdg_constraint_slide_x() | xdg_constraint_slide_y()
        }
        zui_abi.PopupFallback.Resize => {
            xdg_constraint_resize_x() | xdg_constraint_resize_y()
        }
        zui_abi.PopupFallback.FlipThenSlide => {
            xdg_constraint_flip_x() | xdg_constraint_flip_y() | xdg_constraint_slide_x() | xdg_constraint_slide_y()
        }
    };

    return XdgPositionerSpec {
        popup_id: popup_id,
        anchor_rect_in_parent: anchor.anchor_rect_in_parent,
        width: i32(zui_abi.f64_round(zui_abi.f64_max(1.0, desired_size.w))),
        height: i32(zui_abi.f64_round(zui_abi.f64_max(1.0, desired_size.h))),
        offset_x: i32(zui_abi.f64_round(anchor.offset_x)),
        offset_y: i32(zui_abi.f64_round(anchor.offset_y)),
        anchor: xdg_anchor,
        gravity: xdg_gravity,
        constraint_adjustment: constraints,
        has_global_coords: false,
    };
}

// --- GM Rule #4: wp-fractional-scale-v1 (1/120 unit compositor scale) ---

pub fn fractional_scale_from_v1(preferred_scale_120: u32) -> f64 {
    if preferred_scale_120 == 0u32 {
        return 1.0;
    }
    return f64(preferred_scale_120) / 120.0;
}

// --- GM Rule #2: wl_data_offer non-blocking pipe-FD async clipboard bridge ---

pub enum DataOfferState {
    Idle,
    PipePending,
    Fulfilled,
    Revoked,
    Denied,
}

pub fn data_offer_state_eq(a: DataOfferState, b: DataOfferState) -> bool {
    let ta: u32 = a match {
        DataOfferState.Idle => { 1u32 }
        DataOfferState.PipePending => { 2u32 }
        DataOfferState.Fulfilled => { 3u32 }
        DataOfferState.Revoked => { 4u32 }
        DataOfferState.Denied => { 5u32 }
    };
    let tb: u32 = b match {
        DataOfferState.Idle => { 1u32 }
        DataOfferState.PipePending => { 2u32 }
        DataOfferState.Fulfilled => { 3u32 }
        DataOfferState.Revoked => { 4u32 }
        DataOfferState.Denied => { 5u32 }
    };
    return ta == tb;
}

pub struct WaylandPipeOffer {
    pub offer_id: u64,
    pub ticket: zui_abi.AsyncReqTicket,
    pub kind: zui_host.ServiceKind,
    pub pipe_fd: i32,
    pub state: DataOfferState,
    pub mime_type: string.String,
}

pub struct WaylandClipboardBridge {
    pub next_offer_id: u64,
    pub next_pipe_fd: i32,
    pub offers: Vec<WaylandPipeOffer>,
    pub discarded_pipe_reads: i64,
}

impl WaylandClipboardBridge {
    pub fn new() -> WaylandClipboardBridge {
        return WaylandClipboardBridge {
            next_offer_id: 1u64,
            next_pipe_fd: 100,
            offers: Vec.new(),
            discarded_pipe_reads: 0,
        };
    }

    pub fn request_clipboard_read(
        self~,
        driver: zui_host.HostDriver~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64
    ) -> (zui_host.ServiceReceipt, u64) {
        let receipt = driver.services.submit_request(
            zui_host.ServiceKind.ClipboardReadText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            ""
        );
        let is_pending = receipt.status match {
            zui_host.ServiceStatus.Pending => { true }
            _ => { false }
        };
        if !is_pending {
            return (receipt, 0u64);
        }
        let oid = self.next_offer_id;
        self.next_offer_id += 1u64;
        let fd = self.next_pipe_fd;
        self.next_pipe_fd += 1;
        var mime = string.empty();
        string.append(mime~, "text/plain;charset=utf-8", 128) match { .ok(_) => {} .err(_) => {} };
        self.offers.push(WaylandPipeOffer {
            offer_id: oid,
            ticket: receipt.ticket,
            kind: zui_host.ServiceKind.ClipboardReadText,
            pipe_fd: fd,
            state: DataOfferState.PipePending,
            mime_type: mime,
        });
        return (receipt, oid);
    }

    pub fn request_clipboard_write(
        self~,
        driver: zui_host.HostDriver~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        text_utf8: [u8]^
    ) -> (zui_host.ServiceReceipt, u64) {
        let receipt = driver.services.submit_request(
            zui_host.ServiceKind.ClipboardWriteText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            text_utf8
        );
        let is_pending = receipt.status match {
            zui_host.ServiceStatus.Pending => { true }
            _ => { false }
        };
        if !is_pending {
            return (receipt, 0u64);
        }
        let oid = self.next_offer_id;
        self.next_offer_id += 1u64;
        let fd = self.next_pipe_fd;
        self.next_pipe_fd += 1;
        var mime = string.empty();
        string.append(mime~, "text/plain;charset=utf-8", 128) match { .ok(_) => {} .err(_) => {} };
        self.offers.push(WaylandPipeOffer {
            offer_id: oid,
            ticket: receipt.ticket,
            kind: zui_host.ServiceKind.ClipboardWriteText,
            pipe_fd: fd,
            state: DataOfferState.PipePending,
            mime_type: mime,
        });
        return (receipt, oid);
    }

    // Non-blocking Wayland pipe-FD readability callback (`wl_data_offer.receive` completed).
    pub fn on_pipe_readable(
        self~,
        driver: zui_host.HostDriver~,
        offer_id: u64,
        utf8_bytes: [u8]^,
        granted: bool
    ) -> bool {
        var idx: i64 = -1;
        let os = self.offers.as_slice();
        var i: i64 = 0;
        while i < os.len() {
            if os[i].offer_id == offer_id {
                idx = i;
                break;
            }
            i += 1;
        }
        if idx < 0 {
            self.discarded_pipe_reads += 1;
            return false;
        }
        let ticket = os[idx].ticket;
        let was_pending = data_offer_state_eq(os[idx].state, DataOfferState.PipePending);
        if !was_pending {
            self.discarded_pipe_reads += 1;
            return false;
        }
        let ok = driver.services.fulfill(ticket, utf8_bytes, granted);
        let osm = self.offers.as_mut_slice();
        if !ok {
            osm[idx].state = DataOfferState.Revoked;
            self.discarded_pipe_reads += 1;
            return false;
        }
        osm[idx].state = if granted { DataOfferState.Fulfilled } else { DataOfferState.Denied };
        return true;
    }

    pub fn revoke_owner(self~, driver: zui_host.HostDriver~, owner_gen: u64) {
        driver.services.revoke_owner(owner_gen);
        let osm = self.offers.as_mut_slice();
        var i: i64 = 0;
        while i < osm.len() {
            if osm[i].ticket.owner_gen == owner_gen && data_offer_state_eq(osm[i].state, DataOfferState.PipePending) {
                osm[i].state = DataOfferState.Revoked;
            }
            i += 1;
        }
    }

    pub fn revoke_all(self~) {
        let osm = self.offers.as_mut_slice();
        var i: i64 = 0;
        while i < osm.len() {
            if data_offer_state_eq(osm[i].state, DataOfferState.PipePending) {
                osm[i].state = DataOfferState.Revoked;
            }
            i += 1;
        }
    }

    pub fn offer_state(self^, offer_id: u64) -> DataOfferState {
        let os = self.offers.as_slice();
        var i: i64 = 0;
        while i < os.len() {
            if os[i].offer_id == offer_id {
                return os[i].state;
            }
            i += 1;
        }
        return DataOfferState.Idle;
    }
}

// --- zwp_text_input_v3 IME Bridge (§5.6) ---

pub struct WaylandTextInputBridge {
    pub active_session_id: zui_abi.SessionId,
    pub enabled: bool,
    pub last_serial: u32,
    pub pending_has_preedit: bool,
    pub pending_preedit: string.String,
    pub pending_preedit_cursor: i64,
    pub pending_has_commit: bool,
    pub pending_commit: string.String,
    pub pending_has_delete: bool,
    pub pending_delete_before: i64,
    pub pending_delete_after: i64,
    pub last_cursor_rect: zui_abi.RectF,
    pub cursor_rect_valid: bool,
    pub next_req_seq: u64,
}

impl WaylandTextInputBridge {
    pub fn new() -> WaylandTextInputBridge {
        return WaylandTextInputBridge {
            active_session_id: zui_abi.SessionId.invalid(),
            enabled: false,
            last_serial: 0u32,
            pending_has_preedit: false,
            pending_preedit: string.empty(),
            pending_preedit_cursor: 0,
            pending_has_commit: false,
            pending_commit: string.empty(),
            pending_has_delete: false,
            pending_delete_before: 0,
            pending_delete_after: 0,
            last_cursor_rect: zui_abi.RectF.zero(),
            cursor_rect_valid: false,
            next_req_seq: 1u64,
        };
    }

    fn clear_pending(self~) {
        self.pending_has_preedit = false;
        string.clear(self.pending_preedit~);
        self.pending_preedit_cursor = 0;
        self.pending_has_commit = false;
        string.clear(self.pending_commit~);
        self.pending_has_delete = false;
        self.pending_delete_before = 0;
        self.pending_delete_after = 0;
    }

    pub fn enter(self~, session_id: zui_abi.SessionId) {
        self.active_session_id = session_id;
        self.enabled = session_id.is_valid();
        self.cursor_rect_valid = false;
        self.clear_pending();
    }

    // Revoke IME connection (e.g. host_view swap or focus leave) without auto-committing preedit.
    pub fn leave(self~, session: zui_host.TextSession~) {
        self.enabled = false;
        self.cursor_rect_valid = false;
        self.clear_pending();
        session.revoke();
    }

    pub fn on_preedit_string(self~, text_utf8: [u8]^, cursor_begin: i64) {
        string.clear(self.pending_preedit~);
        string.append(self.pending_preedit~, text_utf8, 65536) match { .ok(_) => {} .err(_) => {} };
        self.pending_preedit_cursor = cursor_begin;
        self.pending_has_preedit = true;
    }

    pub fn on_commit_string(self~, text_utf8: [u8]^) {
        string.clear(self.pending_commit~);
        string.append(self.pending_commit~, text_utf8, 65536) match { .ok(_) => {} .err(_) => {} };
        self.pending_has_commit = true;
    }

    pub fn on_delete_surrounding_text(self~, before_length: i64, after_length: i64) {
        self.pending_delete_before = zui_abi.i64_max(0, before_length);
        self.pending_delete_after = zui_abi.i64_max(0, after_length);
        self.pending_has_delete = true;
    }

    // Double-buffered zwp_text_input_v3.done(serial): applies pending delete/commit/preedit
    // atomically in one TextSession batch, producing at most ONE commit mutation.
    pub fn on_done(self~, serial: u32, session: zui_host.TextSession~) -> zui_host.EditStatus {
        self.last_serial = serial;
        if !self.enabled {
            self.clear_pending();
            return zui_host.EditStatus.SessionRevoked;
        }
        let batch_st = session.begin_batch(self.active_session_id);
        let batch_ok = batch_st match {
            zui_host.EditStatus.Accepted => { true }
            _ => { false }
        };
        if !batch_ok {
            self.clear_pending();
            return batch_st;
        }

        var status = zui_host.EditStatus.Accepted;

        // 1. Optional delete_surrounding_text around current caret (UTF-8 byte lengths per Wayland spec).
        if self.pending_has_delete && (self.pending_delete_before > 0 || self.pending_delete_after > 0) {
            let caret = session.sel_active_byte;
            let doc_len = session.committed_bytes().len();
            let del_start = zui_abi.i64_max(0, caret - self.pending_delete_before);
            let del_end = zui_abi.i64_min(doc_len, caret + self.pending_delete_after);
            let seq = self.next_req_seq;
            self.next_req_seq += 1u64;
            status = session.replace_range(
                self.active_session_id,
                session.doc_rev,
                seq,
                zui_host.TextIndexUnit.Utf8Byte,
                del_start,
                del_end,
                ""
            );
        }

        // 2. Commit string (single commit mutation).
        let ok_so_far = status match { zui_host.EditStatus.Accepted => { true } _ => { false } };
        if ok_so_far && self.pending_has_commit {
            let seq = self.next_req_seq;
            self.next_req_seq += 1u64;
            status = session.commit_preedit(
                self.active_session_id,
                session.doc_rev,
                seq,
                string.as_bytes(self.pending_commit^)
            );
        }

        // 3. Preedit update (or clear preedit if empty string delivered without commit).
        let ok_after_commit = status match { zui_host.EditStatus.Accepted => { true } _ => { false } };
        if ok_after_commit && self.pending_has_preedit {
            let pbytes = string.as_bytes(self.pending_preedit^);
            let seq = self.next_req_seq;
            self.next_req_seq += 1u64;
            if pbytes.len() == 0 && session.preedit_active {
                status = session.cancel_preedit(self.active_session_id, seq);
            } else if pbytes.len() > 0 {
                let cursor = zui_abi.i64_clamp(self.pending_preedit_cursor, 0, pbytes.len());
                status = session.set_preedit(
                    self.active_session_id,
                    session.doc_rev,
                    seq,
                    pbytes,
                    cursor
                );
            }
        }

        let _ = session.end_batch(self.active_session_id);
        self.clear_pending();
        return status;
    }

    pub fn sync_cursor_rectangle(
        self~,
        session: zui_host.TextSession^,
        expected_env_rev: u64
    ) -> zui_host.CaretGeometryResult {
        let res = session.query_caret_geometry(self.active_session_id, expected_env_rev);
        res.status match {
            zui_host.GeometryStatus.Valid => {
                self.last_cursor_rect = res.rect;
                self.cursor_rect_valid = true;
            }
            _ => {
                self.cursor_rect_valid = false;
            }
        };
        return res;
    }
}

// --- wl_shm Software Presenter (WL_SHM_FORMAT_ARGB8888 / BGRA8888 double-buffered) ---

pub fn wl_shm_format_argb8888() -> u32 { return 0u32; }

pub struct WlShmFramePacket {
    pub surface: zui_abi.SurfaceId,
    pub buffer_slot: i32,
    pub format: u32,
    pub width: i64,
    pub height: i64,
    pub stride: i64,
    pub scale: f64,
    pub damage_rect: zui_abi.RectI,
    pub frame_seq: u64,
    pub checksum_u64: u64,
    pub bgra_bytes: Vec<u8>,
}

pub struct WlShmPresenter {
    pub active_slot: i32,
    pub next_frame_seq: u64,
    pub presented_frames: i64,
}

impl WlShmPresenter {
    pub fn new() -> WlShmPresenter {
        return WlShmPresenter {
            active_slot: 0,
            next_frame_seq: 1u64,
            presented_frames: 0,
        };
    }

    pub fn present_software_surface(
        self~,
        driver: zui_host.HostDriver~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> Option<WlShmFramePacket> {
        if !driver.surface_attached || !driver.surface.eq(surf.surface_id) {
            return Option.<WlShmFramePacket>.None();
        }
        let full = zui_abi.RectI.new(0, 0, surf.width, surf.height);
        let eff_damage = if damage.is_empty() { full } else { damage.intersect(full) };
        let bgra = surf.to_bgra8();
        let checksum = surf.checksum_u64();
        let slot = self.active_slot;
        self.active_slot = if slot == 0 { 1 } else { 0 };
        let seq = self.next_frame_seq;
        self.next_frame_seq += 1u64;
        self.presented_frames += 1;
        driver.mark_frame_presented();

        return Option.<WlShmFramePacket>.Some(WlShmFramePacket {
            surface: surf.surface_id,
            buffer_slot: slot,
            format: wl_shm_format_argb8888(),
            width: surf.width,
            height: surf.height,
            stride: surf.width * 4,
            scale: surf.scale,
            damage_rect: eff_damage,
            frame_seq: seq,
            checksum_u64: checksum,
            bgra_bytes: bgra,
        });
    }
}

// --- WaylandHost aggregate wrapping HostDriver + all Wayland protocol bridges ---

pub struct WaylandHost {
    pub driver: zui_host.HostDriver,
    pub probe: LinuxRuntimeProbe,
    pub headless_fallback: bool,
    pub preferred_scale_120: u32,
    pub surface_reconfigure_count: i64,
    pub clipboard: WaylandClipboardBridge,
    pub text_input: WaylandTextInputBridge,
    pub shm: WlShmPresenter,
}

impl WaylandHost {
    // Auto-selects desktop_wayland() when compositor is connected, else graceful headless fallback.
    pub fn new(root_id: u64, width: f64, height: f64, scale: f64, probe: LinuxRuntimeProbe) -> WaylandHost {
        let is_headless = !probe.wayland_connected;
        let caps = if is_headless {
            zui_abi.HostCapabilities.headless()
        } else {
            zui_abi.HostCapabilities.desktop_wayland()
        };
        let s120 = u32(zui_abi.i64_max(1, i64(zui_abi.f64_round(scale * 120.0))));
        return WaylandHost {
            driver: zui_host.HostDriver.new_with_caps(root_id, width, height, scale, caps),
            probe: probe,
            headless_fallback: is_headless,
            preferred_scale_120: s120,
            surface_reconfigure_count: 0,
            clipboard: WaylandClipboardBridge.new(),
            text_input: WaylandTextInputBridge.new(),
            shm: WlShmPresenter.new(),
        };
    }

    // Explicit desktop_wayland() host for Wayland protocol driving & deterministic CI tests.
    pub fn new_desktop_wayland(root_id: u64, width: f64, height: f64, scale: f64, probe: LinuxRuntimeProbe) -> WaylandHost {
        let caps = zui_abi.HostCapabilities.desktop_wayland();
        let is_headless = !probe.wayland_connected;
        let s120 = u32(zui_abi.i64_max(1, i64(zui_abi.f64_round(scale * 120.0))));
        return WaylandHost {
            driver: zui_host.HostDriver.new_with_caps(root_id, width, height, scale, caps),
            probe: probe,
            headless_fallback: is_headless,
            preferred_scale_120: s120,
            surface_reconfigure_count: 0,
            clipboard: WaylandClipboardBridge.new(),
            text_input: WaylandTextInputBridge.new(),
            shm: WlShmPresenter.new(),
        };
    }

    // GM Rule #1: Open popup via parent-relative PopupAnchor -> xdg_positioner spec.
    pub fn open_xdg_popup(
        self~,
        popup_id: u64,
        owner: zui_abi.BindingId,
        anchor: zui_abi.PopupAnchor,
        desired_size: zui_abi.SizeF
    ) -> XdgPositionerSpec {
        let _ = self.driver.open_popup(popup_id, owner, anchor, desired_size);
        return lower_popup_anchor_to_xdg_positioner(popup_id, anchor, desired_size);
    }

    // Compositor xdg_popup.configure(x, y, width, height) callback (parent-surface relative).
    pub fn on_xdg_popup_configure(
        self~,
        popup_id: u64,
        x: i32,
        y: i32,
        width: i32,
        height: i32
    ) -> bool {
        let ps = self.driver.popups.as_mut_slice();
        var i: i64 = 0;
        while i < ps.len() {
            if ps[i].popup_id == popup_id && ps[i].active {
                ps[i].resolved_rect = zui_abi.RectF.new(f64(x), f64(y), f64(width), f64(height));
                self.driver.dirty_paint = true;
                self.driver.pending_wake = true;
                return true;
            }
            i += 1;
        }
        return false;
    }

    pub fn popup_resolved_rect(self^, popup_id: u64) -> Option<zui_abi.RectF> {
        let ps = self.driver.popups.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            if ps[i].popup_id == popup_id && ps[i].active {
                return Option.<zui_abi.RectF>.Some(ps[i].resolved_rect);
            }
            i += 1;
        }
        return Option.<zui_abi.RectF>.None();
    }

    // GM Rule #4: wp-fractional-scale-v1 preferred_scale event (1/120 units).
    pub fn on_fractional_scale_preferred(self~, preferred_scale_120: u32) -> f64 {
        let scale = fractional_scale_from_v1(preferred_scale_120);
        self.preferred_scale_120 = preferred_scale_120;
        self.driver.env.scale = scale;
        self.driver.env.rev += 1u64;
        self.driver.dirty_layout = true;
        self.driver.dirty_paint = true;
        self.driver.pending_wake = true;
        self.surface_reconfigure_count += 1;
        return scale;
    }

    pub fn on_xdg_toplevel_configure(self~, width: f64, height: f64) {
        self.driver.env.viewport = zui_abi.RectF.new(0.0, 0.0, width, height);
        self.driver.env.rev += 1u64;
        self.driver.dirty_layout = true;
        self.driver.dirty_paint = true;
        self.driver.pending_wake = true;
        self.surface_reconfigure_count += 1;
    }

    // HostView swap revokes old text input and pending clipboard offers cleanly (§6.5).
    pub fn swap_host_view(self~, session: zui_host.TextSession~) -> zui_abi.HostViewId {
        let next_view = self.driver.swap_host_view();
        self.clipboard.revoke_all();
        self.text_input.leave(session);
        return next_view;
    }

    pub fn present_software(
        self~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> Option<WlShmFramePacket> {
        return self.shm.present_software_surface(self.driver~, surf, damage);
    }
}

// ============================================================================
// Part 3: AT-SPI Accessibility Bridge (§5.7)
// ============================================================================

// Standard AT-SPI2 AtspiRole numeric constants.
pub fn atspi_role_canvas() -> u32 { return 6u32; }
pub fn atspi_role_check_box() -> u32 { return 7u32; }
pub fn atspi_role_frame() -> u32 { return 23u32; }
pub fn atspi_role_list() -> u32 { return 31u32; }
pub fn atspi_role_list_item() -> u32 { return 32u32; }
pub fn atspi_role_page_tab() -> u32 { return 37u32; }
pub fn atspi_role_page_tab_list() -> u32 { return 38u32; }
pub fn atspi_role_panel() -> u32 { return 39u32; }
pub fn atspi_role_popup_menu() -> u32 { return 41u32; }
pub fn atspi_role_push_button() -> u32 { return 43u32; }
pub fn atspi_role_split_pane() -> u32 { return 53u32; }
pub fn atspi_role_status_bar() -> u32 { return 54u32; }
pub fn atspi_role_text() -> u32 { return 61u32; }

pub fn map_role_to_atspi(role: zui_host.SemanticsRole) -> u32 {
    role match {
        zui_host.SemanticsRole.Root => { return atspi_role_frame(); }
        zui_host.SemanticsRole.Panel => { return atspi_role_panel(); }
        zui_host.SemanticsRole.Button => { return atspi_role_push_button(); }
        zui_host.SemanticsRole.TextInput => { return atspi_role_text(); }
        zui_host.SemanticsRole.Checkbox => { return atspi_role_check_box(); }
        zui_host.SemanticsRole.List => { return atspi_role_list(); }
        zui_host.SemanticsRole.ListItem => { return atspi_role_list_item(); }
        zui_host.SemanticsRole.TabList => { return atspi_role_page_tab_list(); }
        zui_host.SemanticsRole.Tab => { return atspi_role_page_tab(); }
        zui_host.SemanticsRole.SplitPane => { return atspi_role_split_pane(); }
        zui_host.SemanticsRole.Popup => { return atspi_role_popup_menu(); }
        zui_host.SemanticsRole.Status => { return atspi_role_status_bar(); }
        zui_host.SemanticsRole.Canvas => { return atspi_role_canvas(); }
    };
}

pub fn build_atspi_object_path(node_id: u64) -> string.String {
    var out = string.empty();
    string.append(out~, "/org/a11y/atspi/accessible/", 256) match { .ok(_) => {} .err(_) => {} };
    let dec = std_int.format_u64(node_id);
    var num_bytes: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < dec.len {
        num_bytes.push(dec.bytes[i]);
        i += 1;
    }
    string.append(out~, num_bytes.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };
    return out;
}

pub enum AtSpiActionKind {
    DoAction,
    GrabFocus,
    SetText,
    Cancel,
}

pub struct AtSpiAccessibleNode {
    pub node_id: u64,
    pub parent_id: u64,
    pub binding: zui_abi.BindingId,
    pub object_path: string.String,
    pub atspi_role: u32,
    pub name: string.String,
    pub value: string.String,
    pub focused: bool,
    pub enabled: bool,
    pub has_bounds: bool,
    pub bounds: zui_abi.RectF,
    pub action_mask: u32,
}

pub struct AtSpiBridge {
    pub root: zui_abi.RootId,
    pub tree_gen: u64,
    pub rev: u64,
    pub focused_node_id: u64,
    pub nodes: Vec<AtSpiAccessibleNode>,
}

impl AtSpiBridge {
    pub fn new(root: zui_abi.RootId) -> AtSpiBridge {
        return AtSpiBridge {
            root: root,
            tree_gen: 0u64,
            rev: 0u64,
            focused_node_id: 0u64,
            nodes: Vec.new(),
        };
    }

    pub fn sync_from_tree(
        self~,
        tree: zui_host.SemanticsTree^,
        summary: zui_host.SemanticsUpdateSummary
    ) {
        self.root = summary.root;
        self.tree_gen = summary.tree_gen;
        self.rev = summary.next_rev;
        self.focused_node_id = summary.focused_node_id;
        self.nodes.clear();

        let ns = tree.nodes.as_slice();
        var i: i64 = 0;
        while i < ns.len() {
            let n = ns[i]^;
            var name_copy = string.empty();
            string.append(name_copy~, string.as_bytes(n.name^), 65536) match { .ok(_) => {} .err(_) => {} };
            var val_copy = string.empty();
            string.append(val_copy~, string.as_bytes(n.value^), 65536) match { .ok(_) => {} .err(_) => {} };

            self.nodes.push(AtSpiAccessibleNode {
                node_id: n.node_id,
                parent_id: n.parent_id,
                binding: n.binding,
                object_path: build_atspi_object_path(n.node_id),
                atspi_role: map_role_to_atspi(n.role),
                name: name_copy,
                value: val_copy,
                focused: n.flags.focused,
                enabled: n.flags.enabled,
                has_bounds: n.has_bounds,
                bounds: n.bounds,
                action_mask: n.action_mask,
            });
            i += 1;
        }
    }

    pub fn node_count(self^) -> i64 { return self.nodes.len(); }

    pub fn find_node_index(self^, node_id: u64) -> i64 {
        let ns = self.nodes.as_slice();
        var i: i64 = 0;
        while i < ns.len() {
            if ns[i].node_id == node_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Translate incoming AT-SPI action (DoAction/GrabFocus/SetText/Cancel) into
    // zui_host.SemanticsActionRequest with BindingId + tree_gen liveness verification.
    pub fn dispatch_atspi_action(
        self^,
        tree: zui_host.SemanticsTree^,
        node_id: u64,
        binding: zui_abi.BindingId,
        action: AtSpiActionKind
    ) -> zui_host.SemanticsActionOutcome {
        let bit = action match {
            AtSpiActionKind.DoAction => { zui_host.act_click() }
            AtSpiActionKind.GrabFocus => { zui_host.act_focus() }
            AtSpiActionKind.SetText => { zui_host.act_set_value() }
            AtSpiActionKind.Cancel => { zui_host.act_cancel() }
        };
        let req = zui_host.SemanticsActionRequest {
            root: self.root,
            tree_gen: self.tree_gen,
            node_id: node_id,
            binding: binding,
            action_bit: bit,
            item_key: zui_abi.ItemKey.invalid(),
        };
        return tree.validate_action(req);
    }
}

// ============================================================================
// Part 4: Vulkan `zgfx` Backend (`VulkanBackend`, v0.6.2 §5.4 & §6.5)
// ============================================================================

// Exact Vulkan specification numeric constants.
pub fn vk_attachment_load_op_load() -> u32 { return 0u32; }
pub fn vk_attachment_load_op_clear() -> u32 { return 1u32; }
pub fn vk_attachment_load_op_dont_care() -> u32 { return 2u32; }

pub fn vk_attachment_store_op_store() -> u32 { return 0u32; }
pub fn vk_attachment_store_op_dont_care() -> u32 { return 1u32; }

pub fn vk_image_usage_sampled_bit() -> u32 { return 4u32; }
pub fn vk_image_usage_color_attachment_bit() -> u32 { return 16u32; }
pub fn vk_image_usage_depth_stencil_attachment_bit() -> u32 { return 32u32; }
pub fn vk_image_usage_transient_attachment_bit() -> u32 { return 64u32; }

pub fn vk_success() -> i32 { return 0; }
pub fn vk_error_device_lost() -> i32 { return -4; }
pub fn vk_error_out_of_date_khr() -> i32 { return -1000001004; }

pub fn map_load_op_to_vk(op: zui_gfx.AttachmentLoadOp) -> u32 {
    op match {
        zui_gfx.AttachmentLoadOp.Load => { return vk_attachment_load_op_load(); }
        zui_gfx.AttachmentLoadOp.Clear => { return vk_attachment_load_op_clear(); }
        zui_gfx.AttachmentLoadOp.DiscardPrevious => { return vk_attachment_load_op_dont_care(); }
    };
}

pub fn map_store_op_to_vk(op: zui_gfx.AttachmentStoreOp) -> u32 {
    op match {
        zui_gfx.AttachmentStoreOp.Store => { return vk_attachment_store_op_store(); }
        zui_gfx.AttachmentStoreOp.Discard => { return vk_attachment_store_op_dont_care(); }
    };
}

pub struct VkAttachmentDescription {
    pub target_id: u64,
    pub format: zui_gfx.PixelFormat,
    pub sample_count: u8,
    pub load_op: u32,
    pub store_op: u32,
    pub stencil_load_op: u32,
    pub stencil_store_op: u32,
    pub image_usage_flags: u32,
    pub resolve_target_id: Option<u64>,
    pub is_transient: bool,
}

pub struct VkRenderPassRecord {
    pub pass_id: u64,
    pub kind: zui_gfx.PassKind,
    pub is_borrowed: bool,
    pub allows_transient_memory: bool,
    pub color_attachments: Vec<VkAttachmentDescription>,
    pub depth_stencil: Option<VkAttachmentDescription>,
}

pub struct VkCompiledPlan {
    pub passes: Vec<VkRenderPassRecord>,
    pub barrier_count: i64,
}

pub enum VkResultAction {
    Continue,
    SurfaceRecreated(zui_abi.SurfaceId),
    DeviceLostRetired(i64),
}

fn lower_vk_attachment(att: zui_gfx.AttachmentAccess, is_depth_stencil: bool) -> VkAttachmentDescription {
    let load_vk = map_load_op_to_vk(att.load_op);
    let store_vk = map_store_op_to_vk(att.store_op);
    let is_transient = zui_gfx.store_op_eq(att.store_op, zui_gfx.AttachmentStoreOp.Discard)
        && !att.has_subsequent_reader;

    var usage = if is_depth_stencil {
        vk_image_usage_depth_stencil_attachment_bit()
    } else {
        vk_image_usage_color_attachment_bit()
    };
    if is_transient {
        usage = usage | vk_image_usage_transient_attachment_bit();
    } else if att.has_subsequent_reader {
        usage = usage | vk_image_usage_sampled_bit();
    }

    let resolve_id = att.resolve match {
        zui_gfx.ResolveAction.None() => { Option.<u64>.None() }
        zui_gfx.ResolveAction.ResolveToTarget(tid) => { Option.<u64>.Some(tid) }
    };

    let st_load = if is_depth_stencil { load_vk } else { vk_attachment_load_op_dont_care() };
    let st_store = if is_depth_stencil { store_vk } else { vk_attachment_store_op_dont_care() };

    return VkAttachmentDescription {
        target_id: att.target_id,
        format: att.format,
        sample_count: att.sample_count,
        load_op: load_vk,
        store_op: store_vk,
        stencil_load_op: st_load,
        stencil_store_op: st_store,
        image_usage_flags: usage,
        resolve_target_id: resolve_id,
        is_transient: is_transient,
    };
}

pub struct VulkanBackend {
    pub lib_loaded: bool,
    pub api_version: u32,
    pub device_state: zui_gfx.DeviceState,
    pub compiled_pass_count: i64,
    pub device_lost_events: i64,
    pub out_of_date_events: i64,
}

impl VulkanBackend {
    pub fn new(device: zui_abi.DeviceId, probe: LinuxRuntimeProbe^) -> VulkanBackend {
        return VulkanBackend {
            lib_loaded: probe.vulkan_lib_loaded,
            api_version: probe.vulkan_api_version,
            device_state: zui_gfx.DeviceState.new(device),
            compiled_pass_count: 0,
            device_lost_events: 0,
            out_of_date_events: 0,
        };
    }

    // Validate RenderPlan first, lower to Vulkan, and emit VkAttachmentDescriptions
    // preserving HUD LOAD, transient MSAA/stencil DONT_CARE + TRANSIENT_ATTACHMENT_BIT, and resolves.
    pub fn compile_render_plan(
        self~,
        plan: zui_gfx.RenderPlan^
    ) -> VkCompiledPlan!zui_gfx.PlanValidationError {
        plan.validate()!;
        let lowered = plan.lower_for_backend(zui_gfx.TargetBackend.Vulkan);
        var vk_passes: Vec<VkRenderPassRecord> = Vec.new();
        let ps = lowered.passes.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            let p = ps[i]^;
            var cols: Vec<VkAttachmentDescription> = Vec.new();
            let ca = p.desc.color_attachments.as_slice();
            var c: i64 = 0;
            while c < ca.len() {
                cols.push(lower_vk_attachment(ca[c], false));
                c += 1;
            }
            let ds_vk = p.desc.depth_stencil match {
                Option.None() => { Option.<VkAttachmentDescription>.None() }
                Option.Some(ds) => { Option.<VkAttachmentDescription>.Some(lower_vk_attachment(ds, true)) }
            };
            vk_passes.push(VkRenderPassRecord {
                pass_id: p.desc.pass_id,
                kind: p.desc.kind,
                is_borrowed: p.is_borrowed_host_pass,
                allows_transient_memory: p.allows_transient_memory,
                color_attachments: cols,
                depth_stencil: ds_vk,
            });
            i += 1;
        }
        self.compiled_pass_count += vk_passes.len();
        return VkCompiledPlan {
            passes: vk_passes,
            barrier_count: lowered.dependency_count(),
        };
    }

    // Map Vulkan runtime status codes to ZUI §6.5 lifecycle transitions:
    // - VK_ERROR_DEVICE_LOST (-4) -> immediate DeviceState.on_device_lost + driver.on_device_lost
    // - VK_ERROR_OUT_OF_DATE_KHR (-1000001004) -> detach_surface + attach fresh SurfaceId generation
    pub fn handle_vk_result(
        self~,
        driver: zui_host.HostDriver~,
        vk_result: i32,
        width: f64,
        height: f64,
        scale: f64
    ) -> VkResultAction {
        if vk_result == vk_error_device_lost() {
            self.device_lost_events += 1;
            let retired = self.device_state.on_device_lost(self.device_state.device);
            driver.on_device_lost();
            return VkResultAction.DeviceLostRetired(retired);
        }
        if vk_result == vk_error_out_of_date_khr() {
            self.out_of_date_events += 1;
            let old_surf = driver.surface;
            let _ = self.device_state.detach_surface(old_surf);
            driver.detach_surface();
            let new_surf = driver.attach_surface(width, height, scale);
            self.device_state.attach_surface(new_surf);
            return VkResultAction.SurfaceRecreated(new_surf);
        }
        return VkResultAction.Continue;
    }
}
