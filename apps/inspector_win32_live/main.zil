// ZUI Real Windows x64 Native HWND Desktop App: Chinese Replay Inspector (`apps/inspector_win32_live`).
// Drives the EXACT SAME shared `zui_inspector_core.InspectorCore` as Linux (`apps/replay_inspector`)
// on a real Win32 `HWND` (`RegisterClassExW` + `CreateWindowExW` + `ShowWindow` + `UpdateWindow` +
// `GetMessageW`/`PeekMessageW` + `BeginPaint`/`StretchDIBits`/`EndPaint` + `CreateFileW` atomic I/O).
//
// Architectural invariants:
// - ZERO `dlopen` / `dlsym` / `dlclose` (uses `win32.create_win32_font_registry()`).
// - Real Win32 kernel-atomic `CreateFileW(..., CREATE_NEW=1u32, ...)` exclusive temp-file creation.
// - Prepare-time checked presentation (`render_frame_bundle_with_writer` -> `package_dib_checked` ->
//   `BeginPaint` + `StretchDIBits` + `EndPaint` -> `present_dib_packet`).
// - ZIL automatically links `-luser32 -lgdi32` (and `kernel32`) on `--target win64`.

import std.env;
import std.io;
import std.string;
import std.time;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_data;
import zui_controls;
import zui_timeline;
import zui_inspector_core;
import zui_platform_win32 as win32;

// ===== 1. Win32 x64 Native Structs & Direct OS FFI Declarations =====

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

// user32.dll / gdi32.dll
extern "C" fn GetModuleHandleW(name: c_handle) -> c_handle;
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
extern "C" fn GetMessageW(message: WinMessage~&, window: c_handle, first: i32, last: i32) -> i32;
extern "C" fn PeekMessageW(
    message: WinMessage~&,
    window: c_handle,
    first: i32,
    last: i32,
    remove_msg: u32,
) -> i32;
extern "C" fn TranslateMessage(message: WinMessage^&) -> i32;
extern "C" fn DispatchMessageW(message: WinMessage^&) -> i64;
extern "C" fn ShowWindow(window: c_handle, show: i32) -> i32;
extern "C" fn UpdateWindow(window: c_handle) -> i32;
extern "C" fn DestroyWindow(window: c_handle) -> i32;
extern "C" fn PostQuitMessage(code: i32);
extern "C" fn PostMessageW(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i32;
extern "C" fn SetWindowTextW(window: c_handle, text: u8^&) -> i32;
extern "C" fn GetClientRect(window: c_handle, rect: WinRect~&) -> i32;
extern "C" fn InvalidateRect(window: c_handle, rect: c_handle, erase: i32) -> i32;
extern "C" fn BeginPaint(window: c_handle, paint: WinPaint~&) -> c_handle;
extern "C" fn EndPaint(window: c_handle, paint: WinPaint^&) -> i32;
extern "C" fn GetCursor() -> c_handle;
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
extern "C" fn SetTimer(window: c_handle, id: usize, elapse_ms: u32, timer_func: c_handle) -> usize;
extern "C" fn KillTimer(window: c_handle, id: usize) -> i32;
extern "C" fn GetKeyState(vkey: i32) -> i16;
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
extern "C" fn GetClipboardData(format: u32) -> c_handle;
extern "C" fn SetClipboardData(format: u32, mem: c_handle) -> c_handle;
extern "C" fn GetWindowLongPtrW(window: c_handle, index: i32) -> i64;
extern "C" fn SetWindowLongPtrW(window: c_handle, index: i32, value: i64) -> i64;

// kernel32.dll (kernel-atomic exclusive temp-file creation, OS file-identity, clipboard global memory & dynamic imm32.dll lookup)
struct WinByHandleFileInfo {
    file_attributes: u32,      // offset 0
    creation_low: u32,         // offset 4
    creation_high: u32,        // offset 8
    last_access_low: u32,      // offset 12
    last_access_high: u32,     // offset 16
    last_write_low: u32,       // offset 20
    last_write_high: u32,      // offset 24
    volume_serial_number: u32, // offset 28
    file_size_high: u32,       // offset 32
    file_size_low: u32,        // offset 36
    number_of_links: u32,      // offset 40
    file_index_high: u32,      // offset 44
    file_index_low: u32,       // offset 48
} // exact 52 bytes, 4-byte aligned

struct WinCompositionForm {
    dw_style: u32,
    pt_current_pos: WinPoint,
    rc_area: WinRect,
}

extern "C" fn CreateFileW(
    file_name: u8^&,
    desired_access: u32,
    share_mode: u32,
    security_attrs: c_handle,
    creation_disposition: u32,
    flags_and_attrs: u32,
    template_file: c_handle,
) -> i64;
extern "C" fn WriteFile(
    file: i64,
    buffer: u8^&,
    num_bytes: u32,
    written: u32~&,
    overlapped: c_handle,
) -> i32;
extern "C" fn CloseHandle(handle: i64) -> i32;
extern "C" fn DeleteFileW(file_name: u8^&) -> i32;
extern "C" fn GetLastError() -> u32;
extern "C" fn GetCurrentDirectoryW(buffer_len: u32, buffer: u8~&) -> u32;
extern "C" fn GetFullPathNameW(
    file_name: u8^&,
    buffer_len: u32,
    buffer: u8~&,
    file_part: c_handle,
) -> u32;
extern "C" fn GetFileInformationByHandle(
    file: i64,
    info: WinByHandleFileInfo~&,
) -> i32;
extern "C" fn GetFileInformationByHandleEx(
    file: i64,
    info_class: i32,
    file_info: u8~&,
    buffer_size: u32,
) -> i32;
extern "C" fn CompareStringOrdinal(
    lp_string1: u8^&,
    cch_count1: i32,
    lp_string2: u8^&,
    cch_count2: i32,
    b_ignore_case: i32,
) -> i32;
extern "C" fn GetFileAttributesW(file_name: u8^&) -> u32;
extern "C" fn GlobalAlloc(flags: u32, bytes: usize) -> c_handle;
extern "C" fn GlobalLock(mem: c_handle) -> c_handle;
extern "C" fn GlobalUnlock(mem: c_handle) -> i32;
extern "C" fn GlobalSize(mem: c_handle) -> usize;
extern "C" fn GlobalFree(mem: c_handle) -> c_handle;
extern "C" fn LoadLibraryA(lib_name: u8^&) -> c_handle;
extern "C" fn GetProcAddress(module: c_handle, proc_name: u8^&) -> c_handle;
extern "C" fn FreeLibrary(module: c_handle) -> i32;
extern "C" fn memcpy(dst: c_handle, src: u8^&, n: usize) -> c_handle;
extern "C" fn memmove(dst: u8~&, src: c_handle, n: usize) -> c_handle;

// Runtime Win32 imm32.dll loader via kernel32 LoadLibraryA + GetProcAddress:
// Requires ZERO extra linker flags and ZERO Linux dlopen/dlsym/dlclose!
struct Imm32Api {
    lib: c_handle,
    sym_get_context: c_handle,
    sym_get_comp_str_w: c_handle,
    sym_release_context: c_handle,
    sym_set_comp_window: c_handle,
}

impl Imm32Api {
    fn load() -> Imm32Api {
        let dll_name = "imm32.dll\0";
        let s_get_ctx = "ImmGetContext\0";
        let s_get_str = "ImmGetCompositionStringW\0";
        let s_rel_ctx = "ImmReleaseContext\0";
        let s_set_win = "ImmSetCompositionWindow\0";
        var lib = c_null();
        var p_get_ctx = c_null();
        var p_get_str = c_null();
        var p_rel_ctx = c_null();
        var p_set_win = c_null();
        trust {
            lib = LoadLibraryA(dll_name[0]^);
            if lib != c_null() {
                p_get_ctx = GetProcAddress(lib, s_get_ctx[0]^);
                p_get_str = GetProcAddress(lib, s_get_str[0]^);
                p_rel_ctx = GetProcAddress(lib, s_rel_ctx[0]^);
                p_set_win = GetProcAddress(lib, s_set_win[0]^);
            }
        }
        return Imm32Api {
            lib: lib,
            sym_get_context: p_get_ctx,
            sym_get_comp_str_w: p_get_str,
            sym_release_context: p_rel_ctx,
            sym_set_comp_window: p_set_win,
        };
    }

    fn is_available(self^) -> bool {
        return self.lib != c_null()
            && self.sym_get_context != c_null()
            && self.sym_get_comp_str_w != c_null()
            && self.sym_release_context != c_null();
    }

    fn get_context(self^, hwnd: c_handle) -> c_handle {
        if self.sym_get_context == c_null() {
            return c_null();
        }
        var h = self.sym_get_context;
        trust {
            let f = (h.^&.cast.<fn(c_handle) -> c_handle>()).*;
            return f(hwnd);
        }
    }

    fn release_context(self^, hwnd: c_handle, himc: c_handle) {
        if self.sym_release_context == c_null() || himc == c_null() {
            return;
        }
        var h = self.sym_release_context;
        trust {
            let f = (h.^&.cast.<fn(c_handle, c_handle) -> i32>()).*;
            let _ = f(hwnd, himc);
        }
    }

    fn query_comp_str_len(self^, himc: c_handle, gcs_flag: u32) -> i32 {
        if self.sym_get_comp_str_w == c_null() || himc == c_null() {
            return 0;
        }
        var h = self.sym_get_comp_str_w;
        trust {
            let f = (h.^&.cast.<fn(c_handle, u32, c_handle, u32) -> i32>()).*;
            return f(himc, gcs_flag, c_null(), 0u32);
        }
    }

    fn read_comp_str_utf16(self^, himc: c_handle, gcs_flag: u32) -> (Vec<u8>, i64) {
        var out: Vec<u8> = Vec.new();
        let byte_len = self.query_comp_str_len(himc, gcs_flag);
        if byte_len <= 0 || byte_len > 65536 {
            return (out, 0);
        }
        let n = i64(byte_len);
        let _ = out.reserve(n);
        var z: i64 = 0;
        while z < n {
            out.push(0u8);
            z += 1;
        }
        var h = self.sym_get_comp_str_w;
        var got: i32 = 0;
        {
            let m = out.as_mut_slice();
            trust {
                let f = (h.^&.cast.<fn(c_handle, u32, u8~&, u32) -> i32>()).*;
                got = f(himc, gcs_flag, m[0]~, u32(n));
            }
        }
        if got <= 0 {
            out.clear();
            return (out, 0);
        }
        let eff = if i64(got) > n { n } else { i64(got) };
        return (out, eff / 2);
    }

    fn read_cursor_pos_utf16(self^, himc: c_handle) -> i64 {
        let pos = self.query_comp_str_len(himc, win32.gcs_cursorpos());
        return if pos >= 0 { i64(pos) } else { 0 };
    }

    fn set_caret_point(self^, hwnd: c_handle, x_px: i32, y_px: i32) {
        if !self.is_available() || self.sym_set_comp_window == c_null() {
            return;
        }
        let himc = self.get_context(hwnd);
        if himc == c_null() {
            return;
        }
        let cf = WinCompositionForm {
            dw_style: win32.cfs_point(),
            pt_current_pos: WinPoint { x: x_px, y: y_px },
            rc_area: WinRect { left: 0, top: 0, right: 0, bottom: 0 },
        };
        var h = self.sym_set_comp_window;
        trust {
            let f = (h.^&.cast.<fn(c_handle, WinCompositionForm^&) -> i32>()).*;
            let _ = f(himc, cf^);
        }
        self.release_context(hwnd, himc);
    }
}

impl Drop for Imm32Api {
    fn drop(self~) {
        if self.lib != c_null() {
            let l = self.lib;
            self.lib = c_null();
            trust {
                let _ = FreeLibrary(l);
            }
        }
    }
}

// Real Win32 CF_UNICODETEXT clipboard write driven by shared `win32.Win32ClipboardWriteFsm`:
//   1. UTF-16LE + 2-byte NUL already encoded & validated (<= 2 MiB + 2 = 2,097,154 bytes)
//   2. GlobalAlloc(GMEM_MOVEABLE, byte_len) -> if null, return error immediately (old clipboard untouched!)
//   3. GlobalLock(hmem) -> if null, GlobalFree(hmem) and return error (old clipboard untouched!)
//   4. Copy UTF-16LE + NUL bytes into locked memory, then GlobalUnlock(hmem)
//   5. ONLY NOW OpenClipboard(window) -> if 0, GlobalFree(hmem) and return error (old clipboard untouched!)
//   6. EmptyClipboard() -> CHECK return value (!= 0)! If 0, GlobalFree(hmem), CloseClipboard(), return error (old clipboard untouched!)
//   7. SetClipboardData(CF_UNICODETEXT, hmem) -> if null, GlobalFree(hmem), CloseClipboard(), return error
//      (note: SetClipboardData happens AFTER EmptyClipboard succeeded, so Windows already cleared the old clipboard;
//       `Win32ClipboardWriteOutcome.SetDataFailed.old_clipboard_preserved()` honestly reports `false`.
//       If SetClipboardData succeeds, OS owns hmem — NEVER GlobalFree!)
//   8. CloseClipboard() and return success!
fn win32_os_clipboard_write_utf16le(window: c_handle, wide_nul: [u8]^) -> bool {
    var fsm = win32.Win32ClipboardWriteFsm.new(wide_nul);
    var hmem = c_null();
    var locked_ptr = c_null();
    var guard: i32 = 0;
    while guard < 16 {
        guard += 1;
        let act = fsm.next_action();
        act match {
            win32.Win32ClipboardWriteAction.Alloc(n) => {
                trust {
                    hmem = GlobalAlloc(win32.gmem_moveable(), usize(n));
                }
                fsm.report_alloc(hmem != c_null());
            }
            win32.Win32ClipboardWriteAction.Lock => {
                trust {
                    locked_ptr = GlobalLock(hmem);
                }
                fsm.report_lock(locked_ptr != c_null());
            }
            win32.Win32ClipboardWriteAction.CopyAndUnlock => {
                trust {
                    let _ = memcpy(locked_ptr, wide_nul[0]^, usize(wide_nul.len()));
                    let _ = GlobalUnlock(hmem);
                }
                locked_ptr = c_null();
                fsm.report_copy_and_unlock();
            }
            win32.Win32ClipboardWriteAction.Open => {
                var opened: i32 = 0;
                trust {
                    opened = OpenClipboard(window);
                }
                fsm.report_open(opened != 0);
            }
            win32.Win32ClipboardWriteAction.Empty => {
                var emptied: i32 = 0;
                trust {
                    emptied = EmptyClipboard();
                }
                fsm.report_empty(emptied != 0);
            }
            win32.Win32ClipboardWriteAction.SetData => {
                var placed = c_null();
                trust {
                    placed = SetClipboardData(win32.cf_unicodetext(), hmem);
                }
                if placed != c_null() {
                    // Ownership transferred to Windows OS; clear local handle so we never free it.
                    hmem = c_null();
                    fsm.report_set_data(true);
                } else {
                    fsm.report_set_data(false);
                }
            }
            win32.Win32ClipboardWriteAction.FreeHmem => {
                if hmem != c_null() {
                    let to_free = hmem;
                    hmem = c_null();
                    trust {
                        let _ = GlobalFree(to_free);
                    }
                }
                fsm.report_free_hmem();
            }
            win32.Win32ClipboardWriteAction.Close => {
                trust {
                    let _ = CloseClipboard();
                }
                fsm.report_close();
            }
            win32.Win32ClipboardWriteAction.Done(outcome) => {
                return outcome.is_ok();
            }
        };
    }
    return false;
}

struct Win32RawClipboardRead {
    bytes: Vec<u8>,
    total_global_size: i64,
}

// Real Win32 CF_UNICODETEXT clipboard read (OpenClipboard -> GetClipboardData -> GlobalSize ->
// bounded <= 2 MiB + 2-byte NUL GlobalLock copy). Preserves real `GlobalSize` so `win32_clipboard_decode_cf_unicodetext_checked`
// can verify an in-bounds UTF-16LE NUL terminator (including exact 1 MiB ASCII + 2-byte NUL = 2,097,154 bytes)
// and reject over-cap payloads with PayloadTooLarge!
fn win32_os_clipboard_read_utf16le(window: c_handle) -> Option<Win32RawClipboardRead> {
    let max_cap = win32.win32_clipboard_max_utf16_bytes();
    var out: Vec<u8> = Vec.new();
    var total_size: i64 = 0;
    var ok = false;
    trust {
        if OpenClipboard(window) != 0 {
            let hmem = GetClipboardData(win32.cf_unicodetext());
            if hmem != c_null() {
                let sz = GlobalSize(hmem);
                total_size = if sz > 2147483647usize { max_cap + 2 } else { i64(sz) };
                let copy_bytes: i64 = if total_size > max_cap { max_cap } else { total_size };
                if copy_bytes > 0 {
                    let src = GlobalLock(hmem);
                    if src != c_null() {
                        let _ = out.reserve(copy_bytes);
                        var z: i64 = 0;
                        while z < copy_bytes {
                            out.push(0u8);
                            z += 1;
                        }
                        let m = out.as_mut_slice();
                        let _ = memmove(m[0]~, src, usize(copy_bytes));
                        let _ = GlobalUnlock(hmem);
                        ok = true;
                    }
                } else {
                    // Empty HGLOBAL (0 bytes) — return to checked decoder for explicit UnterminatedUtf16 rejection.
                    ok = true;
                }
            }
            let _ = CloseClipboard();
        }
    }
    if !ok {
        return Option.<Win32RawClipboardRead>.None();
    }
    return Option.<Win32RawClipboardRead>.Some(Win32RawClipboardRead {
        bytes: out,
        total_global_size: total_size,
    });
}

// Real Win32 OS leaf-name equivalence comparator using kernel32 `CompareStringOrdinal`
// (handles full NTFS/Unicode case-folding including Cyrillic, Greek, etc., while respecting
// per-directory case sensitivity via `policy`).
// Fail-closed (`true`) if UTF-16 encoding or `CompareStringOrdinal` reports an error (`0`).
pub fn win32_leaf_names_conflict(
    a_leaf: [u8]^,
    b_leaf: [u8]^,
    policy: zui_inspector_core.PathMatchPolicy,
) -> bool {
    if a_leaf.len() == 0 || b_leaf.len() == 0 {
        return true;
    }
    let sa = if policy.is_windows() {
        zui_inspector_core.win_trim_leaf_slice(a_leaf)
    } else {
        a_leaf
    };
    let sb = if policy.is_windows() {
        zui_inspector_core.win_trim_leaf_slice(b_leaf)
    } else {
        b_leaf
    };
    let wa = win32.encode_utf16_le_nul(sa);
    let wb = win32.encode_utf16_le_nul(sb);
    let was = wa.as_slice();
    let wbs = wb.as_slice();
    if was.len() < 2 || wbs.len() < 2 {
        return true;
    }
    let cch_a = i32((was.len() / 2) - 1);
    let cch_b = i32((wbs.len() / 2) - 1);
    let ignore_case: i32 = if policy.is_windows() { 1 } else { 0 };
    let cmp = trust {
        CompareStringOrdinal(was[0]^, cch_a, wbs[0]^, cch_b, ignore_case)
    };
    if cmp == 0 {
        return true;
    }
    return cmp == 2; // CSTR_EQUAL = 2
}

fn win32_current_working_dir_utf8() -> Vec<u8> {
    var wbuf: [u8; 8192] = [0u8; 8192];
    var n: u32 = 0u32;
    trust {
        n = GetCurrentDirectoryW(4096u32, wbuf[0]~);
    }
    if n > 0u32 && n < 4096u32 {
        return win32.decode_utf16_le_units(wbuf[0..8192], i64(n));
    }
    if n >= 4096u32 {
        let cap_units = i64(n) + 1;
        var dyn_buf: Vec<u8> = Vec.new();
        let _ = dyn_buf.reserve(cap_units * 2);
        var z: i64 = 0;
        while z < cap_units * 2 {
            dyn_buf.push(0u8);
            z += 1;
        }
        let m = dyn_buf.as_mut_slice();
        var n2: u32 = 0u32;
        trust {
            n2 = GetCurrentDirectoryW(u32(cap_units), m[0]~);
        }
        if n2 > 0u32 && i64(n2) < cap_units {
            return win32.decode_utf16_le_units(dyn_buf.as_slice(), i64(n2));
        }
    }
    return zui_inspector_core.current_working_dir_bytes();
}

fn win32_full_path_utf8(raw_path: [u8]^) -> Option<Vec<u8>> {
    if raw_path.len() == 0 {
        return Option.None();
    }
    let wpath = win32.encode_utf16_le_nul(raw_path);
    let wslice = wpath.as_slice();
    if wslice.len() < 2 {
        return Option.None();
    }
    var wbuf: [u8; 8192] = [0u8; 8192];
    var n: u32 = 0u32;
    trust {
        n = GetFullPathNameW(wslice[0]^, 4096u32, wbuf[0]~, c_null());
    }
    if n > 0u32 && n < 4096u32 {
        return Option.Some(win32.decode_utf16_le_units(wbuf[0..8192], i64(n)));
    }
    if n >= 4096u32 {
        let cap_units = i64(n) + 1;
        var dyn_buf: Vec<u8> = Vec.new();
        let _ = dyn_buf.reserve(cap_units * 2);
        var z: i64 = 0;
        while z < cap_units * 2 {
            dyn_buf.push(0u8);
            z += 1;
        }
        let m = dyn_buf.as_mut_slice();
        var n2: u32 = 0u32;
        trust {
            n2 = GetFullPathNameW(wslice[0]^, u32(cap_units), m[0]~, c_null());
        }
        if n2 > 0u32 && i64(n2) < cap_units {
            return Option.Some(win32.decode_utf16_le_units(dyn_buf.as_slice(), i64(n2)));
        }
    }
    return Option.None();
}

fn is_win_dot_or_dotdot(s: [u8]^) -> bool {
    if s.len() == 1 && s[0] == 46u8 {
        return true;
    }
    if s.len() == 2 && s[0] == 46u8 && s[1] == 46u8 {
        return true;
    }
    return false;
}

// Queries Win32 file/directory identity via `CreateFileW(..., SHARE_ALL, OPEN_EXISTING,
// FILE_FLAG_BACKUP_SEMANTICS)` + `GetFileInformationByHandle` and optional per-directory
// `GetFileInformationByHandleEx(FileCaseSensitiveInfo = 23)`.
// Returns `(status, vol_serial, index_hi, index_lo, dir_case_sensitive)`:
//   status = 0 => exists and identity queried
//   status = 1 => does not exist (ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND / ERROR_INVALID_NAME / ERROR_DIRECTORY)
//   status = 2 => exists or access/sharing error (indeterminate -> fail-closed!)
//   dir_case_sensitive = 1 only when FileCaseSensitiveInfo explicitly reports FILE_CS_FLAG_CASE_SENSITIVE_DIR (1);
//   0 on standard case-insensitive directories or fallback (NEVER misclassifies case-insensitive dirs as sensitive!).
fn win32_query_handle_identity(path: [u8]^, query_case_sens: bool) -> (i32, u64, u64, u64, i32) {
    if path.len() == 0 {
        return (1, 0u64, 0u64, 0u64, -1);
    }
    let wpath = win32.encode_utf16_le_nul(path);
    let wslice = wpath.as_slice();
    if wslice.len() < 2 {
        return (2, 0u64, 0u64, 0u64, -1);
    }
    var handle: i64 = -1;
    var err: u32 = 0u32;
    let first_access: u32 = if query_case_sens { 128u32 } else { 0u32 }; // FILE_READ_ATTRIBUTES=0x80 or 0
    trust {
        // share=7 (READ|WRITE|DELETE), creation=3 (OPEN_EXISTING), flags=0x02000000 (FILE_FLAG_BACKUP_SEMANTICS)
        handle = CreateFileW(wslice[0]^, first_access, 7u32, c_null(), 3u32, 33554432u32, c_null());
        if handle == -1 || handle == 0 {
            err = GetLastError();
            if query_case_sens && err != 2u32 && err != 3u32 && err != 123u32 && err != 267u32 {
                handle = CreateFileW(wslice[0]^, 0u32, 7u32, c_null(), 3u32, 33554432u32, c_null());
                if handle == -1 || handle == 0 {
                    err = GetLastError();
                }
            }
        }
    }
    if handle == -1 || handle == 0 {
        if err == 2u32 || err == 3u32 || err == 123u32 || err == 267u32 {
            // Distinguish a dangling symlink / reparse point from a genuinely missing file:
            // CreateFileW(OPEN_EXISTING) follows reparse points and reports not-found when the
            // target is missing, whereas GetFileAttributesW inspects the link entry itself.
            // INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF (4294967295u32),
            // FILE_ATTRIBUTE_REPARSE_POINT = 0x0400 (1024u32).
            var attrs: u32 = 4294967295u32;
            trust {
                attrs = GetFileAttributesW(wslice[0]^);
            }
            if attrs != 4294967295u32 && (attrs & 1024u32) != 0u32 {
                return (2, 0u64, 0u64, 0u64, -1);
            }
            return (1, 0u64, 0u64, 0u64, -1);
        }
        return (2, 0u64, 0u64, 0u64, -1);
    }
    var info = WinByHandleFileInfo {
        file_attributes: 0u32,
        creation_low: 0u32,
        creation_high: 0u32,
        last_access_low: 0u32,
        last_access_high: 0u32,
        last_write_low: 0u32,
        last_write_high: 0u32,
        volume_serial_number: 0u32,
        file_size_high: 0u32,
        file_size_low: 0u32,
        number_of_links: 0u32,
        file_index_high: 0u32,
        file_index_low: 0u32,
    };
    var ok_info: i32 = 0;
    var cs_mode: i32 = -1;
    var cs_buf: [u8; 4] = [0u8; 4];
    trust {
        ok_info = GetFileInformationByHandle(handle, info~);
        if ok_info != 0 && query_case_sens {
            // FileCaseSensitiveInfo = 23, FILE_CASE_SENSITIVE_INFO = 4-byte ULONG Flags
            let ok_cs = GetFileInformationByHandleEx(handle, 23, cs_buf[0]~, 4u32);
            if ok_cs != 0 && (cs_buf[0] & 1u8) != 0u8 {
                cs_mode = 1;
            } else {
                cs_mode = 0;
            }
        }
        let _ = CloseHandle(handle);
    }
    if ok_info == 0 {
        return (2, 0u64, 0u64, 0u64, -1);
    }
    return (
        0,
        u64(info.volume_serial_number),
        u64(info.file_index_high),
        u64(info.file_index_low),
        cs_mode,
    );
}

fn resolve_win32_path_identity(cwd: [u8]^, raw_path: [u8]^) -> zui_inspector_core.ResolvedPathIdentity {
    if raw_path.len() == 0 {
        return zui_inspector_core.ResolvedPathIdentity.empty();
    }
    let full_path = win32_full_path_utf8(raw_path) match {
        Option.Some(fp) => fp,
        Option.None() => zui_inspector_core.normalize_path_lexical_with_policy(
            cwd,
            raw_path,
            zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive,
        ),
    };
    let (full_parent, full_leaf) = zui_inspector_core.split_parent_and_leaf(
        full_path.as_slice(),
        zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive,
    );

    // Query raw_path directly through the OS first (before any string splitting).
    let (f_rc, f_vol, f_hi, f_lo, _) = win32_query_handle_identity(raw_path, false);
    if f_rc == 0 {
        let (p_rc, p_vol, p_hi, p_lo, p_cs) = if full_parent.len() > 0 {
            win32_query_handle_identity(full_parent.as_slice(), true)
        } else {
            (1, 0u64, 0u64, 0u64, -1)
        };
        let eff_p_vol = if p_rc == 0 { p_vol } else { 0u64 };
        let eff_p_hi = if p_rc == 0 { p_hi } else { 0u64 };
        let eff_p_lo = if p_rc == 0 { p_lo } else { 0u64 };
        var id = zui_inspector_core.ResolvedPathIdentity.existing(
            f_vol,
            f_hi,
            f_lo,
            eff_p_vol,
            eff_p_hi,
            eff_p_lo,
            full_leaf,
            full_path,
        );
        if p_rc == 0 {
            id.set_parent_case_sensitive(p_cs);
        }
        return id;
    }
    if f_rc == 2 {
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(full_path);
    }

    // Target does not exist: split raw_path into `(raw_parent, raw_leaf)` WITHOUT collapsing `..`
    // in user code first so junctions/symlinks before `..` are queried through Win32 CreateFileW.
    let (raw_parent, raw_leaf) = zui_inspector_core.split_parent_and_leaf(
        raw_path,
        zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive,
    );
    if raw_leaf.len() == 0 || is_win_dot_or_dotdot(raw_leaf.as_slice()) {
        let (fp_rc, fp_vol, fp_hi, fp_lo, _) = win32_query_handle_identity(full_path.as_slice(), false);
        if fp_rc == 0 {
            return zui_inspector_core.ResolvedPathIdentity.existing(
                fp_vol,
                fp_hi,
                fp_lo,
                0u64,
                0u64,
                0u64,
                full_leaf,
                full_path,
            );
        }
        if fp_rc == 2 {
            return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(full_path);
        }
        return zui_inspector_core.ResolvedPathIdentity.missing_parent(full_leaf, full_path);
    }

    var p_rc: i32 = 1;
    var p_vol: u64 = 0u64;
    var p_hi: u64 = 0u64;
    var p_lo: u64 = 0u64;
    var p_cs: i32 = -1;
    if raw_parent.len() > 0 {
        let (r1, v1, h1, l1, c1) = win32_query_handle_identity(raw_parent.as_slice(), true);
        p_rc = r1;
        p_vol = v1;
        p_hi = h1;
        p_lo = l1;
        p_cs = c1;
        if p_rc == 1 && full_parent.len() > 0 {
            let (r2, v2, h2, l2, c2) = win32_query_handle_identity(full_parent.as_slice(), true);
            p_rc = r2;
            p_vol = v2;
            p_hi = h2;
            p_lo = l2;
            p_cs = c2;
        }
    } else if full_parent.len() > 0 {
        let (r2, v2, h2, l2, c2) = win32_query_handle_identity(full_parent.as_slice(), true);
        p_rc = r2;
        p_vol = v2;
        p_hi = h2;
        p_lo = l2;
        p_cs = c2;
    } else {
        let (r3, v3, h3, l3, c3) = win32_query_handle_identity(".", true);
        p_rc = r3;
        p_vol = v3;
        p_hi = h3;
        p_lo = l3;
        p_cs = c3;
    }

    if p_rc == 0 {
        var id = zui_inspector_core.ResolvedPathIdentity.missing_with_parent(
            p_vol,
            p_hi,
            p_lo,
            raw_leaf,
            full_path,
        );
        id.set_parent_case_sensitive(p_cs);
        return id;
    }
    if p_rc == 2 {
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(full_path);
    }
    return zui_inspector_core.ResolvedPathIdentity.missing_parent(raw_leaf, full_path);
}

// ===== 2. Kernel-Atomic Win32 Exclusive Temp-File Creator (`CREATE_NEW = 1u32`) =====
// Contract matches `zui_inspector_core.write_file_atomic_exclusive_with`:
//   0 => brand-new file exclusively created and all bytes written
//   1 => ERROR_FILE_EXISTS (80) or ERROR_ALREADY_EXISTS (183); existing file untouched
//   2 => unrecoverable I/O error; deletes ONLY a file exclusively created by THIS call

pub fn win32_exclusive_create_file(tmp_path: [u8]^, data: [u8]^) -> i32 {
    if tmp_path.len() == 0 {
        return 2;
    }
    var i: i64 = 0;
    while i < tmp_path.len() {
        if tmp_path[i] == 0u8 {
            return 2;
        }
        i += 1;
    }

    let wpath = win32.encode_utf16_le_nul(tmp_path);
    let wslice = wpath.as_slice();
    if wslice.len() < 2 {
        return 2;
    }

    // GENERIC_WRITE = 0x40000000u32, CREATE_NEW = 1u32, FILE_ATTRIBUTE_NORMAL = 128u32
    var handle: i64 = -1;
    var err: u32 = 0u32;
    trust {
        handle = CreateFileW(
            wslice[0]^,
            1073741824u32,
            0u32,
            c_null(),
            1u32,
            128u32,
            c_null(),
        );
        if handle == -1 || handle == 0 {
            err = GetLastError();
        }
    }
    if handle == -1 || handle == 0 {
        if err == 80u32 || err == 183u32 {
            return 1;
        }
        return 2;
    }

    var written_total: i64 = 0;
    var ok = true;
    while written_total < data.len() {
        let rem = data.len() - written_total;
        let chunk_req: u32 = if rem > 1073741824 { 1073741824u32 } else { u32(rem) };
        var chunk_written: u32 = 0u32;
        let w_ok = trust {
            WriteFile(handle, data[written_total]^, chunk_req, chunk_written~, c_null())
        };
        if w_ok == 0 || chunk_written == 0u32 {
            ok = false;
            break;
        }
        written_total += i64(chunk_written);
    }

    let close_ok = trust { CloseHandle(handle) };
    if !ok || close_ok == 0 {
        // ONLY unlink because CreateFileW(..., CREATE_NEW, ...) exclusively created THIS file!
        trust {
            let _ = DeleteFileW(wslice[0]^);
        }
        return 2;
    }
    return 0;
}

// ===== 3. RAII Window / Class Guards & Win32 Helpers =====

struct RegisteredClass {
    instance: c_handle,
    class_utf16: Vec<u8>,
}

impl Drop for RegisteredClass {
    fn drop(self~) {
        let view = self.class_utf16.as_slice();
        if view.len() >= 2 {
            trust {
                let _ = UnregisterClassW(view[0]^, self.instance);
            }
        }
    }
}

struct OwnedWindow {
    raw: c_handle,
}

impl Drop for OwnedWindow {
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
    let wide = win32.encode_utf16_le_nul(title_utf8);
    let view = wide.as_slice();
    if view.len() >= 2 {
        trust {
            let _ = SetWindowTextW(window, view[0]^);
        }
    }
}

fn query_client_size(window: c_handle, fallback_w: i64, fallback_h: i64) -> (i64, i64) {
    var client = WinRect {
        left: 0,
        top: 0,
        right: i32(fallback_w),
        bottom: i32(fallback_h),
    };
    trust {
        let _ = GetClientRect(window, client~);
    }
    let cw = if client.right > client.left { i64(client.right - client.left) } else { fallback_w };
    let ch = if client.bottom > client.top { i64(client.bottom - client.top) } else { fallback_h };
    return (cw, ch);
}

fn current_key_modifiers() -> zui_abi.Modifiers {
    var shift = false;
    var ctrl = false;
    var alt = false;
    trust {
        // High bit (sign bit of signed i16) indicates key is currently down.
        shift = GetKeyState(16) < 0i16;   // VK_SHIFT
        ctrl = GetKeyState(17) < 0i16;    // VK_CONTROL
        alt = GetKeyState(18) < 0i16;     // VK_MENU
    }
    return zui_abi.Modifiers.new(shift, ctrl, alt, false);
}

// Synchronous WndProc -> main-loop IME bridge stored in GWLP_USERDATA (-21).
// Lifetime invariant: `AttachedWndProcBridge.drop()` clears GWLP_USERDATA back to 0 BEFORE
// `OwnedWindow.drop()` calls DestroyWindow, and `WndProcImeBridge` outlives `OwnedWindow`.
struct WndProcImeBridge {
    imm32: Imm32Api,
    ime_queue: win32.Win32ImeEventQueue,
}

struct AttachedWndProcBridge {
    window: c_handle,
}

impl Drop for AttachedWndProcBridge {
    fn drop(self~) {
        if self.window != c_null() {
            let w = self.window;
            self.window = c_null();
            trust {
                let _ = SetWindowLongPtrW(w, -21, 0);
            }
        }
    }
}

fn wnd_proc_bridge_to_i64(p: WndProcImeBridge~&) -> i64 {
    var x = p;
    trust {
        return (x.^&.cast.<i64>()).*;
    }
}

fn wndproc_enqueue_ime_start(bridge: WndProcImeBridge~) {
    bridge.ime_queue.enqueue_start();
}

fn wndproc_enqueue_ime_end(bridge: WndProcImeBridge~) {
    bridge.ime_queue.enqueue_end();
}

// Synchronously extract GCS_RESULTSTR and GCS_COMPSTR + GCS_CURSORPOS during WM_IME_COMPOSITION
// while IMM32 guarantees the composition buffer matches this exact message, decode to immutable
// UTF-8 immediately, and enqueue ordered QueuedImeEvent entries in strict FIFO order.
fn wndproc_extract_and_enqueue_ime_comp(
    window: c_handle,
    bridge: WndProcImeBridge~,
    gcs_flags: u32,
) {
    var comp_buf: Vec<u8> = Vec.new();
    var comp_units: i64 = 0;
    var res_buf: Vec<u8> = Vec.new();
    var res_units: i64 = 0;
    var cur_u16: i64 = 0;
    if gcs_flags != 0u32 && bridge.imm32.is_available() {
        let himc = bridge.imm32.get_context(window);
        if himc != c_null() {
            if (gcs_flags & win32.gcs_resultstr()) != 0u32 {
                let r_pair = bridge.imm32.read_comp_str_utf16(himc, win32.gcs_resultstr());
                res_buf = r_pair.0;
                res_units = r_pair.1;
            }
            if (gcs_flags & win32.gcs_compstr()) != 0u32 {
                let c_pair = bridge.imm32.read_comp_str_utf16(himc, win32.gcs_compstr());
                comp_buf = c_pair.0;
                comp_units = c_pair.1;
            }
            if (gcs_flags & win32.gcs_cursorpos()) != 0u32 {
                cur_u16 = bridge.imm32.read_cursor_pos_utf16(himc);
            }
            bridge.imm32.release_context(window, himc);
        }
    }
    let _ = bridge.ime_queue.enqueue_composition_utf16(
        gcs_flags,
        comp_buf.as_slice(),
        comp_units,
        cur_u16,
        res_buf.as_slice(),
        res_units,
    );
}

// Custom app-private messages forwarded from synchronous WndProc callbacks into GetMessageW loop.
fn wm_app_resize() -> i32 { return 32769; }       // WM_APP + 1
fn wm_app_close() -> i32 { return 32770; }        // WM_APP + 2
fn wm_app_dpi_changed() -> i32 { return 32771; }  // WM_APP + 3
fn wm_app_ime_wake() -> i32 { return 32772; }     // WM_APP + 4 (wakes loop to drain synchronous IME queue)
fn wm_app_killfocus() -> i32 { return 32775; }    // WM_APP + 7

fn inspector_wnd_proc(window: c_handle, message: i32, wparam: i64, lparam: i64) -> i64 {
    trust {
        if message == 5 {
            // WM_SIZE is sent synchronously; forward client (w, h) to the main loop.
            let new_w = lparam & 65535;
            let new_h = (lparam >> 16) & 65535;
            let _ = PostMessageW(window, 32769, new_w, new_h);
            return 0;
        }
        if message == 736 {
            // WM_DPICHANGED: apply suggested window rect via SetWindowPos (SWP_NOZORDER|SWP_NOACTIVATE=20)
            // and forward new DPI + suggested size into main loop.
            var sw: i64 = 0;
            var sh: i64 = 0;
            if lparam != 0 {
                var lp = lparam;
                let rc_ptr = (lp.^&.cast.<WinRect^&>()).*;
                let rc = rc_ptr.*;
                let rx = rc.left;
                let ry = rc.top;
                let rw = rc.right - rc.left;
                let rh = rc.bottom - rc.top;
                if rw > 0 && rh > 0 {
                    let _ = SetWindowPos(window, c_null(), rx, ry, rw, rh, 20u32);
                    sw = i64(rw);
                    sh = i64(rh);
                }
            }
            let _ = PostMessageW(window, 32771, wparam, win32.win32_pack_lparam(sw, sh));
            return 0;
        }
        if message == 269 {
            // WM_IME_STARTCOMPOSITION: enqueue Start synchronously in FIFO order.
            let raw_ptr = GetWindowLongPtrW(window, -21);
            if raw_ptr != 0 {
                var rp = raw_ptr;
                let bp = (rp.^&.cast.<WndProcImeBridge~&>()).*;
                wndproc_enqueue_ime_start(bp.*~);
                let _ = PostMessageW(window, 32772, 0, 0);
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 271 {
            // WM_IME_COMPOSITION: synchronously extract GCS_RESULTSTR / GCS_COMPSTR / GCS_CURSORPOS
            // from IMM32 while this exact message is active, decode to immutable UTF-8, and enqueue!
            let raw_ptr = GetWindowLongPtrW(window, -21);
            if raw_ptr != 0 {
                var rp = raw_ptr;
                let bp = (rp.^&.cast.<WndProcImeBridge~&>()).*;
                let gcs_flags = u32(lparam & 4294967295);
                wndproc_extract_and_enqueue_ime_comp(window, bp.*~, gcs_flags);
                let _ = PostMessageW(window, 32772, 0, 0);
            }
            if lparam == 0 || (lparam & 2056) != 0 {
                // Suppress duplicate DefWindowProcW WM_CHAR synthesis for GCS_RESULTSTR/GCS_COMPSTR.
                return 0;
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 270 {
            // WM_IME_ENDCOMPOSITION: enqueue End synchronously in FIFO order.
            let raw_ptr = GetWindowLongPtrW(window, -21);
            if raw_ptr != 0 {
                var rp = raw_ptr;
                let bp = (rp.^&.cast.<WndProcImeBridge~&>()).*;
                wndproc_enqueue_ime_end(bp.*~);
                let _ = PostMessageW(window, 32772, 0, 0);
            }
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 8 {
            // WM_KILLFOCUS
            let _ = PostMessageW(window, 32775, 0, 0);
            return DefWindowProcW(window, message, wparam, lparam);
        }
        if message == 20 {
            // WM_ERASEBKGND: suppress GDI background erase flicker; StretchDIBits paints full client.
            return 1;
        }
        if message == 16 {
            // WM_CLOSE: forward cleanly to the main loop so RAII destroys window & saves prefs/PPM.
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

// ===== 4. Checked Single-Path Render -> DIB Package -> StretchDIBits -> Commit =====

fn paint_and_present_frame(
    window: c_handle,
    host: win32.Win32Host~,
    core: zui_inspector_core.InspectorCore~,
) -> bool {
    if host.driver.dirty_layout {
        core.dirty_layout = true;
    }
    if host.driver.dirty_paint {
        core.dirty_paint = true;
    }

    let bundle = core.render_frame_bundle_with_writer(
        host.driver~,
        "",
        win32_exclusive_create_file,
    );
    let cand = zui_host.PresentCandidate.from_credential(bundle.surface.credential);
    let pkg = host.package_dib_checked(cand, bundle.surface^);

    var paint = WinPaint {
        dc: c_null(),
        erase: 0,
        area: WinRect { left: 0, top: 0, right: 0, bottom: 0 },
        restore: 0,
        update: 0,
        reserved: [0u8,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],
    };

    var blitted = false;
    if pkg.0.is_accepted() {
        pkg.1 match {
            Option.Some(pkt) => {
                trust {
                    let dc = BeginPaint(window, paint~);
                    if dc == c_null() {
                        PostQuitMessage(21);
                        return false;
                    }
                    var client = WinRect {
                        left: 0,
                        top: 0,
                        right: i32(pkt.width),
                        bottom: i32(pkt.height),
                    };
                    let _ = GetClientRect(window, client~);
                    let dest_w = if client.right > client.left { client.right - client.left } else { i32(pkt.width) };
                    let dest_h = if client.bottom > client.top { client.bottom - client.top } else { i32(pkt.height) };
                    let pixels = pkt.bgra_bytes.as_slice();
                    if pkt.width > 0 && pkt.height > 0 && pixels.len() >= pkt.width * pkt.height * 4 {
                        let bmi = WinBitmapInfo {
                            bi_size: 40u32,
                            bi_width: pkt.header.bi_width,
                            bi_height: pkt.header.bi_height, // negative = top-down 32-bit BGRA
                            bi_planes: pkt.header.bi_planes,
                            bi_bit_count: pkt.header.bi_bit_count,
                            bi_compression: pkt.header.bi_compression,
                            bi_size_image: pkt.header.bi_size_image,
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
                            i32(pkt.width),
                            i32(pkt.height),
                            pixels[0]^,
                            bmi^,
                            win32.win32_dib_rgb_colors(),
                            win32.win32_srccopy(),
                        );
                        if lines > 0 {
                            blitted = true;
                        }
                    }
                    let _ = EndPaint(window, paint^);
                }
                if blitted {
                    let committed = host.present_dib_packet(cand, pkt);
                    return committed.is_accepted();
                }
                return false;
            }
            Option.None() => {}
        };
    }

    // Always validate the Win32 update region with BeginPaint/EndPaint so WM_PAINT never spins.
    trust {
        let dc = BeginPaint(window, paint~);
        if dc != c_null() {
            let _ = EndPaint(window, paint^);
        }
    }
    return false;
}

fn post_click_node_center(
    window: c_handle,
    core: zui_inspector_core.InspectorCore^,
    scale: f64,
    node_id: u64,
) -> bool {
    let idx = core.tree.find_index_by_node_id(node_id);
    if idx < 0 {
        return false;
    }
    let nd = core.tree.nodes.as_slice()[idx]^;
    if nd.hidden || nd.rect.is_empty() {
        return false;
    }
    let s = if scale > 0.0 { scale } else { 1.0 };
    let cx = i64(zui_abi.f64_round((nd.rect.x + nd.rect.w * 0.5) * s));
    let cy = i64(zui_abi.f64_round((nd.rect.y + nd.rect.h * 0.5) * s));
    let lp = win32.win32_pack_lparam(cx, cy);
    trust {
        let _ = PostMessageW(window, 512, 0, lp); // WM_MOUSEMOVE
        let _ = PostMessageW(window, 513, 1, lp); // WM_LBUTTONDOWN (MK_LBUTTON=1)
        let _ = PostMessageW(window, 514, 0, lp); // WM_LBUTTONUP
    }
    return true;
}

fn pump_live_win32_clipboard(
    window: c_handle,
    host: win32.Win32Host~,
    core: zui_inspector_core.InspectorCore~,
    ts_ns: u64,
) -> bool {
    var changed = false;
    var writes_done: i32 = 0;
    while writes_done < 8 {
        host.take_pending_clipboard_write_utf16le() match {
            Option.Some(pair) => {
                let ticket = pair.0;
                let wide = pair.1;
                let ok_os = win32_os_clipboard_write_utf16le(window, wide.as_slice());
                let _ = host.driver.services.fulfill(ticket, "", ok_os);
                writes_done += 1;
            }
            Option.None() => { break; }
        };
    }

    var reads_done: i32 = 0;
    while reads_done < 8 {
        host.peek_pending_clipboard_read_ticket() match {
            Option.Some(ticket) => {
                win32_os_clipboard_read_utf16le(window) match {
                    Option.Some(raw) => {
                        let (ok_read, _decode_err) = host.fulfill_clipboard_read_utf16le_checked(
                            ticket,
                            raw.bytes.as_slice(),
                            raw.total_global_size,
                            win32.win32_clipboard_max_utf16_bytes(),
                            true,
                        );
                        if ok_read {
                            if core.swap_editor.apply_paste_completion(host.driver.services^, ticket, ts_ns) {
                                core.mark_layout_dirty(host.driver~);
                                changed = true;
                            } else if core.search_editor.apply_paste_completion(host.driver.services^, ticket, ts_ns) {
                                core.request_filter_update(host.driver~);
                                changed = true;
                            }
                        }
                    }
                    Option.None() => {
                        let _ = host.fulfill_clipboard_read_utf16le_checked(
                            ticket,
                            "",
                            0,
                            win32.win32_clipboard_max_utf16_bytes(),
                            false,
                        );
                    }
                };
                reads_done += 1;
            }
            Option.None() => { break; }
        };
    }
    return changed;
}

fn position_ime_candidate_window(
    window: c_handle,
    imm32: Imm32Api^,
    host: win32.Win32Host^,
    core: zui_inspector_core.InspectorCore^,
) {
    let sc = if host.driver.env.scale > 0.0 { host.driver.env.scale } else { 1.0 };
    var target_id: u64 = 0u64;
    if core.is_swap_input_focused() {
        target_id = core.swap_input_el.node_id;
    } else if core.is_search_focused() {
        target_id = core.search_el.node_id;
    }
    if target_id == 0u64 {
        return;
    }
    let idx = core.tree.find_index_by_node_id(target_id);
    if idx < 0 {
        return;
    }
    let r = core.tree.nodes.as_slice()[idx].rect;
    let px = i32(zui_abi.f64_round((r.x + 8.0) * sc));
    let py = i32(zui_abi.f64_round((r.y + r.h) * sc));
    imm32.set_caret_point(window, px, py);
}

fn apply_ime_event_to_core(
    host: win32.Win32Host~,
    core: zui_inspector_core.InspectorCore~,
    ev: win32.Win32ImeEvent^,
    ts_ns: u64,
) -> bool {
    if core.is_swap_input_focused() {
        return ev.kind match {
            win32.Win32ImeEventKind.UpdatePreedit => {
                let _ = core.swap_editor.set_ime_preedit(ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte);
                core.mark_layout_dirty(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CommitResult => {
                let _ = core.swap_editor.commit_ime_preedit(ev.result_utf8.as_slice(), ts_ns);
                core.mark_layout_dirty(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CommitAndPreedit => {
                let _ = core.swap_editor.commit_ime_preedit(ev.result_utf8.as_slice(), ts_ns);
                let _ = core.swap_editor.set_ime_preedit(ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte);
                core.mark_layout_dirty(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CancelComposition => {
                let _ = core.swap_editor.cancel_ime_preedit();
                core.mark_layout_dirty(host.driver~);
                true
            }
            _ => false,
        };
    }
    if core.is_search_focused() {
        return ev.kind match {
            win32.Win32ImeEventKind.UpdatePreedit => {
                let _ = core.search_editor.set_ime_preedit(ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte);
                core.mark_layout_dirty(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CommitResult => {
                let _ = core.search_editor.commit_ime_preedit(ev.result_utf8.as_slice(), ts_ns);
                core.request_filter_update(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CommitAndPreedit => {
                let _ = core.search_editor.commit_ime_preedit(ev.result_utf8.as_slice(), ts_ns);
                let _ = core.search_editor.set_ime_preedit(ev.preedit_utf8.as_slice(), ev.preedit_cursor_utf8_byte);
                core.request_filter_update(host.driver~);
                true
            }
            win32.Win32ImeEventKind.CancelComposition => {
                let _ = core.search_editor.cancel_ime_preedit();
                core.mark_layout_dirty(host.driver~);
                true
            }
            _ => false,
        };
    }
    return false;
}

fn handle_core_side_effects(
    window: c_handle,
    host: win32.Win32Host~,
    core: zui_inspector_core.InspectorCore~,
    res: zui_inspector_core.InputResult,
    ts_ns: u64,
) -> bool {
    if res.wants_clipboard_copy {
        let loc = core.format_selected_location();
        core.last_copied_location = zui_data.clone_string_safe(loc^);
        let tok = host.driver.mint_gesture_token(ts_ns);
        let _ = host.request_clipboard_write(
            tok,
            core.copy_loc_el.binding.node_gen,
            core.copy_loc_el.slot,
            core.copy_loc_el.binding.binding_gen,
            string.as_bytes(loc^),
        );
    }
    return pump_live_win32_clipboard(window, host, core, ts_ns);
}

// ===== 5. CLI Parsing & Main Entrypoint =====

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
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

fn parse_i64_ascii(s: [u8]^) -> i64 {
    if s.len() == 0 {
        return -1;
    }
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        let ch = s[i];
        if ch < 48u8 || ch > 57u8 {
            return -1;
        }
        acc = acc * 10 + i64(ch - 48u8);
        i += 1;
    }
    return acc;
}

fn is_env_smoke_enabled() -> bool {
    return env.get("ZUI_WIN32_SMOKE") match {
        Option.None() => false,
        Option.Some(val) => {
            let s = val.as_slice();
            s.len() == 1 && s[0] == 49u8
        }
    };
}

fn print_usage() {
    let _ = io.println("Usage: inspector_win32_live [--a PATH] [--b PATH] [--prefs PATH] [--ppm PATH] [--width W] [--height H] [--smoke]");
    let _ = io.println("  --a <path>      Baseline .zrec recording path");
    let _ = io.println("  --b <path>      Candidate .zrec recording path (requires --a)");
    let _ = io.println("  --prefs <path>  Persistent layout/theme/filter preferences file");
    let _ = io.println("  --ppm <path>    Export final frame PPM via Win32 CREATE_NEW atomic write");
    let _ = io.println("  --width <px>    Initial window width (default 960, min 320)");
    let _ = io.println("  --height <px>   Initial window height (default 540, min 240)");
    let _ = io.println("  --smoke         Automated live Win32 HWND smoke test (also ZUI_WIN32_SMOKE=1)");
}

pub fn main() -> i32 {
    let argc = env.arg_count();
    var path_a: Vec<u8> = Vec.new();
    var path_b: Vec<u8> = Vec.new();
    var prefs_arg: Vec<u8> = Vec.new();
    var ppm_arg: Vec<u8> = Vec.new();
    var win_w: i64 = 960;
    var win_h: i64 = 540;
    var smoke_mode = is_env_smoke_enabled();

    var arg_i: i64 = 1;
    while arg_i < argc {
        env.arg(arg_i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--help") || bytes_eq(s, "-h") {
                    print_usage();
                    return 0;
                } else if bytes_eq(s, "--a") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match { Option.Some(v) => { path_a = v; } Option.None() => {} };
                } else if bytes_eq(s, "--b") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match { Option.Some(v) => { path_b = v; } Option.None() => {} };
                } else if bytes_eq(s, "--prefs") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match { Option.Some(v) => { prefs_arg = v; } Option.None() => {} };
                } else if bytes_eq(s, "--ppm") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match { Option.Some(v) => { ppm_arg = v; } Option.None() => {} };
                } else if bytes_eq(s, "--width") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match {
                        Option.Some(v) => {
                            let w = parse_i64_ascii(v.as_slice());
                            if w >= 320 { win_w = w; }
                        }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--height") && arg_i + 1 < argc {
                    arg_i += 1;
                    env.arg(arg_i) match {
                        Option.Some(v) => {
                            let h = parse_i64_ascii(v.as_slice());
                            if h >= 240 { win_h = h; }
                        }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--smoke") || bytes_eq(s, "--smoke-hwnd") {
                    smoke_mode = true;
                } else {
                    let _ = io.println("错误: 未知命令行参数（使用 --help 查看用法）");
                    return 2;
                }
            }
            Option.None() => {}
        };
        arg_i += 1;
    }

    if path_b.len() > 0 && path_a.len() == 0 {
        let _ = io.println("错误: 指定 --b 时必须同时指定 --a");
        return 4;
    }

    let cwd = win32_current_working_dir_utf8();
    let empty_id = zui_inspector_core.ResolvedPathIdentity.empty();
    let id_a = resolve_win32_path_identity(cwd.as_slice(), path_a.as_slice());
    let id_b = resolve_win32_path_identity(cwd.as_slice(), path_b.as_slice());
    let id_prefs = resolve_win32_path_identity(cwd.as_slice(), prefs_arg.as_slice());
    let id_ppm = resolve_win32_path_identity(cwd.as_slice(), ppm_arg.as_slice());
    let conflict = zui_inspector_core.check_output_path_conflicts_resolved_with_leaf_cmp(
        cwd.as_slice(),
        zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive,
        path_a.as_slice(),
        id_a^,
        path_b.as_slice(),
        id_b^,
        "",
        empty_id^,
        prefs_arg.as_slice(),
        id_prefs^,
        ppm_arg.as_slice(),
        id_ppm^,
        win32_leaf_names_conflict,
    );
    if !conflict.ok {
        let _ = io.println(string.as_bytes(conflict.message^));
        return 5;
    }

    var has_loaded_prefs = false;
    var loaded_prefs = zui_inspector_core.InspectorPrefs.defaults();
    if prefs_arg.len() > 0 {
        let pr = zui_inspector_core.load_prefs_file_checked(prefs_arg.as_slice());
        if pr.status.eq(zui_inspector_core.PrefsLoadStatus.Loaded) {
            has_loaded_prefs = true;
            loaded_prefs = pr.prefs;
        } else if !pr.status.eq(zui_inspector_core.PrefsLoadStatus.MissingFile) {
            let _ = io.println(string.as_bytes(pr.message^));
            return 6;
        }
    }

    // Register real Win32 window class & create top-level WS_OVERLAPPEDWINDOW HWND
    let class_name = win32.encode_utf16_le_nul("ZUI.ReplayInspector.Win32");
    let window_title = win32.encode_utf16_le_nul("ZUI 中文回放检查器 v0.6.2");

    var raw_instance = c_null();
    var raw_window = c_null();
    var class_ok = false;

    trust {
        raw_instance = GetModuleHandleW(c_null());
        if raw_instance != c_null() {
            let class_view = class_name.as_slice();
            let title_view = window_title.as_slice();
            let wc = WinWindowClass {
                size: 80,
                style: 3, // CS_HREDRAW | CS_VREDRAW
                procedure: c_callback(inspector_wnd_proc),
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
                raw_window = CreateWindowExW(
                    0,
                    class_view[0]^,
                    title_view[0]^,
                    0x00CF0000, // WS_OVERLAPPEDWINDOW
                    80,
                    60,
                    i32(win_w),
                    i32(win_h),
                    c_null(),
                    c_null(),
                    raw_instance,
                    c_null(),
                );
            }
        }
    }

    if raw_instance == c_null() { return 10; }
    if !class_ok { return 11; }
    let registered = RegisteredClass {
        instance: raw_instance,
        class_utf16: class_name,
    };
    if raw_window == c_null() {
        let _ = registered;
        return 12;
    }
    var ime_bridge = WndProcImeBridge {
        imm32: Imm32Api.load(),
        ime_queue: win32.Win32ImeEventQueue.new(),
    };
    let window = OwnedWindow { raw: raw_window };
    trust {
        let bridge_ptr = wnd_proc_bridge_to_i64(ime_bridge.~&);
        let _ = SetWindowLongPtrW(window.raw, -21, bridge_ptr);
    }
    let ime_bridge_guard = AttachedWndProcBridge { window: window.raw };
    set_window_title_utf8(window.raw, "ZUI 中文回放检查器 v0.6.2");

    // Initialize shared InspectorCore + Win32Host matching the actual Win32 client rect
    let (init_cw, init_ch) = query_client_size(window.raw, win_w, win_h);
    var client_w: i64 = init_cw;
    var client_h: i64 = init_ch;
    var host = win32.Win32Host.new(1u64, f64(client_w), f64(client_h), 96u32);
    var core = zui_inspector_core.InspectorCore.new_with_fonts(
        host.driver~,
        win32.create_win32_font_registry(),
    );
    core.set_path_match_policy(zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive);
    core.set_protected_output_paths(
        id_prefs.canonical_path.as_slice(),
        id_ppm.canonical_path.as_slice(),
    );

    if path_a.len() > 0 && path_b.len() > 0 {
        let lout = core.load_external_pair(host.driver~, path_a.as_slice(), path_b.as_slice());
        if !lout.ok {
            let _ = io.println(string.as_bytes(lout.message^));
            let _ = ime_bridge_guard;
            let _ = window;
            let _ = ime_bridge;
            let _ = registered;
            return lout.error_code;
        }
    } else if path_a.len() > 0 {
        let lout = core.load_single_recording(host.driver~, path_a.as_slice());
        if !lout.ok {
            let _ = io.println(string.as_bytes(lout.message^));
            let _ = ime_bridge_guard;
            let _ = window;
            let _ = ime_bridge;
            let _ = registered;
            return lout.error_code;
        }
    }

    if has_loaded_prefs {
        core.restore_prefs(host.driver~, loaded_prefs);
    }
    core.sync_ui_if_needed(host.driver~);

    let initial_filtered = core.filtered_indices.len();
    let is_builtin_demo = core.mode match {
        zui_inspector_core.CompareMode.BuiltinDemo => true,
        _ => false,
    };

    var timer_active = false;
    trust {
        let _ = ShowWindow(window.raw, 1); // SW_SHOWNORMAL
        let _ = UpdateWindow(window.raw);
        let _ = InvalidateRect(window.raw, c_null(), 0);
        if smoke_mode {
            let _ = SetTimer(window.raw, 1usize, 50u32, c_null());
            timer_active = true;
        }
    }

    var painted: i64 = 0;
    var pointer_seq: u64 = 0u64;
    var pointer_down = false;
    var exit_code: i32 = 0;
    var smoke_stage: i32 = 0;
    var smoke_ticks: i32 = 0;
    var smoke_only_diff_verified = false;
    var smoke_locate_verified = false;
    var ime_state = win32.Win32ImeCompositionState.new();
    var char_surrogate_acc = win32.Win32CharSurrogateAccumulator.new();
    var message = zero_win_msg();

    loop {
        var available: i32 = 0;
        trust {
            available = GetMessageW(message~, c_null(), 0, 0);
        }
        if available == -1 {
            exit_code = 15;
            break;
        }
        if available == 0 {
            exit_code = i32(message.wparam);
            break;
        }

        let msg = message.message;
        var should_close = false;
        var needs_redraw = false;

        if msg == win32.wm_paint() {
            if paint_and_present_frame(window.raw, host~, core~) {
                painted += 1;
            }
            if smoke_mode {
                if smoke_stage == 0 && painted >= 1 {
                    if is_builtin_demo && initial_filtered != 520 {
                        exit_code = 31;
                        should_close = true;
                    } else if !post_click_node_center(window.raw, core^, host.driver.env.scale, core.only_diff_el.node_id) {
                        exit_code = 32;
                        should_close = true;
                    } else {
                        smoke_stage = 1;
                    }
                } else if smoke_stage == 1 && painted >= 2 && core.only_diff {
                    if is_builtin_demo && core.filtered_indices.len() != 2 {
                        exit_code = 33;
                        should_close = true;
                    } else {
                        smoke_only_diff_verified = true;
                        if !post_click_node_center(window.raw, core^, host.driver.env.scale, core.locate_diff_el.node_id) {
                            exit_code = 34;
                            should_close = true;
                        } else {
                            smoke_stage = 2;
                        }
                    }
                } else if smoke_stage == 2 && painted >= 3 {
                    if is_builtin_demo && core.selected_step != 42 {
                        exit_code = 35;
                        should_close = true;
                    } else {
                        smoke_locate_verified = true;
                        trust {
                            let _ = PostMessageW(window.raw, 16, 0, 0); // WM_CLOSE
                        }
                        smoke_stage = 3;
                    }
                }
            }
        } else if msg == win32.wm_mousemove()
            || msg == win32.wm_lbuttondown()
            || msg == win32.wm_lbuttonup()
            || msg == win32.wm_rbuttondown()
            || msg == win32.wm_rbuttonup()
        {
            var eff_wp = message.wparam;
            var eff_lp = message.lparam;
            if msg == win32.wm_mousemove() {
                // Coalesce burst WM_MOUSEMOVE events via PeekMessageW (PM_REMOVE = 1u32).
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
            let ts = time.monotonic_ns();
            var active_seq: u64 = 0u64;
            if msg == win32.wm_lbuttondown() || msg == win32.wm_rbuttondown() {
                if !pointer_down {
                    pointer_seq += 1u64;
                    pointer_down = true;
                }
                active_seq = pointer_seq;
            } else if msg == win32.wm_lbuttonup() || msg == win32.wm_rbuttonup() {
                active_seq = pointer_seq;
                if (eff_wp & 3) == 0 {
                    pointer_down = false;
                }
            } else if pointer_down {
                active_seq = pointer_seq;
            }
            win32.translate_win32_mouse_msg(
                msg,
                eff_wp,
                eff_lp,
                host.driver.env.scale,
                host.driver.env.rev,
                active_seq,
                ts,
            ) match {
                Option.Some(pe) => {
                    let r = core.handle_pointer_event(host.driver~, pe);
                    if handle_core_side_effects(window.raw, host~, core~, r, ts) || r.needs_redraw {
                        needs_redraw = true;
                    }
                }
                Option.None() => {}
            };
        } else if msg == win32.wm_mousewheel() {
            let ts = time.monotonic_ns();
            win32.translate_win32_wheel_msg(
                msg,
                message.wparam,
                message.lparam,
                host.driver.env.scale,
                host.driver.env.rev,
                ts,
            ) match {
                Option.Some(we) => {
                    if core.scroll_list_by(host.driver~, we.delta_y) {
                        needs_redraw = true;
                    }
                }
                Option.None() => {}
            };
        } else if msg == win32.wm_keydown() || msg == win32.wm_keyup() || msg == win32.wm_char() {
            let ts = time.monotonic_ns();
            let mods = if msg == win32.wm_char() {
                zui_abi.Modifiers.none()
            } else {
                current_key_modifiers()
            };
            if msg == win32.wm_keydown() && !mods.ctrl && !mods.alt {
                trust {
                    let _ = TranslateMessage(message^);
                }
            }
            win32.translate_win32_key_msg_stateful(
                char_surrogate_acc~,
                msg,
                message.wparam,
                message.lparam,
                mods,
                ts,
            ) match {
                Option.Some(ki) => {
                    let r = core.handle_key_and_text(
                        host.driver~,
                        ki.key,
                        ki.keysym,
                        ki.text_utf8.as_slice(),
                    );
                    if handle_core_side_effects(window.raw, host~, core~, r, ts) || r.needs_redraw {
                        needs_redraw = true;
                    }
                }
                Option.None() => {}
            };
        } else if msg == wm_app_dpi_changed() || msg == win32.wm_dpichanged() {
            let (nw, nh) = query_client_size(window.raw, client_w, client_h);
            let dpi_ev = win32.translate_win32_dpi_changed(
                message.wparam,
                0,
                0,
                i32(nw),
                i32(nh),
            );
            client_w = nw;
            client_h = nh;
            host.on_dpi_changed(dpi_ev.dpi_y, dpi_ev.logical_w, dpi_ev.logical_h);
            core.on_viewport_resized(host.driver~, dpi_ev.logical_w, dpi_ev.logical_h);
            needs_redraw = true;
        } else if msg == wm_app_ime_wake() {
            // Wakeup posted by inspector_wnd_proc after synchronous IMM32 extraction; drained below.
        } else if msg == wm_app_killfocus() || msg == win32.wm_killfocus() {
            char_surrogate_acc.reset();
        } else if msg == win32.wm_size() || msg == wm_app_resize() {
            let (nw, nh) = if msg == win32.wm_size() {
                win32.win32_size_from_lparam(message.lparam)
            } else {
                (message.wparam, message.lparam)
            };
            if nw > 0 && nh > 0 && (nw != client_w || nh != client_h) {
                client_w = nw;
                client_h = nh;
                let sc = host.driver.env.scale;
                core.on_viewport_resized(host.driver~, f64(nw) / sc, f64(nh) / sc);
                needs_redraw = true;
            }
        } else if msg == win32.wm_close() || msg == wm_app_close() {
            should_close = true;
        } else if msg == 275 {
            // WM_TIMER: smoke-mode watchdog prevents indefinite hangs on headless/CI runners.
            if smoke_mode {
                smoke_ticks += 1;
                if smoke_ticks > 200 {
                    exit_code = 99;
                    should_close = true;
                }
            }
        } else {
            trust {
                let _ = TranslateMessage(message^);
                let _ = DispatchMessageW(message^);
            }
        }

        // Drain all ordered immutable IME events synchronously extracted inside inspector_wnd_proc.
        // Popping one owned QueuedImeEvent at a time releases the queue borrow before any Win32 call.
        var ime_drained: i32 = 0;
        while ime_drained < 64 {
            let popped = ime_bridge.ime_queue.pop_front();
            popped match {
                Option.Some(qev) => {
                    let ime_ts = time.monotonic_ns();
                    if qev.kind.eq(win32.QueuedImeEventKind.Start) {
                        char_surrogate_acc.reset();
                    }
                    let ime_ev = ime_state.on_queued_event(qev);
                    if ime_ev.kind.eq(win32.Win32ImeEventKind.StartComposition) {
                        position_ime_candidate_window(window.raw, ime_bridge.imm32^, host^, core^);
                    } else if apply_ime_event_to_core(host~, core~, ime_ev^, ime_ts) {
                        position_ime_candidate_window(window.raw, ime_bridge.imm32^, host^, core^);
                        needs_redraw = true;
                    }
                    ime_drained += 1;
                }
                Option.None() => { break; }
            };
        }
        if !ime_bridge.ime_queue.is_empty() && !should_close {
            trust {
                let _ = PostMessageW(window.raw, wm_app_ime_wake(), 0, 0);
            }
        }

        if needs_redraw && !should_close {
            trust {
                let _ = InvalidateRect(window.raw, c_null(), 0);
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

    // Re-verify Win32 OS file-identity conflict guard before writing PPM or prefs (protects after interactive swap-B).
    if exit_code == 0 && (ppm_arg.len() > 0 || prefs_arg.len() > 0) {
        let cur_a = string.as_bytes(core.path_a^);
        let cur_b = string.as_bytes(core.path_b^);
        let post_id_a = resolve_win32_path_identity(cwd.as_slice(), cur_a);
        let post_id_b = resolve_win32_path_identity(cwd.as_slice(), cur_b);
        let post_id_prefs = resolve_win32_path_identity(cwd.as_slice(), prefs_arg.as_slice());
        let post_id_ppm = resolve_win32_path_identity(cwd.as_slice(), ppm_arg.as_slice());
        let post_conf = zui_inspector_core.check_output_path_conflicts_resolved_with_leaf_cmp(
            cwd.as_slice(),
            zui_inspector_core.PathMatchPolicy.WindowsCaseInsensitive,
            cur_a,
            post_id_a^,
            cur_b,
            post_id_b^,
            "",
            empty_id^,
            prefs_arg.as_slice(),
            post_id_prefs^,
            ppm_arg.as_slice(),
            post_id_ppm^,
            win32_leaf_names_conflict,
        );
        if !post_conf.ok {
            let _ = io.println(string.as_bytes(post_conf.message^));
            exit_code = 5;
        }
    }

    // Export optional final PPM screenshot via kernel-atomic Win32 CREATE_NEW writer.
    var ppm_failed = false;
    if exit_code == 0 && ppm_arg.len() > 0 {
        let final_bundle = core.render_frame_bundle_with_writer(
            host.driver~,
            ppm_arg.as_slice(),
            win32_exclusive_create_file,
        );
        if !final_bundle.metrics.ppm_written {
            let err_b = string.as_bytes(final_bundle.ppm_error^);
            if err_b.len() > 0 {
                let _ = io.println(err_b);
            }
            ppm_failed = true;
        }
    }

    // Persist optional preferences via kernel-atomic Win32 CREATE_NEW writer.
    var prefs_failed = false;
    if exit_code == 0 && prefs_arg.len() > 0 {
        let sr = zui_inspector_core.save_prefs_file_checked_with(
            prefs_arg.as_slice(),
            core.save_prefs(),
            win32_exclusive_create_file,
        );
        if !sr.is_ok() {
            let _ = io.println(string.as_bytes(sr.message^));
            prefs_failed = true;
        }
    }

    let final_filtered = core.filtered_indices.len();
    let final_selected = core.selected_step;
    let final_rebuilds = core.tree_rebuilds;

    // Explicit RAII cleanup: detach GWLP_USERDATA -> DestroyWindow -> free IME bridge -> UnregisterClassW.
    let _ = ime_bridge_guard;
    let _ = window;
    let _ = ime_bridge;
    let _ = registered;

    if exit_code != 0 {
        return exit_code;
    }
    if ppm_failed || prefs_failed {
        return 6;
    }

    if smoke_mode {
        if painted < 2 { return 81; }
        if !smoke_only_diff_verified { return 82; }
        if !smoke_locate_verified { return 83; }
        if is_builtin_demo && (final_filtered != 2 || final_selected != 42) { return 84; }

        let _ = io.print("ZUI_INSPECTOR_WIN32_LIVE_OK painted=");
        let _ = io.print_i64(painted);
        let _ = io.print(" filtered=");
        let _ = io.print_i64(final_filtered);
        let _ = io.print(" selected=");
        let _ = io.print_i64(final_selected);
        let _ = io.print(" tree_rebuilds=");
        let _ = io.println_i64(i64(final_rebuilds));
    }

    return 0;
}
