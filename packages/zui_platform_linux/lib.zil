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
import zui_text;
import std.env as env;
import std.fs as fs;
import std.int as std_int;
import std.string as string;
import std.utf8 as utf8;

extern "C" fn dlopen(filename: u8^&, flags: i32) -> c_handle;
extern "C" fn dlsym(handle: c_handle, symbol: u8^&) -> c_handle;
extern "C" fn dlclose(handle: c_handle) -> i32;
extern "C" fn malloc(size: usize) -> c_handle;
extern "C" fn free(ptr: c_handle);
extern "C" fn memcpy(dst: c_handle, src: u8^&, n: usize) -> c_handle;
extern "C" fn poll(fds: u8~&, nfds: u64, timeout: i32) -> i32;
extern "C" fn clock_gettime(clk_id: i32, tp: i64~&) -> i32;
extern "C" fn socket(domain: i32, sock_type: i32, protocol: i32) -> i32;
extern "C" fn socketpair(domain: i32, sock_type: i32, protocol: i32, sv: i32~&) -> i32;
extern "C" fn connect(sockfd: i32, addr: u8^&, addrlen: u32) -> i32;
extern "C" fn bind(sockfd: i32, addr: u8^&, addrlen: u32) -> i32;
extern "C" fn listen(sockfd: i32, backlog: i32) -> i32;
extern "C" fn unlink(pathname: u8^&) -> i32;
extern "C" fn close(fd: i32) -> i32;
extern "C" fn sendmsg(sockfd: i32, msg: u64^&, flags: i32) -> i64;
extern "C" fn recvmsg(sockfd: i32, msg: u64~&, flags: i32) -> i64;
extern "C" fn pipe2(fds: i32~&, flags: i32) -> i32;
extern "C" fn read(fd: i32, buf: u8~&, count: usize) -> i64;
extern "C" fn write(fd: i32, buf: u8^&, count: usize) -> i64;
extern "C" fn accept4(sockfd: i32, addr: c_handle, addrlen: c_handle, flags: i32) -> i32;
extern "C" fn geteuid() -> u32;
extern "C" fn mkdtemp(template: u8~&) -> c_handle;
extern "C" fn rmdir(pathname: u8^&) -> i32;
extern "C" fn memfd_create(name: u8^&, flags: u32) -> i32;
extern "C" fn ftruncate(fd: i32, length: i64) -> i32;
extern "C" fn mmap(addr: c_handle, length: usize, prot: i32, flags: i32, fd: i32, offset: i64) -> u64;
extern "C" fn munmap(addr: u64, length: usize) -> i32;

pub fn package_version() -> u32 {
    return 602u32;
}

// Real Linux kernel monotonic clock via libc clock_gettime(CLOCK_MONOTONIC = 1).
// Returns nanoseconds from struct timespec { tv_sec: i64, tv_nsec: i64 }.
pub fn monotonic_now_ns() -> u64 {
    var ts: [i64; 2] = [0, 0];
    var rc: i32 = -1;
    trust {
        rc = clock_gettime(1, ts[0].~&);
    }
    if rc != 0 || ts[0] < 0 || ts[1] < 0 {
        return 0u64;
    }
    return u64(ts[0]) *% 1000000000u64 +% u64(ts[1]);
}

// ============================================================================
// Part 1: Dynamic Linux System Probing (libwayland-client, libX11, libvulkan, Fonts)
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

pub struct X11RuntimeProbe {
    pub x11_lib_loaded: bool,
    pub x11_display_env_set: bool,
    pub x11_display_available: bool,
    pub default_depth: i32,
}

pub fn probe_x11_runtime() -> X11RuntimeProbe {
    let disp_env_set = env.get("DISPLAY") match {
        Option.Some(v) => { v.len() > 0 }
        Option.None() => { false }
    };

    let lib_name = "libX11.so.6\0";
    var handle = c_null();
    trust { handle = dlopen(lib_name[0].^&, 1); }
    if handle == c_null() {
        return X11RuntimeProbe {
            x11_lib_loaded: false,
            x11_display_env_set: disp_env_set,
            x11_display_available: false,
            default_depth: 0,
        };
    }

    let sym_open_name = "XOpenDisplay\0";
    let sym_close_name = "XCloseDisplay\0";
    let sym_screen_name = "XDefaultScreen\0";
    let sym_depth_name = "XDefaultDepth\0";
    var p_open = c_null();
    var p_close = c_null();
    var p_screen = c_null();
    var p_depth = c_null();
    trust {
        p_open = dlsym(handle, sym_open_name[0].^&);
        p_close = dlsym(handle, sym_close_name[0].^&);
        p_screen = dlsym(handle, sym_screen_name[0].^&);
        p_depth = dlsym(handle, sym_depth_name[0].^&);
    }

    var available = false;
    var depth: i32 = 0;
    if disp_env_set && p_open != c_null() && p_close != c_null() {
        let dpy = call_x_open_display(p_open, c_null());
        if dpy != c_null() {
            available = true;
            if p_screen != c_null() && p_depth != c_null() {
                let scr = call_x_default_screen(p_screen, dpy);
                depth = call_x_default_depth(p_depth, dpy, scr);
            }
            let _ = call_x_close_display(p_close, dpy);
        }
    }

    trust { let _ = dlclose(handle); }
    return X11RuntimeProbe {
        x11_lib_loaded: true,
        x11_display_env_set: disp_env_set,
        x11_display_available: available,
        default_depth: depth,
    };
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
    pub x11_lib_loaded: bool,
    pub x11_display_available: bool,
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

    let x11_probe = probe_x11_runtime();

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
        x11_lib_loaded: x11_probe.x11_lib_loaded,
        x11_display_available: x11_probe.x11_display_available,
        vulkan_lib_loaded: vk_loaded,
        vulkan_api_version: vk_ver,
        font_count: font_count,
        font_paths: font_paths,
    };
}

// ============================================================================
// Part 1b: Real `libwayland-client.so.0` Live Client Seam (`WaylandLiveClient`)
// ============================================================================

fn linux_make_cstr(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(s.len() + 1);
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
}

fn linux_dlopen(name: [u8]^) -> c_handle {
    let cs = linux_make_cstr(name);
    let sl = cs.as_slice();
    // RTLD_LAZY = 1
    trust { return dlopen(sl[0].^&, 1); }
}

fn linux_dlsym(lib: c_handle, name: [u8]^) -> c_handle {
    if lib == c_null() { return c_null(); }
    let cs = linux_make_cstr(name);
    let sl = cs.as_slice();
    trust { return dlsym(lib, sl[0].^&); }
}

fn call_wl_display_connect_cstr(sym: c_handle, name_cstr: [u8]^) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(u8^&) -> c_handle>()).*;
        return f(name_cstr[0].^&);
    }
}

fn call_wl_display_i32(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

pub struct WaylandClientSymbolsProbe {
    pub lib_loaded: bool,
    pub has_connect: bool,
    pub has_get_fd: bool,
    pub has_dispatch_pending: bool,
    pub has_flush: bool,
    pub has_roundtrip: bool,
    pub has_disconnect: bool,
    pub has_proxy_marshal_flags: bool,
}

impl WaylandClientSymbolsProbe {
    pub fn all_present(self^) -> bool {
        return self.lib_loaded
            && self.has_connect
            && self.has_get_fd
            && self.has_dispatch_pending
            && self.has_flush
            && self.has_roundtrip
            && self.has_disconnect
            && self.has_proxy_marshal_flags;
    }
}

pub struct WaylandLiveClient {
    wl_dl: c_handle,
    display: c_handle,
    pub connected: bool,
    pub display_fd: i32,
    sym_wl_display_connect: c_handle,
    sym_wl_display_get_fd: c_handle,
    sym_wl_display_dispatch_pending: c_handle,
    sym_wl_display_flush: c_handle,
    sym_wl_display_roundtrip: c_handle,
    sym_wl_display_disconnect: c_handle,
    sym_wl_proxy_marshal_flags: c_handle,
}

impl WaylandLiveClient {
    // Probes whether all required live Wayland client C ABI symbols resolve in `libwayland-client.so.0`.
    pub fn probe_symbols() -> WaylandClientSymbolsProbe {
        let wl_dl = linux_dlopen("libwayland-client.so.0");
        if wl_dl == c_null() {
            return WaylandClientSymbolsProbe {
                lib_loaded: false,
                has_connect: false,
                has_get_fd: false,
                has_dispatch_pending: false,
                has_flush: false,
                has_roundtrip: false,
                has_disconnect: false,
                has_proxy_marshal_flags: false,
            };
        }
        let has_connect = linux_dlsym(wl_dl, "wl_display_connect") != c_null();
        let has_get_fd = linux_dlsym(wl_dl, "wl_display_get_fd") != c_null();
        let has_dispatch_pending = linux_dlsym(wl_dl, "wl_display_dispatch_pending") != c_null();
        let has_flush = linux_dlsym(wl_dl, "wl_display_flush") != c_null();
        let has_roundtrip = linux_dlsym(wl_dl, "wl_display_roundtrip") != c_null();
        let has_disconnect = linux_dlsym(wl_dl, "wl_display_disconnect") != c_null();
        let has_proxy_marshal_flags = linux_dlsym(wl_dl, "wl_proxy_marshal_flags") != c_null();
        trust { let _ = dlclose(wl_dl); }
        return WaylandClientSymbolsProbe {
            lib_loaded: true,
            has_connect: has_connect,
            has_get_fd: has_get_fd,
            has_dispatch_pending: has_dispatch_pending,
            has_flush: has_flush,
            has_roundtrip: has_roundtrip,
            has_disconnect: has_disconnect,
            has_proxy_marshal_flags: has_proxy_marshal_flags,
        };
    }

    // Connects to the default Wayland compositor (`WAYLAND_DISPLAY`).
    // Returns Option.None() cleanly when `WAYLAND_DISPLAY` is absent or the compositor is unreachable.
    pub fn connect_default() -> Option<WaylandLiveClient> {
        let wl_env_set = env.get("WAYLAND_DISPLAY") match {
            Option.Some(v) => { v.len() > 0 }
            Option.None() => { false }
        };
        if !wl_env_set {
            return Option.<WaylandLiveClient>.None();
        }
        return WaylandLiveClient.connect_internal("", true);
    }

    // Connects to an explicit Wayland socket name (or `WAYLAND_DISPLAY` if empty).
    pub fn connect(name_utf8: [u8]^) -> Option<WaylandLiveClient> {
        if name_utf8.len() == 0 {
            return WaylandLiveClient.connect_default();
        }
        return WaylandLiveClient.connect_internal(name_utf8, false);
    }

    fn connect_internal(name_utf8: [u8]^, use_default: bool) -> Option<WaylandLiveClient> {
        let wl_dl = linux_dlopen("libwayland-client.so.0");
        if wl_dl == c_null() {
            return Option.<WaylandLiveClient>.None();
        }
        let sym_connect = linux_dlsym(wl_dl, "wl_display_connect");
        let sym_get_fd = linux_dlsym(wl_dl, "wl_display_get_fd");
        let sym_dispatch_pending = linux_dlsym(wl_dl, "wl_display_dispatch_pending");
        let sym_flush = linux_dlsym(wl_dl, "wl_display_flush");
        let sym_roundtrip = linux_dlsym(wl_dl, "wl_display_roundtrip");
        let sym_disconnect = linux_dlsym(wl_dl, "wl_display_disconnect");
        let sym_proxy_marshal_flags = linux_dlsym(wl_dl, "wl_proxy_marshal_flags");

        if sym_connect == c_null()
            || sym_get_fd == c_null()
            || sym_dispatch_pending == c_null()
            || sym_flush == c_null()
            || sym_roundtrip == c_null()
            || sym_disconnect == c_null()
            || sym_proxy_marshal_flags == c_null()
        {
            trust { let _ = dlclose(wl_dl); }
            return Option.<WaylandLiveClient>.None();
        }

        let display = if use_default {
            call_wl_display_connect(sym_connect, c_null())
        } else {
            let name_cs = linux_make_cstr(name_utf8);
            call_wl_display_connect_cstr(sym_connect, name_cs.as_slice())
        };
        if display == c_null() {
            trust { let _ = dlclose(wl_dl); }
            return Option.<WaylandLiveClient>.None();
        }

        let fd = call_wl_display_i32(sym_get_fd, display);
        return Option.<WaylandLiveClient>.Some(WaylandLiveClient {
            wl_dl: wl_dl,
            display: display,
            connected: true,
            display_fd: fd,
            sym_wl_display_connect: sym_connect,
            sym_wl_display_get_fd: sym_get_fd,
            sym_wl_display_dispatch_pending: sym_dispatch_pending,
            sym_wl_display_flush: sym_flush,
            sym_wl_display_roundtrip: sym_roundtrip,
            sym_wl_display_disconnect: sym_disconnect,
            sym_wl_proxy_marshal_flags: sym_proxy_marshal_flags,
        });
    }

    pub fn is_connected(self^) -> bool {
        return self.connected && self.display != c_null();
    }

    pub fn has_proxy_marshal_flags(self^) -> bool {
        return self.sym_wl_proxy_marshal_flags != c_null();
    }

    pub fn fd(self^) -> i32 {
        if !self.connected || self.display == c_null() || self.sym_wl_display_get_fd == c_null() {
            return -1;
        }
        return call_wl_display_i32(self.sym_wl_display_get_fd, self.display);
    }

    pub fn roundtrip(self~) -> i32 {
        if !self.connected || self.display == c_null() || self.sym_wl_display_roundtrip == c_null() {
            return -1;
        }
        return call_wl_display_i32(self.sym_wl_display_roundtrip, self.display);
    }

    pub fn flush(self~) -> i32 {
        if !self.connected || self.display == c_null() || self.sym_wl_display_flush == c_null() {
            return -1;
        }
        return call_wl_display_i32(self.sym_wl_display_flush, self.display);
    }

    pub fn dispatch_pending(self~) -> i32 {
        if !self.connected || self.display == c_null() || self.sym_wl_display_dispatch_pending == c_null() {
            return -1;
        }
        return call_wl_display_i32(self.sym_wl_display_dispatch_pending, self.display);
    }

    // Idempotent teardown (safe to call explicitly and again from Drop).
    pub fn disconnect(self~) {
        if self.display != c_null() {
            if self.sym_wl_display_disconnect != c_null() {
                call_wl_display_disconnect(self.sym_wl_display_disconnect, self.display);
            }
            self.display = c_null();
        }
        if self.wl_dl != c_null() {
            trust { let _ = dlclose(self.wl_dl); }
            self.wl_dl = c_null();
        }
        self.connected = false;
        self.display_fd = -1;
    }
}

impl Drop for WaylandLiveClient {
    fn drop(self: Self~) {
        self.disconnect();
    }
}

// ============================================================================
// Part 1c: Linux Host Font Adapter (FreeType + HarfBuzz dlopen & Multi-Distro Fonts)
// ============================================================================

pub fn load_linux_font_libs() -> zui_text.NativeFontLibTable {
    let ft_dl = linux_dlopen("libfreetype.so.6");
    let hb_dl = linux_dlopen("libharfbuzz.so.0");
    let close_cs = linux_make_cstr("dlclose");
    let close_sl = close_cs.as_slice();
    var sym_close = c_null();
    // RTLD_DEFAULT == NULL on Linux glibc: resolves libc/libdl dlclose cleanly.
    trust { sym_close = dlsym(c_null(), close_sl[0].^&); }
    return zui_text.NativeFontLibTable {
        ft_dl: ft_dl,
        hb_dl: hb_dl,
        sym_close_lib: sym_close,
        sym_ft_init: linux_dlsym(ft_dl, "FT_Init_FreeType"),
        sym_ft_done: linux_dlsym(ft_dl, "FT_Done_FreeType"),
        sym_ft_new_face: linux_dlsym(ft_dl, "FT_New_Face"),
        sym_ft_done_face: linux_dlsym(ft_dl, "FT_Done_Face"),
        sym_ft_set_pixel_sizes: linux_dlsym(ft_dl, "FT_Set_Pixel_Sizes"),
        sym_ft_get_char_index: linux_dlsym(ft_dl, "FT_Get_Char_Index"),
        sym_ft_load_glyph: linux_dlsym(ft_dl, "FT_Load_Glyph"),
        sym_ft_get_kerning: linux_dlsym(ft_dl, "FT_Get_Kerning"),
        sym_hb_ft_font_create: linux_dlsym(hb_dl, "hb_ft_font_create_referenced"),
        sym_hb_font_destroy: linux_dlsym(hb_dl, "hb_font_destroy"),
        sym_hb_buf_create: linux_dlsym(hb_dl, "hb_buffer_create"),
        sym_hb_buf_destroy: linux_dlsym(hb_dl, "hb_buffer_destroy"),
        sym_hb_buf_add_utf8: linux_dlsym(hb_dl, "hb_buffer_add_utf8"),
        sym_hb_buf_guess: linux_dlsym(hb_dl, "hb_buffer_guess_segment_properties"),
        sym_hb_buf_set_dir: linux_dlsym(hb_dl, "hb_buffer_set_direction"),
        sym_hb_shape: linux_dlsym(hb_dl, "hb_shape"),
        sym_hb_get_infos: linux_dlsym(hb_dl, "hb_buffer_get_glyph_infos"),
        sym_hb_get_pos: linux_dlsym(hb_dl, "hb_buffer_get_glyph_positions"),
    };
}

fn push_existing_font_spec(
    out: Vec<zui_text.FontCandidateSpec>~,
    family: [u8]^,
    path: [u8]^,
    weight: u16,
    italic: bool
) -> bool {
    if path.len() == 0 {
        return false;
    }
    if !fs.exists(path) || fs.is_dir(path) {
        return false;
    }
    out.push(zui_text.FontCandidateSpec.new(family, path, weight, italic));
    return true;
}

fn discover_first_linux_latin_sans(out: Vec<zui_text.FontCandidateSpec>~) {
    if push_existing_font_spec(out, "DejaVu Sans", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans", "/usr/share/fonts/TTF/DejaVuSans.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans", "/usr/share/fonts/dejavu/DejaVuSans.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans", "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Sans", "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Sans", "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Sans", "/usr/share/fonts/liberation-sans/LiberationSans-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans", "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans", "/usr/share/fonts/noto/NotoSans-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "FreeSans", "/usr/share/fonts/truetype/freefont/FreeSans.ttf", 400u16, false) { return; }
    let _ = push_existing_font_spec(out, "FreeSans", "/usr/share/fonts/gnu-free/FreeSans.ttf", 400u16, false);
}

fn discover_first_linux_cjk_regular(out: Vec<zui_text.FontCandidateSpec>~) {
    if push_existing_font_spec(out, "WenQuanYi Zen Hei", "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "WenQuanYi Zen Hei", "/usr/share/fonts/wqy-zenhei/wqy-zenhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "WenQuanYi Zen Hei", "/usr/share/fonts/wenquanyi/wqy-zenhei/wqy-zenhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "WenQuanYi Micro Hei", "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "WenQuanYi Micro Hei", "/usr/share/fonts/wqy-microhei/wqy-microhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "WenQuanYi Micro Hei", "/usr/share/fonts/wenquanyi/wqy-microhei/wqy-microhei.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK SC", "/usr/share/fonts/opentype/noto/NotoSansCJKsc-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK SC", "/usr/share/fonts/noto-cjk/NotoSansCJKsc-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Source Han Sans SC", "/usr/share/fonts/opentype/adobe-source-han-sans/SourceHanSansSC-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Source Han Sans SC", "/usr/share/fonts/adobe-source-han-sans/SourceHanSansSC-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Source Han Sans CN", "/usr/share/fonts/adobe-source-han-sans/SourceHanSansCN-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Source Han Sans SC", "/usr/share/fonts/OTF/SourceHanSansSC-Regular.otf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Droid Sans Fallback", "/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Droid Sans Fallback", "/usr/share/fonts/truetype/droid/DroidSansFallback.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Droid Sans Fallback", "/usr/share/fonts/droid/DroidSansFallbackFull.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "AR PL UMing", "/usr/share/fonts/truetype/arphic/uming.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "AR PL UKai", "/usr/share/fonts/truetype/arphic/ukai.ttc", 400u16, false) { return; }
    if push_existing_font_spec(out, "GNU Unifont", "/usr/share/fonts/opentype/unifont/unifont.otf", 400u16, false) { return; }
    let _ = push_existing_font_spec(out, "GNU Unifont", "/usr/share/fonts/truetype/unifont/unifont.ttf", 400u16, false);
}

fn discover_first_linux_cjk_bold(out: Vec<zui_text.FontCandidateSpec>~) {
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", 700u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc", 700u16, false) { return; }
    let _ = push_existing_font_spec(out, "Noto Sans CJK", "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Bold.ttc", 700u16, false);
}

fn discover_first_linux_mono(out: Vec<zui_text.FontCandidateSpec>~) {
    if push_existing_font_spec(out, "DejaVu Sans Mono", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans Mono", "/usr/share/fonts/TTF/DejaVuSansMono.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans Mono", "/usr/share/fonts/dejavu/DejaVuSansMono.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "DejaVu Sans Mono", "/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Mono", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Mono", "/usr/share/fonts/truetype/liberation2/LiberationMono-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Liberation Mono", "/usr/share/fonts/liberation-mono/LiberationMono-Regular.ttf", 400u16, false) { return; }
    if push_existing_font_spec(out, "Noto Sans Mono", "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf", 400u16, false) { return; }
    let _ = push_existing_font_spec(out, "FreeMono", "/usr/share/fonts/truetype/freefont/FreeMono.ttf", 400u16, false);
}

// Discovers Linux system fonts honoring `ZUI_LATIN_FONT` and `ZUI_CJK_FONT` env vars
// plus portable multi-distro Latin sans, CJK Regular/Bold, and Monospace fallback paths.
pub fn discover_linux_system_fonts() -> Vec<zui_text.FontCandidateSpec> {
    var specs: Vec<zui_text.FontCandidateSpec> = Vec.new();

    env.get("ZUI_LATIN_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                let _ = push_existing_font_spec(specs~, "ZUI Latin (env)", p.as_slice(), 400u16, false);
            }
        }
        Option.None() => {}
    };
    discover_first_linux_latin_sans(specs~);

    env.get("ZUI_CJK_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                let _ = push_existing_font_spec(specs~, "ZUI CJK (env)", p.as_slice(), 400u16, false);
            }
        }
        Option.None() => {}
    };
    discover_first_linux_cjk_regular(specs~);
    discover_first_linux_cjk_bold(specs~);
    discover_first_linux_mono(specs~);

    return specs;
}

// Creates a Linux FontRegistry backed by dynamic FreeType + HarfBuzz (`load_linux_font_libs`)
// and registered system fonts (`discover_linux_system_fonts`), falling back to procedural glyphs
// ONLY if zero system faces loaded.
pub fn create_linux_font_registry() -> zui_text.FontRegistry {
    var reg = zui_text.FontRegistry.with_native_libs(true, load_linux_font_libs());
    let specs = discover_linux_system_fonts();
    let loaded = reg.register_candidate_specs(specs.as_slice());
    if loaded == 0 || reg.face_count() == 0 {
        let pf = reg.register_procedural_font("ZUI Procedural", 400u16, false);
        reg.add_fallback(pf);
    }
    return reg;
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
        var seq = self.next_req_seq;
        let status = wl_apply_ti_ops_atomic(
            session,
            self.active_session_id,
            seq~,
            self.pending_has_delete,
            self.pending_delete_before,
            self.pending_delete_after,
            self.pending_has_commit,
            string.as_bytes(self.pending_commit^),
            self.pending_has_preedit,
            false,
            string.as_bytes(self.pending_preedit^),
            self.pending_preedit_cursor,
            self.pending_preedit_cursor
        );
        self.next_req_seq = seq;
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
    pub candidate: zui_host.PresentCandidate,
    pub bgra_bytes: Vec<u8>,
}

pub struct WlShmPresenter {
    pub active_slot: i32,
    pub next_frame_seq: u64,
    pub presented_frames: i64,
    pub rejected_stale_presents: u64,
}

impl WlShmPresenter {
    pub fn new() -> WlShmPresenter {
        return WlShmPresenter {
            active_slot: 0,
            next_frame_seq: 1u64,
            presented_frames: 0,
            rejected_stale_presents: 0u64,
        };
    }

    fn next_monotonic_seq(self^, driver: zui_host.HostDriver^, env_rev: u64) -> u64 {
        let same_presented_target = driver.last_presented_surface.eq(driver.surface)
            && driver.last_presented_device.eq(driver.device)
            && driver.last_presented_env_rev == env_rev;
        if same_presented_target && self.next_frame_seq <= driver.last_presented_output_seq {
            return driver.last_presented_output_seq + 1u64;
        }
        return self.next_frame_seq;
    }

    // Reserve a strictly monotonic output_seq AT PREPARE TIME so two overlapping
    // prepared/uncommitted frames ALWAYS receive distinct monotonic sequence numbers
    // (1, 2, ...); skipped seqs on dropped frames are valid per UI-3.
    pub fn allocate_frame_seq(self~, driver: zui_host.HostDriver^) -> u64 {
        var seq = self.next_frame_seq;
        if seq == 0u64 {
            seq = 1u64;
        }
        let floor = driver.last_presented_output_seq + 1u64;
        if seq < floor {
            seq = floor;
        }
        self.next_frame_seq = seq + 1u64;
        return seq;
    }

    // Prepare a SoftwareSurface bound to a prepare-time FrameCredential capturing
    // target identity, snapped physical size, scale, output_seq, and covered dirty revs.
    // Advances `next_frame_seq` past `output_seq` so later auto-allocated seqs never collide.
    pub fn prepare_software_surface_with_seq(
        self~,
        driver: zui_host.HostDriver^,
        output_seq: u64
    ) -> zui_2d.SoftwareSurface {
        if output_seq >= self.next_frame_seq {
            self.next_frame_seq = output_seq + 1u64;
        }
        let cred = driver.capture_frame_credential(output_seq);
        return zui_2d.SoftwareSurface.new_with_credential(
            cred.width_px,
            cred.height_px,
            cred.scale,
            cred
        );
    }

    pub fn prepare_software_surface(
        self~,
        driver: zui_host.HostDriver^
    ) -> zui_2d.SoftwareSurface {
        let seq = self.allocate_frame_seq(driver);
        return self.prepare_software_surface_with_seq(driver, seq);
    }

    // Stage 1 (Pre-validate & Package ONLY — NEVER flips buffer slot or clears HostDriver dirty flags!):
    // Validates `surf.surface_id`, prepare-time `surf.credential` (when valid, strictly verifying
    // EVERY field of `candidate` against `surf.credential` including `output_seq`, dimensions, and
    // non-expanding coverage), unified `PresentCandidate` via `driver.validate_present_candidate(...)`,
    // `surf.scale`, and `surf.env_rev` BEFORE touching pixel buffers or HostDriver state.
    pub fn package_software_surface(
        self^,
        driver: zui_host.HostDriver^,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI,
        candidate: zui_host.PresentCandidate
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        if surf.width <= 0 || surf.height <= 0
            || surf.linear_pixels.len() != surf.width * surf.height * 4
            || candidate.width_px != surf.width
            || candidate.height_px != surf.height
        {
            return (zui_host.PresentOutcome.RejectedStaleSurface, Option.<WlShmFramePacket>.None());
        }
        if surf.surface_id.is_valid() && !surf.surface_id.eq(candidate.surface) {
            return (zui_host.PresentOutcome.RejectedStaleSurface, Option.<WlShmFramePacket>.None());
        }
        if surf.credential.valid {
            let cred = surf.credential;
            if !candidate.surface.eq(cred.surface)
                || !candidate.device.eq(cred.device)
                || candidate.env_rev != cred.env_rev
                || cred.env_rev != driver.env.rev
                || candidate.output_seq != cred.output_seq
                || candidate.width_px != cred.width_px
                || candidate.height_px != cred.height_px
                || cred.width_px != surf.width
                || cred.height_px != surf.height
                || candidate.covered_layout_rev > cred.covered_layout_rev
                || candidate.covered_paint_rev > cred.covered_paint_rev
                || zui_abi.f64_abs(cred.scale - driver.env.scale) > 0.0001
            {
                return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
            }
        }
        let pre_out = driver.validate_present_candidate(candidate);
        if !pre_out.is_accepted() {
            return (pre_out, Option.<WlShmFramePacket>.None());
        }
        if zui_abi.f64_abs(surf.scale - driver.env.scale) > 0.0001 {
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }
        if surf.env_rev != 0u64
            && (surf.env_rev != candidate.env_rev || surf.env_rev != driver.env.rev)
        {
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }
        let same_presented_target = driver.last_presented_surface.eq(driver.surface)
            && driver.last_presented_device.eq(driver.device)
            && driver.last_presented_env_rev == driver.env.rev;
        if same_presented_target && candidate.output_seq <= driver.last_presented_output_seq {
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }

        let full = zui_abi.RectI.new(0, 0, surf.width, surf.height);
        let eff_damage = if damage.is_empty() { full } else { damage.intersect(full) };
        let bgra = surf.to_bgra8();
        let expected_len = surf.width * surf.height * 4;
        if expected_len <= 0 || bgra.len() < expected_len {
            return (zui_host.PresentOutcome.DeferredBackpressure, Option.<WlShmFramePacket>.None());
        }
        let checksum = surf.checksum_u64();

        return (
            zui_host.PresentOutcome.Accepted,
            Option.<WlShmFramePacket>.Some(WlShmFramePacket {
                surface: surf.surface_id,
                buffer_slot: self.active_slot,
                format: wl_shm_format_argb8888(),
                width: surf.width,
                height: surf.height,
                stride: surf.width * 4,
                scale: surf.scale,
                damage_rect: eff_damage,
                frame_seq: candidate.output_seq,
                checksum_u64: checksum,
                candidate: candidate,
                bgra_bytes: bgra,
            })
        );
    }

    // Single-source Stage 1 helper deriving PresentCandidate directly from `surf.credential`
    // so callers cannot accidentally pair pixels from frame A with metadata from frame B.
    pub fn package_prepared_surface(
        self^,
        driver: zui_host.HostDriver^,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        if !surf.credential.valid {
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }
        let cand = zui_host.PresentCandidate.from_credential(surf.credential);
        return self.package_software_surface(driver, surf, damage, cand);
    }

    // Stage 2 (wl_shm Commit & Receipt Confirmation):
    // FIRST verifies `candidate` field-for-field against `packet.candidate` (rejecting any
    // mismatched candidate/packet pair such as `cand_B` + `pkt_A` BEFORE touching `driver`
    // dirty flags, `active_slot`, `presented_frames`, or `next_frame_seq`!), then re-validates
    // against live `driver`, and confirms via `driver.on_present_receipt(...)` ONLY on actual
    // shm acceptance!
    pub fn commit_packaged_surface(
        self~,
        driver: zui_host.HostDriver~,
        candidate: zui_host.PresentCandidate,
        packet: WlShmFramePacket,
        shm_outcome: zui_host.PresentOutcome
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        let pkt_cand = packet.candidate;
        let cand_matches_pkt = pkt_cand.surface.eq(candidate.surface)
            && pkt_cand.device.eq(candidate.device)
            && pkt_cand.env_rev == candidate.env_rev
            && pkt_cand.output_seq == candidate.output_seq
            && pkt_cand.covered_layout_rev == candidate.covered_layout_rev
            && pkt_cand.covered_paint_rev == candidate.covered_paint_rev
            && pkt_cand.width_px == candidate.width_px
            && pkt_cand.height_px == candidate.height_px
            && packet.frame_seq == pkt_cand.output_seq
            && packet.width == pkt_cand.width_px
            && packet.height == pkt_cand.height_px
            && (!packet.surface.is_valid() || packet.surface.eq(pkt_cand.surface));
        if !cand_matches_pkt {
            self.rejected_stale_presents += 1u64;
            driver.late_present_receipts += 1u64;
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }

        var eff_out = shm_outcome;
        if eff_out.is_accepted() {
            let live_out = driver.validate_present_candidate(candidate);
            if !live_out.is_accepted() {
                eff_out = live_out;
            } else if zui_abi.f64_abs(packet.scale - driver.env.scale) > 0.0001 {
                eff_out = zui_host.PresentOutcome.RejectedStaleEnv;
            }
        }
        if !eff_out.is_accepted() {
            self.rejected_stale_presents += 1u64;
            let _ = driver.on_present_receipt(candidate.into_receipt(eff_out));
            return (eff_out, Option.<WlShmFramePacket>.None());
        }
        let same_presented_target = driver.last_presented_surface.eq(driver.surface)
            && driver.last_presented_device.eq(driver.device)
            && driver.last_presented_env_rev == driver.env.rev;
        if same_presented_target && candidate.output_seq <= driver.last_presented_output_seq {
            self.rejected_stale_presents += 1u64;
            let _ = driver.on_present_receipt(candidate.into_receipt(zui_host.PresentOutcome.RejectedStaleEnv));
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }

        let accepted = driver.on_present_receipt(candidate.into_receipt(zui_host.PresentOutcome.Accepted));
        if !accepted {
            self.rejected_stale_presents += 1u64;
            return (zui_host.PresentOutcome.RejectedStaleEnv, Option.<WlShmFramePacket>.None());
        }

        var committed_pkt = packet;
        let slot = self.active_slot;
        committed_pkt.buffer_slot = slot;
        committed_pkt.frame_seq = candidate.output_seq;
        committed_pkt.candidate = candidate;
        self.active_slot = if slot == 0 { 1 } else { 0 };
        if candidate.output_seq >= self.next_frame_seq {
            self.next_frame_seq = candidate.output_seq + 1u64;
        }
        self.presented_frames += 1;
        return (zui_host.PresentOutcome.Accepted, Option.<WlShmFramePacket>.Some(committed_pkt));
    }

    // Single-source Stage 2 helper committing `packet` directly with its own `packet.candidate`.
    pub fn commit_packaged_frame(
        self~,
        driver: zui_host.HostDriver~,
        packet: WlShmFramePacket,
        shm_outcome: zui_host.PresentOutcome
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        let cand = packet.candidate;
        return self.commit_packaged_surface(driver, cand, packet, shm_outcome);
    }

    pub fn present_software_surface_checked(
        self~,
        driver: zui_host.HostDriver~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI,
        frame_env_rev: u64,
        output_seq: u64,
        covered_layout_rev: u64,
        covered_paint_rev: u64
    ) -> Option<WlShmFramePacket> {
        let seq = if output_seq != 0u64 {
            output_seq
        } else if surf.credential.valid && surf.credential.output_seq != 0u64 {
            surf.credential.output_seq
        } else {
            self.next_monotonic_seq(driver, frame_env_rev)
        };
        let cand = if surf.credential.valid {
            var c = zui_host.PresentCandidate.from_credential(surf.credential);
            c.env_rev = frame_env_rev;
            c.output_seq = seq;
            c.covered_layout_rev = if covered_layout_rev < surf.credential.covered_layout_rev {
                covered_layout_rev
            } else {
                surf.credential.covered_layout_rev
            };
            c.covered_paint_rev = if covered_paint_rev < surf.credential.covered_paint_rev {
                covered_paint_rev
            } else {
                surf.credential.covered_paint_rev
            };
            c
        } else {
            zui_host.PresentCandidate {
                surface: surf.surface_id,
                device: driver.device,
                env_rev: frame_env_rev,
                output_seq: seq,
                covered_layout_rev: covered_layout_rev,
                covered_paint_rev: covered_paint_rev,
                width_px: surf.width,
                height_px: surf.height,
            }
        };
        let (pkg_out, maybe_pkt) = self.package_software_surface(driver, surf, damage, cand);
        if !pkg_out.is_accepted() {
            self.rejected_stale_presents += 1u64;
            let _ = driver.on_present_receipt(cand.into_receipt(pkg_out));
            return Option.<WlShmFramePacket>.None();
        }
        return maybe_pkt match {
            Option.None() => Option.<WlShmFramePacket>.None(),
            Option.Some(pkt) => {
                let (_, committed) = self.commit_packaged_surface(
                    driver,
                    cand,
                    pkt,
                    zui_host.PresentOutcome.Accepted
                );
                committed
            }
        };
    }

    pub fn present_software_surface(
        self~,
        driver: zui_host.HostDriver~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> Option<WlShmFramePacket> {
        if surf.credential.valid {
            let seq = if surf.credential.output_seq != 0u64 {
                surf.credential.output_seq
            } else {
                self.next_monotonic_seq(driver, surf.credential.env_rev)
            };
            return self.present_software_surface_checked(
                driver,
                surf,
                damage,
                surf.credential.env_rev,
                seq,
                surf.credential.covered_layout_rev,
                surf.credential.covered_paint_rev
            );
        }
        // Uncredentialed SoftwareSurface MUST NEVER substitute commit-time dirty_rev!
        // Passing 0u64 coverage guarantees newer dirty work in HostDriver is never wiped.
        let env_rev = if surf.env_rev != 0u64 { surf.env_rev } else { driver.env.rev };
        let seq = self.next_monotonic_seq(driver, env_rev);
        return self.present_software_surface_checked(
            driver,
            surf,
            damage,
            env_rev,
            seq,
            0u64,
            0u64
        );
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
                self.driver.mark_paint_dirty();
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
        self.driver.on_viewport_changed(self.driver.env.viewport.w, self.driver.env.viewport.h, scale);
        self.surface_reconfigure_count += 1;
        return scale;
    }

    pub fn on_xdg_toplevel_configure(self~, width: f64, height: f64) {
        self.driver.on_viewport_changed(width, height, self.driver.env.scale);
        self.surface_reconfigure_count += 1;
    }

    // Host-coupled xdg_toplevel.configure helper: updates HostDriver viewport/env_rev
    // via `on_xdg_toplevel_configure` AND immediately synchronizes `vk.on_env_changed`
    // so both standalone and host-checked Vulkan entrypoints observe the exact same env_rev.
    pub fn on_xdg_toplevel_configure_with_vulkan(
        self~,
        vk: VulkanBackend~,
        width: i64,
        height: i64
    ) {
        self.on_xdg_toplevel_configure(f64(width), f64(height));
        vk.on_env_changed(self.driver.env.rev);
    }

    // Host-coupled Stage 1+2 Vulkan presentation: validates against live `self.driver`
    // and compiles/queues strictly through `vk.prepare_and_queue_present(...)`.
    pub fn prepare_vulkan_present(
        self^,
        vk: VulkanBackend~,
        frame: zui_gfx.PreparedFrame^,
        covered_layout_rev: u64,
        covered_paint_rev: u64
    ) -> (zui_host.PresentOutcome, PendingVulkanPresent) {
        return vk.prepare_and_queue_present(
            self.driver^,
            frame,
            covered_layout_rev,
            covered_paint_rev
        );
    }

    // Host-coupled Stage 3 Vulkan presentation completion: delivers the swapchain
    // outcome strictly through `vk.complete_present(self.driver~, ...)`.
    pub fn complete_vulkan_present(
        self~,
        vk: VulkanBackend~,
        pending: PendingVulkanPresent,
        swapchain_outcome: zui_host.PresentOutcome
    ) -> zui_host.PresentOutcome {
        return vk.complete_present(self.driver~, pending, swapchain_outcome);
    }

    // HostView swap revokes old text input and pending clipboard offers cleanly (§6.5).
    pub fn swap_host_view(self~, session: zui_host.TextSession~) -> zui_abi.HostViewId {
        let next_view = self.driver.swap_host_view();
        self.clipboard.revoke_all();
        self.text_input.leave(session);
        return next_view;
    }

    // Prepare a credentialed SoftwareSurface sized to the current snapped viewport,
    // reserving a strictly monotonic output_seq and capturing prepare-time target
    // identity and covered layout/paint dirty revisions.
    pub fn prepare_software_surface(self~) -> zui_2d.SoftwareSurface {
        return self.shm.prepare_software_surface(self.driver^);
    }

    pub fn prepare_software_surface_with_seq(self~, output_seq: u64) -> zui_2d.SoftwareSurface {
        return self.shm.prepare_software_surface_with_seq(self.driver^, output_seq);
    }

    pub fn package_prepared_surface(
        self^,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        return self.shm.package_prepared_surface(self.driver^, surf, damage);
    }

    pub fn commit_packaged_frame(
        self~,
        packet: WlShmFramePacket,
        shm_outcome: zui_host.PresentOutcome
    ) -> (zui_host.PresentOutcome, Option<WlShmFramePacket>) {
        return self.shm.commit_packaged_frame(self.driver~, packet, shm_outcome);
    }

    pub fn present_software(
        self~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI
    ) -> Option<WlShmFramePacket> {
        return self.shm.present_software_surface(self.driver~, surf, damage);
    }

    pub fn present_software_checked(
        self~,
        surf: zui_2d.SoftwareSurface^,
        damage: zui_abi.RectI,
        frame_env_rev: u64,
        output_seq: u64,
        covered_layout_rev: u64,
        covered_paint_rev: u64
    ) -> Option<WlShmFramePacket> {
        return self.shm.present_software_surface_checked(
            self.driver~,
            surf,
            damage,
            frame_env_rev,
            output_seq,
            covered_layout_rev,
            covered_paint_rev
        );
    }
}

// ============================================================================
// Part 3: AT-SPI2 Accessibility Bridge & D-Bus v1 Wire Protocol (§5.7)
// ============================================================================

// Standard AT-SPI2 AtspiRole numeric constants (from at-spi2-core atspi-constants.h).
pub fn atspi_role_canvas() -> u32 { return 6u32; }
pub fn atspi_role_check_box() -> u32 { return 7u32; }
pub fn atspi_role_frame() -> u32 { return 23u32; }
pub fn atspi_role_label() -> u32 { return 29u32; }
pub fn atspi_role_list() -> u32 { return 31u32; }
pub fn atspi_role_list_item() -> u32 { return 32u32; }
pub fn atspi_role_page_tab() -> u32 { return 37u32; }
pub fn atspi_role_page_tab_list() -> u32 { return 38u32; }
pub fn atspi_role_panel() -> u32 { return 39u32; }
pub fn atspi_role_password_text() -> u32 { return 40u32; }
pub fn atspi_role_popup_menu() -> u32 { return 41u32; }
pub fn atspi_role_push_button() -> u32 { return 43u32; }
pub fn atspi_role_slider() -> u32 { return 51u32; }
pub fn atspi_role_split_pane() -> u32 { return 53u32; }
pub fn atspi_role_status_bar() -> u32 { return 54u32; }
pub fn atspi_role_text() -> u32 { return 61u32; }
pub fn atspi_role_toggle_button() -> u32 { return 62u32; }

// Standard AT-SPI2 AtspiStateType bit positions (64-bit bitset serialized as D-Bus `au` [lo, hi]).
pub fn atspi_state_checked() -> u64 { return 1u64 << 4u64; }
pub fn atspi_state_defunct() -> u64 { return 1u64 << 6u64; }
pub fn atspi_state_editable() -> u64 { return 1u64 << 7u64; }
pub fn atspi_state_enabled() -> u64 { return 1u64 << 8u64; }
pub fn atspi_state_expandable() -> u64 { return 1u64 << 9u64; }
pub fn atspi_state_expanded() -> u64 { return 1u64 << 10u64; }
pub fn atspi_state_focusable() -> u64 { return 1u64 << 11u64; }
pub fn atspi_state_focused() -> u64 { return 1u64 << 12u64; }
pub fn atspi_state_modal() -> u64 { return 1u64 << 16u64; }
pub fn atspi_state_selected() -> u64 { return 1u64 << 24u64; }
pub fn atspi_state_sensitive() -> u64 { return 1u64 << 25u64; }
pub fn atspi_state_showing() -> u64 { return 1u64 << 26u64; }
pub fn atspi_state_visible() -> u64 { return 1u64 << 30u64; }
pub fn atspi_state_read_only() -> u64 { return 1u64 << 41u64; }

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

// Node-aware AT-SPI2 role mapping refining ToggleButton, PasswordText, Slider, and Label
// while preserving exact base mappings for Button/Checkbox/TextInput/List/ListItem/Frame/Panel.
pub fn map_node_to_atspi_role(node: zui_host.SemanticsNode^) -> u32 {
    return node.role match {
        zui_host.SemanticsRole.Button => {
            if (node.action_mask & zui_host.act_toggle()) != 0u32 {
                atspi_role_toggle_button()
            } else {
                atspi_role_push_button()
            }
        }
        zui_host.SemanticsRole.TextInput => {
            if node.flags.password {
                atspi_role_password_text()
            } else {
                atspi_role_text()
            }
        }
        zui_host.SemanticsRole.Panel => {
            if (node.action_mask & zui_host.act_set_value()) != 0u32 {
                atspi_role_slider()
            } else {
                atspi_role_panel()
            }
        }
        zui_host.SemanticsRole.Status => {
            if node.flags.read_only && node.action_mask == 0u32 {
                atspi_role_label()
            } else {
                atspi_role_status_bar()
            }
        }
        _ => map_role_to_atspi(node.role),
    };
}

pub fn compute_atspi_state_bits(n: zui_host.SemanticsNode^, defunct: bool) -> u64 {
    if defunct {
        return atspi_state_defunct();
    }
    var bits: u64 = 0u64;
    if n.flags.enabled {
        bits = bits | atspi_state_enabled() | atspi_state_sensitive();
    }
    if !n.flags.hidden {
        bits = bits | atspi_state_visible();
        if n.has_bounds && !n.bounds.is_empty() {
            bits = bits | atspi_state_showing();
        }
    }
    if n.flags.focusable {
        bits = bits | atspi_state_focusable();
    }
    if n.flags.focused {
        bits = bits | atspi_state_focused();
    }
    if n.flags.checked {
        bits = bits | atspi_state_checked();
    }
    if n.flags.selected {
        bits = bits | atspi_state_selected();
    }
    if n.flags.expanded {
        bits = bits | atspi_state_expanded() | atspi_state_expandable();
    } else if (n.action_mask & (zui_host.act_expand() | zui_host.act_collapse())) != 0u32 {
        bits = bits | atspi_state_expandable();
    }
    if n.flags.modal {
        bits = bits | atspi_state_modal();
    }
    if n.flags.read_only {
        bits = bits | atspi_state_read_only();
    }
    let is_text = n.role match {
        zui_host.SemanticsRole.TextInput => true,
        _ => false,
    };
    if is_text && !n.flags.read_only && n.flags.enabled {
        bits = bits | atspi_state_editable();
    }
    return bits;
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

pub fn parse_atspi_object_path(path: [u8]^) -> i64 {
    let prefix = "/org/a11y/atspi/accessible/";
    if path.len() <= prefix.len() {
        return -1;
    }
    var i: i64 = 0;
    while i < prefix.len() {
        if path[i] != prefix[i] {
            return -1;
        }
        i += 1;
    }
    var acc: i64 = 0;
    while i < path.len() {
        let b = path[i];
        if b < 48u8 || b > 57u8 {
            return -1;
        }
        acc = acc * 10 + i64(b - 48u8);
        i += 1;
    }
    return acc;
}

// --- Real Linux AT-SPI2 / D-Bus Environment & Kernel AF_UNIX Socket Probe ---

fn atspi_bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

fn dbus_hex_nibble(b: u8) -> i32 {
    if b >= 48u8 && b <= 57u8 { return i32(b - 48u8); }
    if b >= 65u8 && b <= 70u8 { return i32(b - 65u8) + 10; }
    if b >= 97u8 && b <= 102u8 { return i32(b - 97u8) + 10; }
    return -1;
}

fn dbus_unescape_value(src: [u8]^, start: i64, end: i64, out: Vec<u8>~) {
    out.clear();
    var i = start;
    while i < end {
        if src[i] == 37u8 && i + 2 < end {
            let hi = dbus_hex_nibble(src[i + 1]);
            let lo = dbus_hex_nibble(src[i + 2]);
            if hi >= 0 && lo >= 0 {
                out.push(u8((hi << 4) | lo));
                i += 3;
            } else {
                out.push(src[i]);
                i += 1;
            }
        } else {
            out.push(src[i]);
            i += 1;
        }
    }
}

fn dbus_slice_starts_with(buf: [u8]^, off: i64, end: i64, pat: [u8]^) -> bool {
    if off < 0 || off + pat.len() > end {
        return false;
    }
    var i: i64 = 0;
    while i < pat.len() {
        if buf[off + i] != pat[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

// Parse D-Bus Unix transport address (`unix:path=/run/...[,guid=...]` or `unix:abstract=/tmp/...[,guid=...]`).
// Scans semicolon-separated address entries cleanly.
pub fn dbus_parse_unix_address(
    addr_utf8: [u8]^,
    out_is_abstract: bool~,
    out_path: string.String~
) -> bool {
    out_is_abstract.* = false;
    string.clear(out_path);
    var entry_start: i64 = 0;
    let total = addr_utf8.len();
    while entry_start < total {
        var entry_end = entry_start;
        while entry_end < total && addr_utf8[entry_end] != 59u8 { // ';'
            entry_end += 1;
        }
        if dbus_slice_starts_with(addr_utf8, entry_start, entry_end, "unix:") {
            var kv_start = entry_start + 5;
            while kv_start < entry_end {
                var kv_end = kv_start;
                while kv_end < entry_end && addr_utf8[kv_end] != 44u8 { // ','
                    kv_end += 1;
                }
                if dbus_slice_starts_with(addr_utf8, kv_start, kv_end, "path=") {
                    var dec: Vec<u8> = Vec.new();
                    dbus_unescape_value(addr_utf8, kv_start + 5, kv_end, dec~);
                    if dec.len() > 0 && dec.len() < 107 {
                        string.append(out_path, dec.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };
                        out_is_abstract.* = false;
                        return true;
                    }
                } else if dbus_slice_starts_with(addr_utf8, kv_start, kv_end, "abstract=") {
                    var dec: Vec<u8> = Vec.new();
                    dbus_unescape_value(addr_utf8, kv_start + 9, kv_end, dec~);
                    if dec.len() > 0 && dec.len() < 106 {
                        string.append(out_path, dec.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };
                        out_is_abstract.* = true;
                        return true;
                    }
                }
                kv_start = kv_end + 1;
            }
        }
        entry_start = entry_end + 1;
    }
    return false;
}

fn dbus_build_sockaddr_un(is_abstract: bool, path: [u8]^, out_addr: Vec<u8>~) -> u32 {
    out_addr.clear();
    let _ = out_addr.reserve(110);
    // AF_UNIX = 1 (u16 little-endian)
    out_addr.push(1u8);
    out_addr.push(0u8);
    if is_abstract {
        // Linux abstract Unix namespace: leading NUL byte, NO trailing NUL included in addrlen.
        out_addr.push(0u8);
        var i: i64 = 0;
        while i < path.len() && out_addr.len() < 110 {
            out_addr.push(path[i]);
            i += 1;
        }
        let addrlen = u32(out_addr.len());
        while out_addr.len() < 110 {
            out_addr.push(0u8);
        }
        return addrlen;
    }
    var i: i64 = 0;
    while i < path.len() && out_addr.len() < 109 {
        out_addr.push(path[i]);
        i += 1;
    }
    out_addr.push(0u8);
    let addrlen = u32(out_addr.len());
    while out_addr.len() < 110 {
        out_addr.push(0u8);
    }
    return addrlen;
}

pub struct AtSpiBusProbe {
    pub atspi_env_set: bool,
    pub session_bus_env_set: bool,
    pub selected_is_abstract: bool,
    pub selected_address: string.String,
    pub socket_path: string.String,
    pub socket_reachable: bool,
    pub last_errno: i32,
}

// Probe an explicit D-Bus Unix address (`unix:path=...` or `unix:abstract=...`) using a real
// Linux kernel AF_UNIX socket connect(2) syscall. Zero crashes when absent/unreachable.
pub fn probe_dbus_unix_address(addr_utf8: [u8]^) -> AtSpiBusProbe {
    var sel_addr = string.empty();
    string.append(sel_addr~, addr_utf8, 1024) match { .ok(_) => {} .err(_) => {} };
    var is_abs = false;
    var sock_path = string.empty();
    let parsed = dbus_parse_unix_address(addr_utf8, is_abs~, sock_path~);
    if !parsed {
        return AtSpiBusProbe {
            atspi_env_set: false,
            session_bus_env_set: false,
            selected_is_abstract: false,
            selected_address: sel_addr,
            socket_path: sock_path,
            socket_reachable: false,
            last_errno: 22, // EINVAL
        };
    }

    var fd: i32 = -1;
    // AF_UNIX = 1, SOCK_STREAM | SOCK_CLOEXEC = 524289
    trust { fd = socket(1, 524289, 0); }
    if fd < 0 {
        let err = wl_last_errno_from_sym(wl_resolve_errno_sym());
        return AtSpiBusProbe {
            atspi_env_set: false,
            session_bus_env_set: false,
            selected_is_abstract: is_abs,
            selected_address: sel_addr,
            socket_path: sock_path,
            socket_reachable: false,
            last_errno: err,
        };
    }

    var addr_buf: Vec<u8> = Vec.new();
    let addrlen = dbus_build_sockaddr_un(is_abs, string.as_bytes(sock_path^), addr_buf~);
    var rc: i32 = -1;
    let asl = addr_buf.as_slice();
    trust { rc = connect(fd, asl[0].^&, addrlen); }
    let err = if rc == 0 { 0 } else { wl_last_errno_from_sym(wl_resolve_errno_sym()) };
    trust { let _ = close(fd); }

    return AtSpiBusProbe {
        atspi_env_set: false,
        session_bus_env_set: false,
        selected_is_abstract: is_abs,
        selected_address: sel_addr,
        socket_path: sock_path,
        socket_reachable: rc == 0,
        last_errno: err,
    };
}

// Probe real Linux environment (`AT_SPI_BUS_ADDRESS`, fallback `DBUS_SESSION_BUS_ADDRESS`)
// and verify live kernel AF_UNIX reachability without ever crashing in headless CI.
pub fn probe_atspi_bus() -> AtSpiBusProbe {
    var atspi_addr = string.empty();
    let has_atspi = env.get("AT_SPI_BUS_ADDRESS") match {
        Option.Some(v) => {
            if v.len() > 0 {
                string.append(atspi_addr~, v.as_slice(), 1024) match { .ok(_) => {} .err(_) => {} };
                true
            } else {
                false
            }
        }
        Option.None() => false,
    };

    var session_addr = string.empty();
    let has_session = env.get("DBUS_SESSION_BUS_ADDRESS") match {
        Option.Some(v) => {
            if v.len() > 0 {
                string.append(session_addr~, v.as_slice(), 1024) match { .ok(_) => {} .err(_) => {} };
                true
            } else {
                false
            }
        }
        Option.None() => false,
    };

    if has_atspi {
        var res = probe_dbus_unix_address(string.as_bytes(atspi_addr^));
        res.atspi_env_set = true;
        res.session_bus_env_set = has_session;
        return res;
    }
    if has_session {
        var res = probe_dbus_unix_address(string.as_bytes(session_addr^));
        res.atspi_env_set = false;
        res.session_bus_env_set = true;
        return res;
    }
    return AtSpiBusProbe {
        atspi_env_set: false,
        session_bus_env_set: false,
        selected_is_abstract: false,
        selected_address: string.empty(),
        socket_path: string.empty(),
        socket_reachable: false,
        last_errno: 2, // ENOENT
    };
}

// Create a real Linux AF_UNIX listening socket (filesystem or Linux abstract namespace)
// for deterministic kernel probe verification in tests. Caller closes fd via `wl_close_fd`.
pub fn dbus_create_test_unix_listener(is_abstract: bool, path_utf8: [u8]^) -> i32 {
    if path_utf8.len() == 0 || path_utf8.len() >= 106 {
        return -1;
    }
    if !is_abstract {
        let cs = linux_make_cstr(path_utf8);
        let sl = cs.as_slice();
        trust { let _ = unlink(sl[0].^&); }
    }
    var fd: i32 = -1;
    trust { fd = socket(1, 524289, 0); }
    if fd < 0 {
        return -1;
    }
    var addr_buf: Vec<u8> = Vec.new();
    let addrlen = dbus_build_sockaddr_un(is_abstract, path_utf8, addr_buf~);
    let asl = addr_buf.as_slice();
    var brc: i32 = -1;
    var lrc: i32 = -1;
    trust {
        brc = bind(fd, asl[0].^&, addrlen);
        if brc == 0 {
            lrc = listen(fd, 4);
        }
    }
    if brc != 0 || lrc != 0 {
        trust { let _ = close(fd); }
        return -1;
    }
    return fd;
}

pub fn dbus_unlink_path(path_utf8: [u8]^) {
    if path_utf8.len() > 0 {
        let cs = linux_make_cstr(path_utf8);
        let sl = cs.as_slice();
        trust { let _ = unlink(sl[0].^&); }
    }
}

// --- Real D-Bus Wire Protocol v1 (Little-Endian `'l'`) Binary Framing ---

pub fn dbus_msg_type_method_call() -> u8 { return 1u8; }
pub fn dbus_msg_type_method_return() -> u8 { return 2u8; }
pub fn dbus_msg_type_error() -> u8 { return 3u8; }
pub fn dbus_msg_type_signal() -> u8 { return 4u8; }

fn dbus_align_off(off: i64, align: i64) -> i64 {
    if align <= 1 {
        return off;
    }
    let rem = off % align;
    if rem == 0 {
        return off;
    }
    return off + (align - rem);
}

fn dbus_pad_to(buf: Vec<u8>~, align: i64) {
    let target = dbus_align_off(buf.len(), align);
    while buf.len() < target {
        buf.push(0u8);
    }
}

fn dbus_f64_to_u64_bits(v: f64) -> u64 {
    var x = v;
    trust { return (x.^&.cast.<u64>()).*; }
}

fn dbus_u64_bits_to_f64(bits: u64) -> f64 {
    var b = bits;
    trust { return (b.^&.cast.<f64>()).*; }
}

pub fn dbus_append_u32(buf: Vec<u8>~, v: u32) {
    dbus_pad_to(buf, 4);
    wl_push_u32_le(buf, v);
}

pub fn dbus_append_i32(buf: Vec<u8>~, v: i32) {
    dbus_append_u32(buf, u32(v));
}

pub fn dbus_append_bool(buf: Vec<u8>~, v: bool) {
    dbus_append_u32(buf, if v { 1u32 } else { 0u32 });
}

pub fn dbus_append_f64(buf: Vec<u8>~, v: f64) {
    dbus_pad_to(buf, 8);
    let bits = dbus_f64_to_u64_bits(v);
    wl_push_u32_le(buf, u32(bits & 4294967295u64));
    wl_push_u32_le(buf, u32((bits >> 32u64) & 4294967295u64));
}

// D-Bus string / object path: 4-byte aligned u32 byte_len (EXCLUDING trailing NUL) + UTF-8 bytes + NUL.
pub fn dbus_append_str(buf: Vec<u8>~, s: [u8]^) {
    dbus_pad_to(buf, 4);
    wl_push_u32_le(buf, u32(s.len()));
    var i: i64 = 0;
    while i < s.len() {
        buf.push(s[i]);
        i += 1;
    }
    buf.push(0u8);
}

pub fn dbus_append_u32_array(buf: Vec<u8>~, vals: [u32]^) {
    dbus_pad_to(buf, 4);
    wl_push_u32_le(buf, u32(vals.len() * 4));
    var i: i64 = 0;
    while i < vals.len() {
        wl_push_u32_le(buf, vals[i]);
        i += 1;
    }
}

pub fn dbus_read_u32(buf: [u8]^, off: i64, limit: i64, out_val: u32~) -> i64 {
    let a = dbus_align_off(off, 4);
    if a < 0 || a + 4 > limit || a + 4 > buf.len() {
        return -1;
    }
    out_val.* = wl_read_u32_le(buf, a);
    return a + 4;
}

pub fn dbus_read_i32(buf: [u8]^, off: i64, limit: i64, out_val: i32~) -> i64 {
    var u: u32 = 0u32;
    let next = dbus_read_u32(buf, off, limit, u~);
    if next < 0 {
        return -1;
    }
    out_val.* = i32(u);
    return next;
}

pub fn dbus_read_bool(buf: [u8]^, off: i64, limit: i64, out_val: bool~) -> i64 {
    var u: u32 = 0u32;
    let next = dbus_read_u32(buf, off, limit, u~);
    if next < 0 || (u != 0u32 && u != 1u32) {
        return -1;
    }
    out_val.* = u == 1u32;
    return next;
}

pub fn dbus_read_f64(buf: [u8]^, off: i64, limit: i64, out_val: f64~) -> i64 {
    let a = dbus_align_off(off, 8);
    if a < 0 || a + 8 > limit || a + 8 > buf.len() {
        return -1;
    }
    let lo = u64(wl_read_u32_le(buf, a));
    let hi = u64(wl_read_u32_le(buf, a + 4));
    out_val.* = dbus_u64_bits_to_f64(lo | (hi << 32u64));
    return a + 8;
}

pub fn dbus_read_str(buf: [u8]^, off: i64, limit: i64, out_s: string.String~) -> i64 {
    let a = dbus_align_off(off, 4);
    if a < 0 || a + 4 > limit || a + 4 > buf.len() {
        return -1;
    }
    let slen = i64(wl_read_u32_le(buf, a));
    let data_start = a + 4;
    if slen < 0 || data_start + slen + 1 > limit || data_start + slen + 1 > buf.len() {
        return -1;
    }
    if buf[data_start + slen] != 0u8 {
        return -1;
    }
    var tmp: Vec<u8> = Vec.new();
    let _ = tmp.reserve(slen);
    var i: i64 = 0;
    while i < slen {
        tmp.push(buf[data_start + i]);
        i += 1;
    }
    string.clear(out_s);
    string.append(out_s, tmp.as_slice(), 65536) match { .ok(_) => {} .err(_) => {} };
    return data_start + slen + 1;
}

pub fn dbus_read_u32_array(buf: [u8]^, off: i64, limit: i64, out_vals: Vec<u32>~) -> i64 {
    let a = dbus_align_off(off, 4);
    if a < 0 || a + 4 > limit || a + 4 > buf.len() {
        return -1;
    }
    let byte_len = i64(wl_read_u32_le(buf, a));
    if byte_len < 0 || (byte_len % 4) != 0 || a + 4 + byte_len > limit || a + 4 + byte_len > buf.len() {
        return -1;
    }
    out_vals.clear();
    var pos = a + 4;
    let end = pos + byte_len;
    while pos < end {
        out_vals.push(wl_read_u32_le(buf, pos));
        pos += 4;
    }
    return end;
}

pub struct DbusMessage {
    pub msg_type: u8,
    pub flags: u8,
    pub protocol_version: u8,
    pub serial: u32,
    pub reply_serial: u32,
    pub path: string.String,
    pub interface_name: string.String,
    pub member: string.String,
    pub error_name: string.String,
    pub destination: string.String,
    pub sender: string.String,
    pub signature: string.String,
    pub body: Vec<u8>,
}

impl DbusMessage {
    pub fn method_call(
        serial: u32,
        path: [u8]^,
        iface: [u8]^,
        member: [u8]^,
        signature: [u8]^,
        body: Vec<u8>
    ) -> DbusMessage {
        var s_path = string.empty();
        string.append(s_path~, path, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_iface = string.empty();
        string.append(s_iface~, iface, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_member = string.empty();
        string.append(s_member~, member, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_sig = string.empty();
        string.append(s_sig~, signature, 256) match { .ok(_) => {} .err(_) => {} };
        return DbusMessage {
            msg_type: dbus_msg_type_method_call(),
            flags: 0u8,
            protocol_version: 1u8,
            serial: serial,
            reply_serial: 0u32,
            path: s_path,
            interface_name: s_iface,
            member: s_member,
            error_name: string.empty(),
            destination: string.empty(),
            sender: string.empty(),
            signature: s_sig,
            body: body,
        };
    }

    pub fn method_return(
        serial: u32,
        reply_serial: u32,
        signature: [u8]^,
        body: Vec<u8>
    ) -> DbusMessage {
        var s_sig = string.empty();
        string.append(s_sig~, signature, 256) match { .ok(_) => {} .err(_) => {} };
        return DbusMessage {
            msg_type: dbus_msg_type_method_return(),
            flags: 0u8,
            protocol_version: 1u8,
            serial: serial,
            reply_serial: reply_serial,
            path: string.empty(),
            interface_name: string.empty(),
            member: string.empty(),
            error_name: string.empty(),
            destination: string.empty(),
            sender: string.empty(),
            signature: s_sig,
            body: body,
        };
    }

    pub fn error_reply(
        serial: u32,
        reply_serial: u32,
        error_name: [u8]^,
        error_text: [u8]^
    ) -> DbusMessage {
        var s_err = string.empty();
        string.append(s_err~, error_name, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_sig = string.empty();
        string.append(s_sig~, "s", 16) match { .ok(_) => {} .err(_) => {} };
        var body: Vec<u8> = Vec.new();
        dbus_append_str(body~, error_text);
        return DbusMessage {
            msg_type: dbus_msg_type_error(),
            flags: 0u8,
            protocol_version: 1u8,
            serial: serial,
            reply_serial: reply_serial,
            path: string.empty(),
            interface_name: string.empty(),
            member: string.empty(),
            error_name: s_err,
            destination: string.empty(),
            sender: string.empty(),
            signature: s_sig,
            body: body,
        };
    }

    pub fn method_call_dest(
        serial: u32,
        dest: [u8]^,
        path: [u8]^,
        iface: [u8]^,
        member: [u8]^,
        signature: [u8]^,
        body: Vec<u8>
    ) -> DbusMessage {
        var msg = DbusMessage.method_call(serial, path, iface, member, signature, body);
        string.append(msg.destination~, dest, 1024) match { .ok(_) => {} .err(_) => {} };
        return msg;
    }

    pub fn signal(
        serial: u32,
        path: [u8]^,
        iface: [u8]^,
        member: [u8]^,
        signature: [u8]^,
        body: Vec<u8>
    ) -> DbusMessage {
        var s_path = string.empty();
        string.append(s_path~, path, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_iface = string.empty();
        string.append(s_iface~, iface, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_member = string.empty();
        string.append(s_member~, member, 1024) match { .ok(_) => {} .err(_) => {} };
        var s_sig = string.empty();
        string.append(s_sig~, signature, 256) match { .ok(_) => {} .err(_) => {} };
        return DbusMessage {
            msg_type: dbus_msg_type_signal(),
            flags: 1u8, // NO_REPLY_EXPECTED
            protocol_version: 1u8,
            serial: serial,
            reply_serial: 0u32,
            path: s_path,
            interface_name: s_iface,
            member: s_member,
            error_name: string.empty(),
            destination: string.empty(),
            sender: string.empty(),
            signature: s_sig,
            body: body,
        };
    }
}

fn dbus_push_header_field_str(buf: Vec<u8>~, code: u8, sig_char: u8, val: [u8]^) {
    dbus_pad_to(buf, 8);
    buf.push(code);
    // Variant signature: length 1, sig_char, NUL -> total 4 bytes from 8-byte boundary -> 4-byte aligned!
    buf.push(1u8);
    buf.push(sig_char);
    buf.push(0u8);
    dbus_append_str(buf, val);
}

fn dbus_push_header_field_u32(buf: Vec<u8>~, code: u8, val: u32) {
    dbus_pad_to(buf, 8);
    buf.push(code);
    buf.push(1u8);
    buf.push(117u8); // 'u'
    buf.push(0u8);
    wl_push_u32_le(buf, val);
}

fn dbus_push_header_field_sig(buf: Vec<u8>~, code: u8, sig: [u8]^) {
    dbus_pad_to(buf, 8);
    buf.push(code);
    buf.push(1u8);
    buf.push(103u8); // 'g'
    buf.push(0u8);
    let n = if sig.len() > 255 { 255 } else { sig.len() };
    buf.push(u8(n));
    var i: i64 = 0;
    while i < n {
        buf.push(sig[i]);
        i += 1;
    }
    buf.push(0u8);
}

// Encode a D-Bus Wire Protocol v1 little-endian ('l') binary frame.
pub fn dbus_encode_message(msg: DbusMessage^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(64 + msg.body.len());
    // Fixed 12-byte header
    out.push(108u8); // 'l' (little-endian)
    out.push(msg.msg_type);
    out.push(msg.flags);
    out.push(1u8);   // D-Bus protocol major version 1
    wl_push_u32_le(out~, u32(msg.body.len()));
    let eff_serial = if msg.serial == 0u32 { 1u32 } else { msg.serial };
    wl_push_u32_le(out~, eff_serial);
    // Placeholder for header fields array byte length at bytes 12..16
    wl_push_u32_le(out~, 0u32);

    let path_b = string.as_bytes(msg.path^);
    if path_b.len() > 0 {
        dbus_push_header_field_str(out~, 1u8, 111u8, path_b); // PATH ('o')
    }
    let iface_b = string.as_bytes(msg.interface_name^);
    if iface_b.len() > 0 {
        dbus_push_header_field_str(out~, 2u8, 115u8, iface_b); // INTERFACE ('s')
    }
    let member_b = string.as_bytes(msg.member^);
    if member_b.len() > 0 {
        dbus_push_header_field_str(out~, 3u8, 115u8, member_b); // MEMBER ('s')
    }
    let err_b = string.as_bytes(msg.error_name^);
    if err_b.len() > 0 {
        dbus_push_header_field_str(out~, 4u8, 115u8, err_b); // ERROR_NAME ('s')
    }
    if msg.reply_serial != 0u32 {
        dbus_push_header_field_u32(out~, 5u8, msg.reply_serial); // REPLY_SERIAL ('u')
    }
    let dest_b = string.as_bytes(msg.destination^);
    if dest_b.len() > 0 {
        dbus_push_header_field_str(out~, 6u8, 115u8, dest_b); // DESTINATION ('s')
    }
    let sender_b = string.as_bytes(msg.sender^);
    if sender_b.len() > 0 {
        dbus_push_header_field_str(out~, 7u8, 115u8, sender_b); // SENDER ('s')
    }
    let sig_b = string.as_bytes(msg.signature^);
    if sig_b.len() > 0 {
        dbus_push_header_field_sig(out~, 8u8, sig_b); // SIGNATURE ('g')
    }

    // Patch exact header fields array length (excluding trailing 8-byte header alignment padding).
    let fields_len = u32(out.len() - 16);
    {
        let ms = out.as_mut_slice();
        ms[12] = u8(fields_len & 255u32);
        ms[13] = u8((fields_len >> 8u32) & 255u32);
        ms[14] = u8((fields_len >> 16u32) & 255u32);
        ms[15] = u8((fields_len >> 24u32) & 255u32);
    }

    // Body starts on exact 8-byte boundary.
    dbus_pad_to(out~, 8);
    let bsl = msg.body.as_slice();
    var i: i64 = 0;
    while i < bsl.len() {
        out.push(bsl[i]);
        i += 1;
    }
    return out;
}

// Compute expected total D-Bus v1 frame length from the first 16 bytes (or -1 if invalid).
pub fn dbus_frame_total_len(prefix16: [u8]^) -> i64 {
    if prefix16.len() < 16 {
        return -1;
    }
    if prefix16[0] != 108u8 || prefix16[3] != 1u8 {
        return -1;
    }
    let body_len = i64(wl_read_u32_le(prefix16, 4));
    let serial = wl_read_u32_le(prefix16, 8);
    let fields_len = i64(wl_read_u32_le(prefix16, 12));
    if serial == 0u32 || body_len < 0 || fields_len < 0 || body_len > 16777216 || fields_len > 1048576 {
        return -1;
    }
    let body_start = dbus_align_off(16 + fields_len, 8);
    return body_start + body_len;
}

// Decode a D-Bus Wire Protocol v1 little-endian ('l') binary frame.
pub fn dbus_decode_message(wire: [u8]^) -> Option<DbusMessage> {
    if wire.len() < 16 {
        return Option.<DbusMessage>.None();
    }
    if wire[0] != 108u8 || wire[3] != 1u8 {
        return Option.<DbusMessage>.None();
    }
    let msg_type = wire[1];
    let flags = wire[2];
    let body_len = i64(wl_read_u32_le(wire, 4));
    let serial = wl_read_u32_le(wire, 8);
    let fields_len = i64(wl_read_u32_le(wire, 12));
    if serial == 0u32 {
        return Option.<DbusMessage>.None();
    }
    let fields_end = 16 + fields_len;
    let body_start = dbus_align_off(fields_end, 8);
    if fields_end > wire.len() || body_start + body_len > wire.len() {
        return Option.<DbusMessage>.None();
    }

    var reply_serial: u32 = 0u32;
    var path = string.empty();
    var iface = string.empty();
    var member = string.empty();
    var err_name = string.empty();
    var dest = string.empty();
    var sender = string.empty();
    var sig = string.empty();

    var pos: i64 = 16;
    while pos < fields_end {
        pos = dbus_align_off(pos, 8);
        if pos >= fields_end {
            break;
        }
        if pos + 3 > fields_end {
            return Option.<DbusMessage>.None();
        }
        let code = wire[pos];
        pos += 1;
        let vsig_len = i64(wire[pos]);
        if vsig_len <= 0 || pos + 1 + vsig_len >= fields_end || wire[pos + 1 + vsig_len] != 0u8 {
            return Option.<DbusMessage>.None();
        }
        let vsig_byte = wire[pos + 1];
        pos += 1 + vsig_len + 1;

        if vsig_len == 1 && (vsig_byte == 115u8 || vsig_byte == 111u8) {
            var tmp_s = string.empty();
            let next = dbus_read_str(wire, pos, fields_end, tmp_s~);
            if next < 0 {
                return Option.<DbusMessage>.None();
            }
            pos = next;
            let tb = string.as_bytes(tmp_s^);
            if code == 1u8 { string.clear(path~); string.append(path~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
            else if code == 2u8 { string.clear(iface~); string.append(iface~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
            else if code == 3u8 { string.clear(member~); string.append(member~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
            else if code == 4u8 { string.clear(err_name~); string.append(err_name~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
            else if code == 6u8 { string.clear(dest~); string.append(dest~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
            else if code == 7u8 { string.clear(sender~); string.append(sender~, tb, 1024) match { .ok(_) => {} .err(_) => {} }; }
        } else if vsig_len == 1 && vsig_byte == 117u8 {
            var uval: u32 = 0u32;
            let next = dbus_read_u32(wire, pos, fields_end, uval~);
            if next < 0 {
                return Option.<DbusMessage>.None();
            }
            pos = next;
            if code == 5u8 { reply_serial = uval; }
        } else if vsig_len == 1 && vsig_byte == 103u8 {
            if pos >= fields_end {
                return Option.<DbusMessage>.None();
            }
            let glen = i64(wire[pos]);
            if pos + 1 + glen >= fields_end || wire[pos + 1 + glen] != 0u8 {
                return Option.<DbusMessage>.None();
            }
            var gbytes: Vec<u8> = Vec.new();
            var k: i64 = 0;
            while k < glen {
                gbytes.push(wire[pos + 1 + k]);
                k += 1;
            }
            if code == 8u8 {
                string.clear(sig~);
                string.append(sig~, gbytes.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };
            }
            pos += 1 + glen + 1;
        } else {
            return Option.<DbusMessage>.None();
        }
    }

    var body: Vec<u8> = Vec.new();
    let _ = body.reserve(body_len);
    var bi: i64 = 0;
    while bi < body_len {
        body.push(wire[body_start + bi]);
        bi += 1;
    }

    return Option.<DbusMessage>.Some(DbusMessage {
        msg_type: msg_type,
        flags: flags,
        protocol_version: 1u8,
        serial: serial,
        reply_serial: reply_serial,
        path: path,
        interface_name: iface,
        member: member,
        error_name: err_name,
        destination: dest,
        sender: sender,
        signature: sig,
        body: body,
    });
}

fn dbus_recv_exact_bytes(fd: i32, count: i64, out: Vec<u8>~, timeout_ms: i32) -> bool {
    if fd < 0 || count < 0 {
        return false;
    }
    if count == 0 {
        return true;
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    var chunk: Vec<u8> = Vec.new();
    let _ = chunk.reserve(count);
    k = 0;
    while k < count { chunk.push(0u8); k += 1; }

    let start_ns = monotonic_now_ns();
    let budget_ns = if timeout_ms <= 0 { 0u64 } else { u64(timeout_ms) *% 1000000u64 };
    let deadline_ns = start_ns +% budget_ns;

    var got: i64 = 0;
    while got < count {
        let need = count - got;
        var tmp: Vec<u8> = Vec.new();
        var ti: i64 = 0;
        while ti < need { tmp.push(0u8); ti += 1; }
        let n = wl_recv_nonblocking(fd, tmp.as_mut_slice(), sym_errno);
        if n > 0 {
            let tsl = tmp.as_slice();
            var j: i64 = 0;
            while j < n {
                out.push(tsl[j]);
                j += 1;
            }
            got += n;
        } else if n < 0 {
            return false;
        } else {
            let now_ns = monotonic_now_ns();
            if now_ns >= deadline_ns {
                return false;
            }
            let rem_ms = i32(((deadline_ns - now_ns) + 999999u64) / 1000000u64);
            let wms = if rem_ms > 50 { 50 } else if rem_ms < 1 { 1 } else { rem_ms };
            let rc = wl_poll_fd(fd, 1u16, wms, poll_buf.as_mut_slice());
            if rc < 0 {
                let err = wl_last_errno_from_sym(sym_errno);
                if err != 4 {
                    return false;
                }
            }
        }
    }
    return true;
}

pub fn dbus_send_message(fd: i32, msg: DbusMessage^) -> bool {
    let wire = dbus_encode_message(msg);
    return wl_send_wire_packet(fd, wire.as_slice());
}

pub fn dbus_recv_message(fd: i32, timeout_ms: i32) -> Option<DbusMessage> {
    var frame: Vec<u8> = Vec.new();
    let _ = frame.reserve(64);
    if !dbus_recv_exact_bytes(fd, 16, frame~, timeout_ms) {
        return Option.<DbusMessage>.None();
    }
    let total_len = dbus_frame_total_len(frame.as_slice());
    if total_len < 16 {
        return Option.<DbusMessage>.None();
    }
    let rem = total_len - 16;
    if rem > 0 {
        if !dbus_recv_exact_bytes(fd, rem, frame~, timeout_ms) {
            return Option.<DbusMessage>.None();
        }
    }
    return dbus_decode_message(frame.as_slice());
}

// D-Bus variant `v` containing a string `'s'`: u8(1), 's', NUL, then 4-byte aligned D-Bus string.
pub fn dbus_append_variant_str(buf: Vec<u8>~, s: [u8]^) {
    buf.push(1u8);
    buf.push(115u8); // 's'
    buf.push(0u8);
    dbus_append_str(buf, s);
}

pub fn dbus_read_variant_str(buf: [u8]^, off: i64, limit: i64, out_s: string.String~) -> i64 {
    if off < 0 || off + 3 > limit || off + 3 > buf.len() {
        return -1;
    }
    if buf[off] != 1u8 || buf[off + 1] != 115u8 || buf[off + 2] != 0u8 {
        return -1;
    }
    return dbus_read_str(buf, off + 3, limit, out_s);
}

pub fn dbus_accept_nonblocking(listen_fd: i32, timeout_ms: i32) -> i32 {
    if listen_fd < 0 {
        return -1;
    }
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    let rc = wl_poll_fd(listen_fd, 1u16, timeout_ms, poll_buf.as_mut_slice());
    if rc <= 0 {
        return -1;
    }
    var client_fd: i32 = -1;
    // SOCK_CLOEXEC = 524288
    trust { client_fd = accept4(listen_fd, c_null(), c_null(), 524288); }
    return client_fd;
}

// Create a real unique temporary directory via libc mkdtemp("<prefix>XXXXXX") for AF_UNIX sockets.
pub fn dbus_create_temp_dir(prefix: [u8]^) -> Option<string.String> {
    if prefix.len() == 0 || prefix.len() > 80 {
        return Option.<string.String>.None();
    }
    var tmpl: Vec<u8> = Vec.new();
    let _ = tmpl.reserve(prefix.len() + 7);
    var i: i64 = 0;
    while i < prefix.len() {
        tmpl.push(prefix[i]);
        i += 1;
    }
    var x: i32 = 0;
    while x < 6 {
        tmpl.push(88u8); // 'X'
        x += 1;
    }
    tmpl.push(0u8);
    var res = c_null();
    {
        let m = tmpl.as_mut_slice();
        trust { res = mkdtemp(m[0].~&); }
    }
    if res == c_null() {
        return Option.<string.String>.None();
    }
    let sl = tmpl.as_slice();
    var out = string.empty();
    let dir_len = sl.len() - 1;
    var tmp_dir: Vec<u8> = Vec.new();
    i = 0;
    while i < dir_len {
        tmp_dir.push(sl[i]);
        i += 1;
    }
    string.append(out~, tmp_dir.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };
    return Option.<string.String>.Some(out);
}

pub fn dbus_remove_dir(path_utf8: [u8]^) {
    if path_utf8.len() > 0 {
        let cs = linux_make_cstr(path_utf8);
        let sl = cs.as_slice();
        trust { let _ = rmdir(sl[0].^&); }
    }
}

fn dbus_hex_char_lower(nib: u8) -> u8 {
    let v = nib & 15u8;
    return if v < 10u8 { 48u8 + v } else { 87u8 + v };
}

// Format UID as D-Bus SASL EXTERNAL hex-encoded ASCII decimal string (e.g. uid 1000 -> "31303030").
pub fn dbus_format_uid_hex(uid: u32) -> Vec<u8> {
    var dec_rev: Vec<u8> = Vec.new();
    if uid == 0u32 {
        dec_rev.push(48u8);
    } else {
        var n = uid;
        while n > 0u32 {
            dec_rev.push(48u8 + u8(n % 10u32));
            n = n / 10u32;
        }
    }
    var hex: Vec<u8> = Vec.new();
    var i = dec_rev.len() - 1;
    let dsl = dec_rev.as_slice();
    while i >= 0 {
        let b = dsl[i];
        hex.push(dbus_hex_char_lower((b >> 4u8) & 15u8));
        hex.push(dbus_hex_char_lower(b & 15u8));
        i -= 1;
    }
    return hex;
}

// Read one CRLF-terminated ASCII SASL line (byte-by-byte so binary D-Bus bytes following
// BEGIN\r\n are never over-read!). Bounded by `max_len` and `timeout_ms`.
pub fn dbus_recv_line_crlf(fd: i32, out_line: Vec<u8>~, max_len: i64, timeout_ms: i32) -> bool {
    out_line.clear();
    if fd < 0 || max_len < 2 {
        return false;
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    var one: Vec<u8> = Vec.new();
    one.push(0u8);

    let start_ns = monotonic_now_ns();
    let budget_ns = if timeout_ms <= 0 { 0u64 } else { u64(timeout_ms) *% 1000000u64 };
    let deadline_ns = start_ns +% budget_ns;

    while out_line.len() < max_len {
        let n = wl_recv_nonblocking(fd, one.as_mut_slice(), sym_errno);
        if n == 1 {
            out_line.push(one.as_slice()[0]);
            let l = out_line.len();
            if l >= 2 && out_line.as_slice()[l - 2] == 13u8 && out_line.as_slice()[l - 1] == 10u8 {
                return true;
            }
        } else if n < 0 {
            return false;
        } else {
            let now_ns = monotonic_now_ns();
            if now_ns >= deadline_ns {
                return false;
            }
            let rem_ms = i32(((deadline_ns - now_ns) + 999999u64) / 1000000u64);
            let wms = if rem_ms > 50 { 50 } else if rem_ms < 1 { 1 } else { rem_ms };
            let rc = wl_poll_fd(fd, 1u16, wms, poll_buf.as_mut_slice());
            if rc < 0 {
                let err = wl_last_errno_from_sym(sym_errno);
                if err != 4 {
                    return false;
                }
            }
        }
    }
    return false;
}

// Real Linux AF_UNIX D-Bus / AT-SPI2 Live Transport:
// - Supports `unix:path=...` and `unix:abstract=...` addresses
// - Performs D-Bus SASL EXTERNAL authentication (`\0AUTH EXTERNAL <hexuid>\r\n` -> `OK <guid>\r\n` -> `BEGIN\r\n`)
// - Performs `org.freedesktop.DBus.Hello` method call and stores assigned unique bus name
// - Emits real marshaled D-Bus v1 `StateChanged`, `TextCaretMoved`, and `FocusChanged` signals over the kernel socket
// - Degrades cleanly without blocking or crashing when no bus is running.
pub struct AtSpiLiveTransport {
    pub sock_fd: i32,
    pub connected: bool,
    pub authenticated: bool,
    pub hello_completed: bool,
    pub is_abstract: bool,
    pub bus_address: string.String,
    pub unique_name: string.String,
    pub server_guid: string.String,
    pub next_serial: u32,
    pub signals_sent: u64,
    pub last_errno: i32,
}

impl AtSpiLiveTransport {
    pub fn disconnected(addr_utf8: [u8]^, err: i32) -> AtSpiLiveTransport {
        var addr_s = string.empty();
        string.append(addr_s~, addr_utf8, 1024) match { .ok(_) => {} .err(_) => {} };
        return AtSpiLiveTransport {
            sock_fd: -1,
            connected: false,
            authenticated: false,
            hello_completed: false,
            is_abstract: false,
            bus_address: addr_s,
            unique_name: string.empty(),
            server_guid: string.empty(),
            next_serial: 1u32,
            signals_sent: 0u64,
            last_errno: err,
        };
    }

    pub fn is_ready(self^) -> bool {
        return self.sock_fd >= 0 && self.connected && self.authenticated && self.hello_completed;
    }

    // Step 1: Non-blocking kernel AF_UNIX socket connect to `unix:path=...` or `unix:abstract=...`.
    pub fn connect_socket(addr_utf8: [u8]^, timeout_ms: i32) -> AtSpiLiveTransport {
        var is_abs = false;
        var sock_path = string.empty();
        if !dbus_parse_unix_address(addr_utf8, is_abs~, sock_path~) {
            return AtSpiLiveTransport.disconnected(addr_utf8, 22); // EINVAL
        }
        let sym_errno = wl_resolve_errno_sym();
        var fd: i32 = -1;
        // AF_UNIX = 1, SOCK_STREAM(1) | SOCK_NONBLOCK(2048) | SOCK_CLOEXEC(524288) = 526337
        trust { fd = socket(1, 526337, 0); }
        if fd < 0 {
            return AtSpiLiveTransport.disconnected(addr_utf8, wl_last_errno_from_sym(sym_errno));
        }

        var addr_buf: Vec<u8> = Vec.new();
        let addrlen = dbus_build_sockaddr_un(is_abs, string.as_bytes(sock_path^), addr_buf~);
        let asl = addr_buf.as_slice();
        var rc: i32 = -1;
        trust { rc = connect(fd, asl[0].^&, addrlen); }
        if rc != 0 {
            let err = wl_last_errno_from_sym(sym_errno);
            // EINPROGRESS = 115
            if err == 115 && timeout_ms > 0 {
                var poll_buf: Vec<u8> = Vec.new();
                var k: i64 = 0;
                while k < 8 { poll_buf.push(0u8); k += 1; }
                let prc = wl_poll_fd(fd, 4u16, timeout_ms, poll_buf.as_mut_slice());
                let revents = u16(poll_buf.as_slice()[6]) | (u16(poll_buf.as_slice()[7]) << 8u16);
                if prc <= 0 || (revents & 24u16) != 0u16 {
                    trust { let _ = close(fd); }
                    return AtSpiLiveTransport.disconnected(addr_utf8, err);
                }
            } else {
                trust { let _ = close(fd); }
                return AtSpiLiveTransport.disconnected(addr_utf8, err);
            }
        }

        var addr_s = string.empty();
        string.append(addr_s~, addr_utf8, 1024) match { .ok(_) => {} .err(_) => {} };
        return AtSpiLiveTransport {
            sock_fd: fd,
            connected: true,
            authenticated: false,
            hello_completed: false,
            is_abstract: is_abs,
            bus_address: addr_s,
            unique_name: string.empty(),
            server_guid: string.empty(),
            next_serial: 1u32,
            signals_sent: 0u64,
            last_errno: 0,
        };
    }

    // Step 2: Send D-Bus SASL EXTERNAL initial NUL byte + `AUTH EXTERNAL <hex-uid>\r\n`.
    pub fn send_sasl_external_auth(self~) -> bool {
        if !self.connected || self.sock_fd < 0 {
            return false;
        }
        var uid: u32 = 0u32;
        trust { uid = geteuid(); }
        let uid_hex = dbus_format_uid_hex(uid);
        let hsl = uid_hex.as_slice();
        var pkt: Vec<u8> = Vec.new();
        let _ = pkt.reserve(18 + hsl.len());
        pkt.push(0u8); // Leading NUL byte required by D-Bus auth protocol
        let prefix = "AUTH EXTERNAL ";
        var i: i64 = 0;
        while i < prefix.len() {
            pkt.push(prefix[i]);
            i += 1;
        }
        i = 0;
        while i < hsl.len() {
            pkt.push(hsl[i]);
            i += 1;
        }
        pkt.push(13u8); // '\r'
        pkt.push(10u8); // '\n'
        return wl_send_wire_packet(self.sock_fd, pkt.as_slice());
    }

    // Step 3: Receive `OK <guid>\r\n` and send `BEGIN\r\n`.
    pub fn recv_sasl_ok_and_begin(self~, timeout_ms: i32) -> bool {
        if !self.connected || self.sock_fd < 0 {
            return false;
        }
        var line: Vec<u8> = Vec.new();
        if !dbus_recv_line_crlf(self.sock_fd, line~, 512, timeout_ms) {
            return false;
        }
        let lsl = line.as_slice();
        // Must begin with "OK " (3 bytes) and end with "\r\n" (2 bytes)
        if lsl.len() < 5 || lsl[0] != 79u8 || lsl[1] != 75u8 || lsl[2] != 32u8 {
            return false;
        }
        var guid_bytes: Vec<u8> = Vec.new();
        var i: i64 = 3;
        while i < lsl.len() - 2 {
            guid_bytes.push(lsl[i]);
            i += 1;
        }
        string.clear(self.server_guid~);
        string.append(self.server_guid~, guid_bytes.as_slice(), 256) match { .ok(_) => {} .err(_) => {} };

        let begin_cmd = "BEGIN\r\n";
        if !wl_send_wire_packet(self.sock_fd, begin_cmd) {
            return false;
        }
        self.authenticated = true;
        return true;
    }

    // Step 4: Send `org.freedesktop.DBus.Hello()` method call and return its D-Bus serial (0 on failure).
    pub fn send_hello(self~) -> u32 {
        if !self.connected || !self.authenticated || self.sock_fd < 0 {
            return 0u32;
        }
        let ser = self.next_serial;
        self.next_serial += 1u32;
        let msg = DbusMessage.method_call_dest(
            ser,
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "Hello",
            "",
            Vec.new()
        );
        if !dbus_send_message(self.sock_fd, msg^) {
            return 0u32;
        }
        return ser;
    }

    // Step 5: Receive `Hello` METHOD_RETURN and store assigned unique bus name (e.g. `:1.42`).
    pub fn recv_hello_reply(self~, expected_serial: u32, timeout_ms: i32) -> bool {
        if !self.connected || !self.authenticated || self.sock_fd < 0 || expected_serial == 0u32 {
            return false;
        }
        let rep = dbus_recv_message(self.sock_fd, timeout_ms) match {
            Option.Some(m) => m,
            Option.None() => { return false; }
        };
        if rep.msg_type != dbus_msg_type_method_return() || rep.reply_serial != expected_serial {
            return false;
        }
        var uname = string.empty();
        if dbus_read_str(rep.body.as_slice(), 0, rep.body.len(), uname~) < 0 {
            return false;
        }
        if string.byte_len(uname^) == 0 {
            return false;
        }
        self.unique_name = uname;
        self.hello_completed = true;
        return true;
    }

    // One-shot live connect + SASL EXTERNAL + D-Bus Hello against a running bus daemon.
    // Never blocks past `timeout_ms` and degrades cleanly when unreachable.
    pub fn connect_unix(addr_utf8: [u8]^, timeout_ms: i32) -> AtSpiLiveTransport {
        var tr = AtSpiLiveTransport.connect_socket(addr_utf8, timeout_ms);
        if !tr.connected {
            return tr;
        }
        if !tr.send_sasl_external_auth() {
            tr.close();
            return tr;
        }
        if !tr.recv_sasl_ok_and_begin(timeout_ms) {
            tr.close();
            return tr;
        }
        let hello_ser = tr.send_hello();
        if hello_ser == 0u32 || !tr.recv_hello_reply(hello_ser, timeout_ms) {
            tr.close();
            return tr;
        }
        return tr;
    }

    // Connect to `AT_SPI_BUS_ADDRESS` (fallback `DBUS_SESSION_BUS_ADDRESS`) cleanly.
    pub fn connect_default(timeout_ms: i32) -> AtSpiLiveTransport {
        let probe = probe_atspi_bus();
        if !probe.socket_reachable || string.byte_len(probe.selected_address^) == 0 {
            return AtSpiLiveTransport.disconnected(string.as_bytes(probe.selected_address^), probe.last_errno);
        }
        return AtSpiLiveTransport.connect_unix(string.as_bytes(probe.selected_address^), timeout_ms);
    }

    pub fn emit_signal(self~, msg: DbusMessage^) -> bool {
        if !self.is_ready() {
            return false;
        }
        if !dbus_send_message(self.sock_fd, msg) {
            return false;
        }
        self.signals_sent += 1u64;
        return true;
    }

    // Emit AT-SPI2 `org.a11y.atspi.Event.Object.StateChanged` signal with D-Bus signature `siiv`.
    pub fn emit_state_changed(self~, node_id: u64, state_name: [u8]^, enabled: bool) -> bool {
        if !self.is_ready() {
            return false;
        }
        let path = build_atspi_object_path(node_id);
        var body: Vec<u8> = Vec.new();
        dbus_append_str(body~, state_name);
        dbus_append_i32(body~, if enabled { 1 } else { 0 });
        dbus_append_i32(body~, 0);
        dbus_append_variant_str(body~, if enabled { "true" } else { "false" });
        let ser = self.next_serial;
        self.next_serial += 1u32;
        let msg = DbusMessage.signal(
            ser,
            string.as_bytes(path^),
            "org.a11y.atspi.Event.Object",
            "StateChanged",
            "siiv",
            body
        );
        return self.emit_signal(msg^);
    }

    // Emit AT-SPI2 `org.a11y.atspi.Event.Object.TextCaretMoved` signal with D-Bus signature `siiv`.
    pub fn emit_text_caret_moved(self~, node_id: u64, caret_offset: i32) -> bool {
        if !self.is_ready() {
            return false;
        }
        let path = build_atspi_object_path(node_id);
        var body: Vec<u8> = Vec.new();
        dbus_append_str(body~, "");
        dbus_append_i32(body~, caret_offset);
        dbus_append_i32(body~, 0);
        dbus_append_variant_str(body~, "");
        let ser = self.next_serial;
        self.next_serial += 1u32;
        let msg = DbusMessage.signal(
            ser,
            string.as_bytes(path^),
            "org.a11y.atspi.Event.Object",
            "TextCaretMoved",
            "siiv",
            body
        );
        return self.emit_signal(msg^);
    }

    // Emit AT-SPI2 `org.a11y.atspi.Event.Object.FocusChanged` signal with D-Bus signature `siiv`.
    pub fn emit_focus_changed(self~, node_id: u64, focused: bool, node_name: [u8]^) -> bool {
        if !self.is_ready() {
            return false;
        }
        let path = build_atspi_object_path(node_id);
        var body: Vec<u8> = Vec.new();
        dbus_append_str(body~, "focused");
        dbus_append_i32(body~, if focused { 1 } else { 0 });
        dbus_append_i32(body~, 0);
        dbus_append_variant_str(body~, node_name);
        let ser = self.next_serial;
        self.next_serial += 1u32;
        let msg = DbusMessage.signal(
            ser,
            string.as_bytes(path^),
            "org.a11y.atspi.Event.Object",
            "FocusChanged",
            "siiv",
            body
        );
        return self.emit_signal(msg^);
    }

    pub fn close(self~) {
        if self.sock_fd >= 0 {
            let fd = self.sock_fd;
            self.sock_fd = -1;
            trust { let _ = close(fd); }
        }
        self.connected = false;
        self.authenticated = false;
        self.hello_completed = false;
    }
}

impl Drop for AtSpiLiveTransport {
    fn drop(self: Self~) {
        self.close();
    }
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
    pub focusable: bool,
    pub checked: bool,
    pub editable: bool,
    pub visible: bool,
    pub defunct: bool,
    pub state_bits: u64,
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
    pub next_reply_serial: u32,
    pub dispatched_actions_count: u64,
    pub rejected_actions_count: u64,
    pub last_set_text_payload: string.String,
    pub last_set_value_f64: f64,
}

impl AtSpiBridge {
    pub fn new(root: zui_abi.RootId) -> AtSpiBridge {
        return AtSpiBridge {
            root: root,
            tree_gen: 0u64,
            rev: 0u64,
            focused_node_id: 0u64,
            nodes: Vec.new(),
            next_reply_serial: 1u32,
            dispatched_actions_count: 0u64,
            rejected_actions_count: 0u64,
            last_set_text_payload: string.empty(),
            last_set_value_f64: 0.0,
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
            let st_bits = compute_atspi_state_bits(n, false);
            let is_editable = (st_bits & atspi_state_editable()) != 0u64;

            self.nodes.push(AtSpiAccessibleNode {
                node_id: n.node_id,
                parent_id: n.parent_id,
                binding: n.binding,
                object_path: build_atspi_object_path(n.node_id),
                atspi_role: map_node_to_atspi_role(n),
                name: name_copy,
                value: val_copy,
                focused: n.flags.focused,
                enabled: n.flags.enabled,
                focusable: n.flags.focusable,
                checked: n.flags.checked,
                editable: is_editable,
                visible: !n.flags.hidden,
                defunct: false,
                state_bits: st_bits,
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

    fn alloc_reply_serial(self~) -> u32 {
        let s = self.next_reply_serial;
        self.next_reply_serial = self.next_reply_serial +% 1u32;
        if self.next_reply_serial == 0u32 {
            self.next_reply_serial = 1u32;
        }
        return s;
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

    fn outcome_to_dbus_reply(
        self~,
        req_serial: u32,
        outcome: zui_host.SemanticsActionOutcome
    ) -> DbusMessage {
        let rser = self.alloc_reply_serial();
        return outcome match {
            zui_host.SemanticsActionOutcome.Accepted => {
                self.dispatched_actions_count += 1u64;
                var body: Vec<u8> = Vec.new();
                dbus_append_bool(body~, true);
                DbusMessage.method_return(rser, req_serial, "b", body)
            }
            zui_host.SemanticsActionOutcome.RejectedStaleTree => {
                self.rejected_actions_count += 1u64;
                DbusMessage.error_reply(rser, req_serial, "org.a11y.atspi.Error.StaleTree", "tree_gen rotated")
            }
            zui_host.SemanticsActionOutcome.RejectedRevokedNode => {
                self.rejected_actions_count += 1u64;
                DbusMessage.error_reply(rser, req_serial, "org.a11y.atspi.Error.DefunctNode", "binding revoked or node missing")
            }
            zui_host.SemanticsActionOutcome.RejectedDisabled => {
                self.rejected_actions_count += 1u64;
                DbusMessage.error_reply(rser, req_serial, "org.a11y.atspi.Error.Disabled", "node disabled or hidden")
            }
            zui_host.SemanticsActionOutcome.RejectedIncompleteContent => {
                self.rejected_actions_count += 1u64;
                DbusMessage.error_reply(rser, req_serial, "org.a11y.atspi.Error.IncompleteContent", "incomplete content")
            }
            zui_host.SemanticsActionOutcome.RejectedUnsupportedAction => {
                self.rejected_actions_count += 1u64;
                DbusMessage.error_reply(rser, req_serial, "org.a11y.atspi.Error.UnsupportedAction", "action not supported")
            }
        };
    }

    fn is_node_live_in_tree(self^, tree: zui_host.SemanticsTree^, node_id: u64, binding: zui_abi.BindingId) -> bool {
        if !self.root.eq(tree.root) || self.tree_gen == 0u64 || self.tree_gen != tree.tree_gen {
            return false;
        }
        let ts = tree.nodes.as_slice();
        var i: i64 = 0;
        while i < ts.len() {
            if ts[i].node_id == node_id {
                return ts[i].binding.eq(binding);
            }
            i += 1;
        }
        return false;
    }

    // Dispatch an authentic AT-SPI2 D-Bus METHOD_CALL (`org.a11y.atspi.Accessible`, `Action`,
    // `Component`, `EditableText`, `Value`) against synced snapshot + live `SemanticsTree`.
    pub fn dispatch_atspi_dbus_call(
        self~,
        tree: zui_host.SemanticsTree^,
        req: DbusMessage^
    ) -> DbusMessage {
        let node_id_i64 = parse_atspi_object_path(string.as_bytes(req.path^));
        if node_id_i64 < 0 {
            let rser = self.alloc_reply_serial();
            return DbusMessage.error_reply(rser, req.serial, "org.freedesktop.DBus.Error.UnknownObject", "invalid AT-SPI object path");
        }
        let node_id = u64(node_id_i64);
        let idx = self.find_node_index(node_id);
        let iface = string.as_bytes(req.interface_name^);
        let member = string.as_bytes(req.member^);

        // 1. org.a11y.atspi.Accessible
        if atspi_bytes_eq(iface, "org.a11y.atspi.Accessible") {
            if atspi_bytes_eq(member, "GetState") {
                var bits: u64 = atspi_state_defunct();
                if idx >= 0 {
                    let n = self.nodes.as_slice()[idx]^;
                    if !n.defunct && self.is_node_live_in_tree(tree, node_id, n.binding) {
                        bits = n.state_bits;
                    }
                }
                let lo = u32(bits & 4294967295u64);
                let hi = u32((bits >> 32u64) & 4294967295u64);
                var words: [u32; 2] = [lo, hi];
                var body: Vec<u8> = Vec.new();
                dbus_append_u32_array(body~, words[0..2]);
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "au", body);
            }
            if idx < 0 {
                let rser = self.alloc_reply_serial();
                return DbusMessage.error_reply(rser, req.serial, "org.a11y.atspi.Error.DefunctNode", "node not found");
            }
            if atspi_bytes_eq(member, "GetRole") {
                let role = self.nodes.as_slice()[idx].atspi_role;
                var body: Vec<u8> = Vec.new();
                dbus_append_u32(body~, role);
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "u", body);
            }
            if atspi_bytes_eq(member, "GetName") {
                var body: Vec<u8> = Vec.new();
                dbus_append_str(body~, string.as_bytes(self.nodes.as_slice()[idx].name^));
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "s", body);
            }
            if atspi_bytes_eq(member, "GetChildCount") {
                var count: i32 = 0;
                let ns = self.nodes.as_slice();
                var ci: i64 = 0;
                while ci < ns.len() {
                    if ns[ci].parent_id == node_id {
                        count += 1;
                    }
                    ci += 1;
                }
                var body: Vec<u8> = Vec.new();
                dbus_append_i32(body~, count);
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "i", body);
            }
            if atspi_bytes_eq(member, "GetParent") {
                let pid = self.nodes.as_slice()[idx].parent_id;
                var body: Vec<u8> = Vec.new();
                if pid == 0u64 {
                    dbus_append_str(body~, "/org/a11y/atspi/null");
                } else {
                    let ppath = build_atspi_object_path(pid);
                    dbus_append_str(body~, string.as_bytes(ppath^));
                }
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "o", body);
            }
        }

        if idx < 0 {
            self.rejected_actions_count += 1u64;
            let rser = self.alloc_reply_serial();
            return DbusMessage.error_reply(rser, req.serial, "org.a11y.atspi.Error.DefunctNode", "node not found");
        }
        let binding = self.nodes.as_slice()[idx].binding;
        let amask = self.nodes.as_slice()[idx].action_mask;

        // 2. org.a11y.atspi.Action
        if atspi_bytes_eq(iface, "org.a11y.atspi.Action") {
            if atspi_bytes_eq(member, "GetNActions") {
                var nact: i32 = 0;
                if (amask & (zui_host.act_click() | zui_host.act_toggle())) != 0u32 { nact += 1; }
                if (amask & zui_host.act_cancel()) != 0u32 { nact += 1; }
                var body: Vec<u8> = Vec.new();
                dbus_append_i32(body~, nact);
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "i", body);
            }
            if atspi_bytes_eq(member, "DoAction") {
                var act_index: i32 = 0;
                let bsl = req.body.as_slice();
                if bsl.len() >= 4 {
                    let _ = dbus_read_i32(bsl, 0, bsl.len(), act_index~);
                }
                let bit = if act_index == 1 && (amask & zui_host.act_cancel()) != 0u32 {
                    zui_host.act_cancel()
                } else if (amask & zui_host.act_toggle()) != 0u32 {
                    zui_host.act_toggle()
                } else {
                    zui_host.act_click()
                };
                let sreq = zui_host.SemanticsActionRequest {
                    root: self.root,
                    tree_gen: self.tree_gen,
                    node_id: node_id,
                    binding: binding,
                    action_bit: bit,
                    item_key: zui_abi.ItemKey.invalid(),
                };
                let outcome = tree.validate_action(sreq);
                return self.outcome_to_dbus_reply(req.serial, outcome);
            }
        }

        // 3. org.a11y.atspi.Component
        if atspi_bytes_eq(iface, "org.a11y.atspi.Component") {
            if atspi_bytes_eq(member, "GrabFocus") {
                let sreq = zui_host.SemanticsActionRequest {
                    root: self.root,
                    tree_gen: self.tree_gen,
                    node_id: node_id,
                    binding: binding,
                    action_bit: zui_host.act_focus(),
                    item_key: zui_abi.ItemKey.invalid(),
                };
                let outcome = tree.validate_action(sreq);
                return self.outcome_to_dbus_reply(req.serial, outcome);
            }
            if atspi_bytes_eq(member, "GetExtents") {
                if !self.is_node_live_in_tree(tree, node_id, binding) {
                    let rser = self.alloc_reply_serial();
                    return DbusMessage.error_reply(rser, req.serial, "org.a11y.atspi.Error.StaleTree", "tree or binding stale");
                }
                let n = self.nodes.as_slice()[idx]^;
                if !n.has_bounds {
                    let rser = self.alloc_reply_serial();
                    return DbusMessage.error_reply(rser, req.serial, "org.a11y.atspi.Error.BoundsUnavailable", "surface bounds invalidated");
                }
                var body: Vec<u8> = Vec.new();
                dbus_append_i32(body~, i32(zui_abi.f64_round(n.bounds.x)));
                dbus_append_i32(body~, i32(zui_abi.f64_round(n.bounds.y)));
                dbus_append_i32(body~, i32(zui_abi.f64_round(n.bounds.w)));
                dbus_append_i32(body~, i32(zui_abi.f64_round(n.bounds.h)));
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "(iiii)", body);
            }
        }

        // 4. org.a11y.atspi.EditableText
        if atspi_bytes_eq(iface, "org.a11y.atspi.EditableText") {
            if atspi_bytes_eq(member, "SetTextContents") {
                var new_text = string.empty();
                let bsl = req.body.as_slice();
                if dbus_read_str(bsl, 0, bsl.len(), new_text~) < 0 {
                    let rser = self.alloc_reply_serial();
                    return DbusMessage.error_reply(rser, req.serial, "org.freedesktop.DBus.Error.InvalidArgs", "expected string body");
                }
                let sreq = zui_host.SemanticsActionRequest {
                    root: self.root,
                    tree_gen: self.tree_gen,
                    node_id: node_id,
                    binding: binding,
                    action_bit: zui_host.act_set_value(),
                    item_key: zui_abi.ItemKey.invalid(),
                };
                let outcome = tree.validate_action(sreq);
                let ok = outcome match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
                if ok {
                    string.clear(self.last_set_text_payload~);
                    string.append(self.last_set_text_payload~, string.as_bytes(new_text^), 65536) match { .ok(_) => {} .err(_) => {} };
                }
                return self.outcome_to_dbus_reply(req.serial, outcome);
            }
        }

        // 5. org.a11y.atspi.Value
        if atspi_bytes_eq(iface, "org.a11y.atspi.Value") {
            if atspi_bytes_eq(member, "SetCurrentValue") {
                var v: f64 = 0.0;
                let bsl = req.body.as_slice();
                if dbus_read_f64(bsl, 0, bsl.len(), v~) < 0 {
                    let rser = self.alloc_reply_serial();
                    return DbusMessage.error_reply(rser, req.serial, "org.freedesktop.DBus.Error.InvalidArgs", "expected double body");
                }
                let sreq = zui_host.SemanticsActionRequest {
                    root: self.root,
                    tree_gen: self.tree_gen,
                    node_id: node_id,
                    binding: binding,
                    action_bit: zui_host.act_set_value(),
                    item_key: zui_abi.ItemKey.invalid(),
                };
                let outcome = tree.validate_action(sreq);
                let ok = outcome match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
                if ok {
                    self.last_set_value_f64 = v;
                }
                return self.outcome_to_dbus_reply(req.serial, outcome);
            }
            if atspi_bytes_eq(member, "GetCurrentValue") {
                var body: Vec<u8> = Vec.new();
                dbus_append_f64(body~, self.last_set_value_f64);
                let rser = self.alloc_reply_serial();
                return DbusMessage.method_return(rser, req.serial, "d", body);
            }
        }

        let rser = self.alloc_reply_serial();
        return DbusMessage.error_reply(rser, req.serial, "org.freedesktop.DBus.Error.UnknownMethod", "unsupported AT-SPI method");
    }

    // Receive one binary D-Bus v1 call over AF_UNIX `fd`, dispatch it, and write back the binary reply.
    pub fn serve_one_dbus_call_on_fd(
        self~,
        fd: i32,
        tree: zui_host.SemanticsTree^,
        timeout_ms: i32
    ) -> bool {
        let req = dbus_recv_message(fd, timeout_ms) match {
            Option.Some(m) => m,
            Option.None() => { return false; }
        };
        let reply = self.dispatch_atspi_dbus_call(tree, req^);
        return dbus_send_message(fd, reply^);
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

pub enum VkFrameCompileError {
    DeviceLost,
    StaleSurface,
    DeviceMismatch,
    StaleEnvRev,
    FrameNotReady,
    InvalidPlan(zui_gfx.PlanValidationError),
}

// Queued Vulkan swapchain presentation handle separating compile & GPU queue readiness
// from real swapchain completion (`complete_present`).
pub struct PendingVulkanPresent {
    pub candidate: zui_host.PresentCandidate,
    pub ticket_id: u64,
    pub compiled_passes: i64,
    pub valid: bool,
}

impl PendingVulkanPresent {
    pub fn invalid(candidate: zui_host.PresentCandidate) -> PendingVulkanPresent {
        return PendingVulkanPresent {
            candidate: candidate,
            ticket_id: 0u64,
            compiled_passes: 0,
            valid: false,
        };
    }
}

fn prepared_frame_candidate(
    frame: zui_gfx.PreparedFrame^,
    covered_layout_rev: u64,
    covered_paint_rev: u64
) -> zui_host.PresentCandidate {
    var w_px: i64 = 0;
    var h_px: i64 = 0;
    let ps = frame.passes.passes.as_slice();
    if ps.len() > 0 {
        let last = ps[ps.len() - 1]^;
        w_px = last.desc.scissor.w;
        h_px = last.desc.scissor.h;
    }
    return zui_host.PresentCandidate {
        surface: frame.surface,
        device: frame.device,
        env_rev: frame.env_rev,
        output_seq: frame.output_seq.seq,
        covered_layout_rev: covered_layout_rev,
        covered_paint_rev: covered_paint_rev,
        width_px: w_px,
        height_px: h_px,
    };
}

fn vk_compile_error_to_outcome(e: VkFrameCompileError) -> zui_host.PresentOutcome {
    return e match {
        VkFrameCompileError.DeviceLost => zui_host.PresentOutcome.RejectedDeviceLost,
        VkFrameCompileError.DeviceMismatch => zui_host.PresentOutcome.RejectedDeviceLost,
        VkFrameCompileError.StaleSurface => zui_host.PresentOutcome.RejectedStaleSurface,
        VkFrameCompileError.StaleEnvRev => zui_host.PresentOutcome.RejectedStaleEnv,
        VkFrameCompileError.FrameNotReady => zui_host.PresentOutcome.DeferredBackpressure,
        VkFrameCompileError.InvalidPlan(_) => zui_host.PresentOutcome.DeferredBackpressure,
    };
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
    pub min_env_rev: u64,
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
            min_env_rev: 0u64,
            compiled_pass_count: 0,
            device_lost_events: 0,
            out_of_date_events: 0,
        };
    }

    // Monotonically advance the minimum acceptable LayoutEnv revision for compiled frames.
    pub fn on_env_changed(self~, env_rev: u64) {
        if env_rev > self.min_env_rev {
            self.min_env_rev = env_rev;
        }
    }

    // Validate RenderPlan first, reject if GPU device is lost, lower to Vulkan, and emit
    // VkAttachmentDescriptions preserving HUD LOAD, transient MSAA/stencil, and resolves.
    pub fn compile_render_plan(
        self~,
        plan: zui_gfx.RenderPlan^
    ) -> VkCompiledPlan!zui_gfx.PlanValidationError {
        plan.validate()!;
        if !self.device_state.alive {
            return .err(zui_gfx.PlanValidationError.EmptyColorAttachments(0u64));
        }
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

    // Lifecycle-checked plan compilation verifying device alive, device identity,
    // active surface attachment, and env_rev freshness (§6.5).
    // Compiling only produces a submittable VkCompiledPlan and never mutates HostDriver dirty state.
    pub fn compile_render_plan_checked(
        self~,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        plan: zui_gfx.RenderPlan^
    ) -> VkCompiledPlan!VkFrameCompileError {
        if !self.device_state.alive {
            return .err(VkFrameCompileError.DeviceLost);
        }
        if !device.eq(self.device_state.device) {
            return .err(VkFrameCompileError.DeviceMismatch);
        }
        if !self.device_state.is_surface_attached(surface) {
            return .err(VkFrameCompileError.StaleSurface);
        }
        if plan.env_rev < self.min_env_rev {
            return .err(VkFrameCompileError.StaleEnvRev);
        }
        return self.compile_render_plan(plan) match {
            .ok(compiled) => compiled,
            .err(e) => .err(VkFrameCompileError.InvalidPlan(e)),
        };
    }

    // Compile a full PreparedFrame verifying device liveness, device identity,
    // surface attachment, env_rev freshness & plan consistency, readiness, and RenderPlan validity.
    // Compiling only produces a submittable VkCompiledPlan and never mutates HostDriver dirty state.
    pub fn compile_prepared_frame(
        self~,
        frame: zui_gfx.PreparedFrame^
    ) -> VkCompiledPlan!VkFrameCompileError {
        if !self.device_state.alive {
            return .err(VkFrameCompileError.DeviceLost);
        }
        if !frame.device.eq(self.device_state.device)
            || !frame.passes.device.eq(self.device_state.device)
        {
            return .err(VkFrameCompileError.DeviceMismatch);
        }
        if !self.device_state.is_surface_attached(frame.surface)
            || !frame.passes.surface.eq(frame.surface)
        {
            return .err(VkFrameCompileError.StaleSurface);
        }
        if frame.env_rev == 0u64
            || frame.env_rev < self.min_env_rev
            || frame.passes.env_rev < self.min_env_rev
            || frame.env_rev != frame.passes.env_rev
        {
            return .err(VkFrameCompileError.StaleEnvRev);
        }
        let ready = frame.status match {
            zui_gfx.PreparedStatus.Ready => true,
            _ => false,
        };
        if !ready {
            return .err(VkFrameCompileError.FrameNotReady);
        }
        return self.compile_render_plan(frame.passes^) match {
            .ok(compiled) => compiled,
            .err(e) => .err(VkFrameCompileError.InvalidPlan(e)),
        };
    }

    // Standalone backend submission entry: without a `HostDriver`, an independent
    // `VulkanBackend` can only validate backend-known state (`device`, attached `surface`,
    // `min_env_rev`, readiness, and plan validity) BEFORE compiling or touching GPU tickets.
    // Host-coupled applications MUST use `WaylandHost.prepare_vulkan_present` /
    // `WaylandHost.complete_vulkan_present` (or `prepare_and_queue_present` / `complete_present`)
    // and `WaylandHost.on_xdg_toplevel_configure_with_vulkan` so live host target validation
    // and `min_env_rev` synchronization are always enforced together.
    pub fn submit_prepared_frame_outcome(
        self~,
        frame: zui_gfx.PreparedFrame^
    ) -> zui_host.PresentOutcome {
        return self.compile_prepared_frame(frame) match {
            .ok(_) => {
                let ticket = self.device_state.begin_frame_ticket(
                    frame.root,
                    frame.surface,
                    frame.env_rev,
                    frame.output_seq
                ) match {
                    Option.Some(t) => t,
                    Option.None() => {
                        if !self.device_state.alive {
                            return zui_host.PresentOutcome.RejectedDeviceLost;
                        }
                        if !self.device_state.is_surface_attached(frame.surface) {
                            return zui_host.PresentOutcome.RejectedStaleSurface;
                        }
                        return zui_host.PresentOutcome.DeferredBackpressure;
                    }
                };
                if !self.device_state.submit_ticket(ticket.ticket_id) {
                    if !self.device_state.alive {
                        return zui_host.PresentOutcome.RejectedDeviceLost;
                    }
                    if !self.device_state.is_surface_attached(frame.surface) {
                        return zui_host.PresentOutcome.RejectedStaleSurface;
                    }
                    return zui_host.PresentOutcome.DeferredBackpressure;
                }
                let live = self.device_state.complete_ticket(ticket.ticket_id);
                if !live {
                    if !self.device_state.alive {
                        return zui_host.PresentOutcome.RejectedDeviceLost;
                    }
                    return zui_host.PresentOutcome.RejectedStaleSurface;
                }
                self.on_env_changed(frame.env_rev);
                zui_host.PresentOutcome.Accepted
            }
            .err(e) => vk_compile_error_to_outcome(e),
        };
    }

    // Stage 1+2 (Compile & Queue ONLY — NEVER clears HostDriver dirty flags!):
    // Validates the unified `PresentCandidate` against `driver` AND compiles `frame`
    // BEFORE touching swapchain/device queue state. On success, submits a GPU FrameTicket
    // and returns `(PresentOutcome.Accepted, PendingVulkanPresent)` without calling
    // `driver.on_present_receipt(...)`.
    pub fn prepare_and_queue_present(
        self~,
        driver: zui_host.HostDriver^,
        frame: zui_gfx.PreparedFrame^,
        covered_layout_rev: u64,
        covered_paint_rev: u64
    ) -> (zui_host.PresentOutcome, PendingVulkanPresent) {
        self.on_env_changed(driver.env.rev);
        let cand = prepared_frame_candidate(frame, covered_layout_rev, covered_paint_rev);
        let pre_out = driver.validate_present_candidate(cand);
        if !pre_out.is_accepted() {
            return (pre_out, PendingVulkanPresent.invalid(cand));
        }
        let same_presented_target = driver.last_presented_surface.eq(driver.surface)
            && driver.last_presented_device.eq(driver.device)
            && driver.last_presented_env_rev == driver.env.rev;
        if same_presented_target && cand.output_seq <= driver.last_presented_output_seq {
            return (zui_host.PresentOutcome.RejectedStaleEnv, PendingVulkanPresent.invalid(cand));
        }

        let compiled_passes: i64 = self.compile_prepared_frame(frame) match {
            .ok(compiled) => compiled.passes.len(),
            .err(e) => {
                return (vk_compile_error_to_outcome(e), PendingVulkanPresent.invalid(cand));
            }
        };

        let ticket = self.device_state.begin_frame_ticket(
            frame.root,
            frame.surface,
            frame.env_rev,
            frame.output_seq
        ) match {
            Option.Some(t) => t,
            Option.None() => {
                let err_out = if !self.device_state.alive {
                    zui_host.PresentOutcome.RejectedDeviceLost
                } else if !self.device_state.is_surface_attached(frame.surface) {
                    zui_host.PresentOutcome.RejectedStaleSurface
                } else {
                    zui_host.PresentOutcome.DeferredBackpressure
                };
                return (err_out, PendingVulkanPresent.invalid(cand));
            }
        };

        if !self.device_state.submit_ticket(ticket.ticket_id) {
            let err_out = if !self.device_state.alive {
                zui_host.PresentOutcome.RejectedDeviceLost
            } else if !self.device_state.is_surface_attached(frame.surface) {
                zui_host.PresentOutcome.RejectedStaleSurface
            } else {
                zui_host.PresentOutcome.DeferredBackpressure
            };
            return (err_out, PendingVulkanPresent.invalid(cand));
        }

        return (
            zui_host.PresentOutcome.Accepted,
            PendingVulkanPresent {
                candidate: cand,
                ticket_id: ticket.ticket_id,
                compiled_passes: compiled_passes,
                valid: true,
            }
        );
    }

    // Stage 3 (Actual Swapchain Completion & Receipt Confirmation):
    // Completes the GPU FrameTicket and delivers `pending.candidate.into_receipt(...)`
    // to `driver.on_present_receipt(...)` ONLY when swapchain presentation actually completes.
    pub fn complete_present(
        self~,
        driver: zui_host.HostDriver~,
        pending: PendingVulkanPresent,
        swapchain_outcome: zui_host.PresentOutcome
    ) -> zui_host.PresentOutcome {
        self.on_env_changed(driver.env.rev);
        var ticket_live = false;
        if pending.valid && pending.ticket_id != 0u64 {
            ticket_live = self.device_state.complete_ticket(pending.ticket_id);
        }

        var eff_out = swapchain_outcome;
        if eff_out.is_accepted() {
            if !pending.valid {
                let recheck = driver.validate_present_candidate(pending.candidate);
                eff_out = if !recheck.is_accepted() {
                    recheck
                } else {
                    zui_host.PresentOutcome.DeferredBackpressure
                };
            } else if !ticket_live {
                if !self.device_state.alive || !pending.candidate.device.eq(self.device_state.device) {
                    eff_out = zui_host.PresentOutcome.RejectedDeviceLost;
                } else {
                    eff_out = zui_host.PresentOutcome.RejectedStaleSurface;
                }
            } else {
                let live_check = driver.validate_present_candidate(pending.candidate);
                if !live_check.is_accepted() {
                    eff_out = live_check;
                }
            }
        }

        let applied = driver.on_present_receipt(pending.candidate.into_receipt(eff_out));
        if eff_out.is_accepted() && !applied {
            return zui_host.PresentOutcome.RejectedStaleEnv;
        }
        return eff_out;
    }

    // Convenience synchronous wrapper separating unified candidate validation + compile/queue
    // (`prepare_and_queue_present`) from swapchain completion (`complete_present`).
    pub fn submit_prepared_frame_for_driver(
        self~,
        driver: zui_host.HostDriver~,
        frame: zui_gfx.PreparedFrame^,
        covered_layout_rev: u64,
        covered_paint_rev: u64
    ) -> zui_host.PresentOutcome {
        let (queue_out, pending) = self.prepare_and_queue_present(
            driver,
            frame,
            covered_layout_rev,
            covered_paint_rev
        );
        if !queue_out.is_accepted() {
            let _ = driver.on_present_receipt(pending.candidate.into_receipt(queue_out));
            return queue_out;
        }
        return self.complete_present(driver, pending, zui_host.PresentOutcome.Accepted);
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
            self.on_env_changed(driver.env.rev);
            return VkResultAction.SurfaceRecreated(new_surf);
        }
        return VkResultAction.Continue;
    }
}

// ============================================================================
// Part 5: Real Linux X11 Live OS Window Host (`X11LiveWindow`, `X11OsEvent`)
// ============================================================================
// Verified against `/usr/include/X11/Xlib.h` & `/usr/include/X11/Xutil.h` on
// Linux x86_64 LP64:
//   sizeof(XEvent) = 192, sizeof(Window/Atom/Time/KeySym) = 8
//   XEvent.type = 0 (i32)
//   XButtonEvent: time=56 (u64), x=64 (i32), y=68 (i32), state=80 (u32), button=84 (u32)
//   XMotionEvent: time=56 (u64), x=64 (i32), y=68 (i32), state=80 (u32)
//   XKeyEvent:    time=56 (u64), x=64 (i32), y=68 (i32), state=80 (u32), keycode=84 (u32)
//   XConfigureEvent: x=48 (i32), y=52 (i32), width=56 (i32), height=60 (i32)
//   XClientMessageEvent: message_type=40 (u64), format=48 (i32), data.l[0]=56 (u64)

fn x11_make_cstr(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(s.len() + 1);
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
}

fn x11_dlsym(lib: c_handle, name: [u8]^) -> c_handle {
    if lib == c_null() { return c_null(); }
    let cs = x11_make_cstr(name);
    let sl = cs.as_slice();
    trust {
        return dlsym(lib, sl[0].^&);
    }
}

fn x11_read_u32_le(buf: [u8]^, off: i64) -> u32 {
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

fn x11_read_i32_le(buf: [u8]^, off: i64) -> i32 {
    let u = u64(x11_read_u32_le(buf, off));
    if u >= 2147483648u64 {
        return i32(i64(u) - 4294967296);
    }
    return i32(u);
}

fn x11_read_u64_le(buf: [u8]^, off: i64) -> u64 {
    let lo = u64(x11_read_u32_le(buf, off));
    let hi = u64(x11_read_u32_le(buf, off + 4));
    return lo | (hi << 32u64);
}

// --- Typed dynamic libX11.so.6 C ABI invocation wrappers ---

fn call_x_open_display(sym: c_handle, name: c_handle) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> c_handle>()).*;
        return f(name);
    }
}

fn call_x_close_display(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

fn call_x_default_screen(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

fn call_x_root_window(sym: c_handle, display: c_handle, screen: i32) -> u64 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> u64>()).*;
        return f(display, screen);
    }
}

fn call_x_default_visual(sym: c_handle, display: c_handle, screen: i32) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> c_handle>()).*;
        return f(display, screen);
    }
}

fn call_x_default_depth(sym: c_handle, display: c_handle, screen: i32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> i32>()).*;
        return f(display, screen);
    }
}

fn call_x_default_gc(sym: c_handle, display: c_handle, screen: i32) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> c_handle>()).*;
        return f(display, screen);
    }
}

fn call_x_black_pixel(sym: c_handle, display: c_handle, screen: i32) -> u64 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> u64>()).*;
        return f(display, screen);
    }
}

fn call_x_create_simple_window(
    sym: c_handle,
    display: c_handle,
    parent: u64,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    border_width: u32,
    border: u64,
    background: u64
) -> u64 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, i32, i32, u32, u32, u32, u64, u64) -> u64>()).*;
        return f(display, parent, x, y, width, height, border_width, border, background);
    }
}

fn call_x_destroy_window(sym: c_handle, display: c_handle, w: u64) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64) -> i32>()).*;
        return f(display, w);
    }
}

fn call_x_store_name(sym: c_handle, display: c_handle, w: u64, name_cstr: [u8]^) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u8^&) -> i32>()).*;
        return f(display, w, name_cstr[0].^&);
    }
}

fn call_x_intern_atom(sym: c_handle, display: c_handle, atom_cstr: [u8]^, only_if_exists: i32) -> u64 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8^&, i32) -> u64>()).*;
        return f(display, atom_cstr[0].^&, only_if_exists);
    }
}

fn call_x_set_wm_protocols(sym: c_handle, display: c_handle, w: u64, proto: u64~, count: i32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64~&, i32) -> i32>()).*;
        return f(display, w, proto.*.~&, count);
    }
}

fn call_x_change_property(
    sym: c_handle,
    display: c_handle,
    w: u64,
    property: u64,
    prop_type: u64,
    format: i32,
    mode: i32,
    data: [u8]^,
    nelements: i32
) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64, u64, i32, i32, u8^&, i32) -> i32>()).*;
        return f(display, w, property, prop_type, format, mode, data[0].^&, nelements);
    }
}

fn call_x_select_input(sym: c_handle, display: c_handle, w: u64, event_mask: i64) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, i64) -> i32>()).*;
        return f(display, w, event_mask);
    }
}

fn call_x_map_window(sym: c_handle, display: c_handle, w: u64) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64) -> i32>()).*;
        return f(display, w);
    }
}

fn call_x_flush(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

fn call_x_sync(sym: c_handle, display: c_handle, discard: i32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> i32>()).*;
        return f(display, discard);
    }
}

fn call_x_pending(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

fn call_x_next_event(sym: c_handle, display: c_handle, ev_buf: [u8]~) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8~&) -> i32>()).*;
        return f(display, ev_buf[0].~&);
    }
}

fn call_x_lookup_keysym(sym: c_handle, ev_buf: [u8]~, index: i32) -> u64 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(u8~&, i32) -> u64>()).*;
        return f(ev_buf[0].~&, index);
    }
}

fn call_x_lookup_string(sym: c_handle, ev_buf: [u8]~, out_buf: [u8]~, buf_len: i32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(u8~&, u8~&, i32, c_handle, c_handle) -> i32>()).*;
        return f(ev_buf[0].~&, out_buf[0].~&, buf_len, c_null(), c_null());
    }
}

fn call_x_connection_number(sym: c_handle, display: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(display);
    }
}

fn call_x_refresh_keyboard_mapping(sym: c_handle, ev_buf: [u8]~) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(u8~&) -> i32>()).*;
        return f(ev_buf[0].~&);
    }
}

fn call_x_create_image(
    sym: c_handle,
    display: c_handle,
    visual: c_handle,
    depth: u32,
    format: i32,
    offset: i32,
    data: c_handle,
    width: u32,
    height: u32,
    bitmap_pad: i32,
    bytes_per_line: i32
) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, c_handle, u32, i32, i32, c_handle, u32, u32, i32, i32) -> c_handle>()).*;
        return f(display, visual, depth, format, offset, data, width, height, bitmap_pad, bytes_per_line);
    }
}

fn call_x_put_image(
    sym: c_handle,
    display: c_handle,
    drawable: u64,
    gc: c_handle,
    image: c_handle,
    src_x: i32,
    src_y: i32,
    dest_x: i32,
    dest_y: i32,
    width: u32,
    height: u32
) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, c_handle, c_handle, i32, i32, i32, i32, u32, u32) -> i32>()).*;
        return f(display, drawable, gc, image, src_x, src_y, dest_x, dest_y, width, height);
    }
}

fn call_x_destroy_image(sym: c_handle, image: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(image);
    }
}

// --- X11 Input Translation Helpers ---

fn x11_modifiers_from_state(state: u32) -> zui_abi.Modifiers {
    return zui_abi.Modifiers.new(
        (state & 1u32) != 0u32,   // ShiftMask = 0x1
        (state & 4u32) != 0u32,   // ControlMask = 0x4
        (state & 8u32) != 0u32,   // Mod1Mask = 0x8 (Alt)
        (state & 64u32) != 0u32,  // Mod4Mask = 0x40 (Super/Meta)
    );
}

fn x11_button_bits_from_state(state: u32) -> u32 {
    var bits: u32 = 0u32;
    if (state & 256u32) != 0u32 { bits = bits | 1u32; }   // Button1Mask = 0x100 -> Left
    if (state & 1024u32) != 0u32 { bits = bits | 2u32; }  // Button3Mask = 0x400 -> Right
    if (state & 512u32) != 0u32 { bits = bits | 4u32; }   // Button2Mask = 0x200 -> Middle
    return bits;
}

fn x11_button_mask_for_code(button: u32) -> u32 {
    if button == 1u32 { return 1u32; } // Left
    if button == 3u32 { return 2u32; } // Right
    if button == 2u32 { return 4u32; } // Middle
    return 0u32;
}

pub fn x11_keysym_to_intent(keysym: u64, mods: zui_abi.Modifiers) -> zui_abi.KeyIntent {
    // Ctrl / Meta editing & navigation shortcuts
    if mods.ctrl || mods.meta {
        if keysym == 102u64 || keysym == 70u64 { return zui_abi.KeyIntent.Find; }      // f / F
        if keysym == 99u64 || keysym == 67u64 { return zui_abi.KeyIntent.Copy; }       // c / C
        if keysym == 120u64 || keysym == 88u64 { return zui_abi.KeyIntent.Cut; }       // x / X
        if keysym == 118u64 || keysym == 86u64 { return zui_abi.KeyIntent.Paste; }     // v / V
        if keysym == 97u64 || keysym == 65u64 { return zui_abi.KeyIntent.SelectAll; }  // a / A
        if keysym == 122u64 || keysym == 90u64 {                                       // z / Z
            if mods.shift { return zui_abi.KeyIntent.Redo; }
            return zui_abi.KeyIntent.Undo;
        }
        if keysym == 121u64 || keysym == 89u64 { return zui_abi.KeyIntent.Redo; }      // y / Y
    }

    // Standard X11 KeySym constants (verified against /usr/include/X11/keysymdef.h)
    if keysym == 65293u64 || keysym == 65421u64 { return zui_abi.KeyIntent.Confirm; }   // XK_Return (0xff0d) / XK_KP_Enter (0xff8d)
    if keysym == 65307u64 { return zui_abi.KeyIntent.Cancel; }                          // XK_Escape (0xff1b)
    if keysym == 65289u64 {                                                             // XK_Tab (0xff09)
        if mods.shift { return zui_abi.KeyIntent.TabPrev; }
        return zui_abi.KeyIntent.TabNext;
    }
    if keysym == 65056u64 { return zui_abi.KeyIntent.TabPrev; }                         // XK_ISO_Left_Tab (0xfe20)
    if keysym == 65288u64 { return zui_abi.KeyIntent.Backspace; }                       // XK_BackSpace (0xff08)
    if keysym == 65535u64 { return zui_abi.KeyIntent.Delete; }                          // XK_Delete (0xffff)
    if keysym == 65362u64 { return zui_abi.KeyIntent.ArrowUp; }                         // XK_Up (0xff52)
    if keysym == 65364u64 { return zui_abi.KeyIntent.ArrowDown; }                       // XK_Down (0xff54)
    if keysym == 65361u64 { return zui_abi.KeyIntent.ArrowLeft; }                       // XK_Left (0xff51)
    if keysym == 65363u64 { return zui_abi.KeyIntent.ArrowRight; }                      // XK_Right (0xff53)
    if keysym == 65360u64 { return zui_abi.KeyIntent.Home; }                            // XK_Home (0xff50)
    if keysym == 65367u64 { return zui_abi.KeyIntent.End; }                             // XK_End (0xff57)
    if keysym == 65365u64 { return zui_abi.KeyIntent.PageUp; }                          // XK_Page_Up (0xff55)
    if keysym == 65366u64 { return zui_abi.KeyIntent.PageDown; }                        // XK_Page_Down (0xff56)
    if keysym == 32u64 { return zui_abi.KeyIntent.Space; }                              // XK_space (0x0020)
    return zui_abi.KeyIntent.None;
}

fn x11_push_utf8_scalar(out: Vec<u8>~, cp: u64) {
    // Skip UTF-16 surrogates (0xd800..=0xdfff) and out-of-range scalars (> 0x10ffff).
    if (cp >= 55296u64 && cp <= 57343u64) || cp > 1114111u64 {
        return;
    }
    if cp <= 127u64 {
        if cp >= 32u64 && cp <= 126u64 {
            out.push(u8(cp));
        }
        return;
    }
    if cp <= 2047u64 {
        out.push(u8(192u64 | (cp >> 6u64)));
        out.push(u8(128u64 | (cp & 63u64)));
        return;
    }
    if cp <= 65535u64 {
        out.push(u8(224u64 | (cp >> 12u64)));
        out.push(u8(128u64 | ((cp >> 6u64) & 63u64)));
        out.push(u8(128u64 | (cp & 63u64)));
        return;
    }
    out.push(u8(240u64 | (cp >> 18u64)));
    out.push(u8(128u64 | ((cp >> 12u64) & 63u64)));
    out.push(u8(128u64 | ((cp >> 6u64) & 63u64)));
    out.push(u8(128u64 | (cp & 63u64)));
}

pub fn x11_keysym_to_utf8(keysym: u64, mods: zui_abi.Modifiers) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    // Keyboard shortcuts (Ctrl/Alt/Meta) are never text input.
    if mods.ctrl || mods.alt || mods.meta {
        return out;
    }
    // Printable ASCII (0x20..=0x7e)
    if keysym >= 32u64 && keysym <= 126u64 {
        out.push(u8(keysym));
        return out;
    }
    // Keypad digits XK_KP_0..XK_KP_9 (0xffb0..=0xffb9)
    if keysym >= 65456u64 && keysym <= 65465u64 {
        out.push(u8(48u64 + (keysym - 65456u64)));
        return out;
    }
    // Latin-1 printable (0xa0..=0xff) -> 2-byte UTF-8
    if keysym >= 160u64 && keysym <= 255u64 {
        x11_push_utf8_scalar(out~, keysym);
        return out;
    }
    // Standard X11 Unicode keysym: (keysym & 0xff000000) == 0x01000000 -> cp = keysym & 0x00ffffff
    if (keysym & 4278190080u64) == 16777216u64 {
        let cp = keysym & 16777215u64;
        x11_push_utf8_scalar(out~, cp);
        return out;
    }
    return out;
}

pub struct X11PointerTracker {
    pub is_down: bool,
    pub active_seq_gen: u64,
    pub last_x: f64,
    pub last_y: f64,
}

impl X11PointerTracker {
    pub fn new() -> X11PointerTracker {
        return X11PointerTracker {
            is_down: false,
            active_seq_gen: 0u64,
            last_x: 0.0,
            last_y: 0.0,
        };
    }

    pub fn on_button_down(
        self~,
        x: f64,
        y: f64,
        env_rev: u64,
        ts_ns: u64,
        buttons: u32,
        mods: zui_abi.Modifiers
    ) -> zui_abi.PointerEvent {
        if !self.is_down {
            self.active_seq_gen += 1u64;
            self.is_down = true;
        }
        self.last_x = x;
        self.last_y = y;
        var pe = zui_abi.PointerEvent.mouse(
            zui_abi.PointerPhase.Down,
            zui_abi.PointF.new(x, y),
            env_rev,
            self.active_seq_gen,
            ts_ns,
            buttons
        );
        pe.modifiers = mods;
        return pe;
    }

    pub fn on_motion(
        self~,
        x: f64,
        y: f64,
        env_rev: u64,
        ts_ns: u64,
        buttons: u32,
        mods: zui_abi.Modifiers
    ) -> zui_abi.PointerEvent {
        self.last_x = x;
        self.last_y = y;
        let gen = if self.is_down { self.active_seq_gen } else { 0u64 };
        var pe = zui_abi.PointerEvent.mouse(
            zui_abi.PointerPhase.Move,
            zui_abi.PointF.new(x, y),
            env_rev,
            gen,
            ts_ns,
            buttons
        );
        pe.modifiers = mods;
        return pe;
    }

    pub fn on_button_up(
        self~,
        x: f64,
        y: f64,
        env_rev: u64,
        ts_ns: u64,
        buttons: u32,
        mods: zui_abi.Modifiers
    ) -> zui_abi.PointerEvent {
        self.last_x = x;
        self.last_y = y;
        let gen = self.active_seq_gen;
        if buttons == 0u32 {
            self.is_down = false;
        }
        var pe = zui_abi.PointerEvent.mouse(
            zui_abi.PointerPhase.Up,
            zui_abi.PointF.new(x, y),
            env_rev,
            gen,
            ts_ns,
            buttons
        );
        pe.modifiers = mods;
        return pe;
    }

    pub fn on_focus_out(self~, env_rev: u64, ts_ns: u64) -> Option<zui_abi.PointerEvent> {
        if self.is_down {
            self.is_down = false;
            let pe = zui_abi.PointerEvent.mouse(
                zui_abi.PointerPhase.Cancel,
                zui_abi.PointF.new(self.last_x, self.last_y),
                env_rev,
                self.active_seq_gen,
                ts_ns,
                0u32
            );
            return Option.<zui_abi.PointerEvent>.Some(pe);
        }
        return Option.<zui_abi.PointerEvent>.None();
    }
}

pub struct X11KeyInput {
    pub key: zui_abi.KeyEvent,
    pub keysym: u64,
    pub text_utf8: Vec<u8>,
}

pub enum X11OsEvent {
    None,
    Expose,
    Resized(i64, i64),
    Pointer(zui_abi.PointerEvent),
    Scroll(f64, f64, f64, f64),
    Key(zui_abi.KeyEvent),
    KeyInput(X11KeyInput),
    FocusLost,
    CloseRequested,
}

pub struct X11LiveWindow {
    x11_dl: c_handle,
    display: c_handle,
    visual: c_handle,
    gc: c_handle,
    pub window: u64,
    pub screen: i32,
    pub depth: i32,
    pub width: i64,
    pub height: i64,
    pub is_open: bool,
    pub presented_frames: i64,
    pub pointer_tracker: X11PointerTracker,
    wm_delete_atom: u64,
    event_buf: Vec<u8>,
    key_str_buf: Vec<u8>,
    poll_buf: Vec<u8>,
    sym_x_close_display: c_handle,
    sym_x_destroy_window: c_handle,
    sym_x_flush: c_handle,
    sym_x_sync: c_handle,
    sym_x_pending: c_handle,
    sym_x_next_event: c_handle,
    sym_x_lookup_keysym: c_handle,
    sym_x_lookup_string: c_handle,
    sym_x_refresh_keyboard_mapping: c_handle,
    sym_x_connection_number: c_handle,
    sym_x_create_image: c_handle,
    sym_x_put_image: c_handle,
    sym_x_destroy_image: c_handle,
}

impl X11LiveWindow {
    pub fn open(title_utf8: [u8]^, width: i64, height: i64) -> Option<X11LiveWindow> {
        let lib_name = "libX11.so.6\0";
        var x11_dl = c_null();
        // RTLD_LAZY = 1
        trust { x11_dl = dlopen(lib_name[0].^&, 1); }
        if x11_dl == c_null() {
            return Option.<X11LiveWindow>.None();
        }

        let sym_open = x11_dlsym(x11_dl, "XOpenDisplay");
        let sym_close = x11_dlsym(x11_dl, "XCloseDisplay");
        let sym_screen = x11_dlsym(x11_dl, "XDefaultScreen");
        let sym_root = x11_dlsym(x11_dl, "XRootWindow");
        let sym_visual = x11_dlsym(x11_dl, "XDefaultVisual");
        let sym_depth = x11_dlsym(x11_dl, "XDefaultDepth");
        let sym_gc = x11_dlsym(x11_dl, "XDefaultGC");
        let sym_black = x11_dlsym(x11_dl, "XBlackPixel");
        let sym_create_win = x11_dlsym(x11_dl, "XCreateSimpleWindow");
        let sym_destroy_win = x11_dlsym(x11_dl, "XDestroyWindow");
        let sym_store_name = x11_dlsym(x11_dl, "XStoreName");
        let sym_intern_atom = x11_dlsym(x11_dl, "XInternAtom");
        let sym_set_wm_protocols = x11_dlsym(x11_dl, "XSetWMProtocols");
        let sym_change_prop = x11_dlsym(x11_dl, "XChangeProperty");
        let sym_select_input = x11_dlsym(x11_dl, "XSelectInput");
        let sym_map_win = x11_dlsym(x11_dl, "XMapWindow");
        let sym_flush = x11_dlsym(x11_dl, "XFlush");
        let sym_sync = x11_dlsym(x11_dl, "XSync");
        let sym_pending = x11_dlsym(x11_dl, "XPending");
        let sym_next_event = x11_dlsym(x11_dl, "XNextEvent");
        let sym_lookup_keysym = x11_dlsym(x11_dl, "XLookupKeysym");
        let sym_lookup_string = x11_dlsym(x11_dl, "XLookupString");
        let sym_refresh_mapping = x11_dlsym(x11_dl, "XRefreshKeyboardMapping");
        let sym_connection_number = x11_dlsym(x11_dl, "XConnectionNumber");
        let sym_create_image = x11_dlsym(x11_dl, "XCreateImage");
        let sym_put_image = x11_dlsym(x11_dl, "XPutImage");
        let sym_destroy_image = x11_dlsym(x11_dl, "XDestroyImage");

        if sym_open == c_null()
            || sym_close == c_null()
            || sym_screen == c_null()
            || sym_root == c_null()
            || sym_visual == c_null()
            || sym_depth == c_null()
            || sym_gc == c_null()
            || sym_black == c_null()
            || sym_create_win == c_null()
            || sym_destroy_win == c_null()
            || sym_store_name == c_null()
            || sym_intern_atom == c_null()
            || sym_set_wm_protocols == c_null()
            || sym_select_input == c_null()
            || sym_map_win == c_null()
            || sym_flush == c_null()
            || sym_sync == c_null()
            || sym_pending == c_null()
            || sym_next_event == c_null()
            || sym_lookup_keysym == c_null()
            || sym_create_image == c_null()
            || sym_put_image == c_null()
            || sym_destroy_image == c_null()
        {
            trust { let _ = dlclose(x11_dl); }
            return Option.<X11LiveWindow>.None();
        }

        // Open default DISPLAY (returns NULL cleanly when DISPLAY is unset or unreachable).
        let display = call_x_open_display(sym_open, c_null());
        if display == c_null() {
            trust { let _ = dlclose(x11_dl); }
            return Option.<X11LiveWindow>.None();
        }

        let eff_w = zui_abi.i64_max(1, width);
        let eff_h = zui_abi.i64_max(1, height);
        let screen = call_x_default_screen(sym_screen, display);
        let root_win = call_x_root_window(sym_root, display, screen);
        let visual = call_x_default_visual(sym_visual, display, screen);
        let depth = call_x_default_depth(sym_depth, display, screen);
        let gc = call_x_default_gc(sym_gc, display, screen);
        let bg = call_x_black_pixel(sym_black, display, screen);

        let window = call_x_create_simple_window(
            sym_create_win,
            display,
            root_win,
            0,
            0,
            u32(eff_w),
            u32(eff_h),
            0u32,
            bg,
            bg
        );
        if window == 0u64 {
            let _ = call_x_close_display(sym_close, display);
            trust { let _ = dlclose(x11_dl); }
            return Option.<X11LiveWindow>.None();
        }

        // Set window title via WM_NAME (XStoreName) and EWMH _NET_WM_NAME (UTF8_STRING).
        let title_cstr = x11_make_cstr(title_utf8);
        let _ = call_x_store_name(sym_store_name, display, window, title_cstr.as_slice());
        if sym_change_prop != c_null() && title_utf8.len() > 0 {
            let net_wm_name = x11_make_cstr("_NET_WM_NAME");
            let utf8_str = x11_make_cstr("UTF8_STRING");
            let atom_net_wm_name = call_x_intern_atom(sym_intern_atom, display, net_wm_name.as_slice(), 0);
            let atom_utf8 = call_x_intern_atom(sym_intern_atom, display, utf8_str.as_slice(), 0);
            if atom_net_wm_name != 0u64 && atom_utf8 != 0u64 {
                // format = 8, PropModeReplace = 0
                let _ = call_x_change_property(
                    sym_change_prop,
                    display,
                    window,
                    atom_net_wm_name,
                    atom_utf8,
                    8,
                    0,
                    title_utf8,
                    i32(title_utf8.len())
                );
            }
        }

        // Register WM_DELETE_WINDOW protocol so window manager close requests arrive as ClientMessage.
        let wm_del_cstr = x11_make_cstr("WM_DELETE_WINDOW");
        var wm_delete_atom = call_x_intern_atom(sym_intern_atom, display, wm_del_cstr.as_slice(), 0);
        if wm_delete_atom != 0u64 {
            let _ = call_x_set_wm_protocols(sym_set_wm_protocols, display, window, wm_delete_atom~, 1);
        }

        // KeyPressMask(0x1) | KeyReleaseMask(0x2) | ButtonPressMask(0x4) | ButtonReleaseMask(0x8)
        // | PointerMotionMask(0x40) | ExposureMask(0x8000) | StructureNotifyMask(0x20000)
        // | FocusChangeMask(0x200000) = 0x22804f (2261071)
        let event_mask: i64 = 2261071;
        let _ = call_x_select_input(sym_select_input, display, window, event_mask);
        let _ = call_x_map_window(sym_map_win, display, window);
        let _ = call_x_sync(sym_sync, display, 0);
        let _ = call_x_flush(sym_flush, display);

        // Pre-allocate reusable 192-byte XEvent buffer (sizeof(XEvent) == 192 on x86_64).
        var ev_buf: Vec<u8> = Vec.new();
        let _ = ev_buf.reserve(192);
        var i: i64 = 0;
        while i < 192 {
            ev_buf.push(0u8);
            i += 1;
        }

        // Pre-allocate reusable 32-byte XLookupString buffer and 8-byte struct pollfd buffer.
        var key_str_buf: Vec<u8> = Vec.new();
        let _ = key_str_buf.reserve(32);
        i = 0;
        while i < 32 {
            key_str_buf.push(0u8);
            i += 1;
        }

        var poll_buf: Vec<u8> = Vec.new();
        let _ = poll_buf.reserve(8);
        i = 0;
        while i < 8 {
            poll_buf.push(0u8);
            i += 1;
        }

        return Option.<X11LiveWindow>.Some(X11LiveWindow {
            x11_dl: x11_dl,
            display: display,
            visual: visual,
            gc: gc,
            window: window,
            screen: screen,
            depth: depth,
            width: eff_w,
            height: eff_h,
            is_open: true,
            presented_frames: 0,
            pointer_tracker: X11PointerTracker.new(),
            wm_delete_atom: wm_delete_atom,
            event_buf: ev_buf,
            key_str_buf: key_str_buf,
            poll_buf: poll_buf,
            sym_x_close_display: sym_close,
            sym_x_destroy_window: sym_destroy_win,
            sym_x_flush: sym_flush,
            sym_x_sync: sym_sync,
            sym_x_pending: sym_pending,
            sym_x_next_event: sym_next_event,
            sym_x_lookup_keysym: sym_lookup_keysym,
            sym_x_lookup_string: sym_lookup_string,
            sym_x_refresh_keyboard_mapping: sym_refresh_mapping,
            sym_x_connection_number: sym_connection_number,
            sym_x_create_image: sym_create_image,
            sym_x_put_image: sym_put_image,
            sym_x_destroy_image: sym_destroy_image,
        });
    }

    pub fn window_id(self^) -> u64 {
        return self.window;
    }

    pub fn connection_fd(self^) -> i32 {
        if !self.is_open || self.display == c_null() || self.sym_x_connection_number == c_null() {
            return -1;
        }
        return call_x_connection_number(self.sym_x_connection_number, self.display);
    }

    // Kernel-level idle wait on the X11 display socket via libc poll().
    // Returns true if events are already queued or became readable before timeout_ms.
    pub fn wait_for_event(self~, timeout_ms: i32) -> bool {
        if !self.is_open || self.display == c_null() {
            return false;
        }
        if call_x_pending(self.sym_x_pending, self.display) > 0 {
            return true;
        }
        let _ = call_x_flush(self.sym_x_flush, self.display);
        if call_x_pending(self.sym_x_pending, self.display) > 0 {
            return true;
        }
        let fd = self.connection_fd();
        if fd < 0 {
            return false;
        }
        let fd_u = u32(fd);
        let pfd = self.poll_buf.as_mut_slice();
        // struct pollfd (Linux x86_64): int fd (0..4), short events = POLLIN (1) (4..6), short revents = 0 (6..8)
        pfd[0] = u8(fd_u & 255u32);
        pfd[1] = u8((fd_u >> 8u32) & 255u32);
        pfd[2] = u8((fd_u >> 16u32) & 255u32);
        pfd[3] = u8((fd_u >> 24u32) & 255u32);
        pfd[4] = 1u8;
        pfd[5] = 0u8;
        pfd[6] = 0u8;
        pfd[7] = 0u8;
        var rc: i32 = 0;
        trust {
            rc = poll(pfd[0].~&, 1u64, timeout_ms);
        }
        return rc > 0;
    }

    // Deadline-aware kernel poll() wait on the X11 display socket.
    // - If earliest_deadline_ns > 0 && earliest_deadline_ns <= now_ns: non-blocking check (timeout = 0).
    // - If earliest_deadline_ns > now_ns: sleeps up to ceil((earliest_deadline_ns - now_ns) / 1ms)
    //   clamped to [1, max_wait_ms] (or unclamped upper bound if max_wait_ms < 0).
    // - If earliest_deadline_ns == 0: pure kernel poll(max_wait_ms).
    pub fn wait_for_event_deadline(
        self~,
        now_ns: u64,
        earliest_deadline_ns: u64,
        max_wait_ms: i32
    ) -> bool {
        if !self.is_open || self.display == c_null() {
            return false;
        }
        if earliest_deadline_ns == 0u64 {
            return self.wait_for_event(max_wait_ms);
        }
        if earliest_deadline_ns <= now_ns {
            return self.wait_for_event(0);
        }
        let delta_ns = earliest_deadline_ns - now_ns;
        var delta_ms_u64 = (delta_ns + 999999u64) / 1000000u64;
        if delta_ms_u64 > 2147483647u64 {
            delta_ms_u64 = 2147483647u64;
        }
        var timeout_ms = i32(delta_ms_u64);
        if timeout_ms < 1 {
            timeout_ms = 1;
        }
        if max_wait_ms == 0 {
            timeout_ms = 0;
        } else if max_wait_ms > 0 && timeout_ms > max_wait_ms {
            timeout_ms = max_wait_ms;
        }
        return self.wait_for_event(timeout_ms);
    }

    pub fn flush(self~) {
        if self.is_open && self.display != c_null() && self.sym_x_flush != c_null() {
            let _ = call_x_flush(self.sym_x_flush, self.display);
        }
    }

    pub fn sync(self~) {
        if self.is_open && self.display != c_null() && self.sym_x_sync != c_null() {
            let _ = call_x_sync(self.sym_x_sync, self.display, 0);
        }
    }

    // Contract 3: Present a zui_2d SoftwareSurface to the real X11 window with a single
    // BGRA conversion and an explicit PresentOutcome receipt.
    // Copies surface.to_bgra8() ONCE into a malloc-backed buffer so XDestroyImage frees cleanly
    // without ever touching ZIL Vec memory (zero leaks, zero double-free).
    pub fn present_surface_checked(self~, surface: zui_2d.SoftwareSurface^) -> zui_host.PresentOutcome {
        if !self.is_open || self.display == c_null() || self.window == 0u64 {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }
        if surface.width <= 0 || surface.height <= 0 {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }
        let bgra = surface.to_bgra8();
        let expected_len = surface.width * surface.height * 4;
        if expected_len <= 0 || bgra.len() < expected_len {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }

        var buf = c_null();
        trust {
            buf = malloc(usize(expected_len));
        }
        if buf == c_null() {
            return zui_host.PresentOutcome.DeferredBackpressure;
        }

        let bgra_sl = bgra.as_slice();
        trust {
            let _ = memcpy(buf, bgra_sl[0].^&, usize(expected_len));
        }

        let img = call_x_create_image(
            self.sym_x_create_image,
            self.display,
            self.visual,
            u32(self.depth),
            2, // ZPixmap
            0, // offset
            buf,
            u32(surface.width),
            u32(surface.height),
            32, // bitmap_pad
            i32(surface.width * 4) // bytes_per_line
        );
        if img == c_null() {
            trust { free(buf); }
            return zui_host.PresentOutcome.DeferredBackpressure;
        }

        let _ = call_x_put_image(
            self.sym_x_put_image,
            self.display,
            self.window,
            self.gc,
            img,
            0,
            0,
            0,
            0,
            u32(surface.width),
            u32(surface.height)
        );
        let _ = call_x_flush(self.sym_x_flush, self.display);
        // XDestroyImage frees both XImage metadata and the malloc-owned pixel buffer `buf`.
        let _ = call_x_destroy_image(self.sym_x_destroy_image, img);
        self.presented_frames += 1;
        return zui_host.PresentOutcome.Accepted;
    }

    // Backwards-compatible wrapper returning whether present_surface_checked was accepted.
    pub fn present_surface(self~, surface: zui_2d.SoftwareSurface^) -> bool {
        let outcome = self.present_surface_checked(surface);
        return outcome.is_accepted();
    }

    // Non-blocking OS event poll using XPending + XNextEvent.
    // Tracks pointer gesture seq_gen lifecycle internally via pointer_tracker.
    // Skips unrecognized internal X11 events (e.g. MapNotify/NoExpose/wheel ButtonRelease)
    // so returning X11OsEvent.None strictly indicates no actionable OS events remain queued.
    pub fn poll_next_event(self~, env_rev: u64) -> X11OsEvent {
        if !self.is_open || self.display == c_null() {
            return X11OsEvent.None;
        }

        while call_x_pending(self.sym_x_pending, self.display) > 0 {
            let _ = call_x_next_event(self.sym_x_next_event, self.display, self.event_buf.as_mut_slice());
            let ev = self.event_buf.as_slice();
            let ev_type = x11_read_i32_le(ev, 0);

            // Expose (12)
            if ev_type == 12 {
                return X11OsEvent.Expose;
            }

            // FocusOut (10)
            if ev_type == 10 {
                self.pointer_tracker.on_focus_out(env_rev, 0u64) match {
                    Option.Some(cancel_pe) => { return X11OsEvent.Pointer(cancel_pe); }
                    Option.None() => { return X11OsEvent.FocusLost; }
                };
            }

            // ConfigureNotify (22): width=56, height=60
            if ev_type == 22 {
                let w = i64(x11_read_i32_le(ev, 56));
                let h = i64(x11_read_i32_le(ev, 60));
                if w > 0 && h > 0 {
                    self.width = w;
                    self.height = h;
                    return X11OsEvent.Resized(w, h);
                }
            }

            // ButtonPress (4) / ButtonRelease (5): time=56, x=64, y=68, state=80, button=84
            if ev_type == 4 || ev_type == 5 {
                let t_ms = x11_read_u64_le(ev, 56);
                let x = f64(x11_read_i32_le(ev, 64));
                let y = f64(x11_read_i32_le(ev, 68));
                let state = x11_read_u32_le(ev, 80);
                let button = x11_read_u32_le(ev, 84);
                // Mouse wheel: button 4 = scroll up (-48.0), button 5 = scroll down (+48.0).
                // Ignore ButtonRelease (ev_type == 5) for wheel buttons.
                if button == 4u32 || button == 5u32 {
                    if ev_type == 4 {
                        let dy = if button == 4u32 { -48.0 } else { 48.0 };
                        return X11OsEvent.Scroll(0.0, dy, x, y);
                    }
                } else if button == 1u32 || button == 2u32 || button == 3u32 {
                    let mods = x11_modifiers_from_state(state);
                    let btn_bit = x11_button_mask_for_code(button);
                    var buttons = x11_button_bits_from_state(state);
                    let ts_ns = t_ms *% 1000000u64;
                    if ev_type == 4 {
                        buttons = buttons | btn_bit;
                        return X11OsEvent.Pointer(self.pointer_tracker.on_button_down(x, y, env_rev, ts_ns, buttons, mods));
                    } else {
                        buttons = buttons & (!btn_bit);
                        return X11OsEvent.Pointer(self.pointer_tracker.on_button_up(x, y, env_rev, ts_ns, buttons, mods));
                    }
                }
            }

            // MotionNotify (6): time=56, x=64, y=68, state=80
            if ev_type == 6 {
                let t_ms = x11_read_u64_le(ev, 56);
                let x = f64(x11_read_i32_le(ev, 64));
                let y = f64(x11_read_i32_le(ev, 68));
                let state = x11_read_u32_le(ev, 80);
                let mods = x11_modifiers_from_state(state);
                let buttons = x11_button_bits_from_state(state);
                return X11OsEvent.Pointer(
                    self.pointer_tracker.on_motion(x, y, env_rev, t_ms *% 1000000u64, buttons, mods)
                );
            }

            // KeyPress (2) / KeyRelease (3): time=56, state=80, keycode=84
            if ev_type == 2 || ev_type == 3 {
                let t_ms = x11_read_u64_le(ev, 56);
                let state = x11_read_u32_le(ev, 80);
                let keycode = x11_read_u32_le(ev, 84);
                let mods = x11_modifiers_from_state(state);
                var keysym = call_x_lookup_keysym(
                    self.sym_x_lookup_keysym,
                    self.event_buf.as_mut_slice(),
                    if mods.shift { 1 } else { 0 }
                );
                if keysym == 0u64 {
                    keysym = call_x_lookup_keysym(self.sym_x_lookup_keysym, self.event_buf.as_mut_slice(), 0);
                }
                let intent = x11_keysym_to_intent(keysym, mods);
                var text_utf8: Vec<u8> = Vec.new();
                if ev_type == 2 && !mods.ctrl && !mods.alt && !mods.meta {
                    var got_ascii = false;
                    if self.sym_x_lookup_string != c_null() {
                        let n = call_x_lookup_string(
                            self.sym_x_lookup_string,
                            self.event_buf.as_mut_slice(),
                            self.key_str_buf.as_mut_slice(),
                            32
                        );
                        if n > 0 && n <= 32 {
                            let sbuf = self.key_str_buf.as_slice();
                            var all_printable = true;
                            var k: i64 = 0;
                            let n64 = i64(n);
                            while k < n64 {
                                let b = sbuf[k];
                                if b < 32u8 || b > 126u8 {
                                    all_printable = false;
                                }
                                k += 1;
                            }
                            if all_printable {
                                k = 0;
                                while k < n64 {
                                    text_utf8.push(sbuf[k]);
                                    k += 1;
                                }
                                got_ascii = true;
                            }
                        }
                    }
                    if !got_ascii {
                        text_utf8 = x11_keysym_to_utf8(keysym, mods);
                    }
                }
                return X11OsEvent.KeyInput(X11KeyInput {
                    key: zui_abi.KeyEvent {
                        intent: intent,
                        physical_key: keycode,
                        pressed: ev_type == 2,
                        repeat: false,
                        modifiers: mods,
                        timestamp_ns: t_ms *% 1000000u64,
                    },
                    keysym: keysym,
                    text_utf8: text_utf8,
                });
            }

            // ClientMessage (33): format=48, data.l[0]=56
            if ev_type == 33 {
                let fmt = x11_read_i32_le(ev, 48);
                let l0 = x11_read_u64_le(ev, 56);
                if fmt == 32 && self.wm_delete_atom != 0u64 && l0 == self.wm_delete_atom {
                    return X11OsEvent.CloseRequested;
                }
            }

            // DestroyNotify (17): window destroyed externally (e.g. without WM) -> close cleanly without BadDrawable!
            if ev_type == 17 {
                self.window = 0u64;
                self.is_open = false;
                return X11OsEvent.CloseRequested;
            }

            // MappingNotify (34): refresh Xlib client keymap cache on XKB layout switch or dynamic Unicode keymap!
            if ev_type == 34 {
                if self.sym_x_refresh_keyboard_mapping != c_null() {
                    let _ = call_x_refresh_keyboard_mapping(self.sym_x_refresh_keyboard_mapping, self.event_buf.as_mut_slice());
                }
            }
        }

        return X11OsEvent.None;
    }

    // Backwards-compatible wrapper forwarding to poll_next_event (pointer seq_gen is tracked internally).
    pub fn poll_event(self~, env_rev: u64, _ignored_seq: u64) -> X11OsEvent {
        return self.poll_next_event(env_rev);
    }

    // Idempotent resource cleanup (safe to call explicitly and again from Drop).
    pub fn close(self~) {
        if self.display != c_null() {
            if self.window != 0u64 && self.sym_x_destroy_window != c_null() {
                let _ = call_x_destroy_window(self.sym_x_destroy_window, self.display, self.window);
            }
            self.window = 0u64;
            if self.sym_x_flush != c_null() {
                let _ = call_x_flush(self.sym_x_flush, self.display);
            }
            if self.sym_x_close_display != c_null() {
                let _ = call_x_close_display(self.sym_x_close_display, self.display);
            }
            self.display = c_null();
        }
        if self.x11_dl != c_null() {
            trust { let _ = dlclose(self.x11_dl); }
            self.x11_dl = c_null();
        }
        self.is_open = false;
    }
}

impl Drop for X11LiveWindow {
    fn drop(self: Self~) {
        self.close();
    }
}

// ============================================================================
// Part 6: Real Native Wayland Wire Protocol Window (`WaylandLiveWindow`)
// Zero-variadic-C-ABI-hazard native Wayland client speaking the binary Wayland
// wire protocol directly over Linux AF_UNIX SOCK_STREAM + memfd_create +
// SCM_RIGHTS (sendmsg/recvmsg) + mmap/munmap + poll(2).
// ============================================================================

fn wl_ptr_u8_ro_to_u64(p: u8^&) -> u64 {
    var pv = p;
    trust {
        return (pv.^&.cast.<u64>()).*;
    }
}

fn wl_ptr_u8_rw_to_u64(p: u8~&) -> u64 {
    var pv = p;
    trust {
        return (pv.^&.cast.<u64>()).*;
    }
}

fn wl_ptr_u64_rw_to_u64(p: u64~&) -> u64 {
    var pv = p;
    trust {
        return (pv.^&.cast.<u64>()).*;
    }
}

fn wl_u64_to_c_handle(addr: u64) -> c_handle {
    var a = addr;
    trust {
        return (a.^&.cast.<c_handle>()).*;
    }
}

fn wl_resolve_errno_sym() -> c_handle {
    let sym_name = "__errno_location\0";
    var sym = c_null();
    trust { sym = dlsym(c_null(), sym_name[0].^&); }
    return sym;
}

fn wl_last_errno_from_sym(sym: c_handle) -> i32 {
    if sym == c_null() {
        return 0;
    }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn() -> i32~&>()).*;
        let ep = f();
        return ep.*;
    }
}

fn wl_push_u32_le(buf: Vec<u8>~, v: u32) {
    buf.push(u8(v & 255u32));
    buf.push(u8((v >> 8u32) & 255u32));
    buf.push(u8((v >> 16u32) & 255u32));
    buf.push(u8((v >> 24u32) & 255u32));
}

fn wl_push_i32_le(buf: Vec<u8>~, v: i32) {
    wl_push_u32_le(buf, u32(v));
}

fn wl_push_header(buf: Vec<u8>~, obj_id: u32, size: u32, opcode: u32) {
    wl_push_u32_le(buf, obj_id);
    wl_push_u32_le(buf, (size << 16u32) | (opcode & 65535u32));
}

pub fn wl_encode_wire_header(buf: Vec<u8>~, obj_id: u32, size: u32, opcode: u32) {
    wl_push_header(buf, obj_id, size, opcode);
}

pub fn wl_encode_u32_le(buf: Vec<u8>~, v: u32) {
    wl_push_u32_le(buf, v);
}

pub fn wl_encode_i32_le(buf: Vec<u8>~, v: i32) {
    wl_push_i32_le(buf, v);
}

pub fn wl_create_unix_socketpair() -> (i32, i32) {
    var fds: [i32; 2] = [-1, -1];
    var rc: i32 = -1;
    // AF_UNIX = 1, SOCK_STREAM | SOCK_CLOEXEC = 524289
    trust { rc = socketpair(1, 524289, 0, fds[0].~&); }
    if rc != 0 {
        return (-1, -1);
    }
    return (fds[0], fds[1]);
}

pub fn wl_send_wire_packet(fd: i32, packet: [u8]^) -> bool {
    if fd < 0 || packet.len() <= 0 {
        return false;
    }
    var sent_total: i64 = 0;
    while sent_total < packet.len() {
        let n = wl_send_raw(fd, packet, sent_total, packet.len() - sent_total, -1);
        if n <= 0 {
            return false;
        }
        sent_total += n;
    }
    return true;
}

// Read available Wayland wire bytes from an AF_UNIX fd up to `max_bytes` within `timeout_ms`.
// Returns bytes appended to `out` (0 on timeout, -1 on EOF/error).
pub fn wl_recv_wire_bytes_poll(fd: i32, out: Vec<u8>~, timeout_ms: i32) -> i64 {
    if fd < 0 {
        return -1;
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    var tmp: Vec<u8> = Vec.new();
    k = 0;
    while k < 4096 { tmp.push(0u8); k += 1; }

    var total: i64 = 0;
    let first_n = wl_recv_nonblocking(fd, tmp.as_mut_slice(), sym_errno);
    if first_n > 0 {
        let tsl = tmp.as_slice();
        var i: i64 = 0;
        while i < first_n { out.push(tsl[i]); i += 1; }
        total += first_n;
    } else if first_n < 0 {
        return -1;
    } else if timeout_ms > 0 {
        let rc = wl_poll_fd(fd, 1u16, timeout_ms, poll_buf.as_mut_slice());
        if rc > 0 {
            let n2 = wl_recv_nonblocking(fd, tmp.as_mut_slice(), sym_errno);
            if n2 > 0 {
                let tsl = tmp.as_slice();
                var i: i64 = 0;
                while i < n2 { out.push(tsl[i]); i += 1; }
                total += n2;
            } else if n2 < 0 {
                return -1;
            }
        }
    }
    // Drain any immediately buffered follow-up bytes without blocking.
    var drains: i32 = 0;
    while drains < 16 {
        let n = wl_recv_nonblocking(fd, tmp.as_mut_slice(), sym_errno);
        if n > 0 {
            let tsl = tmp.as_slice();
            var i: i64 = 0;
            while i < n { out.push(tsl[i]); i += 1; }
            total += n;
            drains += 1;
        } else {
            break;
        }
    }
    return total;
}

pub fn wl_close_fd(fd: i32) {
    if fd >= 0 {
        trust { let _ = close(fd); }
    }
}

// Create a real Linux kernel pipe with O_NONBLOCK | O_CLOEXEC (526336).
pub fn wl_pipe2_nonblock() -> (i32, i32) {
    var fds: [i32; 2] = [-1, -1];
    var rc: i32 = -1;
    trust { rc = pipe2(fds[0].~&, 526336); }
    if rc != 0 {
        return (-1, -1);
    }
    return (fds[0], fds[1]);
}

// Send Wayland wire packet over AF_UNIX attaching an fd via SCM_RIGHTS on the first chunk.
pub fn wl_send_wire_packet_with_fd(fd: i32, packet: [u8]^, attach_fd: i32) -> bool {
    if fd < 0 || packet.len() <= 0 {
        return false;
    }
    var sent_total: i64 = 0;
    var cur_fd = attach_fd;
    while sent_total < packet.len() {
        let n = wl_send_raw(fd, packet, sent_total, packet.len() - sent_total, cur_fd);
        if n <= 0 {
            return false;
        }
        cur_fd = -1;
        sent_total += n;
    }
    return true;
}

// Read available Wayland wire bytes AND collect received SCM_RIGHTS fds into `out_fds`.
pub fn wl_recv_wire_bytes_with_fds_poll(
    fd: i32,
    out: Vec<u8>~,
    out_fds: Vec<i32>~,
    timeout_ms: i32
) -> i64 {
    if fd < 0 {
        return -1;
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    var tmp: Vec<u8> = Vec.new();
    k = 0;
    while k < 4096 { tmp.push(0u8); k += 1; }

    var total: i64 = 0;
    let first_n = wl_recv_nonblocking_with_fds(fd, tmp.as_mut_slice(), out_fds, sym_errno);
    if first_n > 0 {
        let tsl = tmp.as_slice();
        var i: i64 = 0;
        while i < first_n { out.push(tsl[i]); i += 1; }
        total += first_n;
    } else if first_n < 0 {
        return -1;
    } else if timeout_ms > 0 {
        let rc = wl_poll_fd(fd, 1u16, timeout_ms, poll_buf.as_mut_slice());
        if rc > 0 {
            let n2 = wl_recv_nonblocking_with_fds(fd, tmp.as_mut_slice(), out_fds, sym_errno);
            if n2 > 0 {
                let tsl = tmp.as_slice();
                var i: i64 = 0;
                while i < n2 { out.push(tsl[i]); i += 1; }
                total += n2;
            } else if n2 < 0 {
                return -1;
            }
        }
    }
    var drains: i32 = 0;
    while drains < 16 {
        let n = wl_recv_nonblocking_with_fds(fd, tmp.as_mut_slice(), out_fds, sym_errno);
        if n > 0 {
            let tsl = tmp.as_slice();
            var i: i64 = 0;
            while i < n { out.push(tsl[i]); i += 1; }
            total += n;
            drains += 1;
        } else {
            break;
        }
    }
    return total;
}

// Bounded, SIGPIPE-safe write to a pipe fd (checks POLLERR|POLLHUP|POLLNVAL via poll before write).
pub fn wl_write_fd_bounded(fd: i32, data: [u8]^, timeout_ms: i32) -> bool {
    if fd < 0 {
        return false;
    }
    if data.len() == 0 {
        return true;
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }

    let start_ns = monotonic_now_ns();
    let budget_ns = if timeout_ms <= 0 { 0u64 } else { u64(timeout_ms) *% 1000000u64 };
    let deadline_ns = start_ns +% budget_ns;

    var written: i64 = 0;
    while written < data.len() {
        let now_ns = monotonic_now_ns();
        let rem_ms = if now_ns >= deadline_ns {
            0
        } else {
            let r = i32(((deadline_ns - now_ns) + 999999u64) / 1000000u64);
            if r > 50 { 50 } else if r < 1 { 1 } else { r }
        };
        // POLLOUT = 4
        let prc = wl_poll_fd(fd, 4u16, rem_ms, poll_buf.as_mut_slice());
        if prc < 0 {
            let err = wl_last_errno_from_sym(sym_errno);
            if err == 4 {
                continue;
            }
            return false;
        }
        if prc == 0 {
            if monotonic_now_ns() >= deadline_ns {
                return false;
            }
            continue;
        }
        let revents = u16(poll_buf.as_slice()[6]) | (u16(poll_buf.as_slice()[7]) << 8u16);
        // POLLERR(8) | POLLHUP(16) | POLLNVAL(32) = 56 -> reader closed! Abort cleanly without SIGPIPE.
        if (revents & 56u16) != 0u16 {
            return false;
        }
        let rem = data.len() - written;
        let chunk = if rem > 65536 { 65536 } else { rem };
        var n: i64 = -1;
        trust { n = write(fd, data[written].^&, usize(chunk)); }
        if n > 0 {
            written += n;
        } else if n < 0 {
            let err = wl_last_errno_from_sym(sym_errno);
            if err == 11 || err == 4 {
                if monotonic_now_ns() >= deadline_ns {
                    return false;
                }
            } else {
                return false;
            }
        } else {
            return false;
        }
    }
    return true;
}

// Non-blocking read from a pipe fd:
//   > 0 : bytes read
//     0 : EAGAIN / EINTR (no bytes ready right now)
//    -1 : EOF (writer closed pipe cleanly)
//    -2 : hard read error
pub fn wl_read_fd_nonblock(fd: i32, out_chunk: [u8]~, sym_errno: c_handle) -> i64 {
    if fd < 0 || out_chunk.len() <= 0 {
        return -2;
    }
    var n: i64 = -1;
    trust { n = read(fd, out_chunk[0].~&, usize(out_chunk.len())); }
    if n > 0 {
        return n;
    }
    if n == 0 {
        return -1; // EOF
    }
    let err = wl_last_errno_from_sym(sym_errno);
    if err == 11 || err == 4 {
        return 0;
    }
    return -2;
}

// Bounded read of an entire pipe fd up to `max_bytes` within `timeout_ms`.
// Returns `(status, bytes)`: status 0 = EOF ok, 1 = exceeded max_bytes, -1 = timeout/error.
pub fn wl_read_fd_all_bounded(fd: i32, max_bytes: i64, timeout_ms: i32) -> (i32, Vec<u8>) {
    var out: Vec<u8> = Vec.new();
    if fd < 0 || max_bytes < 0 {
        return (-1, out);
    }
    let sym_errno = wl_resolve_errno_sym();
    var poll_buf: Vec<u8> = Vec.new();
    var k: i64 = 0;
    while k < 8 { poll_buf.push(0u8); k += 1; }
    var tmp: Vec<u8> = Vec.new();
    k = 0;
    while k < 4096 { tmp.push(0u8); k += 1; }

    let start_ns = monotonic_now_ns();
    let budget_ns = if timeout_ms <= 0 { 0u64 } else { u64(timeout_ms) *% 1000000u64 };
    let deadline_ns = start_ns +% budget_ns;

    loop {
        let n = wl_read_fd_nonblock(fd, tmp.as_mut_slice(), sym_errno);
        if n > 0 {
            if out.len() + n > max_bytes {
                return (1, out);
            }
            let tsl = tmp.as_slice();
            var i: i64 = 0;
            while i < n {
                out.push(tsl[i]);
                i += 1;
            }
        } else if n == -1 {
            return (0, out);
        } else if n == -2 {
            return (-1, out);
        } else {
            let now_ns = monotonic_now_ns();
            if now_ns >= deadline_ns {
                return (-1, out);
            }
            let rem_ms = i32(((deadline_ns - now_ns) + 999999u64) / 1000000u64);
            let wms = if rem_ms > 50 { 50 } else if rem_ms < 1 { 1 } else { rem_ms };
            let prc = wl_poll_fd(fd, 1u16, wms, poll_buf.as_mut_slice());
            if prc < 0 {
                let err = wl_last_errno_from_sym(sym_errno);
                if err != 4 {
                    return (-1, out);
                }
            }
        }
    }
}

// --- Wayland `wl_data_device_manager`, `wl_data_source`, `wl_data_device`, `wl_data_offer` Wire Encoders ---

pub fn wl_dd_encode_create_data_source(buf: Vec<u8>~, mgr_id: u32, new_source_id: u32) {
    // wl_data_device_manager.create_data_source(id: new_id) -> opcode 0, size 12
    wl_push_header(buf, mgr_id, 12u32, 0u32);
    wl_push_u32_le(buf, new_source_id);
}

pub fn wl_dd_encode_get_data_device(buf: Vec<u8>~, mgr_id: u32, new_dev_id: u32, seat_id: u32) {
    // wl_data_device_manager.get_data_device(id: new_id, seat: object) -> opcode 1, size 16
    wl_push_header(buf, mgr_id, 16u32, 1u32);
    wl_push_u32_le(buf, new_dev_id);
    wl_push_u32_le(buf, seat_id);
}

pub fn wl_dd_encode_source_offer(buf: Vec<u8>~, source_id: u32, mime_type: [u8]^) {
    // wl_data_source.offer(mime_type: string) -> opcode 0
    let sz = u32(8 + wl_str_wire_len(mime_type));
    wl_push_header(buf, source_id, sz, 0u32);
    wl_push_str(buf, mime_type);
}

pub fn wl_dd_encode_source_destroy(buf: Vec<u8>~, source_id: u32) {
    // wl_data_source.destroy() -> opcode 1, size 8
    wl_push_header(buf, source_id, 8u32, 1u32);
}

pub fn wl_dd_encode_set_selection(buf: Vec<u8>~, dev_id: u32, source_id: u32, serial: u32) {
    // wl_data_device.set_selection(source: object?, serial: uint) -> opcode 1, size 16
    wl_push_header(buf, dev_id, 16u32, 1u32);
    wl_push_u32_le(buf, source_id);
    wl_push_u32_le(buf, serial);
}

pub fn wl_dd_encode_offer_receive(buf: Vec<u8>~, offer_id: u32, mime_type: [u8]^) {
    // wl_data_offer.receive(mime_type: string, fd: fd [SCM_RIGHTS]) -> opcode 1
    let sz = u32(8 + wl_str_wire_len(mime_type));
    wl_push_header(buf, offer_id, sz, 1u32);
    wl_push_str(buf, mime_type);
}

pub fn wl_dd_encode_offer_destroy(buf: Vec<u8>~, offer_id: u32) {
    // wl_data_offer.destroy() -> opcode 2, size 8
    wl_push_header(buf, offer_id, 8u32, 2u32);
}

// Server-side event encoders for deterministic socketpair + SCM_RIGHTS clipboard tests:
pub fn wl_dd_encode_event_data_offer(buf: Vec<u8>~, dev_id: u32, new_offer_id: u32) {
    // wl_data_device.data_offer(id: new_id) -> opcode 0, size 12
    wl_push_header(buf, dev_id, 12u32, 0u32);
    wl_push_u32_le(buf, new_offer_id);
}

pub fn wl_dd_encode_event_offer_mime(buf: Vec<u8>~, offer_id: u32, mime_type: [u8]^) {
    // wl_data_offer.offer(mime_type: string) -> opcode 0
    let sz = u32(8 + wl_str_wire_len(mime_type));
    wl_push_header(buf, offer_id, sz, 0u32);
    wl_push_str(buf, mime_type);
}

pub fn wl_dd_encode_event_selection(buf: Vec<u8>~, dev_id: u32, offer_id: u32) {
    // wl_data_device.selection(id: object?) -> opcode 5, size 12
    wl_push_header(buf, dev_id, 12u32, 5u32);
    wl_push_u32_le(buf, offer_id);
}

pub fn wl_dd_encode_event_source_send(buf: Vec<u8>~, source_id: u32, mime_type: [u8]^) {
    // wl_data_source.send(mime_type: string, fd: fd [SCM_RIGHTS]) -> opcode 1
    let sz = u32(8 + wl_str_wire_len(mime_type));
    wl_push_header(buf, source_id, sz, 1u32);
    wl_push_str(buf, mime_type);
}

pub fn wl_dd_encode_event_source_cancelled(buf: Vec<u8>~, source_id: u32) {
    // wl_data_source.cancelled() -> opcode 2, size 8
    wl_push_header(buf, source_id, 8u32, 2u32);
}

pub struct WaylandDataDeviceProbeResult {
    pub connected: bool,
    pub manager_advertised: bool,
    pub manager_global_name: u32,
    pub manager_global_version: u32,
    pub manager_bound: bool,
    pub seat_bound: bool,
    pub data_device_created: bool,
    pub protocol_errors: u64,
}

pub struct WaylandWireOfferInfo {
    pub offer_id: u32,
    pub offers_utf8_charset: bool,
    pub offers_utf8_string: bool,
    pub offers_text_plain: bool,
}

pub struct WaylandAsyncClipboardRead {
    pub request_token: u64,
    pub ticket: zui_abi.AsyncReqTicket,
    pub read_fd: i32,
    pub max_bytes: i64,
    pub buf: Vec<u8>,
    pub oversized: bool,
    pub revoked: bool,
    pub done: bool,
}

fn wl_str_wire_len(s: [u8]^) -> i64 {
    let n = s.len() + 1;
    let rem = n % 4;
    let pad = if rem == 0 { 0 } else { 4 - rem };
    return 4 + n + pad;
}

fn wl_push_str(buf: Vec<u8>~, s: [u8]^) {
    let n = s.len() + 1;
    wl_push_u32_le(buf, u32(n));
    var i: i64 = 0;
    while i < s.len() {
        buf.push(s[i]);
        i += 1;
    }
    buf.push(0u8);
    let rem = n % 4;
    if rem != 0 {
        var pad = 4 - rem;
        while pad > 0 {
            buf.push(0u8);
            pad -= 1;
        }
    }
}

pub fn wl_encode_str(buf: Vec<u8>~, s: [u8]^) {
    wl_push_str(buf, s);
}

// Wayland allow-null string wire encoding:
// NULL string encodes as u32(0) (4 bytes); non-null string encodes as u32(len+1) + bytes + NUL + 4-byte pad.
pub fn wl_encode_nullable_str(buf: Vec<u8>~, is_null: bool, s: [u8]^) {
    if is_null {
        wl_push_u32_le(buf, 0u32);
    } else {
        wl_push_str(buf, s);
    }
}

pub fn wl_nullable_str_wire_len(is_null: bool, s: [u8]^) -> i64 {
    if is_null {
        return 4;
    }
    return wl_str_wire_len(s);
}

// Decode a Wayland wire string (supporting allow-null: u32 len == 0 -> is_null=true).
// Returns next byte offset aligned to 4-byte boundary, or -1 if malformed/out-of-bounds.
pub fn wl_decode_wire_str(
    buf: [u8]^,
    off: i64,
    limit: i64,
    out_is_null: bool~,
    out_text: string.String~
) -> i64 {
    out_is_null.* = false;
    string.clear(out_text);
    if off < 0 || off + 4 > limit || off + 4 > buf.len() {
        return -1;
    }
    let slen = i64(wl_read_u32_le(buf, off));
    if slen == 0 {
        out_is_null.* = true;
        return off + 4;
    }
    let rem = slen % 4;
    let padded = slen + (if rem == 0 { 0 } else { 4 - rem });
    let data_start = off + 4;
    if data_start + padded > limit || data_start + padded > buf.len() {
        return -1;
    }
    // Wayland non-null string MUST be NUL-terminated at index slen - 1.
    if buf[data_start + slen - 1] != 0u8 {
        return -1;
    }
    let text_len = slen - 1;
    if text_len > 0 {
        var tmp: Vec<u8> = Vec.new();
        let _ = tmp.reserve(text_len);
        var i: i64 = 0;
        while i < text_len {
            tmp.push(buf[data_start + i]);
            i += 1;
        }
        let sl = tmp.as_slice();
        if utf8.locate(sl, 0, 0).error >= 0 {
            return -1;
        }
        let ok_app = string.append(out_text, sl, 65536) match {
            .ok(_) => true,
            .err(_) => false,
        };
        if !ok_app {
            string.clear(out_text);
            return -1;
        }
    }
    return data_start + padded;
}

pub fn wl_read_wire_u32_le(buf: [u8]^, off: i64) -> u32 {
    return wl_read_u32_le(buf, off);
}

pub fn wl_read_wire_i32_le(buf: [u8]^, off: i64) -> i32 {
    return wl_read_i32_le(buf, off);
}

// --- Wayland `zwp_text_input_manager_v3` & `zwp_text_input_v3` Wire Protocol Constants & Encoders ---
// Official text-input-unstable-v3.xml opcodes, content hints, and content purposes.

pub fn wl_ti_hint_none() -> u32 { return 0u32; }
pub fn wl_ti_hint_completion() -> u32 { return 1u32; }
pub fn wl_ti_hint_spellcheck() -> u32 { return 2u32; }
pub fn wl_ti_hint_auto_capitalization() -> u32 { return 4u32; }
pub fn wl_ti_hint_lowercase() -> u32 { return 8u32; }
pub fn wl_ti_hint_uppercase() -> u32 { return 16u32; }
pub fn wl_ti_hint_titlecase() -> u32 { return 32u32; }
pub fn wl_ti_hint_hidden_text() -> u32 { return 64u32; }
pub fn wl_ti_hint_sensitive_data() -> u32 { return 128u32; }
pub fn wl_ti_hint_latin() -> u32 { return 256u32; }
pub fn wl_ti_hint_multiline() -> u32 { return 512u32; }

pub fn wl_ti_purpose_normal() -> u32 { return 0u32; }
pub fn wl_ti_purpose_alpha() -> u32 { return 1u32; }
pub fn wl_ti_purpose_digits() -> u32 { return 2u32; }
pub fn wl_ti_purpose_number() -> u32 { return 3u32; }
pub fn wl_ti_purpose_phone() -> u32 { return 4u32; }
pub fn wl_ti_purpose_url() -> u32 { return 5u32; }
pub fn wl_ti_purpose_email() -> u32 { return 6u32; }
pub fn wl_ti_purpose_name() -> u32 { return 7u32; }
pub fn wl_ti_purpose_password() -> u32 { return 8u32; }
pub fn wl_ti_purpose_pin() -> u32 { return 9u32; }
pub fn wl_ti_purpose_date() -> u32 { return 10u32; }
pub fn wl_ti_purpose_time() -> u32 { return 11u32; }
pub fn wl_ti_purpose_datetime() -> u32 { return 12u32; }
pub fn wl_ti_purpose_terminal() -> u32 { return 13u32; }

pub fn wl_ti_change_cause_input_method() -> u32 { return 0u32; }
pub fn wl_ti_change_cause_other() -> u32 { return 1u32; }

// Client request encoders (exact Wayland wire format)
pub fn wl_ti_encode_registry_bind_v3(buf: Vec<u8>~, global_name: u32, version: u32, new_id: u32) {
    let iface = "zwp_text_input_manager_v3";
    let str_w = wl_str_wire_len(iface);
    let msg_size = u32(8 + 4 + str_w + 4 + 4);
    wl_push_header(buf, 2u32, msg_size, 0u32);
    wl_push_u32_le(buf, global_name);
    wl_push_str(buf, iface);
    wl_push_u32_le(buf, version);
    wl_push_u32_le(buf, new_id);
}

// zwp_text_input_manager_v3.destroy() -> opcode 0, size 8
pub fn wl_ti_encode_manager_destroy(buf: Vec<u8>~, manager_id: u32) {
    wl_push_header(buf, manager_id, 8u32, 0u32);
}

// zwp_text_input_manager_v3.get_text_input(id: new_id, seat: object) -> opcode 1, size 16
pub fn wl_ti_encode_get_text_input(buf: Vec<u8>~, manager_id: u32, new_text_input_id: u32, seat_id: u32) {
    wl_push_header(buf, manager_id, 16u32, 1u32);
    wl_push_u32_le(buf, new_text_input_id);
    wl_push_u32_le(buf, seat_id);
}

// zwp_text_input_v3.destroy() -> opcode 0, size 8
pub fn wl_ti_encode_destroy(buf: Vec<u8>~, ti_id: u32) {
    wl_push_header(buf, ti_id, 8u32, 0u32);
}

// zwp_text_input_v3.enable() -> opcode 1, size 8
pub fn wl_ti_encode_enable(buf: Vec<u8>~, ti_id: u32) {
    wl_push_header(buf, ti_id, 8u32, 1u32);
}

// zwp_text_input_v3.disable() -> opcode 2, size 8
pub fn wl_ti_encode_disable(buf: Vec<u8>~, ti_id: u32) {
    wl_push_header(buf, ti_id, 8u32, 2u32);
}

// zwp_text_input_v3.set_surrounding_text(text: string, cursor: int, anchor: int) -> opcode 3
pub fn wl_ti_encode_set_surrounding_text(buf: Vec<u8>~, ti_id: u32, text_utf8: [u8]^, cursor: i32, anchor: i32) {
    let str_w = wl_str_wire_len(text_utf8);
    let msg_size = u32(8 + str_w + 8);
    wl_push_header(buf, ti_id, msg_size, 3u32);
    wl_push_str(buf, text_utf8);
    wl_push_i32_le(buf, cursor);
    wl_push_i32_le(buf, anchor);
}

// zwp_text_input_v3.set_text_change_cause(cause: uint) -> opcode 4, size 12
pub fn wl_ti_encode_set_text_change_cause(buf: Vec<u8>~, ti_id: u32, cause: u32) {
    wl_push_header(buf, ti_id, 12u32, 4u32);
    wl_push_u32_le(buf, cause);
}

// zwp_text_input_v3.set_content_type(hint: uint, purpose: uint) -> opcode 5, size 16
pub fn wl_ti_encode_set_content_type(buf: Vec<u8>~, ti_id: u32, hint: u32, purpose: u32) {
    wl_push_header(buf, ti_id, 16u32, 5u32);
    wl_push_u32_le(buf, hint);
    wl_push_u32_le(buf, purpose);
}

// zwp_text_input_v3.set_cursor_rectangle(x: int, y: int, width: int, height: int) -> opcode 6, size 24
pub fn wl_ti_encode_set_cursor_rectangle(buf: Vec<u8>~, ti_id: u32, x: i32, y: i32, width: i32, height: i32) {
    wl_push_header(buf, ti_id, 24u32, 6u32);
    wl_push_i32_le(buf, x);
    wl_push_i32_le(buf, y);
    wl_push_i32_le(buf, width);
    wl_push_i32_le(buf, height);
}

// zwp_text_input_v3.commit() -> opcode 7, size 8
pub fn wl_ti_encode_commit(buf: Vec<u8>~, ti_id: u32) {
    wl_push_header(buf, ti_id, 8u32, 7u32);
}

// Server-side event encoders (for real AF_UNIX socketpair mock Wayland compositor tests)
// wl_registry(2).global(name: uint, interface: string, version: uint) -> opcode 0
pub fn wl_encode_event_registry_global(buf: Vec<u8>~, name: u32, iface: [u8]^, version: u32) {
    let str_w = wl_str_wire_len(iface);
    let msg_size = u32(8 + 4 + str_w + 4);
    wl_push_header(buf, 2u32, msg_size, 0u32);
    wl_push_u32_le(buf, name);
    wl_push_str(buf, iface);
    wl_push_u32_le(buf, version);
}

// zwp_text_input_v3.enter(surface: object) -> opcode 0, size 12
pub fn wl_ti_encode_event_enter(buf: Vec<u8>~, ti_id: u32, surface_id: u32) {
    wl_push_header(buf, ti_id, 12u32, 0u32);
    wl_push_u32_le(buf, surface_id);
}

// zwp_text_input_v3.leave(surface: object) -> opcode 1, size 12
pub fn wl_ti_encode_event_leave(buf: Vec<u8>~, ti_id: u32, surface_id: u32) {
    wl_push_header(buf, ti_id, 12u32, 1u32);
    wl_push_u32_le(buf, surface_id);
}

// zwp_text_input_v3.preedit_string(text: string?, cursor_begin: int, cursor_end: int) -> opcode 2
pub fn wl_ti_encode_event_preedit_string(
    buf: Vec<u8>~,
    ti_id: u32,
    is_null: bool,
    text_utf8: [u8]^,
    cursor_begin: i32,
    cursor_end: i32
) {
    let str_w = wl_nullable_str_wire_len(is_null, text_utf8);
    let msg_size = u32(8 + str_w + 8);
    wl_push_header(buf, ti_id, msg_size, 2u32);
    wl_encode_nullable_str(buf, is_null, text_utf8);
    wl_push_i32_le(buf, cursor_begin);
    wl_push_i32_le(buf, cursor_end);
}

// zwp_text_input_v3.commit_string(text: string?) -> opcode 3
pub fn wl_ti_encode_event_commit_string(buf: Vec<u8>~, ti_id: u32, is_null: bool, text_utf8: [u8]^) {
    let str_w = wl_nullable_str_wire_len(is_null, text_utf8);
    let msg_size = u32(8 + str_w);
    wl_push_header(buf, ti_id, msg_size, 3u32);
    wl_encode_nullable_str(buf, is_null, text_utf8);
}

// zwp_text_input_v3.delete_surrounding_text(before_length: uint, after_length: uint) -> opcode 4, size 16
pub fn wl_ti_encode_event_delete_surrounding_text(buf: Vec<u8>~, ti_id: u32, before_length: u32, after_length: u32) {
    wl_push_header(buf, ti_id, 16u32, 4u32);
    wl_push_u32_le(buf, before_length);
    wl_push_u32_le(buf, after_length);
}

// zwp_text_input_v3.done(serial: uint) -> opcode 5, size 12
pub fn wl_ti_encode_event_done(buf: Vec<u8>~, ti_id: u32, serial: u32) {
    wl_push_header(buf, ti_id, 12u32, 5u32);
    wl_push_u32_le(buf, serial);
}

pub fn wl_ti_max_surrounding_bytes() -> i64 { return 4000; }

pub struct SurroundingTextWindow {
    pub text: string.String,
    pub cursor: i32,
    pub anchor: i32,
    pub window_start_byte: i64,
    pub window_end_byte: i64,
    pub truncated: bool,
}

fn wl_utf8_is_cont(b: u8) -> bool {
    return (b & 192u8) == 128u8;
}

fn wl_utf8_floor_boundary(text: [u8]^, idx: i64) -> i64 {
    let n = text.len();
    var p = zui_abi.i64_clamp(idx, 0, n);
    while p > 0 && p < n && wl_utf8_is_cont(text[p]) {
        p -= 1;
    }
    return p;
}

fn wl_utf8_ceil_boundary(text: [u8]^, idx: i64) -> i64 {
    let n = text.len();
    var p = zui_abi.i64_clamp(idx, 0, n);
    while p < n && wl_utf8_is_cont(text[p]) {
        p += 1;
    }
    return p;
}

fn wl_is_valid_utf8_bytes(bytes: [u8]^) -> bool {
    return utf8.locate(bytes, 0, 0).error < 0;
}

fn wl_is_valid_utf8_boundary(bytes: [u8]^, off: i64) -> bool {
    if off < 0 || off > bytes.len() {
        return false;
    }
    if off == 0 || off == bytes.len() {
        return true;
    }
    return !wl_utf8_is_cont(bytes[off]);
}

// Atomically validate and apply a zwp_text_input_v3 transaction to `session` in strict
// wayland-protocols 1.36 text-input-unstable-v3.xml (L342-L430) order:
//   0. Upfront atomic validation (session liveness, UTF-8 validity, selection & surrounding
//      delete byte boundaries, preedit cursor boundaries, byte limits) BEFORE mutating `session`.
//   1. Replace existing preedit string with cursor (`cancel_preedit`).
//   2. Delete requested surrounding text around selection `[sel_lo..sel_hi)`:
//      `[sel_lo - before_length .. sel_lo)` and `[sel_hi .. sel_hi + after_length)`.
//   3. Insert `commit_string` replacing selection `[sel_lo..sel_hi)` with caret at its end.
//      (When `has_commit` is true, steps 2+3 execute as a single atomic `replace_range`
//       over `[sel_lo - before_length .. sel_hi + after_length)`.)
//   4. Insert new `preedit_string` (if non-null & non-empty) at cursor position.
fn wl_apply_ti_ops_atomic(
    session: zui_host.TextSession~,
    sid: zui_abi.SessionId,
    next_req_seq: u64~,
    has_delete: bool,
    delete_before: i64,
    delete_after: i64,
    has_commit: bool,
    commit_bytes: [u8]^,
    has_preedit: bool,
    preedit_is_null: bool,
    preedit_bytes: [u8]^,
    preedit_cursor_begin: i64,
    preedit_cursor_end: i64
) -> zui_host.EditStatus {
    if !session.active || !session.session.eq(sid) {
        return zui_host.EditStatus.SessionRevoked;
    }

    let del_before: i64 = if has_delete { delete_before } else { 0 };
    let del_after: i64 = if has_delete { delete_after } else { 0 };
    if del_before < 0 || del_after < 0 {
        return zui_host.EditStatus.InvalidRange;
    }
    let has_del = del_before > 0 || del_after > 0;

    let orig_anchor = session.sel_anchor_byte;
    let orig_active = session.sel_active_byte;
    let sel_reversed = orig_anchor > orig_active;
    let sel_lo = zui_abi.i64_min(orig_anchor, orig_active);
    let sel_hi = zui_abi.i64_max(orig_anchor, orig_active);

    // 0. Upfront atomic validation BEFORE mutating `session` (never half-delete or cancel preedit on error).
    var doc_len: i64 = 0;
    var del_before_start: i64 = sel_lo;
    var del_after_end: i64 = sel_hi;
    {
        let doc = session.committed_bytes();
        doc_len = doc.len();
        if !wl_is_valid_utf8_boundary(doc, sel_lo) || !wl_is_valid_utf8_boundary(doc, sel_hi) {
            return zui_host.EditStatus.InvalidRange;
        }
        if has_del {
            if del_before > sel_lo || del_after > (doc_len - sel_hi) {
                return zui_host.EditStatus.InvalidRange;
            }
            del_before_start = sel_lo - del_before;
            del_after_end = sel_hi + del_after;
            if !wl_is_valid_utf8_boundary(doc, del_before_start)
                || !wl_is_valid_utf8_boundary(doc, del_after_end)
            {
                return zui_host.EditStatus.InvalidRange;
            }
        }
    }

    if has_commit && !wl_is_valid_utf8_bytes(commit_bytes) {
        return zui_host.EditStatus.InvalidUtf8;
    }

    var apply_preedit = false;
    var preedit_cursor: i64 = 0;
    if has_preedit && !preedit_is_null {
        if !wl_is_valid_utf8_bytes(preedit_bytes) {
            return zui_host.EditStatus.InvalidUtf8;
        }
        let cursor_hidden = preedit_cursor_begin == -1 && preedit_cursor_end == -1;
        if !cursor_hidden {
            if preedit_cursor_begin < 0 || preedit_cursor_end < 0 {
                return zui_host.EditStatus.InvalidRange;
            }
            if !wl_is_valid_utf8_boundary(preedit_bytes, preedit_cursor_begin)
                || !wl_is_valid_utf8_boundary(preedit_bytes, preedit_cursor_end)
            {
                return zui_host.EditStatus.InvalidRange;
            }
            preedit_cursor = preedit_cursor_begin;
        }
        if preedit_bytes.len() > 0 {
            apply_preedit = true;
        }
    }

    let max_doc_bytes: i64 = 1048576;
    let removed_len = del_before + del_after + (if has_commit { sel_hi - sel_lo } else { 0 });
    let inserted_len = if has_commit { commit_bytes.len() } else { 0 };
    if (doc_len - removed_len + inserted_len) > max_doc_bytes {
        return zui_host.EditStatus.LimitExceeded;
    }
    if apply_preedit && preedit_bytes.len() > max_doc_bytes {
        return zui_host.EditStatus.LimitExceeded;
    }

    // Keep adapter req_seq strictly above session.last_applied_seq so prior editor operations
    // (such as set_selection / set_preedit) never cause spurious DuplicateIgnored rejections.
    if next_req_seq.* <= session.last_applied_seq {
        next_req_seq.* = session.last_applied_seq +% 1u64;
        if next_req_seq.* == 0u64 {
            next_req_seq.* = 1u64;
        }
    }

    let bst = session.begin_batch(sid);
    let bok = bst match { zui_host.EditStatus.Accepted => true, _ => false };
    if !bok {
        return bst;
    }
    var status = zui_host.EditStatus.Accepted;

    // 1. Replace existing preedit string with cursor (per text-input-unstable-v3.xml L414).
    if session.preedit_active {
        let seq = next_req_seq.*;
        next_req_seq.* += 1u64;
        status = session.cancel_preedit(sid, seq);
    }

    // 2 & 3. Delete surrounding text around selection [sel_lo..sel_hi) and/or insert commit_string.
    let ok0 = status match { zui_host.EditStatus.Accepted => true, _ => false };
    if ok0 {
        if has_commit {
            let seq = next_req_seq.*;
            next_req_seq.* += 1u64;
            if has_del {
                status = session.replace_range(
                    sid,
                    session.doc_rev,
                    seq,
                    zui_host.TextIndexUnit.Utf8Byte,
                    del_before_start,
                    del_after_end,
                    commit_bytes
                );
            } else {
                status = session.commit_preedit(
                    sid,
                    session.doc_rev,
                    seq,
                    commit_bytes
                );
            }
        } else if has_del {
            if sel_lo == sel_hi {
                let seq = next_req_seq.*;
                next_req_seq.* += 1u64;
                status = session.replace_range(
                    sid,
                    session.doc_rev,
                    seq,
                    zui_host.TextIndexUnit.Utf8Byte,
                    del_before_start,
                    del_after_end,
                    ""
                );
            } else {
                let seq = next_req_seq.*;
                next_req_seq.* += 1u64;
                if del_after == 0 {
                    status = session.replace_range(
                        sid,
                        session.doc_rev,
                        seq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        del_before_start,
                        sel_lo,
                        ""
                    );
                } else if del_before == 0 {
                    status = session.replace_range(
                        sid,
                        session.doc_rev,
                        seq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        sel_hi,
                        del_after_end,
                        ""
                    );
                } else {
                    var sel_copy: Vec<u8> = Vec.new();
                    {
                        let dbytes = session.committed_bytes();
                        let _ = sel_copy.reserve(sel_hi - sel_lo);
                        var k = sel_lo;
                        while k < sel_hi {
                            sel_copy.push(dbytes[k]);
                            k += 1;
                        }
                    }
                    status = session.replace_range(
                        sid,
                        session.doc_rev,
                        seq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        del_before_start,
                        del_after_end,
                        sel_copy.as_slice()
                    );
                }
                let ok_del = status match { zui_host.EditStatus.Accepted => true, _ => false };
                if ok_del {
                    let new_sel_lo = sel_lo - del_before;
                    let new_sel_hi = sel_hi - del_before;
                    let new_anchor = if sel_reversed { new_sel_hi } else { new_sel_lo };
                    let new_active = if sel_reversed { new_sel_lo } else { new_sel_hi };
                    let sel_seq = next_req_seq.*;
                    next_req_seq.* += 1u64;
                    status = session.set_selection(
                        sid,
                        session.doc_rev,
                        sel_seq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        new_anchor,
                        new_active
                    );
                }
            }
        }
    }

    // 4. Insert new preedit_string (if non-null and non-empty; empty/NULL already cleared in step 1).
    let ok1 = status match { zui_host.EditStatus.Accepted => true, _ => false };
    if ok1 && apply_preedit {
        let seq = next_req_seq.*;
        next_req_seq.* += 1u64;
        status = session.set_preedit(
            sid,
            session.doc_rev,
            seq,
            preedit_bytes,
            preedit_cursor
        );
    }

    let _ = session.end_batch(sid);
    return status;
}

// Per wayland-protocols 1.36 zwp_text_input_v3.set_surrounding_text (L141-L154):
// Slice UTF-8 surrounding text to at most 4000 bytes on clean UTF-8 character boundaries,
// centered around the cursor/selection, translating cursor and anchor relative to the window start.
pub fn slice_surrounding_text_4000(text: [u8]^, cursor: i64, anchor: i64) -> SurroundingTextWindow {
    let max_b = wl_ti_max_surrounding_bytes();
    let n = text.len();
    let c = wl_utf8_floor_boundary(text, cursor);
    let a = wl_utf8_floor_boundary(text, anchor);

    if n <= max_b {
        var out_s = string.empty();
        string.append(out_s~, text, 4096) match { .ok(_) => {} .err(_) => {} };
        return SurroundingTextWindow {
            text: out_s,
            cursor: i32(c),
            anchor: i32(a),
            window_start_byte: 0,
            window_end_byte: n,
            truncated: false,
        };
    }

    let sel_lo = zui_abi.i64_min(c, a);
    let sel_hi = zui_abi.i64_max(c, a);
    let half = max_b / 2;
    let center = if (sel_hi - sel_lo) <= max_b {
        sel_lo + (sel_hi - sel_lo) / 2
    } else {
        c
    };

    var raw_start = center - half;
    var raw_end = raw_start + max_b;
    if raw_start < 0 {
        raw_start = 0;
        raw_end = max_b;
    }
    if raw_end > n {
        raw_end = n;
        raw_start = n - max_b;
        if raw_start < 0 {
            raw_start = 0;
        }
    }

    let win_start = wl_utf8_ceil_boundary(text, raw_start);
    var win_end = wl_utf8_floor_boundary(text, raw_end);
    if win_end < win_start {
        win_end = win_start;
    }

    var tmp: Vec<u8> = Vec.new();
    var i = win_start;
    while i < win_end {
        tmp.push(text[i]);
        i += 1;
    }
    var out_s = string.empty();
    let sl = tmp.as_slice();
    string.append(out_s~, sl, 4096) match { .ok(_) => {} .err(_) => {} };

    let win_len = sl.len();
    let rel_c = wl_utf8_floor_boundary(sl, zui_abi.i64_clamp(c - win_start, 0, win_len));
    let rel_a = wl_utf8_floor_boundary(sl, zui_abi.i64_clamp(a - win_start, 0, win_len));

    return SurroundingTextWindow {
        text: out_s,
        cursor: i32(rel_c),
        anchor: i32(rel_a),
        window_start_byte: win_start,
        window_end_byte: win_end,
        truncated: true,
    };
}

pub struct WaylandTextInputTransaction {
    pub serial: u32,
    pub serial_matched: bool,
    pub surface_id: u32,
    pub enable_gen: u64,
    pub session_id: zui_abi.SessionId,
    pub binding_id: zui_abi.BindingId,
    pub has_delete: bool,
    pub delete_before: u32,
    pub delete_after: u32,
    pub has_commit: bool,
    pub commit_text: string.String,
    pub has_preedit: bool,
    pub preedit_is_null: bool,
    pub preedit_text: string.String,
    pub preedit_cursor_begin: i32,
    pub preedit_cursor_end: i32,
}

pub struct WaylandTextInputProbeResult {
    pub connected: bool,
    pub has_seat: bool,
    pub v3_advertised: bool,
    pub v3_global_name: u32,
    pub v3_global_version: u32,
    pub v3_bound: bool,
    pub v3_object_created: bool,
    pub v1_advertised: bool,
    pub v1_global_name: u32,
    pub v1_global_version: u32,
    pub protocol_errors: u64,
}

fn wl_read_u32_le(buf: [u8]^, off: i64) -> u32 {
    if off < 0 || off + 4 > buf.len() {
        return 0u32;
    }
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

fn wl_read_i32_le(buf: [u8]^, off: i64) -> i32 {
    return i32(wl_read_u32_le(buf, off));
}

fn wl_wire_str_eq(buf: [u8]^, str_off: i64, wire_len_with_nul: i64, expected: [u8]^) -> bool {
    if wire_len_with_nul <= 0 || str_off < 0 || str_off + wire_len_with_nul > buf.len() {
        return false;
    }
    // Wayland wire string includes trailing NUL byte.
    let text_len = wire_len_with_nul - 1;
    if text_len != expected.len() {
        return false;
    }
    var i: i64 = 0;
    while i < text_len {
        if buf[str_off + i] != expected[i] {
            return false;
        }
        i += 1;
    }
    return buf[str_off + text_len] == 0u8;
}

fn wl_poll_fd(fd: i32, events: u16, timeout_ms: i32, poll_buf: [u8]~) -> i32 {
    if fd < 0 || poll_buf.len() < 8 {
        return -1;
    }
    let fd_u = u32(fd);
    poll_buf[0] = u8(fd_u & 255u32);
    poll_buf[1] = u8((fd_u >> 8u32) & 255u32);
    poll_buf[2] = u8((fd_u >> 16u32) & 255u32);
    poll_buf[3] = u8((fd_u >> 24u32) & 255u32);
    poll_buf[4] = u8(events & 255u16);
    poll_buf[5] = u8((events >> 8u16) & 255u16);
    poll_buf[6] = 0u8;
    poll_buf[7] = 0u8;
    var rc: i32 = -1;
    trust {
        rc = poll(poll_buf[0].~&, 1u64, timeout_ms);
    }
    return rc;
}

// Send bytes from data[start..start+len] over AF_UNIX stream socket with optional SCM_RIGHTS fd.
// Uses MSG_NOSIGNAL (16384) to avoid SIGPIPE on compositor disconnect.
fn wl_send_raw(fd: i32, data: [u8]^, start: i64, len: i64, attach_fd: i32) -> i64 {
    if fd < 0 || start < 0 || len <= 0 || start + len > data.len() {
        return -1;
    }
    var iov: [u64; 2] = [0u64, 0u64];
    var cmsg: [u64; 3] = [0u64, 0u64, 0u64];
    var msg: [u64; 7] = [0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64];
    var sent: i64 = -1;
    trust {
        iov[0] = wl_ptr_u8_ro_to_u64(data[start].^&);
        iov[1] = u64(len);
        msg[2] = wl_ptr_u64_rw_to_u64(iov[0].~&);
        msg[3] = 1u64;
        if attach_fd >= 0 {
            // CMSG_LEN(4) = 20, SOL_SOCKET = 1, SCM_RIGHTS = 1, CMSG_SPACE(4) = 24
            cmsg[0] = 20u64;
            cmsg[1] = 1u64 | (1u64 << 32u64);
            cmsg[2] = u64(u32(attach_fd));
            msg[4] = wl_ptr_u64_rw_to_u64(cmsg[0].~&);
            msg[5] = 24u64;
        }
        sent = sendmsg(fd, msg[0].^&, 16384);
    }
    return sent;
}

// Non-blocking recvmsg draining socket bytes AND closing any received SCM_RIGHTS fds
// (such as wl_keyboard.keymap fd) so no file descriptors ever leak.
// Returns >0 bytes read, 0 on EAGAIN/EINTR, -1 on EOF or fatal socket error.
fn wl_recv_nonblocking(fd: i32, out_chunk: [u8]~, sym_errno: c_handle) -> i64 {
    if fd < 0 || out_chunk.len() <= 0 {
        return -1;
    }
    var iov: [u64; 2] = [0u64, 0u64];
    var cmsg: [u64; 16] = [
        0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64,
        0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64
    ];
    var msg: [u64; 7] = [0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64];
    var n: i64 = -1;
    trust {
        iov[0] = wl_ptr_u8_rw_to_u64(out_chunk[0].~&);
        iov[1] = u64(out_chunk.len());
        msg[2] = wl_ptr_u64_rw_to_u64(iov[0].~&);
        msg[3] = 1u64;
        msg[4] = wl_ptr_u64_rw_to_u64(cmsg[0].~&);
        msg[5] = 128u64;
        // MSG_DONTWAIT(64) | MSG_CMSG_CLOEXEC(1073741824) = 1073741888
        n = recvmsg(fd, msg[0].~&, 1073741888);
    }
    if n > 0 {
        let ctrl_len = msg[5];
        var off: u64 = 0u64;
        while off + 16u64 <= ctrl_len && off < 128u64 {
            let word_idx = i64(off / 8u64);
            let clen = cmsg[word_idx];
            if clen < 16u64 || off + clen > ctrl_len {
                off = ctrl_len;
            } else {
                let lvl_type = cmsg[word_idx + 1];
                let lvl = u32(lvl_type & 4294967295u64);
                let ctype = u32((lvl_type >> 32u64) & 4294967295u64);
                if lvl == 1u32 && ctype == 1u32 {
                    let data_bytes = clen - 16u64;
                    let fd_count = data_bytes / 4u64;
                    var k: u64 = 0u64;
                    while k < fd_count {
                        let byte_pos = off + 16u64 + k * 4u64;
                        if byte_pos + 4u64 <= 128u64 {
                            let w = cmsg[i64(byte_pos / 8u64)];
                            let rfd_u32 = if (byte_pos % 8u64) == 0u64 {
                                u32(w & 4294967295u64)
                            } else {
                                u32((w >> 32u64) & 4294967295u64)
                            };
                            let rfd = i32(rfd_u32);
                            if rfd >= 0 {
                                trust { let _ = close(rfd); }
                            }
                        }
                        k += 1u64;
                    }
                }
                let step = ((clen + 7u64) / 8u64) * 8u64;
                if step == 0u64 {
                    off = ctrl_len;
                } else {
                    off += step;
                }
            }
        }
        return n;
    }
    if n == 0 {
        return -1;
    }
    let err = wl_last_errno_from_sym(sym_errno);
    if err == 11 || err == 4 {
        return 0;
    }
    return -1;
}

// Non-blocking recvmsg draining socket bytes AND appending received SCM_RIGHTS fds into `out_fds`
// (caller owns the fds and MUST close them once dispatched or on teardown).
fn wl_recv_nonblocking_with_fds(
    fd: i32,
    out_chunk: [u8]~,
    out_fds: Vec<i32>~,
    sym_errno: c_handle
) -> i64 {
    if fd < 0 || out_chunk.len() <= 0 {
        return -1;
    }
    var iov: [u64; 2] = [0u64, 0u64];
    var cmsg: [u64; 16] = [
        0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64,
        0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64
    ];
    var msg: [u64; 7] = [0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64];
    var n: i64 = -1;
    trust {
        iov[0] = wl_ptr_u8_rw_to_u64(out_chunk[0].~&);
        iov[1] = u64(out_chunk.len());
        msg[2] = wl_ptr_u64_rw_to_u64(iov[0].~&);
        msg[3] = 1u64;
        msg[4] = wl_ptr_u64_rw_to_u64(cmsg[0].~&);
        msg[5] = 128u64;
        // MSG_DONTWAIT(64) | MSG_CMSG_CLOEXEC(1073741824) = 1073741888
        n = recvmsg(fd, msg[0].~&, 1073741888);
    }
    if n > 0 {
        let ctrl_len = msg[5];
        var off: u64 = 0u64;
        while off + 16u64 <= ctrl_len && off < 128u64 {
            let word_idx = i64(off / 8u64);
            let clen = cmsg[word_idx];
            if clen < 16u64 || off + clen > ctrl_len {
                off = ctrl_len;
            } else {
                let lvl_type = cmsg[word_idx + 1];
                let lvl = u32(lvl_type & 4294967295u64);
                let ctype = u32((lvl_type >> 32u64) & 4294967295u64);
                if lvl == 1u32 && ctype == 1u32 {
                    let data_bytes = clen - 16u64;
                    let fd_count = data_bytes / 4u64;
                    var k: u64 = 0u64;
                    while k < fd_count {
                        let byte_pos = off + 16u64 + k * 4u64;
                        if byte_pos + 4u64 <= 128u64 {
                            let w = cmsg[i64(byte_pos / 8u64)];
                            let rfd_u32 = if (byte_pos % 8u64) == 0u64 {
                                u32(w & 4294967295u64)
                            } else {
                                u32((w >> 32u64) & 4294967295u64)
                            };
                            let rfd = i32(rfd_u32);
                            if rfd >= 0 {
                                out_fds.push(rfd);
                            }
                        }
                        k += 1u64;
                    }
                }
                let step = ((clen + 7u64) / 8u64) * 8u64;
                if step == 0u64 {
                    off = ctrl_len;
                } else {
                    off += step;
                }
            }
        }
        return n;
    }
    if n == 0 {
        return -1;
    }
    let err = wl_last_errno_from_sym(sym_errno);
    if err == 11 || err == 4 {
        return 0;
    }
    return -1;
}

// Resolve Wayland Unix socket path strictly from environment:
// Returns empty Vec if WAYLAND_DISPLAY is unset/empty (NEVER guesses!).
fn wl_resolve_socket_path(explicit_display: [u8]^, use_env: bool) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var disp_buf: Vec<u8> = Vec.new();
    if use_env {
        env.get("WAYLAND_DISPLAY") match {
            Option.Some(v) => {
                if v.len() == 0 {
                    return out;
                }
                let sl = v.as_slice();
                var i: i64 = 0;
                while i < sl.len() {
                    disp_buf.push(sl[i]);
                    i += 1;
                }
            }
            Option.None() => {
                return out;
            }
        };
    } else {
        if explicit_display.len() == 0 {
            return out;
        }
        var i: i64 = 0;
        while i < explicit_display.len() {
            disp_buf.push(explicit_display[i]);
            i += 1;
        }
    }

    let dsl = disp_buf.as_slice();
    if dsl.len() == 0 {
        return out;
    }
    // Absolute path starting with '/' (47)
    if dsl[0] == 47u8 {
        var i: i64 = 0;
        while i < dsl.len() {
            out.push(dsl[i]);
            i += 1;
        }
        return out;
    }

    // Relative display name -> join $XDG_RUNTIME_DIR + "/" + $WAYLAND_DISPLAY
    env.get("XDG_RUNTIME_DIR") match {
        Option.Some(rt) => {
            if rt.len() == 0 {
                return out;
            }
            let rsl = rt.as_slice();
            var i: i64 = 0;
            while i < rsl.len() {
                out.push(rsl[i]);
                i += 1;
            }
            if rsl[rsl.len() - 1] != 47u8 {
                out.push(47u8);
            }
            i = 0;
            while i < dsl.len() {
                out.push(dsl[i]);
                i += 1;
            }
        }
        Option.None() => {}
    };
    return out;
}

// Map Linux evdev keycodes (as delivered by wl_keyboard.key) to X11-compatible keysyms
// so shared InspectorCore key handling works identically across X11 and Wayland.
pub fn wl_evdev_keycode_to_keysym(keycode: u32, shift: bool) -> u64 {
    if keycode == 1u32 { return 65307u64; }   // KEY_ESC -> XK_Escape
    if keycode == 14u32 { return 65288u64; }  // KEY_BACKSPACE -> XK_BackSpace
    if keycode == 15u32 { return if shift { 65056u64 } else { 65289u64 }; } // KEY_TAB
    if keycode == 28u32 || keycode == 96u32 { return 65293u64; } // KEY_ENTER / KEY_KPENTER
    if keycode == 57u32 { return 32u64; }     // KEY_SPACE
    if keycode == 103u32 { return 65362u64; } // KEY_UP
    if keycode == 108u32 { return 65364u64; } // KEY_DOWN
    if keycode == 105u32 { return 65361u64; } // KEY_LEFT
    if keycode == 106u32 { return 65363u64; } // KEY_RIGHT
    if keycode == 102u32 { return 65360u64; } // KEY_HOME
    if keycode == 107u32 { return 65367u64; } // KEY_END
    if keycode == 104u32 { return 65365u64; } // KEY_PAGEUP
    if keycode == 109u32 { return 65366u64; } // KEY_PAGEDOWN
    if keycode == 111u32 { return 65535u64; } // KEY_DELETE

    // Digits 1..9, 0 (evdev 2..11)
    if keycode == 2u32 { return if shift { 33u64 } else { 49u64 }; }  // 1 / !
    if keycode == 3u32 { return if shift { 64u64 } else { 50u64 }; }  // 2 / @
    if keycode == 4u32 { return if shift { 35u64 } else { 51u64 }; }  // 3 / #
    if keycode == 5u32 { return if shift { 36u64 } else { 52u64 }; }  // 4 / $
    if keycode == 6u32 { return if shift { 37u64 } else { 53u64 }; }  // 5 / %
    if keycode == 7u32 { return if shift { 94u64 } else { 54u64 }; }  // 6 / ^
    if keycode == 8u32 { return if shift { 38u64 } else { 55u64 }; }  // 7 / &
    if keycode == 9u32 { return if shift { 42u64 } else { 56u64 }; }  // 8 / *
    if keycode == 10u32 { return if shift { 40u64 } else { 57u64 }; } // 9 / (
    if keycode == 11u32 { return if shift { 41u64 } else { 48u64 }; } // 0 / )

    // Punctuation
    if keycode == 12u32 { return if shift { 95u64 } else { 45u64 }; } // - / _
    if keycode == 13u32 { return if shift { 43u64 } else { 61u64 }; } // = / +
    if keycode == 26u32 { return if shift { 123u64 } else { 91u64 }; } // [ / {
    if keycode == 27u32 { return if shift { 125u64 } else { 93u64 }; } // ] / }
    if keycode == 39u32 { return if shift { 58u64 } else { 59u64 }; }  // ; / :
    if keycode == 40u32 { return if shift { 34u64 } else { 39u64 }; }  // ' / "
    if keycode == 41u32 { return if shift { 126u64 } else { 96u64 }; } // ` / ~
    if keycode == 43u32 { return if shift { 124u64 } else { 92u64 }; } // \ / |
    if keycode == 51u32 { return if shift { 60u64 } else { 44u64 }; }  // , / <
    if keycode == 52u32 { return if shift { 62u64 } else { 46u64 }; }  // . / >
    if keycode == 53u32 { return if shift { 63u64 } else { 47u64 }; }  // / / ?

    // QWERTY row (16..25): q w e r t y u i o p
    var ch: u64 = 0u64;
    if keycode == 16u32 { ch = 113u64; }
    else if keycode == 17u32 { ch = 119u64; }
    else if keycode == 18u32 { ch = 101u64; }
    else if keycode == 19u32 { ch = 114u64; }
    else if keycode == 20u32 { ch = 116u64; }
    else if keycode == 21u32 { ch = 121u64; }
    else if keycode == 22u32 { ch = 117u64; }
    else if keycode == 23u32 { ch = 105u64; }
    else if keycode == 24u32 { ch = 111u64; }
    else if keycode == 25u32 { ch = 112u64; }
    // ASDF row (30..38): a s d f g h j k l
    else if keycode == 30u32 { ch = 97u64; }
    else if keycode == 31u32 { ch = 115u64; }
    else if keycode == 32u32 { ch = 100u64; }
    else if keycode == 33u32 { ch = 102u64; }
    else if keycode == 34u32 { ch = 103u64; }
    else if keycode == 35u32 { ch = 104u64; }
    else if keycode == 36u32 { ch = 106u64; }
    else if keycode == 37u32 { ch = 107u64; }
    else if keycode == 38u32 { ch = 108u64; }
    // ZXCV row (44..50): z x c v b n m
    else if keycode == 44u32 { ch = 122u64; }
    else if keycode == 45u32 { ch = 120u64; }
    else if keycode == 46u32 { ch = 99u64; }
    else if keycode == 47u32 { ch = 118u64; }
    else if keycode == 48u32 { ch = 98u64; }
    else if keycode == 49u32 { ch = 110u64; }
    else if keycode == 50u32 { ch = 109u64; }

    if ch >= 97u64 && ch <= 122u64 {
        return if shift { ch - 32u64 } else { ch };
    }
    return 0u64;
}

pub enum WaylandOsEvent {
    None,
    Configure(i64, i64),
    Pointer(zui_abi.PointerEvent),
    Scroll(f64, f64, f64, f64),
    KeyInput(X11KeyInput),
    CloseRequested,
}

fn bytes_eq_local_wl(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

pub struct WaylandLiveWindow {
    sock_fd: i32,
    sym_errno: c_handle,
    next_obj_id: u32,
    compositor_id: u32,
    shm_id: u32,
    xdg_wm_base_id: u32,
    seat_id: u32,
    seat_version: u32,
    surface_id: u32,
    xdg_surface_id: u32,
    xdg_toplevel_id: u32,
    pointer_id: u32,
    keyboard_id: u32,
    shm_pool_id: u32,
    buf_ids: [u32; 2],
    shm_fd: i32,
    shm_addr: u64,
    shm_slot_bytes: i64,
    shm_pool_bytes: i64,
    pool_width: i64,
    pool_height: i64,
    pub width: i64,
    pub height: i64,
    pub is_open: bool,
    pub close_requested: bool,
    pub compositor_close_events_count: u64,
    pub configure_acks_count: u64,
    pub frames_committed_count: u64,
    pub buffers_released_count: u64,
    pub protocol_errors_count: u64,
    pub last_error_object_id: u32,
    pub last_error_code: u32,
    pub slot_busy: [bool; 2],
    pub pointer_tracker: X11PointerTracker,
    pub text_input_manager_v3_global_name: u32,
    pub text_input_manager_v3_global_version: u32,
    pub text_input_manager_v3_id: u32,
    pub text_input_v3_id: u32,
    pub text_input_v1_advertised: bool,
    pub text_input_v1_global_name: u32,
    pub text_input_v1_global_version: u32,
    pub text_input_entered_surface_id: u32,
    pub text_input_focused: bool,
    pub text_input_enabled: bool,
    pub text_input_commit_serial: u32,
    pub text_input_last_done_serial: u32,
    pub text_input_applied_done_count: u64,
    pub text_input_stale_done_rejected_count: u64,
    pub text_input_serial_mismatch_count: u64,
    pub text_input_awaiting_serial_sync: bool,
    pub active_ime_enable_gen: u64,
    pub active_ime_session_id: zui_abi.SessionId,
    pub active_ime_binding_id: zui_abi.BindingId,
    pub active_ime_surface_id: u32,
    pub active_ime_min_commit_serial: u32,
    pub dropped_stale_session_events: u64,
    pub text_input_enter_count: u64,
    pub text_input_leave_count: u64,
    pub text_input_last_cursor_rect: zui_abi.RectI,
    pub text_input_last_preedit_cursor_begin: i32,
    pub text_input_last_preedit_cursor_end: i32,
    active_ime_has_min_serial: bool,
    ti_needs_activation_commit: bool,
    ti_pending_surface_id: u32,
    ti_pending_enable_gen: u64,
    ti_pending_session_id: zui_abi.SessionId,
    ti_pending_binding_id: zui_abi.BindingId,
    ti_pending_has_preedit: bool,
    ti_pending_preedit_is_null: bool,
    ti_pending_preedit: string.String,
    ti_pending_preedit_cursor_begin: i32,
    ti_pending_preedit_cursor_end: i32,
    ti_pending_has_commit: bool,
    ti_pending_commit: string.String,
    ti_pending_has_delete: bool,
    ti_pending_delete_before: u32,
    ti_pending_delete_after: u32,
    ti_pending_invalid: bool,
    ti_pending_leave_count: u64,
    ti_pending_leave_session_id: zui_abi.SessionId,
    ti_pending_leave_binding_id: zui_abi.BindingId,
    ti_next_req_seq: u64,
    ti_in_txs: Vec<WaylandTextInputTransaction>,
    ti_out_txs: Vec<WaylandTextInputTransaction>,
    pending_configure_w: i64,
    pending_configure_h: i64,
    pointer_x: f64,
    pointer_y: f64,
    pointer_buttons: u32,
    modifiers: zui_abi.Modifiers,
    current_env_rev: u64,
    sync_cb_id: u32,
    sync_done: bool,
    init_complete: bool,
    send_buf: Vec<u8>,
    recv_buf: Vec<u8>,
    recv_pos: i64,
    recv_tmp: Vec<u8>,
    recv_fds: Vec<i32>,
    recv_fd_pos: i64,
    poll_buf: Vec<u8>,
    in_events: Vec<WaylandOsEvent>,
    out_events: Vec<WaylandOsEvent>,
    pub last_input_serial: u32,
    pub data_device_manager_global_name: u32,
    pub data_device_manager_global_version: u32,
    pub data_device_manager_id: u32,
    pub data_device_manager_version: u32,
    pub data_device_id: u32,
    pub data_source_id: u32,
    pub selection_offer_id: u32,
    pub selection_offers_utf8_charset: bool,
    pub selection_offers_utf8_string: bool,
    pub selection_offers_text_plain: bool,
    pub clipboard_source_utf8: string.String,
    pub clipboard_sends_completed_count: u64,
    pub clipboard_source_cancelled_count: u64,
    pub clipboard_reads_fulfilled_count: u64,
    pub clipboard_oversized_rejected_count: u64,
    pub clipboard_discarded_revoked_count: u64,
    next_clip_req_token: u64,
    pending_data_offers: Vec<WaylandWireOfferInfo>,
    async_clipboard_reads: Vec<WaylandAsyncClipboardRead>,
}

impl WaylandLiveWindow {
    fn alloc_id(self~) -> u32 {
        let id = self.next_obj_id;
        self.next_obj_id += 1u32;
        return id;
    }

    fn pop_recv_fd(self~) -> i32 {
        if self.recv_fd_pos >= self.recv_fds.len() {
            return -1;
        }
        let fd = self.recv_fds.as_slice()[self.recv_fd_pos];
        self.recv_fd_pos += 1;
        if self.recv_fd_pos >= self.recv_fds.len() {
            self.recv_fds.clear();
            self.recv_fd_pos = 0;
        }
        return fd;
    }

    fn dd_try_create_device(self~) -> bool {
        if self.data_device_manager_id != 0u32 && self.seat_id != 0u32 && self.data_device_id == 0u32 {
            let dev_id = self.alloc_id();
            self.data_device_id = dev_id;
            wl_dd_encode_get_data_device(self.send_buf~, self.data_device_manager_id, dev_id, self.seat_id);
            return true;
        }
        return false;
    }

    fn dd_find_pending_offer_idx(self^, offer_id: u32) -> i64 {
        let os = self.pending_data_offers.as_slice();
        var i: i64 = 0;
        while i < os.len() {
            if os[i].offer_id == offer_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    fn dd_is_supported_text_mime(mime: [u8]^) -> bool {
        return bytes_eq_local_wl(mime, "text/plain;charset=utf-8")
            || bytes_eq_local_wl(mime, "UTF8_STRING")
            || bytes_eq_local_wl(mime, "text/plain");
    }

    fn dd_preferred_selection_mime(self^) -> [u8]^ {
        if self.selection_offers_utf8_charset {
            return "text/plain;charset=utf-8";
        }
        if self.selection_offers_utf8_string {
            return "UTF8_STRING";
        }
        if self.selection_offers_text_plain {
            return "text/plain";
        }
        return "";
    }

    fn ti_clear_pending(self~) {
        self.ti_pending_surface_id = 0u32;
        self.ti_pending_enable_gen = 0u64;
        self.ti_pending_session_id = zui_abi.SessionId.invalid();
        self.ti_pending_binding_id = zui_abi.BindingId.invalid();
        self.ti_pending_has_preedit = false;
        self.ti_pending_preedit_is_null = false;
        string.clear(self.ti_pending_preedit~);
        self.ti_pending_preedit_cursor_begin = 0;
        self.ti_pending_preedit_cursor_end = 0;
        self.ti_pending_has_commit = false;
        string.clear(self.ti_pending_commit~);
        self.ti_pending_has_delete = false;
        self.ti_pending_delete_before = 0u32;
        self.ti_pending_delete_after = 0u32;
        self.ti_pending_invalid = false;
    }

    fn ti_stamp_pending_owner(self~) {
        if self.ti_pending_enable_gen == 0u64 {
            self.ti_pending_surface_id = self.active_ime_surface_id;
            self.ti_pending_enable_gen = self.active_ime_enable_gen;
            self.ti_pending_session_id = self.active_ime_session_id;
            self.ti_pending_binding_id = self.active_ime_binding_id;
        }
    }

    fn ti_discard_queued_txs(self~) {
        let dropped = u64(self.ti_in_txs.len() + self.ti_out_txs.len());
        if dropped > 0u64 {
            self.ti_in_txs.clear();
            self.ti_out_txs.clear();
            self.dropped_stale_session_events += dropped;
            self.text_input_stale_done_rejected_count += dropped;
        }
    }

    fn ti_invalidate_active_session(self~) {
        self.active_ime_enable_gen += 1u64;
        self.active_ime_session_id = zui_abi.SessionId.invalid();
        self.active_ime_binding_id = zui_abi.BindingId.invalid();
        self.active_ime_surface_id = 0u32;
        self.active_ime_min_commit_serial = 0u32;
        self.active_ime_has_min_serial = false;
        self.ti_needs_activation_commit = false;
        self.text_input_awaiting_serial_sync = false;
        self.ti_clear_pending();
        self.ti_discard_queued_txs();
    }

    fn ti_tx_matches_active_session(
        self^,
        tx: WaylandTextInputTransaction^,
        session_active: bool,
        session_id: zui_abi.SessionId,
        binding_id: zui_abi.BindingId
    ) -> bool {
        if !session_active || !self.text_input_focused || !self.text_input_enabled {
            return false;
        }
        if self.active_ime_enable_gen == 0u64 || tx.enable_gen != self.active_ime_enable_gen {
            return false;
        }
        if !self.active_ime_session_id.is_valid() || !self.active_ime_binding_id.is_valid() {
            return false;
        }
        if !self.active_ime_session_id.eq(session_id) || !self.active_ime_binding_id.eq(binding_id) {
            return false;
        }
        if !tx.session_id.eq(session_id) || !tx.binding_id.eq(binding_id) {
            return false;
        }
        if self.active_ime_surface_id != 0u32 && tx.surface_id != self.active_ime_surface_id {
            return false;
        }
        return true;
    }

    fn ti_try_create_object(self~) -> bool {
        if self.text_input_manager_v3_id != 0u32 && self.seat_id != 0u32 && self.text_input_v3_id == 0u32 {
            let ti_id = self.alloc_id();
            self.text_input_v3_id = ti_id;
            wl_ti_encode_get_text_input(self.send_buf~, self.text_input_manager_v3_id, ti_id, self.seat_id);
            return true;
        }
        return false;
    }

    fn ti_enqueue_tx(self~, tx: WaylandTextInputTransaction) {
        self.ti_in_txs.push(tx);
    }

    pub fn poll_text_input_transaction(self~) -> Option<WaylandTextInputTransaction> {
        if self.ti_out_txs.len() == 0 {
            while self.ti_in_txs.len() > 0 {
                self.ti_in_txs.pop() match {
                    Option.Some(t) => { self.ti_out_txs.push(t); }
                    Option.None() => {}
                };
            }
        }
        return self.ti_out_txs.pop();
    }

    fn enqueue_event(self~, ev: WaylandOsEvent) {
        self.in_events.push(ev);
    }

    fn has_queued_events(self^) -> bool {
        return self.out_events.len() > 0 || self.in_events.len() > 0;
    }

    fn dequeue_event(self~) -> WaylandOsEvent {
        if self.out_events.len() == 0 {
            while self.in_events.len() > 0 {
                self.in_events.pop() match {
                    Option.Some(e) => { self.out_events.push(e); }
                    Option.None() => {}
                };
            }
        }
        return self.out_events.pop() match {
            Option.Some(e) => e,
            Option.None() => WaylandOsEvent.None,
        };
    }

    fn queue_destroy_obj(self~, obj_id: u32, opcode: u32) {
        if obj_id != 0u32 {
            wl_push_header(self.send_buf~, obj_id, 8u32, opcode);
        }
    }

    fn flush_send_buf(self~) -> bool {
        if self.sock_fd < 0 {
            return false;
        }
        var sent_total: i64 = 0;
        let total = self.send_buf.len();
        var retries: i32 = 0;
        while sent_total < total {
            let n = wl_send_raw(self.sock_fd, self.send_buf.as_slice(), sent_total, total - sent_total, -1);
            if n > 0 {
                sent_total += n;
                retries = 0;
            } else {
                let err = wl_last_errno_from_sym(self.sym_errno);
                if (err == 4 || err == 11) && retries < 200 {
                    retries += 1;
                    // POLLOUT = 4
                    let _ = wl_poll_fd(self.sock_fd, 4u16, 10, self.poll_buf.as_mut_slice());
                } else {
                    self.send_buf.clear();
                    self.is_open = false;
                    return false;
                }
            }
        }
        self.send_buf.clear();
        return true;
    }

    fn send_with_fd(self~, msg_bytes: [u8]^, fd_to_send: i32) -> bool {
        if !self.flush_send_buf() {
            return false;
        }
        var sent_total: i64 = 0;
        let total = msg_bytes.len();
        var attached = fd_to_send;
        var retries: i32 = 0;
        while sent_total < total {
            let n = wl_send_raw(self.sock_fd, msg_bytes, sent_total, total - sent_total, attached);
            if n > 0 {
                sent_total += n;
                attached = -1;
                retries = 0;
            } else {
                let err = wl_last_errno_from_sym(self.sym_errno);
                if (err == 4 || err == 11) && retries < 200 {
                    retries += 1;
                    let _ = wl_poll_fd(self.sock_fd, 4u16, 10, self.poll_buf.as_mut_slice());
                } else {
                    return false;
                }
            }
        }
        return true;
    }

    fn send_registry_bind(self~, name: u32, iface: [u8]^, ver: u32, new_id: u32) {
        let str_w = wl_str_wire_len(iface);
        let msg_size = u32(8 + 4 + str_w + 4 + 4);
        // wl_registry (id = 2), opcode 0 = bind(name: uint, interface: string, version: uint, id: new_id)
        wl_push_header(self.send_buf~, 2u32, msg_size, 0u32);
        wl_push_u32_le(self.send_buf~, name);
        wl_push_str(self.send_buf~, iface);
        wl_push_u32_le(self.send_buf~, ver);
        wl_push_u32_le(self.send_buf~, new_id);
    }

    fn send_set_title(self~, title_utf8: [u8]^) {
        if self.xdg_toplevel_id == 0u32 {
            return;
        }
        let str_w = wl_str_wire_len(title_utf8);
        let msg_size = u32(8 + str_w);
        // xdg_toplevel opcode 2 = set_title(title: string)
        wl_push_header(self.send_buf~, self.xdg_toplevel_id, msg_size, 2u32);
        wl_push_str(self.send_buf~, title_utf8);
    }

    fn send_set_app_id(self~, app_id: [u8]^) {
        if self.xdg_toplevel_id == 0u32 {
            return;
        }
        let str_w = wl_str_wire_len(app_id);
        let msg_size = u32(8 + str_w);
        // xdg_toplevel opcode 3 = set_app_id(app_id: string)
        wl_push_header(self.send_buf~, self.xdg_toplevel_id, msg_size, 3u32);
        wl_push_str(self.send_buf~, app_id);
    }

    fn dispatch_parsed_messages(self~) {
        var did_reply = false;
        var keep_parsing = true;
        while keep_parsing {
            let avail = self.recv_buf.len() - self.recv_pos;
            if avail < 8 {
                keep_parsing = false;
            } else {
                var obj_id: u32 = 0u32;
                var msg_size: i64 = 0;
                var opcode: u32 = 0u32;
                {
                    let rb = self.recv_buf.as_slice();
                    obj_id = wl_read_u32_le(rb, self.recv_pos);
                    let word1 = wl_read_u32_le(rb, self.recv_pos + 4);
                    msg_size = i64((word1 >> 16u32) & 65535u32);
                    opcode = word1 & 65535u32;
                }
                if msg_size < 8 || msg_size > avail {
                    if msg_size < 8 {
                        // Malformed stream header -> abort parsing cleanly.
                        self.protocol_errors_count += 1u64;
                        self.recv_pos = self.recv_buf.len();
                    }
                    keep_parsing = false;
                } else {
                    let payload_off = self.recv_pos + 8;
                    let payload_len = msg_size - 8;
                    self.recv_pos += msg_size;

                    // 1. wl_display (id = 1)
                    if obj_id == 1u32 {
                        if opcode == 0u32 && payload_len >= 8 {
                            // wl_display.error(object_id: object, code: uint, message: string)
                            let rb = self.recv_buf.as_slice();
                            self.last_error_object_id = wl_read_u32_le(rb, payload_off);
                            self.last_error_code = wl_read_u32_le(rb, payload_off + 4);
                            self.protocol_errors_count += 1u64;
                        }
                        // opcode 1 = delete_id -> ignored cleanly
                    }
                    // 2. Active sync wl_callback
                    else if self.sync_cb_id != 0u32 && obj_id == self.sync_cb_id {
                        if opcode == 0u32 {
                            self.sync_done = true;
                            self.sync_cb_id = 0u32;
                        }
                    }
                    // 3. wl_registry (id = 2)
                    else if obj_id == 2u32 {
                        if opcode == 0u32 && payload_len >= 12 {
                            // global(name: uint, interface: string, version: uint)
                            var g_name: u32 = 0u32;
                            var g_ver: u32 = 0u32;
                            // 1=compositor, 2=shm, 3=xdg_wm_base, 4=seat, 5=text_input_manager_v3, 6=text_input_manager_v1
                            var bind_kind: i32 = 0;
                            {
                                let rb = self.recv_buf.as_slice();
                                g_name = wl_read_u32_le(rb, payload_off);
                                let slen = i64(wl_read_u32_le(rb, payload_off + 4));
                                let rem = slen % 4;
                                let padded = slen + (if rem == 0 { 0 } else { 4 - rem });
                                let ver_off = payload_off + 8 + padded;
                                if slen > 0 && ver_off + 4 <= payload_off + payload_len {
                                    g_ver = wl_read_u32_le(rb, ver_off);
                                    let s_off = payload_off + 8;
                                    if wl_wire_str_eq(rb, s_off, slen, "wl_compositor") {
                                        bind_kind = 1;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "wl_shm") {
                                        bind_kind = 2;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "xdg_wm_base") {
                                        bind_kind = 3;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "wl_seat") {
                                        bind_kind = 4;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "zwp_text_input_manager_v3") {
                                        bind_kind = 5;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "zwp_text_input_manager_v1") {
                                        bind_kind = 6;
                                    } else if wl_wire_str_eq(rb, s_off, slen, "wl_data_device_manager") {
                                        bind_kind = 7;
                                    }
                                }
                            }
                            if bind_kind == 1 && self.compositor_id == 0u32 {
                                let v = if g_ver < 4u32 { g_ver } else { 4u32 };
                                let nid = self.alloc_id();
                                self.compositor_id = nid;
                                self.send_registry_bind(g_name, "wl_compositor", v, nid);
                                did_reply = true;
                            } else if bind_kind == 2 && self.shm_id == 0u32 {
                                let nid = self.alloc_id();
                                self.shm_id = nid;
                                self.send_registry_bind(g_name, "wl_shm", 1u32, nid);
                                did_reply = true;
                            } else if bind_kind == 3 && self.xdg_wm_base_id == 0u32 {
                                let v = if g_ver < 2u32 { g_ver } else { 2u32 };
                                let nid = self.alloc_id();
                                self.xdg_wm_base_id = nid;
                                self.send_registry_bind(g_name, "xdg_wm_base", v, nid);
                                did_reply = true;
                            } else if bind_kind == 4 && self.seat_id == 0u32 {
                                let v = if g_ver < 5u32 { g_ver } else { 5u32 };
                                let nid = self.alloc_id();
                                self.seat_id = nid;
                                self.seat_version = v;
                                self.send_registry_bind(g_name, "wl_seat", v, nid);
                                let _ = self.ti_try_create_object();
                                let _ = self.dd_try_create_device();
                                did_reply = true;
                            } else if bind_kind == 5 {
                                self.text_input_manager_v3_global_name = g_name;
                                self.text_input_manager_v3_global_version = g_ver;
                                if self.text_input_manager_v3_id == 0u32 {
                                    let v = if g_ver < 1u32 { 1u32 } else { 1u32 };
                                    let nid = self.alloc_id();
                                    self.text_input_manager_v3_id = nid;
                                    self.send_registry_bind(g_name, "zwp_text_input_manager_v3", v, nid);
                                    let _ = self.ti_try_create_object();
                                    did_reply = true;
                                }
                            } else if bind_kind == 6 {
                                self.text_input_v1_advertised = true;
                                self.text_input_v1_global_name = g_name;
                                self.text_input_v1_global_version = g_ver;
                            } else if bind_kind == 7 {
                                self.data_device_manager_global_name = g_name;
                                self.data_device_manager_global_version = g_ver;
                                if self.data_device_manager_id == 0u32 {
                                    let v = if g_ver < 3u32 { g_ver } else { 3u32 };
                                    let eff_v = if v < 1u32 { 1u32 } else { v };
                                    let nid = self.alloc_id();
                                    self.data_device_manager_id = nid;
                                    self.data_device_manager_version = eff_v;
                                    self.send_registry_bind(g_name, "wl_data_device_manager", eff_v, nid);
                                    let _ = self.dd_try_create_device();
                                    did_reply = true;
                                }
                            }
                        }
                    }
                    // 4. xdg_wm_base: opcode 0 = ping(serial) -> reply pong(serial) opcode 3!
                    else if self.xdg_wm_base_id != 0u32 && obj_id == self.xdg_wm_base_id {
                        if opcode == 0u32 && payload_len >= 4 {
                            let serial = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            wl_push_header(self.send_buf~, self.xdg_wm_base_id, 12u32, 3u32);
                            wl_push_u32_le(self.send_buf~, serial);
                            did_reply = true;
                        }
                    }
                    // 5. xdg_toplevel: opcode 0 = configure(w, h, states), opcode 1 = close()
                    else if self.xdg_toplevel_id != 0u32 && obj_id == self.xdg_toplevel_id {
                        if opcode == 0u32 && payload_len >= 8 {
                            let rb = self.recv_buf.as_slice();
                            let cw = i64(wl_read_i32_le(rb, payload_off));
                            let ch = i64(wl_read_i32_le(rb, payload_off + 4));
                            if cw > 0 && ch > 0 {
                                self.pending_configure_w = cw;
                                self.pending_configure_h = ch;
                            }
                        } else if opcode == 1u32 {
                            self.compositor_close_events_count += 1u64;
                            self.close_requested = true;
                            self.enqueue_event(WaylandOsEvent.CloseRequested);
                        }
                    }
                    // 6. xdg_surface: opcode 0 = configure(serial) -> ack_configure(serial) opcode 4!
                    else if self.xdg_surface_id != 0u32 && obj_id == self.xdg_surface_id {
                        if opcode == 0u32 && payload_len >= 4 {
                            let serial = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            wl_push_header(self.send_buf~, self.xdg_surface_id, 12u32, 4u32);
                            wl_push_u32_le(self.send_buf~, serial);
                            self.configure_acks_count += 1u64;
                            did_reply = true;
                            if self.pending_configure_w > 0 && self.pending_configure_h > 0 {
                                let nw = self.pending_configure_w;
                                let nh = self.pending_configure_h;
                                self.pending_configure_w = 0;
                                self.pending_configure_h = 0;
                                self.width = nw;
                                self.height = nh;
                                if self.init_complete {
                                    self.enqueue_event(WaylandOsEvent.Configure(nw, nh));
                                }
                            }
                        }
                    }
                    // 7. wl_buffer: opcode 0 = release() -> free double-buffer slot!
                    else if (self.buf_ids[0] != 0u32 && obj_id == self.buf_ids[0])
                        || (self.buf_ids[1] != 0u32 && obj_id == self.buf_ids[1])
                    {
                        if opcode == 0u32 {
                            if obj_id == self.buf_ids[0] {
                                self.slot_busy[0] = false;
                            } else {
                                self.slot_busy[1] = false;
                            }
                            self.buffers_released_count += 1u64;
                        }
                    }
                    // 8. wl_seat: opcode 0 = capabilities(caps)
                    else if self.seat_id != 0u32 && obj_id == self.seat_id {
                        if opcode == 0u32 && payload_len >= 4 {
                            let caps = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            if (caps & 1u32) != 0u32 && self.pointer_id == 0u32 {
                                let pid = self.alloc_id();
                                self.pointer_id = pid;
                                wl_push_header(self.send_buf~, self.seat_id, 12u32, 0u32);
                                wl_push_u32_le(self.send_buf~, pid);
                                did_reply = true;
                            }
                            if (caps & 2u32) != 0u32 && self.keyboard_id == 0u32 {
                                let kid = self.alloc_id();
                                self.keyboard_id = kid;
                                wl_push_header(self.send_buf~, self.seat_id, 12u32, 1u32);
                                wl_push_u32_le(self.send_buf~, kid);
                                did_reply = true;
                            }
                        }
                    }
                    // 9. wl_pointer events
                    else if self.pointer_id != 0u32 && obj_id == self.pointer_id {
                        if opcode == 0u32 && payload_len >= 16 {
                            // enter(serial, surface, surface_x, surface_y)
                            let rb = self.recv_buf.as_slice();
                            let ser = wl_read_u32_le(rb, payload_off);
                            if ser != 0u32 { self.last_input_serial = ser; }
                            self.pointer_x = f64(wl_read_i32_le(rb, payload_off + 8)) / 256.0;
                            self.pointer_y = f64(wl_read_i32_le(rb, payload_off + 12)) / 256.0;
                        } else if opcode == 1u32 {
                            // leave(serial, surface)
                            self.pointer_buttons = 0u32;
                            self.pointer_tracker.on_focus_out(self.current_env_rev, 0u64) match {
                                Option.Some(cancel_pe) => {
                                    self.enqueue_event(WaylandOsEvent.Pointer(cancel_pe));
                                }
                                Option.None() => {}
                            };
                        } else if opcode == 2u32 && payload_len >= 12 {
                            // motion(time, surface_x, surface_y)
                            var t_ms: u64 = 0u64;
                            var fx: f64 = 0.0;
                            var fy: f64 = 0.0;
                            {
                                let rb = self.recv_buf.as_slice();
                                t_ms = u64(wl_read_u32_le(rb, payload_off));
                                fx = f64(wl_read_i32_le(rb, payload_off + 4)) / 256.0;
                                fy = f64(wl_read_i32_le(rb, payload_off + 8)) / 256.0;
                            }
                            self.pointer_x = fx;
                            self.pointer_y = fy;
                            let pe = self.pointer_tracker.on_motion(
                                fx,
                                fy,
                                self.current_env_rev,
                                t_ms *% 1000000u64,
                                self.pointer_buttons,
                                self.modifiers
                            );
                            self.enqueue_event(WaylandOsEvent.Pointer(pe));
                        } else if opcode == 3u32 && payload_len >= 16 {
                            // button(serial, time, button, state)
                            var ser: u32 = 0u32;
                            var t_ms: u64 = 0u64;
                            var btn: u32 = 0u32;
                            var st: u32 = 0u32;
                            {
                                let rb = self.recv_buf.as_slice();
                                ser = wl_read_u32_le(rb, payload_off);
                                t_ms = u64(wl_read_u32_le(rb, payload_off + 4));
                                btn = wl_read_u32_le(rb, payload_off + 8);
                                st = wl_read_u32_le(rb, payload_off + 12);
                            }
                            if ser != 0u32 { self.last_input_serial = ser; }
                            // Linux evdev: BTN_LEFT=272(0x110), BTN_RIGHT=273(0x111), BTN_MIDDLE=274(0x112)
                            let bit: u32 = if btn == 272u32 {
                                1u32
                            } else if btn == 273u32 {
                                2u32
                            } else if btn == 274u32 {
                                4u32
                            } else {
                                0u32
                            };
                            if bit != 0u32 {
                                let ts_ns = t_ms *% 1000000u64;
                                if st == 1u32 {
                                    self.pointer_buttons = self.pointer_buttons | bit;
                                    let pe = self.pointer_tracker.on_button_down(
                                        self.pointer_x,
                                        self.pointer_y,
                                        self.current_env_rev,
                                        ts_ns,
                                        self.pointer_buttons,
                                        self.modifiers
                                    );
                                    self.enqueue_event(WaylandOsEvent.Pointer(pe));
                                } else {
                                    self.pointer_buttons = self.pointer_buttons & (!bit);
                                    let pe = self.pointer_tracker.on_button_up(
                                        self.pointer_x,
                                        self.pointer_y,
                                        self.current_env_rev,
                                        ts_ns,
                                        self.pointer_buttons,
                                        self.modifiers
                                    );
                                    self.enqueue_event(WaylandOsEvent.Pointer(pe));
                                }
                            }
                        } else if opcode == 4u32 && payload_len >= 12 {
                            // axis(time, axis, value)
                            var axis: u32 = 0u32;
                            var val: f64 = 0.0;
                            {
                                let rb = self.recv_buf.as_slice();
                                axis = wl_read_u32_le(rb, payload_off + 4);
                                val = f64(wl_read_i32_le(rb, payload_off + 8)) / 256.0;
                            }
                            if axis == 0u32 {
                                self.enqueue_event(WaylandOsEvent.Scroll(0.0, val, self.pointer_x, self.pointer_y));
                            } else {
                                self.enqueue_event(WaylandOsEvent.Scroll(val, 0.0, self.pointer_x, self.pointer_y));
                            }
                        }
                    }
                    // 10. wl_keyboard events
                    else if self.keyboard_id != 0u32 && obj_id == self.keyboard_id {
                        if opcode == 0u32 {
                            // keymap(format, fd [SCM_RIGHTS], size) -> consume & close 1 fd cleanly
                            let kfd = self.pop_recv_fd();
                            wl_close_fd(kfd);
                        } else if opcode == 1u32 && payload_len >= 4 {
                            // enter(serial, surface, keys)
                            let ser = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            if ser != 0u32 { self.last_input_serial = ser; }
                        } else if opcode == 2u32 {
                            // leave -> reset depressed modifiers
                            self.modifiers = zui_abi.Modifiers.none();
                        } else if opcode == 3u32 && payload_len >= 16 {
                            // key(serial, time, key, state)
                            var ser: u32 = 0u32;
                            var t_ms: u64 = 0u64;
                            var keycode: u32 = 0u32;
                            var st: u32 = 0u32;
                            {
                                let rb = self.recv_buf.as_slice();
                                ser = wl_read_u32_le(rb, payload_off);
                                t_ms = u64(wl_read_u32_le(rb, payload_off + 4));
                                keycode = wl_read_u32_le(rb, payload_off + 8);
                                st = wl_read_u32_le(rb, payload_off + 12);
                            }
                            if ser != 0u32 { self.last_input_serial = ser; }
                            let pressed = st == 1u32 || st == 2u32;
                            let is_repeat = st == 2u32;
                            // Track modifier keys directly as well as via wl_keyboard.modifiers
                            if keycode == 42u32 || keycode == 54u32 {
                                self.modifiers.shift = pressed;
                            } else if keycode == 29u32 || keycode == 97u32 {
                                self.modifiers.ctrl = pressed;
                            } else if keycode == 56u32 || keycode == 100u32 {
                                self.modifiers.alt = pressed;
                            } else if keycode == 125u32 || keycode == 126u32 {
                                self.modifiers.meta = pressed;
                            }
                            let keysym = wl_evdev_keycode_to_keysym(keycode, self.modifiers.shift);
                            let intent = x11_keysym_to_intent(keysym, self.modifiers);
                            var text_utf8: Vec<u8> = Vec.new();
                            if pressed && !self.modifiers.ctrl && !self.modifiers.alt && !self.modifiers.meta {
                                text_utf8 = x11_keysym_to_utf8(keysym, self.modifiers);
                            }
                            self.enqueue_event(WaylandOsEvent.KeyInput(X11KeyInput {
                                key: zui_abi.KeyEvent {
                                    intent: intent,
                                    physical_key: keycode,
                                    pressed: pressed,
                                    repeat: is_repeat,
                                    modifiers: self.modifiers,
                                    timestamp_ns: t_ms *% 1000000u64,
                                },
                                keysym: keysym,
                                text_utf8: text_utf8,
                            }));
                        } else if opcode == 4u32 && payload_len >= 16 {
                            // modifiers(serial, mods_depressed, mods_latched, mods_locked, group)
                            let rb = self.recv_buf.as_slice();
                            let ser = wl_read_u32_le(rb, payload_off);
                            if ser != 0u32 { self.last_input_serial = ser; }
                            let depressed = wl_read_u32_le(rb, payload_off + 4);
                            self.modifiers = zui_abi.Modifiers {
                                shift: (depressed & 1u32) != 0u32,
                                ctrl: (depressed & 4u32) != 0u32,
                                alt: (depressed & 8u32) != 0u32,
                                meta: (depressed & 64u32) != 0u32,
                            };
                        }
                    }
                    // 11. zwp_text_input_v3 events (opcodes 0..5)
                    else if self.text_input_v3_id != 0u32 && obj_id == self.text_input_v3_id {
                        let msg_end = payload_off + payload_len;
                        if opcode == 0u32 && payload_len >= 4 {
                            // enter(surface: object)
                            let sid = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            if self.active_ime_surface_id != 0u32 && self.active_ime_surface_id != sid {
                                self.text_input_enabled = false;
                                self.ti_invalidate_active_session();
                            }
                            self.text_input_entered_surface_id = sid;
                            self.active_ime_surface_id = sid;
                            self.text_input_focused = sid != 0u32;
                            self.text_input_enter_count += 1u64;
                            self.ti_clear_pending();
                        } else if opcode == 1u32 && payload_len >= 4 {
                            // leave(surface: object)
                            let _ = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            self.ti_pending_leave_session_id = self.active_ime_session_id;
                            self.ti_pending_leave_binding_id = self.active_ime_binding_id;
                            self.text_input_focused = false;
                            self.text_input_entered_surface_id = 0u32;
                            self.text_input_enabled = false;
                            self.text_input_leave_count += 1u64;
                            self.ti_pending_leave_count += 1u64;
                            self.ti_invalidate_active_session();
                        } else if opcode == 2u32 && payload_len >= 12 {
                            // preedit_string(text: string?, cursor_begin: int, cursor_end: int)
                            var is_null = false;
                            var text_s = string.empty();
                            var c_begin: i32 = 0;
                            var c_end: i32 = 0;
                            var ok = false;
                            {
                                let rb = self.recv_buf.as_slice();
                                let next_off = wl_decode_wire_str(rb, payload_off, msg_end, is_null~, text_s~);
                                if next_off >= 0 && next_off + 8 <= msg_end {
                                    c_begin = wl_read_i32_le(rb, next_off);
                                    c_end = wl_read_i32_le(rb, next_off + 4);
                                    ok = true;
                                }
                            }
                            if ok {
                                self.ti_stamp_pending_owner();
                                self.ti_pending_has_preedit = true;
                                self.ti_pending_preedit_is_null = is_null;
                                string.clear(self.ti_pending_preedit~);
                                string.append(self.ti_pending_preedit~, string.as_bytes(text_s^), 65536) match { .ok(_) => {} .err(_) => {} };
                                self.ti_pending_preedit_cursor_begin = c_begin;
                                self.ti_pending_preedit_cursor_end = c_end;
                            } else {
                                self.protocol_errors_count += 1u64;
                                self.ti_pending_invalid = true;
                            }
                        } else if opcode == 3u32 && payload_len >= 4 {
                            // commit_string(text: string?)
                            var is_null = false;
                            var text_s = string.empty();
                            var ok = false;
                            {
                                let rb = self.recv_buf.as_slice();
                                let next_off = wl_decode_wire_str(rb, payload_off, msg_end, is_null~, text_s~);
                                ok = next_off >= 0;
                            }
                            if ok {
                                self.ti_stamp_pending_owner();
                                if is_null {
                                    self.ti_pending_has_commit = false;
                                    string.clear(self.ti_pending_commit~);
                                } else {
                                    self.ti_pending_has_commit = true;
                                    string.clear(self.ti_pending_commit~);
                                    string.append(self.ti_pending_commit~, string.as_bytes(text_s^), 65536) match { .ok(_) => {} .err(_) => {} };
                                }
                            } else {
                                self.protocol_errors_count += 1u64;
                                self.ti_pending_invalid = true;
                            }
                        } else if opcode == 4u32 && payload_len >= 8 {
                            // delete_surrounding_text(before_length: uint, after_length: uint)
                            var before_len: u32 = 0u32;
                            var after_len: u32 = 0u32;
                            {
                                let rb = self.recv_buf.as_slice();
                                before_len = wl_read_u32_le(rb, payload_off);
                                after_len = wl_read_u32_le(rb, payload_off + 4);
                            }
                            self.ti_stamp_pending_owner();
                            self.ti_pending_has_delete = true;
                            self.ti_pending_delete_before = before_len;
                            self.ti_pending_delete_after = after_len;
                        } else if opcode == 5u32 && payload_len >= 4 {
                            // done(serial: uint): per wayland-protocols 1.36 zwp_text_input_v3.done (L422-L433):
                            //   1. Session/field liveness gate (focused + enabled + active session/binding + matching
                            //      pending ownership stamp) rejects disabled/left/revoked/cross-field events.
                            //   2. Protocol serial != commit_serial on the SAME active session MUST STILL apply
                            //      user text edits, while setting awaiting_serial_sync = true so compositor state
                            //      re-sync is deferred until a subsequent done(serial == commit_serial) arrives.
                            let serial = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            self.text_input_last_done_serial = serial;
                            let has_pending_any = self.ti_pending_has_delete
                                || self.ti_pending_has_commit
                                || self.ti_pending_has_preedit;
                            let pending_stamp_ok = !has_pending_any
                                || (self.ti_pending_enable_gen == self.active_ime_enable_gen
                                    && self.ti_pending_surface_id == self.active_ime_surface_id
                                    && self.ti_pending_session_id.eq(self.active_ime_session_id)
                                    && self.ti_pending_binding_id.eq(self.active_ime_binding_id));
                            let pre_activation_serial = self.active_ime_has_min_serial
                                && ((serial -% self.active_ime_min_commit_serial) >= 2147483648u32);
                            let session_live = self.text_input_focused
                                && self.text_input_enabled
                                && self.active_ime_enable_gen != 0u64
                                && self.active_ime_session_id.is_valid()
                                && self.active_ime_binding_id.is_valid()
                                && pending_stamp_ok
                                && !pre_activation_serial
                                && !self.ti_pending_invalid;
                            if session_live {
                                let serial_ok = serial == self.text_input_commit_serial;
                                if !serial_ok {
                                    self.text_input_serial_mismatch_count += 1u64;
                                    self.text_input_awaiting_serial_sync = true;
                                } else {
                                    self.text_input_awaiting_serial_sync = false;
                                }
                                var commit_copy = string.empty();
                                if self.ti_pending_has_commit {
                                    string.append(commit_copy~, string.as_bytes(self.ti_pending_commit^), 65536) match { .ok(_) => {} .err(_) => {} };
                                }
                                var preedit_copy = string.empty();
                                if self.ti_pending_has_preedit && !self.ti_pending_preedit_is_null {
                                    string.append(preedit_copy~, string.as_bytes(self.ti_pending_preedit^), 65536) match { .ok(_) => {} .err(_) => {} };
                                }
                                self.text_input_last_preedit_cursor_begin = self.ti_pending_preedit_cursor_begin;
                                self.text_input_last_preedit_cursor_end = self.ti_pending_preedit_cursor_end;
                                self.ti_enqueue_tx(WaylandTextInputTransaction {
                                    serial: serial,
                                    serial_matched: serial_ok,
                                    surface_id: self.active_ime_surface_id,
                                    enable_gen: self.active_ime_enable_gen,
                                    session_id: self.active_ime_session_id,
                                    binding_id: self.active_ime_binding_id,
                                    has_delete: self.ti_pending_has_delete,
                                    delete_before: self.ti_pending_delete_before,
                                    delete_after: self.ti_pending_delete_after,
                                    has_commit: self.ti_pending_has_commit,
                                    commit_text: commit_copy,
                                    has_preedit: self.ti_pending_has_preedit,
                                    preedit_is_null: self.ti_pending_preedit_is_null,
                                    preedit_text: preedit_copy,
                                    preedit_cursor_begin: self.ti_pending_preedit_cursor_begin,
                                    preedit_cursor_end: self.ti_pending_preedit_cursor_end,
                                });
                                self.text_input_applied_done_count += 1u64;
                            } else {
                                self.text_input_stale_done_rejected_count += 1u64;
                                self.dropped_stale_session_events += 1u64;
                            }
                            // Per Wayland zwp_text_input_v3 spec, always reset double-buffered pending state on done.
                            self.ti_clear_pending();
                        }
                    }
                    // 12. wl_data_device events: opcode 0 = data_offer(new_id), opcode 5 = selection(offer_id?)
                    else if self.data_device_id != 0u32 && obj_id == self.data_device_id {
                        if opcode == 0u32 && payload_len >= 4 {
                            let new_offer_id = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            if new_offer_id != 0u32 && self.dd_find_pending_offer_idx(new_offer_id) < 0 {
                                // Bound table size defensively against rogue compositors
                                if self.pending_data_offers.len() >= 32 {
                                    self.pending_data_offers.clear();
                                }
                                self.pending_data_offers.push(WaylandWireOfferInfo {
                                    offer_id: new_offer_id,
                                    offers_utf8_charset: false,
                                    offers_utf8_string: false,
                                    offers_text_plain: false,
                                });
                            }
                        } else if opcode == 5u32 && payload_len >= 4 {
                            let offer_id = wl_read_u32_le(self.recv_buf.as_slice(), payload_off);
                            if self.selection_offer_id != 0u32 && self.selection_offer_id != offer_id {
                                wl_dd_encode_offer_destroy(self.send_buf~, self.selection_offer_id);
                                did_reply = true;
                            }
                            self.selection_offer_id = offer_id;
                            self.selection_offers_utf8_charset = false;
                            self.selection_offers_utf8_string = false;
                            self.selection_offers_text_plain = false;
                            if offer_id != 0u32 {
                                let idx = self.dd_find_pending_offer_idx(offer_id);
                                if idx >= 0 {
                                    let info = self.pending_data_offers.as_slice()[idx];
                                    self.selection_offers_utf8_charset = info.offers_utf8_charset;
                                    self.selection_offers_utf8_string = info.offers_utf8_string;
                                    self.selection_offers_text_plain = info.offers_text_plain;
                                }
                            }
                        }
                    }
                    // 13. wl_data_source events: opcode 1 = send(mime, fd [SCM_RIGHTS]), opcode 2 = cancelled()
                    else if self.data_source_id != 0u32 && obj_id == self.data_source_id {
                        let msg_end = payload_off + payload_len;
                        if opcode == 1u32 && payload_len >= 4 {
                            let send_fd = self.pop_recv_fd();
                            var is_null = false;
                            var mime_s = string.empty();
                            var ok_mime = false;
                            {
                                let rb = self.recv_buf.as_slice();
                                let next_off = wl_decode_wire_str(rb, payload_off, msg_end, is_null~, mime_s~);
                                ok_mime = next_off >= 0 && !is_null;
                            }
                            if send_fd >= 0 {
                                if ok_mime && WaylandLiveWindow.dd_is_supported_text_mime(string.as_bytes(mime_s^)) {
                                    let wrote = wl_write_fd_bounded(
                                        send_fd,
                                        string.as_bytes(self.clipboard_source_utf8^),
                                        500
                                    );
                                    if wrote {
                                        self.clipboard_sends_completed_count += 1u64;
                                    }
                                }
                                wl_close_fd(send_fd);
                            }
                        } else if opcode == 2u32 {
                            // cancelled(): compositor replaced our selection -> destroy source cleanly
                            wl_dd_encode_source_destroy(self.send_buf~, self.data_source_id);
                            self.data_source_id = 0u32;
                            self.clipboard_source_cancelled_count += 1u64;
                            did_reply = true;
                        }
                    }
                    // 14. wl_data_offer events: opcode 0 = offer(mime_type: string)
                    else if obj_id != 0u32
                        && (obj_id == self.selection_offer_id || self.dd_find_pending_offer_idx(obj_id) >= 0)
                    {
                        let msg_end = payload_off + payload_len;
                        if opcode == 0u32 && payload_len >= 4 {
                            var is_null = false;
                            var mime_s = string.empty();
                            var ok_mime = false;
                            {
                                let rb = self.recv_buf.as_slice();
                                let next_off = wl_decode_wire_str(rb, payload_off, msg_end, is_null~, mime_s~);
                                ok_mime = next_off >= 0 && !is_null;
                            }
                            if ok_mime {
                                let mb = string.as_bytes(mime_s^);
                                let is_utf8_cs = bytes_eq_local_wl(mb, "text/plain;charset=utf-8");
                                let is_utf8_st = bytes_eq_local_wl(mb, "UTF8_STRING");
                                let is_plain = bytes_eq_local_wl(mb, "text/plain");
                                let idx = self.dd_find_pending_offer_idx(obj_id);
                                if idx >= 0 {
                                    let om = self.pending_data_offers.as_mut_slice();
                                    if is_utf8_cs { om[idx].offers_utf8_charset = true; }
                                    if is_utf8_st { om[idx].offers_utf8_string = true; }
                                    if is_plain { om[idx].offers_text_plain = true; }
                                }
                                if obj_id == self.selection_offer_id {
                                    if is_utf8_cs { self.selection_offers_utf8_charset = true; }
                                    if is_utf8_st { self.selection_offers_utf8_string = true; }
                                    if is_plain { self.selection_offers_text_plain = true; }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Compact recv_buf once parsed messages are consumed.
        if self.recv_pos >= self.recv_buf.len() {
            self.recv_buf.clear();
            self.recv_pos = 0;
        } else if self.recv_pos > 0 {
            let rem = self.recv_buf.len() - self.recv_pos;
            var k: i64 = 0;
            let pos = self.recv_pos;
            let rb = self.recv_buf.as_mut_slice();
            while k < rem {
                rb[k] = rb[pos + k];
                k += 1;
            }
            self.recv_buf.truncate(rem);
            self.recv_pos = 0;
        }

        if self.is_open && did_reply && self.send_buf.len() > 0 {
            let _ = self.flush_send_buf();
        }
    }

    // Drain any readable bytes from the socket without blocking, then dispatch all complete wire events.
    // Returns false if the compositor closed the connection or a fatal socket error occurred.
    fn read_and_dispatch_nonblocking(self~) -> bool {
        if self.sock_fd < 0 {
            self.is_open = false;
            return false;
        }
        var reads: i32 = 0;
        var keep_reading = true;
        var saw_eof = false;
        while keep_reading && reads < 64 {
            let n = wl_recv_nonblocking_with_fds(
                self.sock_fd,
                self.recv_tmp.as_mut_slice(),
                self.recv_fds~,
                self.sym_errno
            );
            if n > 0 {
                let tmp_sl = self.recv_tmp.as_slice();
                var i: i64 = 0;
                while i < n {
                    self.recv_buf.push(tmp_sl[i]);
                    i += 1;
                }
                reads += 1;
            } else if n == 0 {
                keep_reading = false;
            } else {
                // EOF or fatal error: still dispatch any packets already read into recv_buf!
                self.is_open = false;
                saw_eof = true;
                keep_reading = false;
            }
        }
        self.dispatch_parsed_messages();
        if saw_eof {
            return false;
        }
        return true;
    }

    // Synchronize with the compositor using wl_display.sync(new_id) and wait for wl_callback.done.
    pub fn roundtrip(self~) -> bool {
        if !self.is_open || self.sock_fd < 0 {
            return false;
        }
        let cb_id = self.alloc_id();
        self.sync_cb_id = cb_id;
        self.sync_done = false;
        // wl_display(1).sync(callback: new_id) -> opcode 0, size 12
        wl_push_header(self.send_buf~, 1u32, 12u32, 0u32);
        wl_push_u32_le(self.send_buf~, cb_id);
        if !self.flush_send_buf() {
            self.sync_cb_id = 0u32;
            return false;
        }

        let start_ns = monotonic_now_ns();
        let deadline_ns = start_ns +% 2000000000u64; // 2s bounded timeout
        while !self.sync_done {
            if !self.read_and_dispatch_nonblocking() {
                return false;
            }
            if self.sync_done {
                return self.protocol_errors_count == 0u64;
            }
            let now_ns = monotonic_now_ns();
            if now_ns >= deadline_ns {
                return false;
            }
            let rem_ms = i32(((deadline_ns - now_ns) + 999999u64) / 1000000u64);
            let wait_ms = if rem_ms > 50 { 50 } else if rem_ms < 1 { 1 } else { rem_ms };
            // POLLIN = 1
            let rc = wl_poll_fd(self.sock_fd, 1u16, wait_ms, self.poll_buf.as_mut_slice());
            if rc < 0 {
                let err = wl_last_errno_from_sym(self.sym_errno);
                if err != 4 {
                    return false;
                }
            }
        }
        return self.protocol_errors_count == 0u64;
    }

    fn destroy_shm_pool(self~) {
        if self.sock_fd >= 0 {
            if self.buf_ids[0] != 0u32 {
                self.queue_destroy_obj(self.buf_ids[0], 0u32);
                self.buf_ids[0] = 0u32;
            }
            if self.buf_ids[1] != 0u32 {
                self.queue_destroy_obj(self.buf_ids[1], 0u32);
                self.buf_ids[1] = 0u32;
            }
            if self.shm_pool_id != 0u32 {
                // wl_shm_pool.destroy is opcode 1
                self.queue_destroy_obj(self.shm_pool_id, 1u32);
                self.shm_pool_id = 0u32;
            }
            let _ = self.flush_send_buf();
        } else {
            self.buf_ids[0] = 0u32;
            self.buf_ids[1] = 0u32;
            self.shm_pool_id = 0u32;
        }
        if self.shm_addr != 0u64 && self.shm_pool_bytes > 0 {
            trust { let _ = munmap(self.shm_addr, usize(self.shm_pool_bytes)); }
            self.shm_addr = 0u64;
        }
        if self.shm_fd >= 0 {
            trust { let _ = close(self.shm_fd); }
            self.shm_fd = -1;
        }
        self.slot_busy[0] = false;
        self.slot_busy[1] = false;
        self.shm_slot_bytes = 0;
        self.shm_pool_bytes = 0;
        self.pool_width = 0;
        self.pool_height = 0;
    }

    fn create_shm_pool_for_size(self~, w: i64, h: i64) -> bool {
        if self.sock_fd < 0 || self.shm_id == 0u32 || w <= 0 || h <= 0 {
            return false;
        }
        let stride = w * 4;
        let slot_bytes = stride * h;
        let pool_bytes = slot_bytes * 2;
        if stride <= 0 || slot_bytes <= 0 || pool_bytes <= 0 || pool_bytes > 2147483647 {
            return false;
        }

        self.destroy_shm_pool();

        let memfd_name = "zui_wl_shm\0";
        var mfd: i32 = -1;
        // MFD_CLOEXEC = 1
        trust { mfd = memfd_create(memfd_name[0].^&, 1u32); }
        if mfd < 0 {
            return false;
        }
        var trc: i32 = -1;
        trust { trc = ftruncate(mfd, pool_bytes); }
        if trc != 0 {
            trust { let _ = close(mfd); }
            return false;
        }
        var addr: u64 = 0u64;
        // PROT_READ|PROT_WRITE = 3, MAP_SHARED = 1
        trust { addr = mmap(c_null(), usize(pool_bytes), 3, 1, mfd, 0); }
        // MAP_FAILED = 0xffffffffffffffff
        if addr == 0u64 || addr == 18446744073709551615u64 {
            trust { let _ = close(mfd); }
            return false;
        }

        let pool_id = self.alloc_id();
        var create_pool_msg: Vec<u8> = Vec.new();
        // wl_shm.create_pool(id: new_id, fd: fd, size: int) -> opcode 0, size 16
        wl_push_header(create_pool_msg~, self.shm_id, 16u32, 0u32);
        wl_push_u32_le(create_pool_msg~, pool_id);
        wl_push_i32_le(create_pool_msg~, i32(pool_bytes));
        if !self.send_with_fd(create_pool_msg.as_slice(), mfd) {
            trust {
                let _ = munmap(addr, usize(pool_bytes));
                let _ = close(mfd);
            }
            return false;
        }

        let b0 = self.alloc_id();
        let b1 = self.alloc_id();
        // wl_shm_pool.create_buffer(id, offset, width, height, stride, format=1 [WL_SHM_FORMAT_XRGB8888]) -> opcode 0, size 32
        wl_push_header(self.send_buf~, pool_id, 32u32, 0u32);
        wl_push_u32_le(self.send_buf~, b0);
        wl_push_i32_le(self.send_buf~, 0);
        wl_push_i32_le(self.send_buf~, i32(w));
        wl_push_i32_le(self.send_buf~, i32(h));
        wl_push_i32_le(self.send_buf~, i32(stride));
        wl_push_u32_le(self.send_buf~, 1u32);

        wl_push_header(self.send_buf~, pool_id, 32u32, 0u32);
        wl_push_u32_le(self.send_buf~, b1);
        wl_push_i32_le(self.send_buf~, i32(slot_bytes));
        wl_push_i32_le(self.send_buf~, i32(w));
        wl_push_i32_le(self.send_buf~, i32(h));
        wl_push_i32_le(self.send_buf~, i32(stride));
        wl_push_u32_le(self.send_buf~, 1u32);

        if !self.flush_send_buf() {
            trust {
                let _ = munmap(addr, usize(pool_bytes));
                let _ = close(mfd);
            }
            return false;
        }

        self.shm_pool_id = pool_id;
        self.buf_ids[0] = b0;
        self.buf_ids[1] = b1;
        self.shm_fd = mfd;
        self.shm_addr = addr;
        self.shm_slot_bytes = slot_bytes;
        self.shm_pool_bytes = pool_bytes;
        self.pool_width = w;
        self.pool_height = h;
        self.slot_busy[0] = false;
        self.slot_busy[1] = false;
        return true;
    }

    fn open_internal(explicit_display: [u8]^, use_env: bool, title_utf8: [u8]^, width: i64, height: i64) -> Option<WaylandLiveWindow> {
        let sock_path = wl_resolve_socket_path(explicit_display, use_env);
        if sock_path.len() == 0 || sock_path.len() >= 108 {
            return Option.<WaylandLiveWindow>.None();
        }

        // AF_UNIX = 1, SOCK_STREAM | SOCK_CLOEXEC = 524289
        var fd: i32 = -1;
        trust { fd = socket(1, 524289, 0); }
        if fd < 0 {
            return Option.<WaylandLiveWindow>.None();
        }

        // struct sockaddr_un (110 bytes): u16 sun_family = 1, char sun_path[108]
        var addr: Vec<u8> = Vec.new();
        let _ = addr.reserve(110);
        addr.push(1u8);
        addr.push(0u8);
        let psl = sock_path.as_slice();
        var i: i64 = 0;
        while i < psl.len() {
            addr.push(psl[i]);
            i += 1;
        }
        addr.push(0u8);
        while addr.len() < 110 {
            addr.push(0u8);
        }
        let addrlen = u32(2 + psl.len() + 1);

        var conn_rc: i32 = -1;
        let asl = addr.as_slice();
        trust { conn_rc = connect(fd, asl[0].^&, addrlen); }
        if conn_rc != 0 {
            trust { let _ = close(fd); }
            return Option.<WaylandLiveWindow>.None();
        }

        let eff_w = zui_abi.i64_max(1, width);
        let eff_h = zui_abi.i64_max(1, height);

        var recv_tmp: Vec<u8> = Vec.new();
        let _ = recv_tmp.reserve(4096);
        i = 0;
        while i < 4096 {
            recv_tmp.push(0u8);
            i += 1;
        }
        var poll_buf: Vec<u8> = Vec.new();
        let _ = poll_buf.reserve(8);
        i = 0;
        while i < 8 {
            poll_buf.push(0u8);
            i += 1;
        }

        var win = WaylandLiveWindow {
            sock_fd: fd,
            sym_errno: wl_resolve_errno_sym(),
            next_obj_id: 3u32, // 1 = wl_display, 2 = wl_registry
            compositor_id: 0u32,
            shm_id: 0u32,
            xdg_wm_base_id: 0u32,
            seat_id: 0u32,
            seat_version: 0u32,
            surface_id: 0u32,
            xdg_surface_id: 0u32,
            xdg_toplevel_id: 0u32,
            pointer_id: 0u32,
            keyboard_id: 0u32,
            shm_pool_id: 0u32,
            buf_ids: [0u32, 0u32],
            shm_fd: -1,
            shm_addr: 0u64,
            shm_slot_bytes: 0,
            shm_pool_bytes: 0,
            pool_width: 0,
            pool_height: 0,
            width: eff_w,
            height: eff_h,
            is_open: true,
            close_requested: false,
            compositor_close_events_count: 0u64,
            configure_acks_count: 0u64,
            frames_committed_count: 0u64,
            buffers_released_count: 0u64,
            protocol_errors_count: 0u64,
            last_error_object_id: 0u32,
            last_error_code: 0u32,
            slot_busy: [false, false],
            pointer_tracker: X11PointerTracker.new(),
            text_input_manager_v3_global_name: 0u32,
            text_input_manager_v3_global_version: 0u32,
            text_input_manager_v3_id: 0u32,
            text_input_v3_id: 0u32,
            text_input_v1_advertised: false,
            text_input_v1_global_name: 0u32,
            text_input_v1_global_version: 0u32,
            text_input_entered_surface_id: 0u32,
            text_input_focused: false,
            text_input_enabled: false,
            text_input_commit_serial: 0u32,
            text_input_last_done_serial: 0u32,
            text_input_applied_done_count: 0u64,
            text_input_stale_done_rejected_count: 0u64,
            text_input_serial_mismatch_count: 0u64,
            text_input_awaiting_serial_sync: false,
            active_ime_enable_gen: 0u64,
            active_ime_session_id: zui_abi.SessionId.invalid(),
            active_ime_binding_id: zui_abi.BindingId.invalid(),
            active_ime_surface_id: 0u32,
            active_ime_min_commit_serial: 0u32,
            dropped_stale_session_events: 0u64,
            text_input_enter_count: 0u64,
            text_input_leave_count: 0u64,
            text_input_last_cursor_rect: zui_abi.RectI.zero(),
            text_input_last_preedit_cursor_begin: 0,
            text_input_last_preedit_cursor_end: 0,
            active_ime_has_min_serial: false,
            ti_needs_activation_commit: false,
            ti_pending_surface_id: 0u32,
            ti_pending_enable_gen: 0u64,
            ti_pending_session_id: zui_abi.SessionId.invalid(),
            ti_pending_binding_id: zui_abi.BindingId.invalid(),
            ti_pending_has_preedit: false,
            ti_pending_preedit_is_null: false,
            ti_pending_preedit: string.empty(),
            ti_pending_preedit_cursor_begin: 0,
            ti_pending_preedit_cursor_end: 0,
            ti_pending_has_commit: false,
            ti_pending_commit: string.empty(),
            ti_pending_has_delete: false,
            ti_pending_delete_before: 0u32,
            ti_pending_delete_after: 0u32,
            ti_pending_invalid: false,
            ti_pending_leave_count: 0u64,
            ti_pending_leave_session_id: zui_abi.SessionId.invalid(),
            ti_pending_leave_binding_id: zui_abi.BindingId.invalid(),
            ti_next_req_seq: 1u64,
            ti_in_txs: Vec.new(),
            ti_out_txs: Vec.new(),
            pending_configure_w: 0,
            pending_configure_h: 0,
            pointer_x: 0.0,
            pointer_y: 0.0,
            pointer_buttons: 0u32,
            modifiers: zui_abi.Modifiers.none(),
            current_env_rev: 1u64,
            sync_cb_id: 0u32,
            sync_done: false,
            init_complete: false,
            send_buf: Vec.new(),
            recv_buf: Vec.new(),
            recv_pos: 0,
            recv_tmp: recv_tmp,
            recv_fds: Vec.new(),
            recv_fd_pos: 0,
            poll_buf: poll_buf,
            in_events: Vec.new(),
            out_events: Vec.new(),
            last_input_serial: 0u32,
            data_device_manager_global_name: 0u32,
            data_device_manager_global_version: 0u32,
            data_device_manager_id: 0u32,
            data_device_manager_version: 0u32,
            data_device_id: 0u32,
            data_source_id: 0u32,
            selection_offer_id: 0u32,
            selection_offers_utf8_charset: false,
            selection_offers_utf8_string: false,
            selection_offers_text_plain: false,
            clipboard_source_utf8: string.empty(),
            clipboard_sends_completed_count: 0u64,
            clipboard_source_cancelled_count: 0u64,
            clipboard_reads_fulfilled_count: 0u64,
            clipboard_oversized_rejected_count: 0u64,
            clipboard_discarded_revoked_count: 0u64,
            next_clip_req_token: 1u64,
            pending_data_offers: Vec.new(),
            async_clipboard_reads: Vec.new(),
        };

        // Step 1: wl_display(1).get_registry(new_id=2) (opcode 1, size 12) + roundtrip to bind globals.
        wl_push_header(win.send_buf~, 1u32, 12u32, 1u32);
        wl_push_u32_le(win.send_buf~, 2u32);
        if !win.roundtrip() {
            win.close();
            return Option.<WaylandLiveWindow>.None();
        }
        if win.compositor_id == 0u32 || win.shm_id == 0u32 || win.xdg_wm_base_id == 0u32 {
            win.close();
            return Option.<WaylandLiveWindow>.None();
        }

        // Step 2: Create wl_surface + xdg_surface + xdg_toplevel, set title, and perform initial empty commit!
        let surf_id = win.alloc_id();
        let xdg_surf_id = win.alloc_id();
        let toplevel_id = win.alloc_id();
        win.surface_id = surf_id;
        win.xdg_surface_id = xdg_surf_id;
        win.xdg_toplevel_id = toplevel_id;

        // wl_compositor.create_surface(surf_id) -> opcode 0, size 12
        wl_push_header(win.send_buf~, win.compositor_id, 12u32, 0u32);
        wl_push_u32_le(win.send_buf~, surf_id);

        // xdg_wm_base.get_xdg_surface(xdg_surf_id, surf_id) -> opcode 2, size 16
        wl_push_header(win.send_buf~, win.xdg_wm_base_id, 16u32, 2u32);
        wl_push_u32_le(win.send_buf~, xdg_surf_id);
        wl_push_u32_le(win.send_buf~, surf_id);

        // xdg_surface.get_toplevel(toplevel_id) -> opcode 1, size 12
        wl_push_header(win.send_buf~, xdg_surf_id, 12u32, 1u32);
        wl_push_u32_le(win.send_buf~, toplevel_id);

        win.send_set_title(title_utf8);
        win.send_set_app_id("org.zui.wayland");

        // Initial empty wl_surface.commit() (opcode 6, size 8) required by xdg-shell before attaching any buffer!
        wl_push_header(win.send_buf~, surf_id, 8u32, 6u32);
        if !win.flush_send_buf() {
            win.close();
            return Option.<WaylandLiveWindow>.None();
        }

        // Wait until compositor delivers xdg_surface.configure and we ack_configure (bounded 2s timeout).
        let cfg_start = monotonic_now_ns();
        let cfg_deadline = cfg_start +% 2000000000u64;
        while win.configure_acks_count == 0u64 {
            if !win.read_and_dispatch_nonblocking() {
                win.close();
                return Option.<WaylandLiveWindow>.None();
            }
            if win.configure_acks_count > 0u64 {
                break;
            }
            let now_ns = monotonic_now_ns();
            if now_ns >= cfg_deadline {
                win.close();
                return Option.<WaylandLiveWindow>.None();
            }
            let _ = wl_poll_fd(win.sock_fd, 1u16, 20, win.poll_buf.as_mut_slice());
        }

        // Finalize handshake roundtrip (also picks up wl_seat capabilities & verifies zero protocol errors).
        if !win.roundtrip() || win.protocol_errors_count != 0u64 {
            win.close();
            return Option.<WaylandLiveWindow>.None();
        }
        win.init_complete = true;
        return Option.<WaylandLiveWindow>.Some(win);
    }

    // Open a real native Wayland window on $WAYLAND_DISPLAY (returns Option.None() cleanly when unset/unreachable).
    pub fn open(title_utf8: [u8]^, width: i64, height: i64) -> Option<WaylandLiveWindow> {
        return WaylandLiveWindow.open_internal("", true, title_utf8, width, height);
    }

    // Open a real native Wayland window targeting an explicit display name or absolute socket path.
    pub fn open_display(display_name: [u8]^, title_utf8: [u8]^, width: i64, height: i64) -> Option<WaylandLiveWindow> {
        return WaylandLiveWindow.open_internal(display_name, false, title_utf8, width, height);
    }

    pub fn connection_fd(self^) -> i32 {
        return self.sock_fd;
    }

    pub fn is_connected(self^) -> bool {
        return self.is_open && self.sock_fd >= 0;
    }

    pub fn flush(self~) -> bool {
        if !self.is_connected() {
            return false;
        }
        if self.send_buf.len() == 0 {
            return true;
        }
        return self.flush_send_buf();
    }

    pub fn xdg_toplevel_object_id(self^) -> u32 {
        return self.xdg_toplevel_id;
    }

    // Configure buffer object IDs for deterministic socketpair wl_buffer.release unit tests.
    pub fn set_test_buffer_ids(self~, buf0_id: u32, buf1_id: u32) {
        self.buf_ids[0] = buf0_id;
        self.buf_ids[1] = buf1_id;
    }

    // Bind a WaylandLiveWindow to an already-connected AF_UNIX socket fd (e.g. from socketpair)
    // for deterministic wire-protocol unit testing (xdg_toplevel.close, EOF, wl_display.error).
    pub fn attach_connected_socket_for_wire_test(
        sock_fd: i32,
        shm_id: u32,
        surface_id: u32,
        xdg_surface_id: u32,
        xdg_toplevel_id: u32,
        width: i64,
        height: i64,
    ) -> WaylandLiveWindow {
        let eff_w = zui_abi.i64_max(1, width);
        let eff_h = zui_abi.i64_max(1, height);
        var recv_tmp: Vec<u8> = Vec.new();
        let _ = recv_tmp.reserve(4096);
        var i: i64 = 0;
        while i < 4096 {
            recv_tmp.push(0u8);
            i += 1;
        }
        var poll_buf: Vec<u8> = Vec.new();
        let _ = poll_buf.reserve(8);
        i = 0;
        while i < 8 {
            poll_buf.push(0u8);
            i += 1;
        }
        return WaylandLiveWindow {
            sock_fd: sock_fd,
            sym_errno: wl_resolve_errno_sym(),
            next_obj_id: 10u32,
            compositor_id: 3u32,
            shm_id: shm_id,
            xdg_wm_base_id: 0u32,
            seat_id: 0u32,
            seat_version: 0u32,
            surface_id: surface_id,
            xdg_surface_id: xdg_surface_id,
            xdg_toplevel_id: xdg_toplevel_id,
            pointer_id: 0u32,
            keyboard_id: 0u32,
            shm_pool_id: 0u32,
            buf_ids: [0u32, 0u32],
            shm_fd: -1,
            shm_addr: 0u64,
            shm_slot_bytes: 0,
            shm_pool_bytes: 0,
            pool_width: 0,
            pool_height: 0,
            width: eff_w,
            height: eff_h,
            is_open: sock_fd >= 0,
            close_requested: false,
            compositor_close_events_count: 0u64,
            configure_acks_count: 1u64,
            frames_committed_count: 0u64,
            buffers_released_count: 0u64,
            protocol_errors_count: 0u64,
            last_error_object_id: 0u32,
            last_error_code: 0u32,
            slot_busy: [false, false],
            pointer_tracker: X11PointerTracker.new(),
            text_input_manager_v3_global_name: 0u32,
            text_input_manager_v3_global_version: 0u32,
            text_input_manager_v3_id: 0u32,
            text_input_v3_id: 0u32,
            text_input_v1_advertised: false,
            text_input_v1_global_name: 0u32,
            text_input_v1_global_version: 0u32,
            text_input_entered_surface_id: 0u32,
            text_input_focused: false,
            text_input_enabled: false,
            text_input_commit_serial: 0u32,
            text_input_last_done_serial: 0u32,
            text_input_applied_done_count: 0u64,
            text_input_stale_done_rejected_count: 0u64,
            text_input_serial_mismatch_count: 0u64,
            text_input_awaiting_serial_sync: false,
            active_ime_enable_gen: 0u64,
            active_ime_session_id: zui_abi.SessionId.invalid(),
            active_ime_binding_id: zui_abi.BindingId.invalid(),
            active_ime_surface_id: 0u32,
            active_ime_min_commit_serial: 0u32,
            dropped_stale_session_events: 0u64,
            text_input_enter_count: 0u64,
            text_input_leave_count: 0u64,
            text_input_last_cursor_rect: zui_abi.RectI.zero(),
            text_input_last_preedit_cursor_begin: 0,
            text_input_last_preedit_cursor_end: 0,
            active_ime_has_min_serial: false,
            ti_needs_activation_commit: false,
            ti_pending_surface_id: 0u32,
            ti_pending_enable_gen: 0u64,
            ti_pending_session_id: zui_abi.SessionId.invalid(),
            ti_pending_binding_id: zui_abi.BindingId.invalid(),
            ti_pending_has_preedit: false,
            ti_pending_preedit_is_null: false,
            ti_pending_preedit: string.empty(),
            ti_pending_preedit_cursor_begin: 0,
            ti_pending_preedit_cursor_end: 0,
            ti_pending_has_commit: false,
            ti_pending_commit: string.empty(),
            ti_pending_has_delete: false,
            ti_pending_delete_before: 0u32,
            ti_pending_delete_after: 0u32,
            ti_pending_invalid: false,
            ti_pending_leave_count: 0u64,
            ti_pending_leave_session_id: zui_abi.SessionId.invalid(),
            ti_pending_leave_binding_id: zui_abi.BindingId.invalid(),
            ti_next_req_seq: 1u64,
            ti_in_txs: Vec.new(),
            ti_out_txs: Vec.new(),
            pending_configure_w: 0,
            pending_configure_h: 0,
            pointer_x: 0.0,
            pointer_y: 0.0,
            pointer_buttons: 0u32,
            modifiers: zui_abi.Modifiers.none(),
            current_env_rev: 1u64,
            sync_cb_id: 0u32,
            sync_done: false,
            init_complete: true,
            send_buf: Vec.new(),
            recv_buf: Vec.new(),
            recv_pos: 0,
            recv_tmp: recv_tmp,
            recv_fds: Vec.new(),
            recv_fd_pos: 0,
            poll_buf: poll_buf,
            in_events: Vec.new(),
            out_events: Vec.new(),
            last_input_serial: 0u32,
            data_device_manager_global_name: 0u32,
            data_device_manager_global_version: 0u32,
            data_device_manager_id: 0u32,
            data_device_manager_version: 0u32,
            data_device_id: 0u32,
            data_source_id: 0u32,
            selection_offer_id: 0u32,
            selection_offers_utf8_charset: false,
            selection_offers_utf8_string: false,
            selection_offers_text_plain: false,
            clipboard_source_utf8: string.empty(),
            clipboard_sends_completed_count: 0u64,
            clipboard_source_cancelled_count: 0u64,
            clipboard_reads_fulfilled_count: 0u64,
            clipboard_oversized_rejected_count: 0u64,
            clipboard_discarded_revoked_count: 0u64,
            next_clip_req_token: 1u64,
            pending_data_offers: Vec.new(),
            async_clipboard_reads: Vec.new(),
        };
    }

    // Bind a WaylandLiveWindow to an already-connected AF_UNIX socketpair starting before
    // wl_registry discovery (next_obj_id = 3, all globals unbound) for full wire-protocol
    // registry bind + zwp_text_input_manager_v3 / zwp_text_input_v3 roundtrip tests!
    pub fn attach_connected_socket_for_registry_test(
        sock_fd: i32,
        width: i64,
        height: i64,
    ) -> WaylandLiveWindow {
        var win = WaylandLiveWindow.attach_connected_socket_for_wire_test(
            sock_fd, 0u32, 0u32, 0u32, 0u32, width, height
        );
        win.next_obj_id = 3u32;
        win.compositor_id = 0u32;
        return win;
    }

    // Issue wl_display(1).get_registry(new_id = 2) over the wire and flush immediately.
    pub fn send_get_registry(self~) -> bool {
        if !self.is_connected() {
            return false;
        }
        wl_push_header(self.send_buf~, 1u32, 12u32, 1u32);
        wl_push_u32_le(self.send_buf~, 2u32);
        return self.flush_send_buf();
    }

    // --- Real Wayland `zwp_text_input_manager_v3` & `zwp_text_input_v3` Wire Client API ---

    pub fn text_input_v3_advertised(self^) -> bool {
        return self.text_input_manager_v3_global_name != 0u32;
    }

    pub fn has_text_input_v3(self^) -> bool {
        return self.text_input_manager_v3_id != 0u32 && self.text_input_v3_id != 0u32;
    }

    pub fn probe_text_input_capability(self^) -> WaylandTextInputProbeResult {
        return WaylandTextInputProbeResult {
            connected: self.is_connected(),
            has_seat: self.seat_id != 0u32,
            v3_advertised: self.text_input_manager_v3_global_name != 0u32,
            v3_global_name: self.text_input_manager_v3_global_name,
            v3_global_version: self.text_input_manager_v3_global_version,
            v3_bound: self.text_input_manager_v3_id != 0u32,
            v3_object_created: self.text_input_v3_id != 0u32,
            v1_advertised: self.text_input_v1_advertised,
            v1_global_name: self.text_input_v1_global_name,
            v1_global_version: self.text_input_v1_global_version,
            protocol_errors: self.protocol_errors_count,
        };
    }

    // Explicitly create zwp_text_input_v3 via get_text_input(new_id, seat_id) if manager & seat are bound.
    pub fn text_input_ensure_created(self~) -> bool {
        if !self.is_connected() {
            return false;
        }
        if self.text_input_v3_id != 0u32 {
            return true;
        }
        if self.ti_try_create_object() {
            return self.flush_send_buf();
        }
        return false;
    }

    // zwp_text_input_v3.enable() (opcode 1)
    pub fn text_input_enable(self~) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_enable(self.send_buf~, self.text_input_v3_id);
        self.ti_invalidate_active_session();
        self.ti_pending_leave_count = 0u64;
        self.ti_pending_leave_session_id = zui_abi.SessionId.invalid();
        self.ti_pending_leave_binding_id = zui_abi.BindingId.invalid();
        self.text_input_enabled = true;
        self.active_ime_surface_id = self.text_input_entered_surface_id;
        self.active_ime_min_commit_serial = self.text_input_commit_serial +% 1u32;
        self.active_ime_has_min_serial = true;
        self.ti_needs_activation_commit = true;
        return true;
    }

    // zwp_text_input_v3.disable() (opcode 2)
    pub fn text_input_disable(self~) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_disable(self.send_buf~, self.text_input_v3_id);
        self.text_input_enabled = false;
        self.ti_invalidate_active_session();
        return true;
    }

    // zwp_text_input_v3.set_surrounding_text(text, cursor, anchor) (opcode 3)
    // Enforces wayland-protocols 1.36 4000-byte UTF-8 boundary window limit.
    pub fn text_input_set_surrounding_text(self~, text_utf8: [u8]^, cursor: i32, anchor: i32) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        let sw = slice_surrounding_text_4000(text_utf8, i64(cursor), i64(anchor));
        wl_ti_encode_set_surrounding_text(
            self.send_buf~,
            self.text_input_v3_id,
            string.as_bytes(sw.text^),
            sw.cursor,
            sw.anchor
        );
        return true;
    }

    // zwp_text_input_v3.set_text_change_cause(cause) (opcode 4)
    pub fn text_input_set_text_change_cause(self~, cause: u32) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_set_text_change_cause(self.send_buf~, self.text_input_v3_id, cause);
        return true;
    }

    // zwp_text_input_v3.set_content_type(hint, purpose) (opcode 5)
    pub fn text_input_set_content_type(self~, hint: u32, purpose: u32) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_set_content_type(self.send_buf~, self.text_input_v3_id, hint, purpose);
        return true;
    }

    // zwp_text_input_v3.set_cursor_rectangle(x, y, width, height) (opcode 6, surface-local logical coords)
    pub fn text_input_set_cursor_rectangle(self~, x: i32, y: i32, width: i32, height: i32) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_set_cursor_rectangle(self.send_buf~, self.text_input_v3_id, x, y, width, height);
        self.text_input_last_cursor_rect = zui_abi.RectI.new(i64(x), i64(y), i64(width), i64(height));
        return true;
    }

    // zwp_text_input_v3.commit() (opcode 7): increments local commit_serial and flushes wire buffer!
    pub fn text_input_commit(self~) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_commit(self.send_buf~, self.text_input_v3_id);
        self.text_input_commit_serial = self.text_input_commit_serial +% 1u32;
        if self.ti_needs_activation_commit {
            self.active_ime_min_commit_serial = self.text_input_commit_serial;
            self.active_ime_has_min_serial = true;
            self.ti_needs_activation_commit = false;
        }
        return self.flush_send_buf();
    }

    // zwp_text_input_v3.destroy() (opcode 0)
    pub fn text_input_destroy(self~) -> bool {
        if !self.is_connected() || self.text_input_v3_id == 0u32 {
            return false;
        }
        wl_ti_encode_destroy(self.send_buf~, self.text_input_v3_id);
        self.text_input_v3_id = 0u32;
        self.text_input_focused = false;
        self.text_input_enabled = false;
        self.ti_invalidate_active_session();
        return self.flush_send_buf();
    }

    // High-level session sync: binds explicit active session ownership, sends 4000-byte UTF-8
    // bounded surrounding_text (redacted to "", 0, 0 for password fields), content_type,
    // surface-local cursor_rectangle (if valid), and commit() in one wire burst.
    pub fn text_input_sync_from_session(
        self~,
        session: zui_host.TextSession^,
        expected_env_rev: u64,
        hint: u32,
        purpose: u32
    ) -> bool {
        if !self.has_text_input_v3() || !session.active {
            return false;
        }
        let had_valid_owner = self.active_ime_session_id.is_valid() || self.active_ime_binding_id.is_valid();
        let same_session = had_valid_owner
            && self.active_ime_session_id.eq(session.session)
            && self.active_ime_binding_id.eq(session.binding);
        if same_session && self.text_input_awaiting_serial_sync {
            // Per wayland-protocols 1.36 zwp_text_input_v3.done (L422-L433):
            // Defer compositor-side state requests until done(serial == commit_serial) arrives.
            return false;
        }
        if had_valid_owner && !same_session {
            // Switching directly to a different field invalidates prior field's pending/queued IME state!
            self.ti_invalidate_active_session();
            self.ti_pending_leave_count = 0u64;
            self.ti_pending_leave_session_id = zui_abi.SessionId.invalid();
            self.ti_pending_leave_binding_id = zui_abi.BindingId.invalid();
            self.active_ime_min_commit_serial = self.text_input_commit_serial +% 1u32;
            self.active_ime_has_min_serial = true;
            self.ti_needs_activation_commit = true;
        }
        if self.active_ime_enable_gen == 0u64 {
            self.active_ime_enable_gen = 1u64;
        }
        self.active_ime_session_id = session.session;
        self.active_ime_binding_id = session.binding;
        self.active_ime_surface_id = self.text_input_entered_surface_id;

        let snap = session.snapshot();
        if snap.is_password {
            let _ = self.text_input_set_surrounding_text("", 0, 0);
            let _ = self.text_input_set_content_type(
                hint | wl_ti_hint_sensitive_data() | wl_ti_hint_hidden_text(),
                wl_ti_purpose_password()
            );
        } else {
            let sw = slice_surrounding_text_4000(
                string.as_bytes(snap.surrounding_text^),
                snap.sel_active_byte,
                snap.sel_anchor_byte
            );
            let _ = self.text_input_set_surrounding_text(
                string.as_bytes(sw.text^),
                sw.cursor,
                sw.anchor
            );
            let _ = self.text_input_set_content_type(hint, purpose);
        }
        let geom = session.query_caret_geometry(session.session, expected_env_rev);
        geom.status match {
            zui_host.GeometryStatus.Valid => {
                let rx = i32(zui_abi.f64_round(geom.rect.x));
                let ry = i32(zui_abi.f64_round(geom.rect.y));
                let rw = i32(zui_abi.f64_round(zui_abi.f64_max(1.0, geom.rect.w)));
                let rh = i32(zui_abi.f64_round(zui_abi.f64_max(1.0, geom.rect.h)));
                let _ = self.text_input_set_cursor_rectangle(rx, ry, rw, rh);
            }
            _ => {}
        };
        return self.text_input_commit();
    }

    // Apply a decoded WaylandTextInputTransaction atomically to zui_host.TextSession
    // in strict Wayland zwp_text_input_v3 spec order:
    //   0. Upfront atomic validation (UTF-8 boundaries, selection/delete bounds, preedit cursors)
    //   1. Replace existing preedit string with cursor
    //   2. Delete requested surrounding text around selection `[sel_lo..sel_hi)`
    //   3. Insert commit_string replacing selection with cursor at its end
    //   4. Insert new preedit_string (if non-null & non-empty) at cursor position.
    pub fn apply_text_input_transaction(
        self~,
        tx: WaylandTextInputTransaction^,
        session: zui_host.TextSession~
    ) -> zui_host.EditStatus {
        if !self.ti_tx_matches_active_session(tx, session.active, session.session, session.binding) {
            self.dropped_stale_session_events += 1u64;
            return zui_host.EditStatus.SessionRevoked;
        }
        var seq = self.ti_next_req_seq;
        let status = wl_apply_ti_ops_atomic(
            session,
            session.session,
            seq~,
            tx.has_delete,
            i64(tx.delete_before),
            i64(tx.delete_after),
            tx.has_commit,
            string.as_bytes(tx.commit_text^),
            tx.has_preedit,
            tx.preedit_is_null,
            string.as_bytes(tx.preedit_text^),
            i64(tx.preedit_cursor_begin),
            i64(tx.preedit_cursor_end)
        );
        self.ti_next_req_seq = seq;
        return status;
    }

    // Drain non-blocking Wayland socket events and strictly validate/apply queued zwp_text_input_v3
    // transactions (and leave focus revocation without auto-commit) to `session`.
    // Rejects & counts any transaction whose (enable_gen, session_id, binding_id, surface_id)
    // does not match the live active target `session`.
    pub fn pump_text_input_session(self~, session: zui_host.TextSession~) -> i64 {
        if self.is_open && self.sock_fd >= 0 {
            let _ = self.read_and_dispatch_nonblocking();
        }
        var applied: i64 = 0;
        var keep = true;
        while keep {
            self.poll_text_input_transaction() match {
                Option.Some(tx) => {
                    if !self.ti_tx_matches_active_session(tx^, session.active, session.session, session.binding) {
                        self.dropped_stale_session_events += 1u64;
                    } else {
                        let st = self.apply_text_input_transaction(tx^, session);
                        let ok = st match { zui_host.EditStatus.Accepted => true, _ => false };
                        if ok {
                            applied += 1;
                        }
                    }
                }
                Option.None() => {
                    keep = false;
                }
            };
        }
        if self.ti_pending_leave_count > 0u64 {
            let leave_matches = !self.ti_pending_leave_session_id.is_valid()
                || (self.ti_pending_leave_session_id.eq(session.session)
                    && self.ti_pending_leave_binding_id.eq(session.binding));
            if leave_matches {
                self.ti_pending_leave_count = 0u64;
                self.ti_pending_leave_session_id = zui_abi.SessionId.invalid();
                self.ti_pending_leave_binding_id = zui_abi.BindingId.invalid();
                // On leave, cancel any unconfirmed preedit WITHOUT auto-committing it into document!
                if session.preedit_active {
                    if self.ti_next_req_seq <= session.last_applied_seq {
                        self.ti_next_req_seq = session.last_applied_seq +% 1u64;
                        if self.ti_next_req_seq == 0u64 {
                            self.ti_next_req_seq = 1u64;
                        }
                    }
                    let seq = self.ti_next_req_seq;
                    self.ti_next_req_seq += 1u64;
                    let _ = session.cancel_preedit(session.session, seq);
                }
            }
        }
        return applied;
    }

    // Feed raw Wayland wire bytes directly into the protocol dispatcher (useful for deterministic parser tests).
    pub fn feed_wire_bytes(self~, data: [u8]^) {
        var i: i64 = 0;
        while i < data.len() {
            self.recv_buf.push(data[i]);
            i += 1;
        }
        self.dispatch_parsed_messages();
    }

    // Present a zui_2d SoftwareSurface into a double-buffered wl_shm pool with strict
    // wl_buffer.release tracking: NEVER overwrites a buffer still held by the compositor!
    pub fn present_surface_checked(self~, surf: zui_2d.SoftwareSurface^) -> zui_host.PresentOutcome {
        if !self.is_open || self.sock_fd < 0 || self.surface_id == 0u32 || self.protocol_errors_count > 0u64 {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }
        if surf.width <= 0 || surf.height <= 0
            || surf.linear_pixels.len() != surf.width * surf.height * 4
        {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }

        // Process any already-pending wl_buffer.release / ping / configure events first.
        if !self.read_and_dispatch_nonblocking() || self.protocol_errors_count > 0u64 {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }

        // Lazily create or recreate double-buffered wl_shm pool when dimensions change.
        if self.shm_pool_id == 0u32
            || self.shm_addr == 0u64
            || self.pool_width != surf.width
            || self.pool_height != surf.height
        {
            if !self.create_shm_pool_for_size(surf.width, surf.height) {
                return zui_host.PresentOutcome.DeferredBackpressure;
            }
        }

        // Pick an idle slot; if BOTH slots are busy, wait up to 500ms for compositor wl_buffer.release!
        var chosen: i64 = -1;
        if !self.slot_busy[0] {
            chosen = 0;
        } else if !self.slot_busy[1] {
            chosen = 1;
        } else {
            let wait_start = monotonic_now_ns();
            let wait_deadline = wait_start +% 500000000u64;
            while chosen < 0 {
                if !self.read_and_dispatch_nonblocking() {
                    return zui_host.PresentOutcome.RejectedStaleSurface;
                }
                if !self.slot_busy[0] {
                    chosen = 0;
                } else if !self.slot_busy[1] {
                    chosen = 1;
                } else {
                    let now_ns = monotonic_now_ns();
                    if now_ns >= wait_deadline {
                        return zui_host.PresentOutcome.DeferredBackpressure;
                    }
                    let rem_ms = i32(((wait_deadline - now_ns) + 999999u64) / 1000000u64);
                    let wms = if rem_ms > 20 { 20 } else if rem_ms < 1 { 1 } else { rem_ms };
                    let _ = wl_poll_fd(self.sock_fd, 1u16, wms, self.poll_buf.as_mut_slice());
                }
            }
        }

        let bgra = surf.to_bgra8();
        if bgra.len() != self.shm_slot_bytes {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }

        // Copy Top-Down BGRA/XRGB8888 directly into mapped shm slot memory.
        let slot_offset = chosen * self.shm_slot_bytes;
        let dst_addr = self.shm_addr +% u64(slot_offset);
        let bgra_sl = bgra.as_slice();
        trust {
            let dst_h = wl_u64_to_c_handle(dst_addr);
            let _ = memcpy(dst_h, bgra_sl[0].^&, usize(self.shm_slot_bytes));
        }

        let buf_id = self.buf_ids[chosen];
        // wl_surface.attach(buffer, 0, 0) -> opcode 1, size 20
        wl_push_header(self.send_buf~, self.surface_id, 20u32, 1u32);
        wl_push_u32_le(self.send_buf~, buf_id);
        wl_push_i32_le(self.send_buf~, 0);
        wl_push_i32_le(self.send_buf~, 0);

        // wl_surface.damage(0, 0, w, h) -> opcode 2, size 24
        wl_push_header(self.send_buf~, self.surface_id, 24u32, 2u32);
        wl_push_i32_le(self.send_buf~, 0);
        wl_push_i32_le(self.send_buf~, 0);
        wl_push_i32_le(self.send_buf~, i32(surf.width));
        wl_push_i32_le(self.send_buf~, i32(surf.height));

        // wl_surface.commit() -> opcode 6, size 8
        wl_push_header(self.send_buf~, self.surface_id, 8u32, 6u32);

        if !self.flush_send_buf() {
            return zui_host.PresentOutcome.RejectedStaleSurface;
        }

        self.slot_busy[chosen] = true;
        self.frames_committed_count += 1u64;
        let _ = self.read_and_dispatch_nonblocking();
        return zui_host.PresentOutcome.Accepted;
    }

    pub fn present_surface(self~, surf: zui_2d.SoftwareSurface^) -> bool {
        let out = self.present_surface_checked(surf);
        return out.is_accepted();
    }

    // Non-blocking OS event poll: flushes outgoing requests, drains socket without blocking,
    // and yields one translated WaylandOsEvent at a time (WaylandOsEvent.None when empty).
    pub fn poll_next_event(self~, env_rev: u64) -> WaylandOsEvent {
        self.current_env_rev = env_rev;
        if !self.has_queued_events() {
            if !self.is_open || self.sock_fd < 0 {
                return WaylandOsEvent.None;
            }
            if self.send_buf.len() > 0 {
                let _ = self.flush_send_buf();
            }
            let _ = self.read_and_dispatch_nonblocking();
        }
        return self.dequeue_event() match {
            WaylandOsEvent.Pointer(pe_val) => {
                var pe = pe_val;
                if env_rev != 0u64 {
                    pe.env_rev = env_rev;
                }
                WaylandOsEvent.Pointer(pe)
            }
            other => other,
        };
    }

    // Kernel-level idle wait on the Wayland Unix socket via poll(2) -> 0% idle CPU.
    // When the socket becomes readable, immediately drains & dispatches incoming wire packets
    // (including wl_buffer.release, wl_display.error, xdg_toplevel.close, and peer EOF).
    pub fn wait_for_event(self~, timeout_ms: i32) -> bool {
        if self.has_queued_events() {
            return true;
        }
        if !self.is_open || self.sock_fd < 0 {
            return false;
        }
        if self.send_buf.len() > 0 {
            let _ = self.flush_send_buf();
        }
        if !self.read_and_dispatch_nonblocking() {
            return self.has_queued_events();
        }
        if self.has_queued_events() {
            return true;
        }
        let rc = wl_poll_fd(self.sock_fd, 1u16, timeout_ms, self.poll_buf.as_mut_slice());
        if rc > 0 {
            let ok = self.read_and_dispatch_nonblocking();
            if self.has_queued_events() {
                return true;
            }
            return ok;
        }
        return false;
    }

    pub fn wait_for_event_deadline(
        self~,
        now_ns: u64,
        earliest_deadline_ns: u64,
        max_wait_ms: i32
    ) -> bool {
        if self.has_queued_events() {
            return true;
        }
        if !self.is_open || self.sock_fd < 0 {
            return false;
        }
        if earliest_deadline_ns == 0u64 {
            return self.wait_for_event(max_wait_ms);
        }
        if earliest_deadline_ns <= now_ns {
            return self.wait_for_event(0);
        }
        let delta_ns = earliest_deadline_ns - now_ns;
        var delta_ms_u64 = (delta_ns + 999999u64) / 1000000u64;
        if delta_ms_u64 > 2147483647u64 {
            delta_ms_u64 = 2147483647u64;
        }
        var timeout_ms = i32(delta_ms_u64);
        if timeout_ms < 1 {
            timeout_ms = 1;
        }
        if max_wait_ms == 0 {
            timeout_ms = 0;
        } else if max_wait_ms > 0 && timeout_ms > max_wait_ms {
            timeout_ms = max_wait_ms;
        }
        return self.wait_for_event(timeout_ms);
    }

    // Bounded event-dispatch loop waiting until `buffers_released_count >= min_releases`
    // (0% CPU kernel poll(2), no fixed sleep). Stops IMMEDIATELY on the first of:
    //   1) `buffers_released_count >= min_releases`
    //   2) `protocol_errors_count > 0`
    //   3) `close_requested` (e.g. xdg_toplevel.close) or compositor disconnect / socket EOF
    //   4) monotonic `timeout_ns` deadline elapsed.
    pub fn wait_for_buffer_release_bounded(
        self~,
        min_releases: u64,
        timeout_ns: u64,
        env_rev: u64,
    ) -> bool {
        let start_ns = monotonic_now_ns();
        let deadline_ns = start_ns +% timeout_ns;
        let _ = self.flush();
        while true {
            if self.buffers_released_count >= min_releases
                || self.protocol_errors_count > 0u64
                || self.close_requested
                || !self.is_connected()
            {
                break;
            }
            // Pump socket reads and drain any queued OS events before sleeping.
            let _ = self.read_and_dispatch_nonblocking();
            var drained: i32 = 0;
            while drained < 16 {
                let ev = self.poll_next_event(env_rev);
                let stop_drain = ev match {
                    WaylandOsEvent.None => true,
                    WaylandOsEvent.CloseRequested => {
                        self.close_requested = true;
                        true
                    }
                    _ => false,
                };
                if stop_drain {
                    break;
                }
                drained += 1;
            }
            if self.buffers_released_count >= min_releases
                || self.protocol_errors_count > 0u64
                || self.close_requested
                || !self.is_connected()
            {
                break;
            }
            let now_ns = monotonic_now_ns();
            if now_ns >= deadline_ns {
                break;
            }
            let rem_ns = deadline_ns - now_ns;
            var rem_ms_u64 = (rem_ns + 999999u64) / 1000000u64;
            if rem_ms_u64 > 2147483647u64 {
                rem_ms_u64 = 2147483647u64;
            }
            let rem_ms = i32(rem_ms_u64);
            let _ = self.wait_for_event_deadline(now_ns, deadline_ns, rem_ms);
        }
        return self.buffers_released_count >= min_releases && self.protocol_errors_count == 0u64;
    }

    // --- Real Wayland `wl_data_device` Async Clipboard + Token-Guarded Liveness ---

    pub fn has_data_device(self^) -> bool {
        return self.data_device_manager_id != 0u32 && self.data_device_id != 0u32;
    }

    pub fn probe_data_device_capability(self^) -> WaylandDataDeviceProbeResult {
        return WaylandDataDeviceProbeResult {
            connected: self.is_connected(),
            manager_advertised: self.data_device_manager_global_name != 0u32,
            manager_global_name: self.data_device_manager_global_name,
            manager_global_version: self.data_device_manager_global_version,
            manager_bound: self.data_device_manager_id != 0u32,
            seat_bound: self.seat_id != 0u32,
            data_device_created: self.data_device_id != 0u32,
            protocol_errors: self.protocol_errors_count,
        };
    }

    pub fn set_last_input_serial(self~, serial: u32) {
        self.last_input_serial = serial;
    }

    // Create a wl_data_source, advertise UTF-8 MIME types, and set selection gated on real input serial.
    pub fn clipboard_set_selection(self~, text_utf8: [u8]^, serial: u32) -> bool {
        if !self.is_connected() || !self.has_data_device() || serial == 0u32 {
            return false;
        }
        if self.data_source_id != 0u32 {
            wl_dd_encode_source_destroy(self.send_buf~, self.data_source_id);
            self.data_source_id = 0u32;
        }
        let src_id = self.alloc_id();
        self.data_source_id = src_id;
        string.clear(self.clipboard_source_utf8~);
        string.append(self.clipboard_source_utf8~, text_utf8, 1048576) match {
            .ok(_) => {}
            .err(_) => { return false; }
        };
        wl_dd_encode_create_data_source(self.send_buf~, self.data_device_manager_id, src_id);
        wl_dd_encode_source_offer(self.send_buf~, src_id, "text/plain;charset=utf-8");
        wl_dd_encode_source_offer(self.send_buf~, src_id, "UTF8_STRING");
        wl_dd_encode_source_offer(self.send_buf~, src_id, "text/plain");
        wl_dd_encode_set_selection(self.send_buf~, self.data_device_id, src_id, serial);
        return self.flush_send_buf();
    }

    // Token-guarded async clipboard write: validates GestureToken + RootId via AsyncServiceHub
    // AND gates wl_data_device.set_selection on a non-zero Wayland input serial.
    pub fn clipboard_write_async(
        self~,
        driver: zui_host.HostDriver~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        text_utf8: [u8]^,
        serial: u32
    ) -> zui_host.ServiceReceipt {
        let receipt = driver.services.submit_request(
            zui_host.ServiceKind.ClipboardWriteText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            text_utf8
        );
        let is_pending = receipt.status match {
            zui_host.ServiceStatus.Pending => true,
            _ => false,
        };
        if !is_pending {
            return receipt;
        }
        let eff_serial = if serial != 0u32 { serial } else { self.last_input_serial };
        let ok = self.clipboard_set_selection(text_utf8, eff_serial);
        let _ = driver.services.fulfill(receipt.ticket, "", ok);
        return zui_host.ServiceReceipt {
            ticket: receipt.ticket,
            kind: receipt.kind,
            status: driver.services.poll_status(receipt.ticket),
            payload: string.empty(),
        };
    }

    // Token-guarded real Wayland async clipboard read:
    // 1. Submits ClipboardReadText to HostDriver.services (enforcing GestureToken + RootId).
    // 2. Creates a real kernel pipe via pipe2(O_NONBLOCK | O_CLOEXEC).
    // 3. Sends wl_data_offer.receive(mime, write_fd) over AF_UNIX via SCM_RIGHTS and closes write_fd.
    // 4. Returns (ServiceReceipt, request_token) to be pumped non-blockingly via `clipboard_pump_reads`.
    pub fn clipboard_request_read_async(
        self~,
        driver: zui_host.HostDriver~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        max_bytes: i64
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
            zui_host.ServiceStatus.Pending => true,
            _ => false,
        };
        if !is_pending {
            return (receipt, 0u64);
        }
        let mime = self.dd_preferred_selection_mime();
        if !self.is_connected() || self.selection_offer_id == 0u32 || mime.len() == 0 {
            let _ = driver.services.fulfill(receipt.ticket, "", false);
            return (
                zui_host.ServiceReceipt {
                    ticket: receipt.ticket,
                    kind: receipt.kind,
                    status: driver.services.poll_status(receipt.ticket),
                    payload: string.empty(),
                },
                0u64
            );
        }

        let (read_fd, write_fd) = wl_pipe2_nonblock();
        if read_fd < 0 || write_fd < 0 {
            wl_close_fd(read_fd);
            wl_close_fd(write_fd);
            let _ = driver.services.fulfill(receipt.ticket, "", false);
            return (receipt, 0u64);
        }

        var msg: Vec<u8> = Vec.new();
        wl_dd_encode_offer_receive(msg~, self.selection_offer_id, mime);
        let sent = self.send_with_fd(msg.as_slice(), write_fd);
        // Always close our copy of write_fd immediately so reader observes EOF once peer finishes!
        wl_close_fd(write_fd);
        if !sent {
            wl_close_fd(read_fd);
            let _ = driver.services.fulfill(receipt.ticket, "", false);
            return (receipt, 0u64);
        }

        let eff_max = if max_bytes <= 0 { 1048576 } else { max_bytes };
        let tok = self.next_clip_req_token;
        self.next_clip_req_token += 1u64;
        self.async_clipboard_reads.push(WaylandAsyncClipboardRead {
            request_token: tok,
            ticket: receipt.ticket,
            read_fd: read_fd,
            max_bytes: eff_max,
            buf: Vec.new(),
            oversized: false,
            revoked: false,
            done: false,
        });
        return (receipt, tok);
    }

    // Revoke all pending async clipboard reads belonging to `owner_gen` (e.g. ScopeHandle teardown).
    pub fn clipboard_revoke_scope(self~, driver: zui_host.HostDriver~, owner_gen: u64) {
        driver.services.revoke_owner(owner_gen);
        let n = self.async_clipboard_reads.len();
        let ms = self.async_clipboard_reads.as_mut_slice();
        var i: i64 = 0;
        while i < n {
            if !ms[i].done && ms[i].ticket.owner_gen == owner_gen {
                ms[i].revoked = true;
            }
            i += 1;
        }
    }

    // Revoke all pending async clipboard reads belonging to `root` (e.g. RootId teardown).
    pub fn clipboard_revoke_root(self~, driver: zui_host.HostDriver~, root: zui_abi.RootId) {
        if driver.root.eq(root) {
            driver.services.revoke_all();
        }
        let n = self.async_clipboard_reads.len();
        let ms = self.async_clipboard_reads.as_mut_slice();
        var i: i64 = 0;
        while i < n {
            if !ms[i].done && ms[i].ticket.root.eq(root) {
                ms[i].revoked = true;
            }
            i += 1;
        }
    }

    // Non-blocking pump of active Wayland pipe fds:
    // - Drains & closes revoked/dead-scope pipes cleanly (ZERO delivery to dead scope!).
    // - Enforces `max_bytes` payload cap (closing pipe and denying oversized payloads).
    // - On EOF of live pipe, validates UTF-8 and fulfills `driver.services`.
    // Returns number of live clipboard reads newly fulfilled.
    pub fn clipboard_pump_reads(self~, driver: zui_host.HostDriver~, timeout_ms: i32) -> i64 {
        if self.is_connected() {
            let _ = self.read_and_dispatch_nonblocking();
        }
        var fulfilled_now: i64 = 0;
        var tmp: Vec<u8> = Vec.new();
        var k: i64 = 0;
        while k < 4096 { tmp.push(0u8); k += 1; }

        let total = self.async_clipboard_reads.len();
        var i: i64 = 0;
        while i < total {
            var is_done = false;
            var rfd: i32 = -1;
            var is_revoked = false;
            var ticket = zui_abi.AsyncReqTicket.invalid();
            var max_b: i64 = 1048576;
            {
                let sl = self.async_clipboard_reads.as_slice();
                is_done = sl[i].done;
                rfd = sl[i].read_fd;
                is_revoked = sl[i].revoked;
                ticket = sl[i].ticket;
                max_b = sl[i].max_bytes;
            }
            if !is_done {
                let svc_pending = driver.services.poll_status(ticket) match {
                    zui_host.ServiceStatus.Pending => true,
                    _ => false,
                };
                let is_live = !is_revoked && ticket.root.eq(driver.root) && svc_pending;
                if !is_live {
                    // Dead scope / revoked root: drain any buffered bytes, close fd, discard!
                    if rfd >= 0 {
                        var dr: i32 = 0;
                        while dr < 8 {
                            let dn = wl_read_fd_nonblock(rfd, tmp.as_mut_slice(), self.sym_errno);
                            if dn <= 0 {
                                break;
                            }
                            dr += 1;
                        }
                        wl_close_fd(rfd);
                    }
                    self.async_clipboard_reads.as_mut_slice()[i].read_fd = -1;
                    self.async_clipboard_reads.as_mut_slice()[i].buf.clear();
                    self.async_clipboard_reads.as_mut_slice()[i].revoked = true;
                    self.async_clipboard_reads.as_mut_slice()[i].done = true;
                    self.clipboard_discarded_revoked_count += 1u64;
                } else if rfd >= 0 {
                    if timeout_ms > 0 {
                        let _ = wl_poll_fd(rfd, 1u16, timeout_ms, self.poll_buf.as_mut_slice());
                    }
                    var reads: i32 = 0;
                    var hit_eof = false;
                    var hit_err = false;
                    var hit_over = false;
                    while reads < 64 {
                        let n = wl_read_fd_nonblock(rfd, tmp.as_mut_slice(), self.sym_errno);
                        if n > 0 {
                            let cur_len = self.async_clipboard_reads.as_slice()[i].buf.len();
                            if cur_len + n > max_b {
                                hit_over = true;
                                break;
                            }
                            let tsl = tmp.as_slice();
                            var j: i64 = 0;
                            while j < n {
                                self.async_clipboard_reads.as_mut_slice()[i].buf.push(tsl[j]);
                                j += 1;
                            }
                            reads += 1;
                        } else if n == 0 {
                            break;
                        } else if n == -1 {
                            hit_eof = true;
                            break;
                        } else {
                            hit_err = true;
                            break;
                        }
                    }

                    if hit_over {
                        wl_close_fd(rfd);
                        self.async_clipboard_reads.as_mut_slice()[i].read_fd = -1;
                        self.async_clipboard_reads.as_mut_slice()[i].buf.clear();
                        self.async_clipboard_reads.as_mut_slice()[i].oversized = true;
                        self.async_clipboard_reads.as_mut_slice()[i].done = true;
                        self.clipboard_oversized_rejected_count += 1u64;
                        let _ = driver.services.fulfill(ticket, "", false);
                    } else if hit_err {
                        wl_close_fd(rfd);
                        self.async_clipboard_reads.as_mut_slice()[i].read_fd = -1;
                        self.async_clipboard_reads.as_mut_slice()[i].buf.clear();
                        self.async_clipboard_reads.as_mut_slice()[i].done = true;
                        let _ = driver.services.fulfill(ticket, "", false);
                    } else if hit_eof {
                        wl_close_fd(rfd);
                        var payload: Vec<u8> = Vec.new();
                        {
                            let sl = self.async_clipboard_reads.as_slice();
                            let bsl = sl[i].buf.as_slice();
                            let _ = payload.reserve(bsl.len());
                            var bi: i64 = 0;
                            while bi < bsl.len() {
                                payload.push(bsl[bi]);
                                bi += 1;
                            }
                        }
                        self.async_clipboard_reads.as_mut_slice()[i].read_fd = -1;
                        self.async_clipboard_reads.as_mut_slice()[i].done = true;
                        self.async_clipboard_reads.as_mut_slice()[i].buf.clear();
                        let psl = payload.as_slice();
                        let valid_utf8 = utf8.locate(psl, 0, 0).error < 0;
                        if valid_utf8 {
                            if driver.services.fulfill(ticket, psl, true) {
                                self.clipboard_reads_fulfilled_count += 1u64;
                                fulfilled_now += 1;
                            } else {
                                self.clipboard_discarded_revoked_count += 1u64;
                            }
                        } else {
                            let _ = driver.services.fulfill(ticket, "", false);
                        }
                    }
                }
            }
            i += 1;
        }
        return fulfilled_now;
    }

    pub fn request_close(self~) {
        self.close_requested = true;
        self.enqueue_event(WaylandOsEvent.CloseRequested);
    }

    // Idempotent cleanup: destroy Wayland objects in spec-compliant reverse dependency order,
    // close any pending clipboard pipe fds and unconsumed SCM_RIGHTS fds, unmap shm pool,
    // close memfd, and close AF_UNIX socket fd.
    pub fn close(self~) {
        self.destroy_shm_pool();
        // Close any open async clipboard pipe read fds cleanly.
        {
            let ms = self.async_clipboard_reads.as_mut_slice();
            var ci: i64 = 0;
            while ci < ms.len() {
                if ms[ci].read_fd >= 0 {
                    wl_close_fd(ms[ci].read_fd);
                    ms[ci].read_fd = -1;
                }
                ms[ci].done = true;
                ci += 1;
            }
            self.async_clipboard_reads.clear();
        }
        // Close any unconsumed received SCM_RIGHTS fds.
        while self.recv_fd_pos < self.recv_fds.len() {
            let rfd = self.pop_recv_fd();
            wl_close_fd(rfd);
        }
        self.recv_fds.clear();
        self.recv_fd_pos = 0;

        if self.sock_fd >= 0 {
            // Destroy xdg_toplevel -> xdg_surface -> wl_surface BEFORE xdg_wm_base!
            if self.xdg_toplevel_id != 0u32 {
                self.queue_destroy_obj(self.xdg_toplevel_id, 0u32);
                self.xdg_toplevel_id = 0u32;
            }
            if self.xdg_surface_id != 0u32 {
                self.queue_destroy_obj(self.xdg_surface_id, 0u32);
                self.xdg_surface_id = 0u32;
            }
            if self.surface_id != 0u32 {
                self.queue_destroy_obj(self.surface_id, 0u32);
                self.surface_id = 0u32;
            }
            // Destroy wl_data_offer -> wl_data_source -> wl_data_device BEFORE wl_seat!
            if self.selection_offer_id != 0u32 {
                wl_dd_encode_offer_destroy(self.send_buf~, self.selection_offer_id);
                self.selection_offer_id = 0u32;
            }
            if self.data_source_id != 0u32 {
                wl_dd_encode_source_destroy(self.send_buf~, self.data_source_id);
                self.data_source_id = 0u32;
            }
            if self.data_device_id != 0u32 {
                if self.data_device_manager_version >= 2u32 {
                    // wl_data_device.release() is opcode 2 (valid since v2)
                    self.queue_destroy_obj(self.data_device_id, 2u32);
                }
                self.data_device_id = 0u32;
            }
            self.data_device_manager_id = 0u32;
            self.pending_data_offers.clear();

            // Destroy zwp_text_input_v3 -> zwp_text_input_manager_v3 BEFORE wl_seat!
            if self.text_input_v3_id != 0u32 {
                self.queue_destroy_obj(self.text_input_v3_id, 0u32);
                self.text_input_v3_id = 0u32;
            }
            if self.text_input_manager_v3_id != 0u32 {
                self.queue_destroy_obj(self.text_input_manager_v3_id, 0u32);
                self.text_input_manager_v3_id = 0u32;
            }
            self.text_input_focused = false;
            self.text_input_enabled = false;
            self.ti_invalidate_active_session();
            if self.pointer_id != 0u32 {
                if self.seat_version >= 3u32 {
                    self.queue_destroy_obj(self.pointer_id, 1u32);
                }
                self.pointer_id = 0u32;
            }
            if self.keyboard_id != 0u32 {
                if self.seat_version >= 3u32 {
                    self.queue_destroy_obj(self.keyboard_id, 0u32);
                }
                self.keyboard_id = 0u32;
            }
            if self.seat_id != 0u32 {
                if self.seat_version >= 5u32 {
                    self.queue_destroy_obj(self.seat_id, 3u32);
                }
                self.seat_id = 0u32;
            }
            if self.xdg_wm_base_id != 0u32 {
                self.queue_destroy_obj(self.xdg_wm_base_id, 0u32);
                self.xdg_wm_base_id = 0u32;
            }
            let _ = self.flush_send_buf();
            let fd = self.sock_fd;
            self.sock_fd = -1;
            trust { let _ = close(fd); }
        }
        self.compositor_id = 0u32;
        self.shm_id = 0u32;
        self.is_open = false;
    }
}

impl Drop for WaylandLiveWindow {
    fn drop(self: Self~) {
        self.close();
    }
}


