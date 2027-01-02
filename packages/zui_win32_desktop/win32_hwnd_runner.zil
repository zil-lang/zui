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

// kernel32.dll
extern "C" fn GetModuleHandleW(name: c_handle) -> c_handle;
extern "C" fn LoadLibraryA(lib_name: u8^&) -> c_handle;
extern "C" fn FreeLibrary(module: c_handle) -> i32;
extern "C" fn GetProcAddress(module: c_handle, proc_name: u8^&) -> c_handle;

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

// Stack-resident POD bridge attached to HWND via GWLP_USERDATA while the window is alive.
// Dynamically resolves imm32.dll via LoadLibraryA + GetProcAddress (ZERO imm32.lib linker flags,
// ZERO dlopen/dlsym/dlclose) and uses fixed UTF-16LE buffers so synchronous WndProc callbacks
// perform ZERO heap allocations!
struct Win32ImeBridge {
    imm32_mod: c_handle,
    p_get_context: c_handle,
    p_get_comp_str_w: c_handle,
    p_set_comp_window: c_handle,
    p_release_context: c_handle,
    caret_active: i32,
    caret_x_px: i32,
    caret_y_px: i32,
    has_commit: i32,
    commit_len: i32,
    commit_utf16: [u8; 1024],
    has_preedit: i32,
    preedit_len: i32,
    preedit_cursor_u16: i32,
    preedit_utf16: [u8; 1024],
    has_cancel: i32,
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

fn init_win32_ime_bridge() -> Win32ImeBridge {
    let dll_name = c_str_bytes("imm32.dll");
    let dll_view = dll_name.as_slice();
    var mod_h = c_null();
    trust {
        mod_h = LoadLibraryA(dll_view[0]^);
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
        has_commit: 0,
        commit_len: 0,
        commit_utf16: [0u8; 1024],
        has_preedit: 0,
        preedit_len: 0,
        preedit_cursor_u16: 0,
        preedit_utf16: [0u8; 1024],
        has_cancel: 0,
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

struct ImeBridgeGuard {
    window: c_handle,
    imm32_mod: c_handle,
}

impl Drop for ImeBridgeGuard {
    fn drop(self~) {
        trust {
            if self.window != c_null() {
                let _ = SetWindowLongPtrW(self.window, desktop.gwlp_userdata(), 0);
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

fn wndproc_on_ime_composition(window: c_handle, lparam: i64, bridge: Win32ImeBridge~) -> bool {
    if !ime_bridge_ready(bridge) {
        return false;
    }
    let p_get = bridge.p_get_context;
    let p_str = bridge.p_get_comp_str_w;
    let p_rel = bridge.p_release_context;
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
        // GCS_RESULTSTR (0x0800 = 2048): committed Chinese/IME text
        if (lparam & 2048) != 0 {
            let bytes_needed = f_len(himc, 2048u32, c_null(), 0u32);
            if bytes_needed > 0 {
                var cap_bytes = bytes_needed;
                if cap_bytes > 1024 { cap_bytes = 1024; }
                cap_bytes = (cap_bytes / 2) * 2;
                if cap_bytes > 0 {
                    let got = f_read(himc, 2048u32, bridge.commit_utf16[0]~, u32(cap_bytes));
                    if got > 0 {
                        bridge.commit_len = if got <= cap_bytes { got } else { cap_bytes };
                        bridge.has_commit = 1;
                        posted = true;
                    }
                }
            }
        }
        // GCS_COMPSTR (0x0008 = 8): live IME preedit string + GCS_CURSORPOS (0x0080 = 128)
        if (lparam & 8) != 0 {
            let comp_bytes = f_len(himc, 8u32, c_null(), 0u32);
            if comp_bytes > 0 {
                var cap_c = comp_bytes;
                if cap_c > 1024 { cap_c = 1024; }
                cap_c = (cap_c / 2) * 2;
                if cap_c > 0 {
                    let got_c = f_read(himc, 8u32, bridge.preedit_utf16[0]~, u32(cap_c));
                    if got_c > 0 {
                        bridge.preedit_len = if got_c <= cap_c { got_c } else { cap_c };
                        let cur_u16 = f_len(himc, 128u32, c_null(), 0u32);
                        bridge.preedit_cursor_u16 = if cur_u16 >= 0 { cur_u16 } else { bridge.preedit_len / 2 };
                        bridge.has_preedit = 1;
                        posted = true;
                    }
                }
            } else {
                bridge.preedit_len = 0;
                bridge.has_preedit = 0;
                bridge.has_cancel = 1;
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

fn desktop_host_wnd_proc(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i64 {
    trust {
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
            // WM_IME_ENDCOMPOSITION (0x010E): clear any remaining preedit cleanly.
            let ud = GetWindowLongPtrW(window, -21);
            if ud != 0 {
                let ud_copy = ud;
                let b_ptr = (ud_copy.^&.cast.<Win32ImeBridge~&>()).*;
                b_ptr.*.has_cancel = 1;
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
            // WM_DESTROY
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

pub fn run_win32_desktop_app<App>(
    config: desktop.DesktopWindowConfig^,
    app: App~,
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
                let ws_style: i32 = 0x00CF0000; // WS_OVERLAPPEDWINDOW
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

    // Attach stack-resident IMM32 bridge via GWLP_USERDATA (RAII guard detaches BEFORE DestroyWindow).
    var ime_bridge = init_win32_ime_bridge();
    let ime_guard = ImeBridgeGuard {
        window: window.raw,
        imm32_mod: ime_bridge.imm32_mod,
    };
    trust {
        let b_ref = ime_bridge.~&;
        let b_addr = (b_ref.^&.cast.<i64>()).*;
        let _ = SetWindowLongPtrW(window.raw, desktop.gwlp_userdata(), b_addr);
    }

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
            if ime_bridge.has_commit != 0 {
                let clen = zui_abi.i64_clamp(i64(ime_bridge.commit_len), 0, 1024);
                ime_bridge.has_commit = 0;
                ime_bridge.commit_len = 0;
                if clen >= 2 {
                    let committed_utf8 = desktop.decode_utf16_le_bytes(ime_bridge.commit_utf16[0..clen]^);
                    if committed_utf8.len() > 0 {
                        let out = on_event(app, desktop.DesktopInputEvent.ImeCommit(committed_utf8));
                        if out.needs_redraw { needs_redraw = true; }
                        if out.should_close { should_close = true; }
                    }
                }
            }
            if ime_bridge.has_preedit != 0 {
                let plen = zui_abi.i64_clamp(i64(ime_bridge.preedit_len), 0, 1024);
                let cur_u16 = i64(ime_bridge.preedit_cursor_u16);
                ime_bridge.has_preedit = 0;
                ime_bridge.preedit_len = 0;
                if plen >= 2 {
                    let pre_slice = ime_bridge.preedit_utf16[0..plen]^;
                    let pre_utf8 = desktop.decode_utf16_le_bytes(pre_slice);
                    let cur_utf8 = desktop.utf16_units_to_utf8_byte_offset(pre_slice, cur_u16);
                    let out = on_event(app, desktop.DesktopInputEvent.ImePreedit(pre_utf8, cur_utf8));
                    if out.needs_redraw { needs_redraw = true; }
                    if out.should_close { should_close = true; }
                }
            } else if ime_bridge.has_cancel != 0 {
                ime_bridge.has_cancel = 0;
                let out = on_event(app, desktop.DesktopInputEvent.ImeCancel);
                if out.needs_redraw { needs_redraw = true; }
                if out.should_close { should_close = true; }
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

    // Explicit RAII cleanup order: detach GWLP_USERDATA + FreeLibrary(imm32) -> DestroyWindow -> UnregisterClassW.
    let _ = ime_guard;
    let _ = window;
    let _ = registered;
    return (exit_code, stats);
}
