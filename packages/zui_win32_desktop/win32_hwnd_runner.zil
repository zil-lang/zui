// ZUI Reusable Win32 HWND Desktop Runner (`packages/zui_win32_desktop/win32_hwnd_runner.zil`).
// Encapsulates ALL Win32 window boilerplate so business apps NEVER write:
//   - `WndProc` / `WNDCLASSEXW` / `RegisterClassExW` / `CreateWindowExW`
//   - `PeekMessageW` / `WaitMessage` / `TranslateMessage` / `DispatchMessageW`
//   - `BeginPaint` / `StretchDIBits` / `EndPaint` / `BITMAPINFOHEADER`
//   - `GetDpiForWindow` / `WM_DPICHANGED` / UTF-16 surrogate pair decoding
//
// Linking invariants:
//   - Uses ONLY standard `user32.dll`, `gdi32.dll`, and `kernel32.dll` symbols.
//   - ZERO `dlopen` / `dlsym` / `dlclose` symbols!
//   - Idle `WaitMessage()` loop burns 0% CPU when no messages or repaints are pending.

import std.time;
import std.utf8;
import zui_abi;
import lib as desktop;
import win32_wake;
import win32_platform_services as services;

// ============================================================================
// 1. Win32 x64 Native Structs & Standard OS FFI (user32 + gdi32 + kernel32)
// ============================================================================

struct WinRect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

struct WinPoint {
    x: i32,
    y: i32,
}

struct WinMessage {
    window: c_handle,
    message: i32,
    wparam: i64,
    lparam: i64,
    time: i32,
    point: WinPoint,
    private_data: i32,
}

struct WinPaint {
    dc: c_handle,
    erase: i32,
    area: WinRect,
    restore: i32,
    update: i32,
    reserved: [u8; 32],
}

struct WinWindowClass {
    size: i32,
    style: i32,
    procedure: extern "C" fn(c_handle, i32, i64, i64) -> i64,
    class_extra: i32,
    window_extra: i32,
    instance: c_handle,
    icon: c_handle,
    cursor: c_handle,
    background: c_handle,
    menu_name: c_handle,
    class_name: u8^&,
    small_icon: c_handle,
}

struct WinBitmapInfo {
    bi_size: u32,
    bi_width: i32,
    bi_height: i32,
    bi_planes: u16,
    bi_bit_count: u16,
    bi_compression: u32,
    bi_size_image: u32,
    bi_x_pels_per_meter: i32,
    bi_y_pels_per_meter: i32,
    bi_clr_used: u32,
    bi_clr_important: u32,
    bmi_colors: u32,
}

// Win32 COMPOSITIONFORM (28 bytes on x64: DWORD + POINT + RECT)
struct WinCompositionForm {
    dw_style: u32,
    pt_current_pos: WinPoint,
    rc_area: WinRect,
}

// Win32 MINMAXINFO (40 bytes on x64: 5 x POINT)
struct WinMinMaxInfo {
    pt_reserved: WinPoint,
    pt_max_size: WinPoint,
    pt_max_position: WinPoint,
    pt_min_track_size: WinPoint,
    pt_max_track_size: WinPoint,
}

// kernel32.dll
extern "C" fn GetModuleHandleW(name: c_handle) -> c_handle;
extern "C" fn LoadLibraryA(lib_name: u8^&) -> c_handle;
extern "C" fn FreeLibrary(module: c_handle) -> i32;
extern "C" fn GetProcAddress(module: c_handle, proc_name: u8^&) -> c_handle;
extern "C" fn GlobalAlloc(flags: u32, bytes: usize) -> c_handle;
extern "C" fn GlobalLock(mem: c_handle) -> c_handle;
extern "C" fn GlobalUnlock(mem: c_handle) -> i32;
extern "C" fn GlobalFree(mem: c_handle) -> c_handle;
extern "C" fn GlobalSize(mem: c_handle) -> usize;

// user32.dll
extern "C" fn RegisterClassExW(value: WinWindowClass^&) -> u16;
extern "C" fn UnregisterClassW(name: u8^&, instance: c_handle) -> i32;
extern "C" fn CreateWindowExW(
    ex_style: i32,
    class_name: u8^&,
    title: u8^&,
    style: i32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    parent: c_handle,
    menu: c_handle,
    instance: c_handle,
    parameter: c_handle,
) -> c_handle;
extern "C" fn DefWindowProcW(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i64;
extern "C" fn PeekMessageW(
    message: WinMessage~&,
    window: c_handle,
    first: i32,
    last: i32,
    remove_msg: u32,
) -> i32;
extern "C" fn WaitMessage() -> i32;
extern "C" fn TranslateMessage(message: WinMessage^&) -> i32;
extern "C" fn DispatchMessageW(message: WinMessage^&) -> i64;
extern "C" fn ShowWindow(window: c_handle, show: i32) -> i32;
extern "C" fn UpdateWindow(window: c_handle) -> i32;
extern "C" fn DestroyWindow(window: c_handle) -> i32;
extern "C" fn PostQuitMessage(code: i32);
extern "C" fn PostMessageW(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i32;
extern "C" fn SetWindowTextW(window: c_handle, text: u8^&) -> i32;
extern "C" fn SetWindowLongPtrW(window: c_handle, index: i32, new_long: i64) -> i64;
extern "C" fn GetWindowLongPtrW(window: c_handle, index: i32) -> i64;
extern "C" fn GetClientRect(window: c_handle, rect: WinRect~&) -> i32;
extern "C" fn AdjustWindowRectEx(rect: WinRect~&, style: i32, has_menu: i32, ex_style: i32) -> i32;
extern "C" fn ScreenToClient(window: c_handle, point: WinPoint~&) -> i32;
extern "C" fn InvalidateRect(window: c_handle, rect: c_handle, erase: i32) -> i32;
extern "C" fn BeginPaint(window: c_handle, paint: WinPaint~&) -> c_handle;
extern "C" fn EndPaint(window: c_handle, paint: WinPaint^&) -> i32;
extern "C" fn GetCursor() -> c_handle;
extern "C" fn SetTimer(window: c_handle, id: usize, elapse_ms: u32, timer_func: c_handle) -> usize;
extern "C" fn KillTimer(window: c_handle, id: usize) -> i32;
extern "C" fn GetKeyState(vkey: i32) -> i16;
extern "C" fn GetDpiForWindow(window: c_handle) -> u32;
extern "C" fn SetProcessDpiAwarenessContext(value: i64) -> i32;
extern "C" fn SetWindowPos(
    window: c_handle,
    insert_after: c_handle,
    x: i32,
    y: i32,
    cx: i32,
    cy: i32,
    flags: u32,
) -> i32;
extern "C" fn OpenClipboard(window: c_handle) -> i32;
extern "C" fn CloseClipboard() -> i32;
extern "C" fn EmptyClipboard() -> i32;
extern "C" fn IsClipboardFormatAvailable(format: u32) -> i32;
extern "C" fn GetClipboardData(format: u32) -> c_handle;
extern "C" fn SetClipboardData(format: u32, mem: c_handle) -> c_handle;

// gdi32.dll
extern "C" fn StretchDIBits(
    dc: c_handle,
    x_dest: i32,
    y_dest: i32,
    dest_width: i32,
    dest_height: i32,
    x_src: i32,
    y_src: i32,
    src_width: i32,
    src_height: i32,
    bits: u8^&,
    bmi: WinBitmapInfo^&,
    usage: u32,
    rop: u32,
) -> i32;

// ============================================================================
// 2. RAII Guards, Dynamic IMM32 Bridge, WndProc & OS Helpers
// ============================================================================

// Stack-resident bridge attached to HWND via GWLP_USERDATA while the window is alive.
// Dynamically resolves imm32.dll via LoadLibraryA + GetProcAddress (ZERO imm32.lib linker flags,
// ZERO dlopen/dlsym/dlclose) and buffers arbitrary-length UTF-16LE IME events in an ordered FIFO
// queue so rapid back-to-back Chinese commits never overwrite or truncate each other.
struct Win32ImeBridge {
    imm32_mod: c_handle,
    p_get_context: c_handle,
    p_get_comp_str_w: c_handle,
    p_set_comp_window: c_handle,
    p_release_context: c_handle,
    caret_active: i32,
    caret_x_px: i32,
    caret_y_px: i32,
    queue: desktop.Win32ImeEventQueue,
    // Dynamic shell32.dll bridge for WM_DROPFILES (zero static shell32.lib dependency)
    shell32_mod: c_handle,
    p_drag_accept_files: c_handle,
    p_drag_query_file_w: c_handle,
    p_drag_finish: c_handle,
    drop_files_enabled: i32,
    drop_queue: services.Win32DropFileQueue,
    // WM_GETMINMAXINFO logical min window size & DPI configuration
    min_logical_width: i64,
    min_logical_height: i64,
    dpi_override_num: u32,
    window_style: i32,
    // Defense-in-depth pointer to WakeState for WM_DESTROY invalidation
    wake_state_ptr: i64,
}

fn c_str_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len() + 1);
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
}

fn clone_bytes_local(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn resolve_win32_proc(module: c_handle, proc_name: [u8]^) -> c_handle {
    if module == c_null() {
        return c_null();
    }
    let cname = c_str_bytes(proc_name);
    let view = cname.as_slice();
    var p = c_null();
    trust {
        p = GetProcAddress(module, view[0]^);
    }
    return p;
}

fn init_win32_ime_bridge(
    min_logical_width: i64,
    min_logical_height: i64,
    dpi_override_num: u32,
    window_style: i32,
    accept_drop_files: bool,
    wake_state_ptr: i64,
) -> Win32ImeBridge {
    let dll_name = c_str_bytes("imm32.dll");
    let dll_view = dll_name.as_slice();
    var mod_h = c_null();
    trust {
        mod_h = LoadLibraryA(dll_view[0]^);
    }
    var shell_h = c_null();
    var p_accept = c_null();
    var p_query = c_null();
    var p_finish = c_null();
    if accept_drop_files {
        let sh_name = c_str_bytes("shell32.dll");
        let sh_view = sh_name.as_slice();
        trust {
            shell_h = LoadLibraryA(sh_view[0]^);
        }
        p_accept = resolve_win32_proc(shell_h, "DragAcceptFiles");
        p_query = resolve_win32_proc(shell_h, "DragQueryFileW");
        p_finish = resolve_win32_proc(shell_h, "DragFinish");
    }
    return Win32ImeBridge {
        imm32_mod: mod_h,
        p_get_context: resolve_win32_proc(mod_h, "ImmGetContext"),
        p_get_comp_str_w: resolve_win32_proc(mod_h, "ImmGetCompositionStringW"),
        p_set_comp_window: resolve_win32_proc(mod_h, "ImmSetCompositionWindow"),
        p_release_context: resolve_win32_proc(mod_h, "ImmReleaseContext"),
        caret_active: 0,
        caret_x_px: 0,
        caret_y_px: 0,
        queue: desktop.Win32ImeEventQueue.new(),
        shell32_mod: shell_h,
        p_drag_accept_files: p_accept,
        p_drag_query_file_w: p_query,
        p_drag_finish: p_finish,
        drop_files_enabled: if accept_drop_files && p_accept != c_null() && p_query != c_null() && p_finish != c_null() { 1 } else { 0 },
        drop_queue: services.Win32DropFileQueue.new(),
        min_logical_width: min_logical_width,
        min_logical_height: min_logical_height,
        dpi_override_num: dpi_override_num,
        window_style: window_style,
        wake_state_ptr: wake_state_ptr,
    };
}

fn ime_bridge_ready(b: Win32ImeBridge^) -> bool {
    return b.p_get_context != c_null()
        && b.p_get_comp_str_w != c_null()
        && b.p_set_comp_window != c_null()
        && b.p_release_context != c_null();
}

fn apply_ime_candidate_pos_with_himc(b: Win32ImeBridge^, himc: c_handle) {
    if himc == c_null() || b.p_set_comp_window == c_null() || b.caret_active == 0 {
        return;
    }
    let form = WinCompositionForm {
        dw_style: desktop.cfs_point(),
        pt_current_pos: WinPoint { x: b.caret_x_px, y: b.caret_y_px },
        rc_area: WinRect { left: 0, top: 0, right: 0, bottom: 0 },
    };
    let p_set = b.p_set_comp_window;
    trust {
        let f_set = (p_set.^&.cast.<extern "C" fn(c_handle, WinCompositionForm^&) -> i32>()).*;
        let _ = f_set(himc, form^);
    }
}

fn apply_ime_candidate_pos(window: c_handle, b: Win32ImeBridge^) {
    if !ime_bridge_ready(b) || b.caret_active == 0 {
        return;
    }
    let p_get = b.p_get_context;
    let p_rel = b.p_release_context;
    trust {
        let f_get = (p_get.^&.cast.<extern "C" fn(c_handle) -> c_handle>()).*;
        let f_rel = (p_rel.^&.cast.<extern "C" fn(c_handle, c_handle) -> i32>()).*;
        let himc = f_get(window);
        if himc != c_null() {
            apply_ime_candidate_pos_with_himc(b, himc);
            let _ = f_rel(window, himc);
        }
    }
}

fn invalidate_wake_state_raw(wake_ptr_raw: i64) {
    if wake_ptr_raw == 0i64 {
        return;
    }
    let wp_copy = wake_ptr_raw;
    trust {
        let ws_ptr = (wp_copy.^&.cast.<win32_wake.WakeState^&>()).*;
        ws_ptr.*.invalidate();
    }
}

fn call_drag_accept_files(p_accept: c_handle, window: c_handle, enable: i32) {
    if p_accept == c_null() || window == c_null() {
        return;
    }
    let p = p_accept;
    trust {
        let f_accept = (p.^&.cast.<extern "C" fn(c_handle, i32) -> ()>()).*;
        f_accept(window, enable);
    }
}

struct WakeDetachGuard {
    wake_state_ptr: i64,
}

impl Drop for WakeDetachGuard {
    fn drop(self~) {
        invalidate_wake_state_raw(self.wake_state_ptr);
    }
}

struct ImeBridgeGuard {
    window: c_handle,
    imm32_mod: c_handle,
    shell32_mod: c_handle,
    p_drag_accept_files: c_handle,
    drop_files_enabled: i32,
}

impl Drop for ImeBridgeGuard {
    fn drop(self~) {
        if self.drop_files_enabled != 0 {
            call_drag_accept_files(self.p_drag_accept_files, self.window, 0);
        }
        trust {
            if self.window != c_null() {
                let _ = SetWindowLongPtrW(self.window, desktop.gwlp_userdata(), 0);
            }
            if self.shell32_mod != c_null() {
                let _ = FreeLibrary(self.shell32_mod);
            }
            if self.imm32_mod != c_null() {
                let _ = FreeLibrary(self.imm32_mod);
            }
        }
    }
}

struct RegisteredClassGuard {
    instance: c_handle,
    class_utf16: Vec<u8>,
}

impl Drop for RegisteredClassGuard {
    fn drop(self~) {
        let view = self.class_utf16.as_slice();
        if view.len() >= 2 {
            trust {
                let _ = UnregisterClassW(view[0]^, self.instance);
            }
        }
    }
}

struct OwnedWindowGuard {
    raw: c_handle,
}

impl Drop for OwnedWindowGuard {
    fn drop(self~) {
        trust {
            let _ = DestroyWindow(self.raw);
        }
    }
}

fn zero_win_msg() -> WinMessage {
    return WinMessage {
        window: c_null(),
        message: 0,
        wparam: 0,
        lparam: 0,
        time: 0,
        point: WinPoint { x: 0, y: 0 },
        private_data: 0,
    };
}

fn set_window_title_utf8(window: c_handle, title_utf8: [u8]^) {
    if title_utf8.len() == 0 {
        return;
    }
    let wide = desktop.encode_utf16_le_nul(title_utf8);
    let view = wide.as_slice();
    if view.len() >= 2 {
        trust {
            let _ = SetWindowTextW(window, view[0]^);
        }
    }
}

fn query_client_size(window: c_handle, fallback_w: i64, fallback_h: i64) -> (i64, i64) {
    var rect = WinRect {
        left: 0,
        top: 0,
        right: i32(fallback_w),
        bottom: i32(fallback_h),
    };
    trust {
        let _ = GetClientRect(window, rect~);
    }
    let cw = if rect.right > rect.left { i64(rect.right - rect.left) } else { fallback_w };
    let ch = if rect.bottom > rect.top { i64(rect.bottom - rect.top) } else { fallback_h };
    return (cw, ch);
}

fn query_window_dpi(window: c_handle) -> u32 {
    var dpi: u32 = 96u32;
    trust {
        dpi = GetDpiForWindow(window);
    }
    return if dpi >= 48u32 { dpi } else { 96u32 };
}

fn query_key_modifiers() -> zui_abi.Modifiers {
    var shift = false;
    var ctrl = false;
    var alt = false;
    trust {
        shift = GetKeyState(16) < 0i16; // VK_SHIFT
        ctrl = GetKeyState(17) < 0i16;  // VK_CONTROL
        alt = GetKeyState(18) < 0i16;   // VK_MENU
    }
    return zui_abi.Modifiers.new(shift, ctrl, alt, false);
}

fn alloc_zero_bytes(n: i64) -> Vec<u8> {
    var v: Vec<u8> = Vec.new();
    let _ = v.reserve(n);
    var i: i64 = 0;
    while i < n {
        v.push(0u8);
        i += 1;
    }
    return v;
}

fn wndproc_on_ime_composition(window: c_handle, lparam: i64, bridge: Win32ImeBridge~) -> bool {
    if !ime_bridge_ready(bridge) {
        return false;
    }
    let p_get = bridge.p_get_context;
    let p_str = bridge.p_get_comp_str_w;
    let p_rel = bridge.p_release_context;
    let max_bytes = desktop.win32_ime_max_utf16_bytes();
    trust {
        let f_get = (p_get.^&.cast.<extern "C" fn(c_handle) -> c_handle>()).*;
        let f_len = (p_str.^&.cast.<extern "C" fn(c_handle, u32, c_handle, u32) -> i32>()).*;
        let f_read = (p_str.^&.cast.<extern "C" fn(c_handle, u32, u8~&, u32) -> i32>()).*;
        let f_rel = (p_rel.^&.cast.<extern "C" fn(c_handle, c_handle) -> i32>()).*;
        let himc = f_get(window);
        if himc == c_null() {
            return false;
        }
        apply_ime_candidate_pos_with_himc(bridge, himc);
        var posted = false;
        // GCS_RESULTSTR (0x0800 = 2048): committed Chinese/IME text (dynamically sized, FIFO queued)
        if (lparam & 2048) != 0 {
            let bytes_needed = i64(f_len(himc, 2048u32, c_null(), 0u32));
            if bytes_needed > 0 {
                var cap_bytes = if bytes_needed <= max_bytes { bytes_needed } else { max_bytes };
                cap_bytes = (cap_bytes / 2) * 2;
                if cap_bytes >= 2 {
                    var buf = alloc_zero_bytes(cap_bytes);
                    let got = i64(f_read(himc, 2048u32, buf.as_mut_slice()[0]~, u32(cap_bytes)));
                    if got >= 2 {
                        let used = if got <= cap_bytes { got } else { cap_bytes };
                        if bridge.queue.push_commit_utf16(buf.as_slice()[0..used]^) {
                            posted = true;
                        }
                    }
                }
            }
        }
        // GCS_COMPSTR (0x0008 = 8): live IME preedit string + GCS_CURSORPOS (0x0080 = 128)
        if (lparam & 8) != 0 {
            let comp_bytes = i64(f_len(himc, 8u32, c_null(), 0u32));
            if comp_bytes > 0 {
                var cap_c = if comp_bytes <= max_bytes { comp_bytes } else { max_bytes };
                cap_c = (cap_c / 2) * 2;
                if cap_c >= 2 {
                    var cbuf = alloc_zero_bytes(cap_c);
                    let got_c = i64(f_read(himc, 8u32, cbuf.as_mut_slice()[0]~, u32(cap_c)));
                    if got_c >= 2 {
                        let used_c = if got_c <= cap_c { got_c } else { cap_c };
                        let cur_u16 = i64(f_len(himc, 128u32, c_null(), 0u32));
                        let eff_cur = if cur_u16 >= 0 { cur_u16 } else { used_c / 2 };
                        if bridge.queue.push_preedit_utf16(cbuf.as_slice()[0..used_c]^, eff_cur) {
                            posted = true;
                        }
                    }
                }
            } else {
                bridge.queue.push_cancel();
                posted = true;
            }
        }
        let _ = f_rel(window, himc);
        if posted {
            let _ = PostMessageW(window, 32773, 0, 0);
        }
        return true;
    }
}

fn shell_drag_query_file_w_thunk(
    ctx: c_handle,
    hdrop: c_handle,
    file_index: u32,
    buf: c_handle,
    cch: u32,
) -> u32 {
    if ctx == c_null() {
        return 0u32;
    }
    var p = ctx;
    trust {
        let f_query = (p.^&.cast.<extern "C" fn(c_handle, u32, c_handle, u32) -> u32>()).*;
        return f_query(hdrop, file_index, buf, cch);
    }
}

fn shell_drag_finish_thunk(ctx: c_handle, hdrop: c_handle) {
    if ctx == c_null() {
        return;
    }
    var p = ctx;
    trust {
        let f_finish = (p.^&.cast.<extern "C" fn(c_handle) -> ()>()).*;
        f_finish(hdrop);
    }
}

fn wndproc_on_getminmaxinfo(window: c_handle, lparam: i64, bridge: Win32ImeBridge^) -> bool {
    if lparam == 0 || (bridge.min_logical_width <= 0 && bridge.min_logical_height <= 0) {
        return false;
    }
    let eff_dpi = if bridge.dpi_override_num >= 48u32 {
        bridge.dpi_override_num
    } else {
        query_window_dpi(window)
    };
    var pad_w: i64 = 0;
    var pad_h: i64 = 0;
    var sample = WinRect { left: 0, top: 0, right: 100, bottom: 100 };
    trust {
        if AdjustWindowRectEx(sample~, bridge.window_style, 0, 0) != 0 {
            let ow = i64(sample.right - sample.left);
            let oh = i64(sample.bottom - sample.top);
            if ow > 100 { pad_w = ow - 100; }
            if oh > 100 { pad_h = oh - 100; }
        }
    }
    let (px_w, px_h) = services.compute_min_track_size_px(
        bridge.min_logical_width,
        bridge.min_logical_height,
        eff_dpi,
        pad_w,
        pad_h,
    );
    if px_w <= 0 && px_h <= 0 {
        return false;
    }
    let lp_copy = lparam;
    trust {
        let mmi_ptr = (lp_copy.^&.cast.<WinMinMaxInfo~&>()).*;
        if px_w > 0 {
            mmi_ptr.*.pt_min_track_size.x = px_w;
        }
        if px_h > 0 {
            mmi_ptr.*.pt_min_track_size.y = px_h;
        }
    }
    return true;
}

fn wndproc_on_dropfiles(window: c_handle, wparam: i64, bridge: Win32ImeBridge~) -> bool {
    if bridge.p_drag_query_file_w == c_null() || bridge.p_drag_finish == c_null() || wparam == 0 {
        return false;
    }
    let wp_copy = wparam;
    var hdrop = c_null();
    trust {
        hdrop = (wp_copy.^&.cast.<c_handle>()).*;
    }
    // Extract dropped paths using dynamic shell32.dll pointers and ALWAYS invoke DragFinish.
    let p_query = bridge.p_drag_query_file_w;
    let p_finish = bridge.p_drag_finish;
    let count = i64(shell_drag_query_file_w_thunk(
        p_query,
        hdrop,
        services.drag_query_file_count_index(),
        c_null(),
        0u32,
    ));
    var added: i64 = 0;
    let max_chars = services.drop_file_max_utf16_chars();
    var idx: i64 = 0;
    while idx < count {
        let needed = i64(shell_drag_query_file_w_thunk(p_query, hdrop, u32(idx), c_null(), 0u32));
        if needed > 0 && needed < max_chars {
            let buf_chars = needed + 1;
            var u16_buf = alloc_zero_bytes(buf_chars * 2);
            var dst_h = c_null();
            trust {
                let p = u16_buf.as_mut_slice()[0].~&;
                dst_h = (p.^&.cast.<c_handle>()).*;
            }
            let copied = i64(shell_drag_query_file_w_thunk(
                p_query,
                hdrop,
                u32(idx),
                dst_h,
                u32(buf_chars),
            ));
            if copied > 0 {
                let used = if copied * 2 <= u16_buf.len() { copied * 2 } else { u16_buf.len() };
                if bridge.drop_queue.push_utf16_path(u16_buf.as_slice()[0..used]^) {
                    added += 1;
                }
            }
        }
        idx += 1;
    }
    shell_drag_finish_thunk(p_finish, hdrop);
    if added > 0 {
        trust {
            let _ = PostMessageW(window, 32775, 0, 0); // WM_APP_DROPFILES
        }
    }
    return true;
}

fn desktop_host_wnd_proc(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i64 {
    trust {
        if message == 36 {
            // WM_GETMINMAXINFO (0x0024): enforce DPI-scaled logical minimum window size.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge^&>()).*;
                if wndproc_on_getminmaxinfo(window, lparam, b_ptr.*^) {
                    return 0;
                }
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 5 {
            // WM_SIZE: forward client (w, h) to the main event loop.
            let new_w = lparam & 65535;
            let new_h = (lparam >> 16) & 65535;
            let _ = PostMessageW(window, 32769, new_w, new_h);
            return 0;
        }
        if message == 736 {
            // WM_DPICHANGED (0x02E0): apply Windows-suggested rect via SetWindowPos synchronously
            // (lparam RECT* is only valid during WndProc), then forward new DPI to main loop.
            if lparam != 0 {
                let lp_copy = lparam;
                let suggested_ptr = (lp_copy.^&.cast.<WinRect^&>()).*;
                let suggested = suggested_ptr.*;
                let sw = suggested.right - suggested.left;
                let sh = suggested.bottom - suggested.top;
                if sw > 0 && sh > 0 {
                    // SWP_NOZORDER (0x0004) | SWP_NOACTIVATE (0x0010) = 20u32
                    let _ = SetWindowPos(
                        window,
                        c_null(),
                        suggested.left,
                        suggested.top,
                        sw,
                        sh,
                        20u32,
                    );
                }
            }
            let _ = PostMessageW(window, 32771, wparam, 0);
            return 0;
        }
        if message == 563 {
            // WM_DROPFILES (0x0233): decode dropped UTF-16 paths via dynamic shell32.dll.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge~&>()).*;
                if wndproc_on_dropfiles(window, wparam, b_ptr.*~) {
                    return 0;
                }
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 269 {
            // WM_IME_STARTCOMPOSITION (0x010D): synchronously position IME candidate window at caret.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge~&>()).*;
                apply_ime_candidate_pos(window, b_ptr.*^);
            }
            return 0;
        }
        if message == 271 {
            // WM_IME_COMPOSITION (0x010F): synchronously query GCS_RESULTSTR & GCS_COMPSTR + CFS_POINT!
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge~&>()).*;
                if wndproc_on_ime_composition(window, lparam, b_ptr.*~) {
                    return 0;
                }
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 270 {
            // WM_IME_ENDCOMPOSITION (0x010E): enqueue IME cancel in strict FIFO order.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge~&>()).*;
                b_ptr.*.queue.push_cancel();
                let _ = PostMessageW(window, 32773, 1, 0);
            }
            return 0;
        }
        if message == 7 {
            // WM_SETFOCUS
            let _ = PostMessageW(window, 32772, 1, 0);
            return 0;
        }
        if message == 8 {
            // WM_KILLFOCUS
            let _ = PostMessageW(window, 32772, 0, 0);
            return 0;
        }
        if message == 20 {
            // WM_ERASEBKGND: suppress GDI erase flicker; StretchDIBits paints full client.
            return 1;
        }
        if message == 16 {
            // WM_CLOSE: forward to main loop so RAII teardown & optional PPM export run cleanly.
            let _ = PostMessageW(window, 32770, 0, 0);
            return 0;
        }
        if message == 2 {
            // WM_DESTROY: defense-in-depth atomic wake invalidation before HWND recycling.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge^&>()).*;
                invalidate_wake_state_raw(b_ptr.*.wake_state_ptr);
            }
            return 0;
        }
        return DefWindowProcW(window, message, wparam, lparam);
    }
}

fn blit_dib_to_hwnd(window: c_handle, dib: desktop.Win32Bgra32Dib^) -> bool {
    var paint = WinPaint {
        dc: c_null(),
        erase: 0,
        area: WinRect { left: 0, top: 0, right: 0, bottom: 0 },
        restore: 0,
        update: 0,
        reserved: [0u8,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],
    };

    var blitted = false;
    trust {
        let dc = BeginPaint(window, paint~);
        if dc == c_null() {
            PostQuitMessage(21);
            return false;
        }
        var client = WinRect {
            left: 0,
            top: 0,
            right: i32(dib.width),
            bottom: i32(dib.height),
        };
        let _ = GetClientRect(window, client~);
        let dest_w = if client.right > client.left { client.right - client.left } else { i32(dib.width) };
        let dest_h = if client.bottom > client.top { client.bottom - client.top } else { i32(dib.height) };
        let pixels = dib.bgra_bytes.as_slice();
        if dib.is_valid_top_down() && pixels.len() >= dib.width * dib.height * 4 {
            let bmi = WinBitmapInfo {
                bi_size: dib.bi_size,
                bi_width: dib.bi_width,
                bi_height: dib.bi_height, // negative = top-down 32-bit BGRA
                bi_planes: dib.bi_planes,
                bi_bit_count: dib.bi_bit_count,
                bi_compression: dib.bi_compression,
                bi_size_image: dib.bi_size_image,
                bi_x_pels_per_meter: 0,
                bi_y_pels_per_meter: 0,
                bi_clr_used: 0u32,
                bi_clr_important: 0u32,
                bmi_colors: 0u32,
            };
            let lines = StretchDIBits(
                dc,
                0,
                0,
                dest_w,
                dest_h,
                0,
                0,
                i32(dib.width),
                i32(dib.height),
                pixels[0]^,
                bmi^,
                desktop.dib_rgb_colors(),
                desktop.srccopy_rop(),
            );
            if lines > 0 {
                blitted = true;
            }
        }
        let _ = EndPaint(window, paint^);
    }
    return blitted;
}

fn post_smoke_action_to_hwnd(window: c_handle, dpi_scale: f64, act: desktop.SmokeAction) {
    act match {
        desktop.SmokeAction.ClickLogical(lx, ly) => {
            let (px, py) = desktop.logical_to_client_px(lx, ly, dpi_scale);
            let lp = desktop.pack_lparam_xy(px, py);
            trust {
                let _ = PostMessageW(window, 512, 0, lp); // WM_MOUSEMOVE
                let _ = PostMessageW(window, 513, 1, lp); // WM_LBUTTONDOWN
                let _ = PostMessageW(window, 514, 0, lp); // WM_LBUTTONUP
            }
        }
        desktop.SmokeAction.TypeTextUtf8(bytes) => {
            let s = bytes.as_slice();
            var at: i64 = 0;
            while at < s.len() {
                let sc = utf8.decode(s, at);
                if sc.status == 1 {
                    let cp = sc.value;
                    if cp >= 32 && cp <= 65535 {
                        trust {
                            let _ = PostMessageW(window, 258, i64(cp), 1); // WM_CHAR
                        }
                    } else if cp >= 65536 && cp <= 1114111 {
                        let v = cp - 65536;
                        let hi = 55296 + (v >> 10);
                        let lo = 56320 + (v & 1023);
                        trust {
                            let _ = PostMessageW(window, 258, i64(hi), 1); // High surrogate WM_CHAR
                            let _ = PostMessageW(window, 258, i64(lo), 1); // Low surrogate WM_CHAR
                        }
                    }
                    at = if sc.next > at { sc.next } else { at + 1 };
                } else {
                    at += 1;
                }
            }
        }
        desktop.SmokeAction.PressVirtualKey(vk) => {
            trust {
                let _ = PostMessageW(window, 256, vk, 1); // WM_KEYDOWN
            }
        }
        desktop.SmokeAction.WheelAt(lx, ly, delta) => {
            let (px, py) = desktop.logical_to_client_px(lx, ly, dpi_scale);
            let wp = (delta & 65535) << 16;
            let lp = desktop.pack_lparam_xy(px, py);
            trust {
                let _ = PostMessageW(window, 522, wp, lp); // WM_MOUSEWHEEL
            }
        }
        desktop.SmokeAction.RequestClose => {
            trust {
                let _ = PostMessageW(window, 16, 0, 0); // WM_CLOSE
            }
        }
    };
}

// ============================================================================
// 3. Reusable Win32 Desktop Application Entrypoint
// ============================================================================
// Runs a real HiDPI-aware Win32 HWND window with idle `WaitMessage()` 0% CPU loop,
// top-down BGRA32 `StretchDIBits` presentation, UTF-16 surrogate pair input decoding,
// optional `--smoke-hwnd` scripted automation, and optional PPM export on clean exit.

fn win32_post_wake_thunk(hwnd_raw: i64, msg: i32, wparam: i64, lparam: i64, _ctx: i64) -> i32 {
    if hwnd_raw == 0i64 {
        return 0;
    }
    let h_copy = hwnd_raw;
    trust {
        let h = (h_copy.^&.cast.<c_handle>()).*;
        return PostMessageW(h, msg, wparam, lparam);
    }
}

pub fn run_win32_desktop_app<App>(
    config: desktop.DesktopWindowConfig^,
    app: App~,
    on_event: fn(App~, desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome,
    on_render: fn(App~, i64, i64, f64) -> desktop.DesktopRenderOutput,
    on_smoke_step: fn(App~, desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction>,
) -> (i32, desktop.DesktopFrameStats) {
    let internal_wake = win32_wake.WakeState.new();
    return run_win32_desktop_app_with_wake(
        config,
        app,
        internal_wake^,
        on_event,
        on_render,
        on_smoke_step,
    );
}

pub fn run_win32_desktop_app_with_wake<App>(
    config: desktop.DesktopWindowConfig^,
    app: App~,
    wake_state: win32_wake.WakeState^,
    on_event: fn(App~, desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome,
    on_render: fn(App~, i64, i64, f64) -> desktop.DesktopRenderOutput,
    on_smoke_step: fn(App~, desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction>,
) -> (i32, desktop.DesktopFrameStats) {
    // Request Per-Monitor V2 DPI awareness (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4).
    // Safe no-op if already set by manifest or older OS.
    trust {
        let _ = SetProcessDpiAwarenessContext(-4);
    }

    let class_utf16 = desktop.encode_utf16_le_nul(config.class_name.as_slice());
    let title_utf16 = desktop.encode_utf16_le_nul(config.title.as_slice());
    let ws_style: i32 = 0x00CF0000; // WS_OVERLAPPEDWINDOW

    var raw_instance = c_null();
    var raw_window = c_null();
    var class_ok = false;

    trust {
        raw_instance = GetModuleHandleW(c_null());
        if raw_instance != c_null() {
            let class_view = class_utf16.as_slice();
            let title_view = title_utf16.as_slice();
            let wc = WinWindowClass {
                size: 80,
                style: 3, // CS_HREDRAW | CS_VREDRAW
                procedure: c_callback(desktop_host_wnd_proc),
                class_extra: 0,
                window_extra: 0,
                instance: raw_instance,
                icon: c_null(),
                cursor: GetCursor(),
                background: c_null(),
                menu_name: c_null(),
                class_name: class_view[0]^,
                small_icon: c_null(),
            };
            let atom = RegisterClassExW(wc^);
            if atom != 0u16 {
                class_ok = true;
                var wr = WinRect {
                    left: 0,
                    top: 0,
                    right: i32(config.initial_width),
                    bottom: i32(config.initial_height),
                };
                let _ = AdjustWindowRectEx(wr~, ws_style, 0, 0);
                let outer_w = if wr.right > wr.left { wr.right - wr.left } else { i32(config.initial_width) };
                let outer_h = if wr.bottom > wr.top { wr.bottom - wr.top } else { i32(config.initial_height) };
                raw_window = CreateWindowExW(
                    0,
                    class_view[0]^,
                    title_view[0]^,
                    ws_style,
                    60,
                    40,
                    outer_w,
                    outer_h,
                    c_null(),
                    c_null(),
                    raw_instance,
                    c_null(),
                );
            }
        }
    }

    var stats = desktop.DesktopFrameStats.new(config.initial_width, config.initial_height, 1.0);
    if raw_instance == c_null() {
        return (10, stats);
    }
    if !class_ok {
        return (11, stats);
    }
    let registered = RegisteredClassGuard {
        instance: raw_instance,
        class_utf16: class_utf16,
    };
    if raw_window == c_null() {
        let _ = registered;
        return (12, stats);
    }
    let window = OwnedWindowGuard { raw: raw_window };
    set_window_title_utf8(window.raw, config.title.as_slice());

    let dpi_override_num = if config.dpi_scale_override > 0.0 {
        u32(zui_abi.f64_round(config.dpi_scale_override * 96.0))
    } else {
        0u32
    };
    var wake_ptr_raw: i64 = 0i64;
    var hwnd_raw_i64: i64 = 0i64;
    trust {
        let wp = wake_state.^&;
        wake_ptr_raw = (wp.^&.cast.<i64>()).*;
        let hw = window.raw;
        hwnd_raw_i64 = (hw.^&.cast.<i64>()).*;
    }

    // Attach stack-resident IMM32/Shell32/MinMax bridge via GWLP_USERDATA
    // (RAII guards invalidate WakeState + detach GWLP_USERDATA BEFORE DestroyWindow).
    var ime_bridge = init_win32_ime_bridge(
        config.min_logical_width,
        config.min_logical_height,
        dpi_override_num,
        ws_style,
        config.accept_drop_files,
        wake_ptr_raw,
    );
    let ime_guard = ImeBridgeGuard {
        window: window.raw,
        imm32_mod: ime_bridge.imm32_mod,
        shell32_mod: ime_bridge.shell32_mod,
        p_drag_accept_files: ime_bridge.p_drag_accept_files,
        drop_files_enabled: ime_bridge.drop_files_enabled,
    };
    trust {
        let b_ref = ime_bridge.~&;
        let b_addr = (b_ref.^&.cast.<i64>()).*;
        let _ = SetWindowLongPtrW(window.raw, desktop.gwlp_userdata(), b_addr);
    }
    if ime_bridge.drop_files_enabled != 0 {
        call_drag_accept_files(ime_bridge.p_drag_accept_files, window.raw, 1);
    }

    // Attach thread-safe coalesced WakeState to the live HWND with RAII post-destroy guard.
    let _ = wake_state.attach_hwnd(
        hwnd_raw_i64,
        desktop.wm_app_wake(),
        win32_post_wake_thunk,
        0i64,
    );
    let wake_guard = WakeDetachGuard { wake_state_ptr: wake_ptr_raw };

    let (init_cw, init_ch) = query_client_size(window.raw, config.initial_width, config.initial_height);
    var client_w: i64 = init_cw;
    var client_h: i64 = init_ch;
    let init_dpi = query_window_dpi(window.raw);
    var dpi_scale = if config.dpi_scale_override > 0.0 {
        config.dpi_scale_override
    } else {
        desktop.dpi_to_scale(init_dpi)
    };
    let eff_init_dpi = u32(zui_abi.f64_round(dpi_scale * 96.0));
    stats = desktop.DesktopFrameStats.new(client_w, client_h, dpi_scale);

    // Deliver initial viewport size & DPI to app before first paint.
    let _ = on_event(app, desktop.DesktopInputEvent.DpiChanged(eff_init_dpi, dpi_scale, client_w, client_h));

    var timer_active = false;
    trust {
        let _ = ShowWindow(window.raw, 1); // SW_SHOWNORMAL
        let _ = UpdateWindow(window.raw);
        let _ = InvalidateRect(window.raw, c_null(), 0);
        if config.smoke_hwnd {
            let _ = SetTimer(window.raw, 1usize, 50u32, c_null());
            timer_active = true;
        }
    }

    var surrogate_dec = desktop.Utf16SurrogateDecoder.new();
    var exit_code: i32 = 0;
    var needs_redraw = false;
    var smoke_ticks: i32 = 0;
    var last_smoke_frame_dispatched: u64 = 0u64;

    // Idle WaitMessage() 0% CPU event loop.
    loop {
        var msg = zero_win_msg();
        var got_msg: i32 = 0;
        trust {
            got_msg = PeekMessageW(msg~, c_null(), 0, 0, 1u32); // PM_REMOVE
        }

        if got_msg == 0 {
            if needs_redraw {
                trust {
                    let _ = InvalidateRect(window.raw, c_null(), 0);
                }
                needs_redraw = false;
            }
            stats.record_idle_wait();
            var wait_ok: i32 = 0;
            trust {
                wait_ok = WaitMessage();
            }
            if wait_ok == 0 {
                exit_code = 16;
                break;
            }
            continue;
        }

        let m = msg.message;
        if m == desktop.wm_quit() {
            exit_code = i32(msg.wparam);
            break;
        }

        var should_close = false;

        // Flush any queued IME events in strict FIFO order BEFORE handling pointer/key/focus events
        // so already-committed IME strings land in the previously focused field rather than leaking
        // across a focus switch!
        if !ime_bridge.queue.is_empty()
            && (m == desktop.wm_app_ime_event()
                || m == desktop.wm_lbuttondown()
                || m == desktop.wm_rbuttondown()
                || m == desktop.wm_keydown()
                || m == desktop.wm_char()
                || m == desktop.wm_app_focus())
        {
            let pending_ime = ime_bridge.queue.drain_all();
            var qi: i64 = 0;
            let qslice = pending_ime.as_slice();
            while qi < qslice.len() {
                let out = on_event(app, qslice[qi].to_desktop_event());
                if out.needs_redraw { needs_redraw = true; }
                if out.should_close { should_close = true; }
                qi += 1;
            }
        }

        if m == desktop.wm_paint() {
            let rendered = on_render(app, client_w, client_h, dpi_scale);
            if rendered.title_override.len() > 0 {
                set_window_title_utf8(window.raw, rendered.title_override.as_slice());
            }
            if rendered.ime_caret_active {
                let (cx, cy) = desktop.logical_to_client_px(rendered.ime_caret_x, rendered.ime_caret_y, dpi_scale);
                ime_bridge.caret_active = 1;
                ime_bridge.caret_x_px = i32(cx);
                ime_bridge.caret_y_px = i32(cy);
                apply_ime_candidate_pos(window.raw, ime_bridge^);
            } else {
                ime_bridge.caret_active = 0;
            }
            let dib = desktop.pack_surface_to_win32_bgra32(rendered.surface^);
            if blit_dib_to_hwnd(window.raw, dib^) {
                stats.record_present(
                    rendered.surface.width,
                    rendered.surface.height,
                    dpi_scale,
                    rendered.layout_runs,
                    rendered.style_evals,
                );
            }
            if config.smoke_hwnd && stats.frames_presented > last_smoke_frame_dispatched {
                last_smoke_frame_dispatched = stats.frames_presented;
                on_smoke_step(app, stats^) match {
                    Option.Some(act) => {
                        post_smoke_action_to_hwnd(window.raw, dpi_scale, act);
                    }
                    Option.None() => {}
                };
            }
        } else if m == desktop.wm_mousemove()
            || m == desktop.wm_lbuttondown()
            || m == desktop.wm_lbuttonup()
            || m == desktop.wm_rbuttondown()
            || m == desktop.wm_rbuttonup()
        {
            var eff_wp = msg.wparam;
            var eff_lp = msg.lparam;
            if m == desktop.wm_mousemove() {
                // Coalesce burst WM_MOUSEMOVE events so hover & drag stay low-latency.
                var peek = zero_win_msg();
                var drained: i32 = 0;
                while drained < 16 {
                    let has_more = trust { PeekMessageW(peek~, window.raw, 512, 512, 1u32) };
                    if has_more == 0 {
                        break;
                    }
                    eff_wp = peek.wparam;
                    eff_lp = peek.lparam;
                    drained += 1;
                }
            }
            let (px, py) = desktop.unpack_lparam_signed_xy(eff_lp);
            let pos = desktop.client_px_to_logical(px, py, dpi_scale);
            let mods = desktop.mouse_modifiers_from_wparam(eff_wp);
            let buttons = desktop.mouse_buttons_from_wparam(eff_wp);

            let ev = if m == desktop.wm_lbuttondown() {
                desktop.DesktopInputEvent.PointerDown(pos.x, pos.y, 1u32, mods)
            } else if m == desktop.wm_lbuttonup() {
                desktop.DesktopInputEvent.PointerUp(pos.x, pos.y, 1u32, mods)
            } else if m == desktop.wm_rbuttondown() {
                desktop.DesktopInputEvent.PointerDown(pos.x, pos.y, 2u32, mods)
            } else if m == desktop.wm_rbuttonup() {
                desktop.DesktopInputEvent.PointerUp(pos.x, pos.y, 2u32, mods)
            } else {
                desktop.DesktopInputEvent.PointerMove(pos.x, pos.y, buttons, mods)
            };
            let out = on_event(app, ev);
            if out.needs_redraw { needs_redraw = true; }
            if out.should_close { should_close = true; }
        } else if m == desktop.wm_mousewheel() {
            let (sx, sy) = desktop.unpack_lparam_signed_xy(msg.lparam);
            var pt = WinPoint { x: i32(sx), y: i32(sy) };
            trust {
                let _ = ScreenToClient(window.raw, pt~);
            }
            let pos = desktop.client_px_to_logical(i64(pt.x), i64(pt.y), dpi_scale);
            let raw_delta = desktop.unpack_wheel_delta(msg.wparam);
            let dy = (0.0 - (f64(raw_delta) / 120.0)) * 48.0;
            let mods = desktop.mouse_modifiers_from_wparam(msg.wparam);
            let out = on_event(app, desktop.DesktopInputEvent.Wheel(pos.x, pos.y, 0.0, dy, mods));
            if out.needs_redraw { needs_redraw = true; }
            if out.should_close { should_close = true; }
        } else if m == desktop.wm_keydown() {
            if msg.wparam == desktop.vk_processkey() {
                // Active IME composition key: forward to TranslateMessage for WM_IME_COMPOSITION.
                trust {
                    let _ = TranslateMessage(msg^);
                }
            } else {
                let ts = time.monotonic_ns();
                let mods = query_key_modifiers();
                if !mods.ctrl && !mods.alt {
                    trust {
                        let _ = TranslateMessage(msg^);
                    }
                }
                let (ke, ks) = desktop.translate_vk_to_key_event(msg.wparam, msg.lparam, true, mods, ts);
                let out = on_event(app, desktop.DesktopInputEvent.KeyDown(ke, ks));
                if out.needs_redraw { needs_redraw = true; }
                if out.should_close { should_close = true; }
            }
        } else if m == desktop.wm_char() {
            if msg.wparam >= 0 && msg.wparam <= 65535 {
                surrogate_dec.feed_utf16_unit(u32(msg.wparam)) match {
                    Option.Some(utf8_bytes) => {
                        let out = on_event(app, desktop.DesktopInputEvent.TextInput(utf8_bytes));
                        if out.needs_redraw { needs_redraw = true; }
                        if out.should_close { should_close = true; }
                    }
                    Option.None() => {}
                };
            }
        } else if m == desktop.wm_app_ime_event() {
            // Already drained in FIFO order above!
        } else if m == desktop.wm_app_wake() {
            // Reset wake_pending BEFORE invoking on_event so concurrent background completions
            // cannot lose a wakeup while the UI thread processes this Wake event.
            wake_state.on_wake_dequeued();
            let out = on_event(app, desktop.DesktopInputEvent.Wake);
            if out.needs_redraw { needs_redraw = true; }
            if out.should_close { should_close = true; }
        } else if m == desktop.wm_app_dropfiles() {
            let dropped_paths = ime_bridge.drop_queue.drain_all();
            let dslice = dropped_paths.as_slice();
            var di: i64 = 0;
            while di < dslice.len() {
                let out = on_event(
                    app,
                    desktop.DesktopInputEvent.DropFile(clone_bytes_local(dslice[di].as_slice())),
                );
                if out.needs_redraw { needs_redraw = true; }
                if out.should_close { should_close = true; }
                di += 1;
            }
        } else if m == desktop.wm_size() || m == desktop.wm_app_resize() {
            let (nw, nh) = if m == desktop.wm_size() {
                desktop.unpack_size_lparam(msg.lparam)
            } else {
                (msg.wparam, msg.lparam)
            };
            if nw > 0 && nh > 0 && (nw != client_w || nh != client_h) {
                client_w = nw;
                client_h = nh;
                let out = on_event(app, desktop.DesktopInputEvent.Resize(nw, nh));
                if out.needs_redraw { needs_redraw = true; }
                if out.should_close { should_close = true; }
            }
        } else if m == desktop.wm_dpichanged() || m == desktop.wm_app_dpi() {
            let raw_dpi = desktop.unpack_dpi_wparam(msg.wparam);
            dpi_scale = if config.dpi_scale_override > 0.0 {
                config.dpi_scale_override
            } else {
                desktop.dpi_to_scale(raw_dpi)
            };
            let eff_dpi = u32(zui_abi.f64_round(dpi_scale * 96.0));
            let (cw, ch) = query_client_size(window.raw, client_w, client_h);
            client_w = cw;
            client_h = ch;
            let out = on_event(app, desktop.DesktopInputEvent.DpiChanged(eff_dpi, dpi_scale, client_w, client_h));
            if out.needs_redraw { needs_redraw = true; }
            if out.should_close { should_close = true; }
        } else if m == desktop.wm_app_focus() {
            let focused = msg.wparam != 0;
            if !focused {
                surrogate_dec.reset();
            }
            let out = on_event(app, desktop.DesktopInputEvent.FocusChanged(focused));
            if out.needs_redraw { needs_redraw = true; }
            if out.should_close { should_close = true; }
        } else if m == desktop.wm_close() || m == desktop.wm_app_close() {
            let _ = on_event(app, desktop.DesktopInputEvent.CloseRequested);
            should_close = true;
        } else if m == desktop.wm_timer() {
            if config.smoke_hwnd {
                smoke_ticks += 1;
                if smoke_ticks > 240 {
                    exit_code = 99;
                    should_close = true;
                }
            }
        } else {
            trust {
                let _ = TranslateMessage(msg^);
                let _ = DispatchMessageW(msg^);
            }
        }

        if should_close {
            break;
        }
    }

    if timer_active {
        trust {
            let _ = KillTimer(window.raw, 1usize);
        }
    }

    // Export optional PPM snapshot before destroying window.
    if exit_code == 0 && config.out_ppm_path.len() > 0 {
        let final_out = on_render(app, client_w, client_h, dpi_scale);
        final_out.surface.write_ppm(config.out_ppm_path.as_slice()) match {
            .ok(_) => {}
            .err(_) => {
                exit_code = 25;
            }
        };
    }

    if exit_code == 0 {
        stats.mark_clean_shutdown();
    }

    // Explicit RAII cleanup order:
    //   1. invalidate WakeState (alive=false, hwnd=0, drain in-flight posts)
    //   2. detach GWLP_USERDATA + DragAcceptFiles(0) + FreeLibrary(shell32, imm32)
    //   3. DestroyWindow -> UnregisterClassW
    let _ = wake_guard;
    let _ = ime_guard;
    let _ = window;
    let _ = registered;
    return (exit_code, stats);
}

// ============================================================================
// 4. Native Win32 CF_UNICODETEXT Clipboard & Dynamic comdlg32.dll File Dialog
// ============================================================================
// - Clipboard uses ONLY standard `user32.dll` + `kernel32.dll` symbols (zero extra static libs).
// - File Open Dialog dynamically loads `comdlg32.dll` (`GetOpenFileNameW`, `CommDlgExtendedError`)
//   via `LoadLibraryA` + `GetProcAddress` with RAII `FreeLibrary` cleanup (zero `comdlg32.lib`,
//   zero `dlopen`/`dlsym`/`dlclose`).

fn native_open_clipboard_thunk(_ctx: c_handle, hwnd: c_handle) -> i32 {
    trust { return OpenClipboard(hwnd); }
}

fn native_close_clipboard_thunk(_ctx: c_handle) -> i32 {
    trust { return CloseClipboard(); }
}

fn native_empty_clipboard_thunk(_ctx: c_handle) -> i32 {
    trust { return EmptyClipboard(); }
}

fn native_is_format_available_thunk(_ctx: c_handle, format: u32) -> i32 {
    trust { return IsClipboardFormatAvailable(format); }
}

fn native_get_clipboard_data_thunk(_ctx: c_handle, format: u32) -> c_handle {
    trust { return GetClipboardData(format); }
}

fn native_set_clipboard_data_thunk(_ctx: c_handle, format: u32, hmem: c_handle) -> c_handle {
    trust { return SetClipboardData(format, hmem); }
}

fn native_global_alloc_thunk(_ctx: c_handle, flags: u32, bytes: usize) -> c_handle {
    trust { return GlobalAlloc(flags, bytes); }
}

fn native_global_lock_thunk(_ctx: c_handle, hmem: c_handle) -> c_handle {
    trust { return GlobalLock(hmem); }
}

fn native_global_unlock_thunk(_ctx: c_handle, hmem: c_handle) -> i32 {
    trust { return GlobalUnlock(hmem); }
}

fn native_global_free_thunk(_ctx: c_handle, hmem: c_handle) -> c_handle {
    trust { return GlobalFree(hmem); }
}

fn native_global_size_thunk(_ctx: c_handle, hmem: c_handle) -> usize {
    trust { return GlobalSize(hmem); }
}

pub fn native_win32_clipboard_ops() -> services.Win32ClipboardOps {
    return services.Win32ClipboardOps {
        ctx: c_null(),
        open_clipboard: native_open_clipboard_thunk,
        close_clipboard: native_close_clipboard_thunk,
        empty_clipboard: native_empty_clipboard_thunk,
        is_format_available: native_is_format_available_thunk,
        get_clipboard_data: native_get_clipboard_data_thunk,
        set_clipboard_data: native_set_clipboard_data_thunk,
        global_alloc: native_global_alloc_thunk,
        global_lock: native_global_lock_thunk,
        global_unlock: native_global_unlock_thunk,
        global_free: native_global_free_thunk,
        global_size: native_global_size_thunk,
    };
}

pub fn win32_clipboard_read_utf8(hwnd: c_handle) -> services.ClipboardReadResult {
    let ops = native_win32_clipboard_ops();
    return services.win32_clipboard_read_utf8_with_ops(ops^, hwnd);
}

pub fn win32_clipboard_write_utf8(hwnd: c_handle, text_utf8: [u8]^) -> services.ClipboardWriteResult {
    let ops = native_win32_clipboard_ops();
    return services.win32_clipboard_write_utf8_with_ops(ops^, hwnd, text_utf8);
}

pub fn create_native_desktop_clipboard(hwnd: c_handle) -> services.DesktopClipboard {
    return services.DesktopClipboard.from_win32_ops(native_win32_clipboard_ops(), hwnd);
}

struct Comdlg32ModuleGuard {
    module: c_handle,
}

impl Drop for Comdlg32ModuleGuard {
    fn drop(self~) {
        trust {
            if self.module != c_null() {
                let _ = FreeLibrary(self.module);
            }
        }
    }
}

struct Comdlg32ProcCtx {
    p_get_open_file_name_w: c_handle,
    p_comm_dlg_extended_error: c_handle,
}

fn native_get_open_file_name_w_thunk(ctx: c_handle, ofn_ptr: c_handle) -> i32 {
    if ctx == c_null() {
        return 0;
    }
    var c = ctx;
    trust {
        let holder = (c.^&.cast.<Comdlg32ProcCtx^&>()).*;
        let p = holder.*.p_get_open_file_name_w;
        if p == c_null() {
            return 0;
        }
        let f = (p.^&.cast.<extern "C" fn(c_handle) -> i32>()).*;
        return f(ofn_ptr);
    }
}

fn native_comm_dlg_extended_error_thunk(ctx: c_handle) -> u32 {
    if ctx == c_null() {
        return 0u32;
    }
    var c = ctx;
    trust {
        let holder = (c.^&.cast.<Comdlg32ProcCtx^&>()).*;
        let p = holder.*.p_comm_dlg_extended_error;
        if p == c_null() {
            return 0u32;
        }
        let f = (p.^&.cast.<extern "C" fn() -> u32>()).*;
        return f();
    }
}

// Opens a native Windows File Open Dialog via dynamically loaded `comdlg32.dll` (`GetOpenFileNameW`).
pub fn open_file_dialog(hwnd: c_handle, req: services.OpenFileRequest^) -> services.OpenFileResult {
    let dll_name = c_str_bytes("comdlg32.dll");
    let dll_view = dll_name.as_slice();
    var mod_h = c_null();
    trust {
        mod_h = LoadLibraryA(dll_view[0]^);
    }
    if mod_h == c_null() {
        return services.OpenFileResult.unavailable();
    }
    let mod_guard = Comdlg32ModuleGuard { module: mod_h };
    let p_open = resolve_win32_proc(mod_h, "GetOpenFileNameW");
    let p_err = resolve_win32_proc(mod_h, "CommDlgExtendedError");
    if p_open == c_null() {
        let _ = mod_guard;
        return services.OpenFileResult.unavailable();
    }

    let proc_ctx = Comdlg32ProcCtx {
        p_get_open_file_name_w: p_open,
        p_comm_dlg_extended_error: p_err,
    };
    var ctx_h = c_null();
    trust {
        let p = proc_ctx.^&;
        ctx_h = (p.^&.cast.<c_handle>()).*;
    }
    let ops = services.Win32FileDialogOps {
        ctx: ctx_h,
        get_open_file_name_w: native_get_open_file_name_w_thunk,
        comm_dlg_extended_error: native_comm_dlg_extended_error_thunk,
    };
    let res = services.open_file_dialog_with_ops(ops^, hwnd, req);
    let _ = mod_guard;
    return res;
}

