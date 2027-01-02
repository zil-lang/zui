// ZUI Win32 Platform Services (`packages/zui_win32_desktop/win32_platform_services.zil`).
// 100% cross-platform linkable on BOTH Linux and Windows:
//   - ZERO direct Win32 `extern "C"` imports (native OS calls live in `win32_hwnd_runner.zil`
//     and are injected via ops vtables; dynamic `comdlg32.dll` / `shell32.dll` loading uses
//     `LoadLibraryA` + `GetProcAddress` with ZERO extra static import libraries and ZERO `dlopen`).
//   - Covers JL-01:
//       1. Native Win32 `CF_UNICODETEXT` Clipboard + portable `DesktopClipboard` abstraction
//          with strict 1 MiB UTF-8 / 2 MiB + 2 B UTF-16 NUL pre-open budget guard.
//       2. Exact 152-byte Win64 `OPENFILENAMEW` File Open Dialog layout, UTF-16LE double-NUL
//          filter encoding, cancel vs error vs selected UTF-8 path result.
//       3. `WM_GETMINMAXINFO` DPI-scaled logical-to-physical minimum track size calculation.
//       4. `WM_DROPFILES` UTF-16LE path decoding, FIFO drop queue, and `DragQueryFileW`/`DragFinish`
//          extraction bridge.

import std.utf8;
import zui_abi;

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

fn alloc_zero_bytes(n: i64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if n <= 0 {
        return out;
    }
    let _ = out.reserve(n);
    var i: i64 = 0;
    while i < n {
        out.push(0u8);
        i += 1;
    }
    return out;
}

fn write_u16_le(buf: [u8]~, off: i64, v: u16) {
    let x = u32(v);
    buf[off] = u8(x & 255u32);
    buf[off + 1] = u8((x >> 8u32) & 255u32);
}

fn write_u32_le(buf: [u8]~, off: i64, v: u32) {
    buf[off] = u8(v & 255u32);
    buf[off + 1] = u8((v >> 8u32) & 255u32);
    buf[off + 2] = u8((v >> 16u32) & 255u32);
    buf[off + 3] = u8((v >> 24u32) & 255u32);
}

fn write_i32_le(buf: [u8]~, off: i64, v: i32) {
    // Reinterpret two's complement bits cleanly via u32 conversion.
    let bits: u32 = if v >= 0 {
        u32(v)
    } else {
        u32(i64(v) + 4294967296i64)
    };
    write_u32_le(buf, off, bits);
}

fn write_u64_le(buf: [u8]~, off: i64, v: u64) {
    buf[off] = u8(v & 255u64);
    buf[off + 1] = u8((v >> 8u64) & 255u64);
    buf[off + 2] = u8((v >> 16u64) & 255u64);
    buf[off + 3] = u8((v >> 24u64) & 255u64);
    buf[off + 4] = u8((v >> 32u64) & 255u64);
    buf[off + 5] = u8((v >> 40u64) & 255u64);
    buf[off + 6] = u8((v >> 48u64) & 255u64);
    buf[off + 7] = u8((v >> 56u64) & 255u64);
}

pub fn read_u32_le(buf: [u8]^, off: i64) -> u32 {
    if off < 0 || off + 4 > buf.len() {
        return 0u32;
    }
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

pub fn read_i32_le(buf: [u8]^, off: i64) -> i32 {
    let raw = i64(read_u32_le(buf, off));
    return if raw >= 2147483648i64 {
        i32(raw - 4294967296i64)
    } else {
        i32(raw)
    };
}

pub fn read_u64_le(buf: [u8]^, off: i64) -> u64 {
    if off < 0 || off + 8 > buf.len() {
        return 0u64;
    }
    return u64(buf[off])
        | (u64(buf[off + 1]) << 8u64)
        | (u64(buf[off + 2]) << 16u64)
        | (u64(buf[off + 3]) << 24u64)
        | (u64(buf[off + 4]) << 32u64)
        | (u64(buf[off + 5]) << 40u64)
        | (u64(buf[off + 6]) << 48u64)
        | (u64(buf[off + 7]) << 56u64);
}

fn push_utf8_scalar(out: Vec<u8>~, cp: u32) -> bool {
    if cp <= 127u32 {
        out.push(u8(cp));
        return true;
    }
    if cp <= 2047u32 {
        out.push(u8(192u32 | (cp >> 6u32)));
        out.push(u8(128u32 | (cp & 63u32)));
        return true;
    }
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

fn append_utf16_le(out: Vec<u8>~, utf8_bytes: [u8]^) {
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
                let hi = 55296u32 + (v >> 10u32);
                let lo = 56320u32 + (v & 1023u32);
                out.push(u8(hi & 255u32));
                out.push(u8((hi >> 8u32) & 255u32));
                out.push(u8(lo & 255u32));
                out.push(u8((lo >> 8u32) & 255u32));
            } else {
                out.push(253u8);
                out.push(255u8);
            }
            at = if sc.next > at { sc.next } else { at + 1 };
        } else {
            out.push(253u8);
            out.push(255u8);
            at += 1;
        }
    }
}

pub fn encode_utf16_le_nul_service(utf8_bytes: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve((utf8_bytes.len() + 1) * 2);
    append_utf16_le(out~, utf8_bytes);
    out.push(0u8);
    out.push(0u8);
    return out;
}

pub fn decode_utf16_le_nul_service(utf16_le: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let unit_count = utf16_le.len() / 2;
    let _ = out.reserve(unit_count * 3);
    var i: i64 = 0;
    while i < unit_count {
        let u = u32(utf16_le[i * 2]) | (u32(utf16_le[i * 2 + 1]) << 8u32);
        if u == 0u32 {
            break;
        }
        if u >= 55296u32 && u <= 56319u32 {
            if i + 1 < unit_count {
                let lo = u32(utf16_le[(i + 1) * 2]) | (u32(utf16_le[(i + 1) * 2 + 1]) << 8u32);
                if lo >= 56320u32 && lo <= 57343u32 {
                    let cp = 65536u32 + (((u - 55296u32) << 10u32) | (lo - 56320u32));
                    let _ = push_utf8_scalar(out~, cp);
                    i += 2;
                    continue;
                }
            }
            i += 1;
            continue;
        }
        if u >= 56320u32 && u <= 57343u32 {
            i += 1;
            continue;
        }
        let _ = push_utf8_scalar(out~, u);
        i += 1;
    }
    return out;
}

fn handle_to_u64(h: c_handle) -> u64 {
    let copy = h;
    trust {
        return (copy.^&.cast.<u64>()).*;
    }
}

fn slice_first_u64_addr(s: [u8]^) -> u64 {
    if s.len() == 0 {
        return 0u64;
    }
    trust {
        let p = s[0].^&;
        return (p.^&.cast.<u64>()).*;
    }
}

fn mut_slice_first_u64_addr(s: [u8]~) -> u64 {
    if s.len() == 0 {
        return 0u64;
    }
    trust {
        let p = s[0].~&;
        return (p.^&.cast.<u64>()).*;
    }
}

fn mut_slice_first_handle(s: [u8]~) -> c_handle {
    if s.len() == 0 {
        return c_null();
    }
    trust {
        let p = s[0].~&;
        return (p.^&.cast.<c_handle>()).*;
    }
}

// ============================================================================
// 1. Native Win32 CF_UNICODETEXT Clipboard + Portable DesktopClipboard
// ============================================================================

pub fn cf_unicodetext() -> u32 { return 13u32; }
pub fn gmem_moveable() -> u32 { return 2u32; }
pub fn clipboard_max_utf8_bytes() -> i64 { return 1048576; }    // 1 MiB UTF-8 cap
pub fn clipboard_max_utf16_bytes() -> i64 { return 2097154; }   // 2 MiB + 2 B UTF-16 NUL cap

pub enum ClipboardStatus {
    Ok,
    TooLarge,
    OpenFailed,
    EmptyFailed,
    AllocFailed,
    LockFailed,
    SetDataFailed,
    Unavailable,
    NoTextFormat,
    DecodeFailed,
}

impl ClipboardStatus {
    pub fn is_ok(self^) -> bool {
        return self.* match {
            ClipboardStatus.Ok => true,
            _ => false,
        };
    }

    pub fn code(self^) -> i32 {
        return self.* match {
            ClipboardStatus.Ok => 0,
            ClipboardStatus.TooLarge => 1,
            ClipboardStatus.OpenFailed => 2,
            ClipboardStatus.EmptyFailed => 3,
            ClipboardStatus.AllocFailed => 4,
            ClipboardStatus.LockFailed => 5,
            ClipboardStatus.SetDataFailed => 6,
            ClipboardStatus.Unavailable => 7,
            ClipboardStatus.NoTextFormat => 8,
            ClipboardStatus.DecodeFailed => 9,
        };
    }
}

pub struct ClipboardReadResult {
    pub status: ClipboardStatus,
    pub text_utf8: Vec<u8>,
}

impl ClipboardReadResult {
    pub fn ok(text_utf8: Vec<u8>) -> ClipboardReadResult {
        return ClipboardReadResult {
            status: ClipboardStatus.Ok,
            text_utf8: text_utf8,
        };
    }

    pub fn err(status: ClipboardStatus) -> ClipboardReadResult {
        return ClipboardReadResult {
            status: status,
            text_utf8: Vec.new(),
        };
    }

    pub fn is_ok(self^) -> bool {
        return self.status.is_ok();
    }
}

pub struct ClipboardWriteResult {
    pub status: ClipboardStatus,
    pub utf8_bytes: i64,
    pub utf16_bytes: i64,
}

impl ClipboardWriteResult {
    pub fn ok(utf8_bytes: i64, utf16_bytes: i64) -> ClipboardWriteResult {
        return ClipboardWriteResult {
            status: ClipboardStatus.Ok,
            utf8_bytes: utf8_bytes,
            utf16_bytes: utf16_bytes,
        };
    }

    pub fn err(status: ClipboardStatus, utf8_bytes: i64, utf16_bytes: i64) -> ClipboardWriteResult {
        return ClipboardWriteResult {
            status: status,
            utf8_bytes: utf8_bytes,
            utf16_bytes: utf16_bytes,
        };
    }

    pub fn is_ok(self^) -> bool {
        return self.status.is_ok();
    }
}

// Strict bounded UTF-8 -> UTF-16LE+NUL encoder for Win32 CF_UNICODETEXT clipboard writes.
// Enforces BOTH the 1 MiB UTF-8 cap AND the (2 MiB + 2 B) UTF-16LE NUL cap BEFORE any
// Win32 clipboard API is called so over-cap writes NEVER open or empty the clipboard!
pub fn win32_clipboard_encode_utf16_bounded(text_utf8: [u8]^) -> (ClipboardStatus, Vec<u8>) {
    if text_utf8.len() > clipboard_max_utf8_bytes() {
        return (ClipboardStatus.TooLarge, Vec.new());
    }
    let wide = encode_utf16_le_nul_service(text_utf8);
    if wide.len() > clipboard_max_utf16_bytes() {
        return (ClipboardStatus.TooLarge, Vec.new());
    }
    return (ClipboardStatus.Ok, wide);
}

// Strict bounded UTF-16LE -> UTF-8 decoder for Win32 CF_UNICODETEXT clipboard reads.
// Stops at embedded NUL (0x0000), preserves CJK + emoji surrogate pairs, and enforces the
// 1 MiB UTF-8 output budget cleanly.
pub fn win32_clipboard_decode_utf16_bounded(utf16_le: [u8]^) -> (ClipboardStatus, Vec<u8>) {
    let max_u16 = clipboard_max_utf16_bytes();
    let max_u8 = clipboard_max_utf8_bytes();
    let capped_len = if utf16_le.len() <= max_u16 { utf16_le.len() } else { max_u16 };
    let unit_count = capped_len / 2;
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < unit_count {
        let u = u32(utf16_le[i * 2]) | (u32(utf16_le[i * 2 + 1]) << 8u32);
        if u == 0u32 {
            return (ClipboardStatus.Ok, out);
        }
        if u >= 55296u32 && u <= 56319u32 {
            if i + 1 < unit_count {
                let lo = u32(utf16_le[(i + 1) * 2]) | (u32(utf16_le[(i + 1) * 2 + 1]) << 8u32);
                if lo >= 56320u32 && lo <= 57343u32 {
                    if out.len() + 4 > max_u8 {
                        return (ClipboardStatus.TooLarge, Vec.new());
                    }
                    let cp = 65536u32 + (((u - 55296u32) << 10u32) | (lo - 56320u32));
                    let _ = push_utf8_scalar(out~, cp);
                    i += 2;
                    continue;
                }
            }
            i += 1;
            continue;
        }
        if u >= 56320u32 && u <= 57343u32 {
            i += 1;
            continue;
        }
        let need: i64 = if u <= 127u32 {
            1
        } else if u <= 2047u32 {
            2
        } else {
            3
        };
        if out.len() + need > max_u8 {
            return (ClipboardStatus.TooLarge, Vec.new());
        }
        let _ = push_utf8_scalar(out~, u);
        i += 1;
    }
    return (ClipboardStatus.Ok, out);
}

// Injectable Win32 clipboard + GlobalAlloc vtable so production Win32 calls and deterministic
// Linux unit tests execute the EXACT same ownership, budget, and error-handling state machine.
pub struct Win32ClipboardOps {
    pub ctx: c_handle,
    pub open_clipboard: fn(c_handle, c_handle) -> i32,
    pub close_clipboard: fn(c_handle) -> i32,
    pub empty_clipboard: fn(c_handle) -> i32,
    pub is_format_available: fn(c_handle, u32) -> i32,
    pub get_clipboard_data: fn(c_handle, u32) -> c_handle,
    pub set_clipboard_data: fn(c_handle, u32, c_handle) -> c_handle,
    pub global_alloc: fn(c_handle, u32, usize) -> c_handle,
    pub global_lock: fn(c_handle, c_handle) -> c_handle,
    pub global_unlock: fn(c_handle, c_handle) -> i32,
    pub global_free: fn(c_handle, c_handle) -> c_handle,
    pub global_size: fn(c_handle, c_handle) -> usize,
}

pub fn win32_clipboard_write_utf8_with_ops(
    ops: Win32ClipboardOps^,
    hwnd: c_handle,
    text_utf8: [u8]^,
) -> ClipboardWriteResult {
    // CRITICAL INVARIANT: Validate and encode BEFORE calling OpenClipboard / EmptyClipboard
    // so over-cap writes NEVER wipe existing clipboard data!
    let (enc_status, wide) = win32_clipboard_encode_utf16_bounded(text_utf8);
    if !enc_status.is_ok() {
        return ClipboardWriteResult.err(enc_status, text_utf8.len(), 0);
    }
    let wide_slice = wide.as_slice();
    let wide_len = wide_slice.len();

    let open_fn = ops.open_clipboard;
    let close_fn = ops.close_clipboard;
    let empty_fn = ops.empty_clipboard;
    let set_fn = ops.set_clipboard_data;
    let alloc_fn = ops.global_alloc;
    let lock_fn = ops.global_lock;
    let unlock_fn = ops.global_unlock;
    let free_fn = ops.global_free;

    if open_fn(ops.ctx, hwnd) == 0 {
        return ClipboardWriteResult.err(ClipboardStatus.OpenFailed, text_utf8.len(), wide_len);
    }

    // Allocate & populate HGLOBAL BEFORE calling EmptyClipboard so allocation/lock failures
    // leave the user's previous clipboard contents untouched!
    let hmem = alloc_fn(ops.ctx, gmem_moveable(), usize(wide_len));
    if hmem == c_null() {
        let _ = close_fn(ops.ctx);
        return ClipboardWriteResult.err(ClipboardStatus.AllocFailed, text_utf8.len(), wide_len);
    }

    let locked = lock_fn(ops.ctx, hmem);
    if locked == c_null() {
        let _ = free_fn(ops.ctx, hmem);
        let _ = close_fn(ops.ctx);
        return ClipboardWriteResult.err(ClipboardStatus.LockFailed, text_utf8.len(), wide_len);
    }

    var lock_h = locked;
    trust {
        let dst = (lock_h.^&.cast.<u8~&>()).*;
        var i: i64 = 0;
        while i < wide_len {
            dst.add(usize(i)).* = wide_slice[i];
            i += 1;
        }
    }
    let _ = unlock_fn(ops.ctx, hmem);

    if empty_fn(ops.ctx) == 0 {
        let _ = free_fn(ops.ctx, hmem);
        let _ = close_fn(ops.ctx);
        return ClipboardWriteResult.err(ClipboardStatus.EmptyFailed, text_utf8.len(), wide_len);
    }

    let set_res = set_fn(ops.ctx, cf_unicodetext(), hmem);
    if set_res == c_null() {
        // SetClipboardData failed: caller still owns hmem and MUST free it!
        let _ = free_fn(ops.ctx, hmem);
        let _ = close_fn(ops.ctx);
        return ClipboardWriteResult.err(ClipboardStatus.SetDataFailed, text_utf8.len(), wide_len);
    }

    // SetClipboardData succeeded: OS now owns hmem; NEVER call GlobalFree(hmem).
    let _ = close_fn(ops.ctx);
    return ClipboardWriteResult.ok(text_utf8.len(), wide_len);
}

pub fn win32_clipboard_read_utf8_with_ops(
    ops: Win32ClipboardOps^,
    hwnd: c_handle,
) -> ClipboardReadResult {
    let open_fn = ops.open_clipboard;
    let close_fn = ops.close_clipboard;
    let avail_fn = ops.is_format_available;
    let get_fn = ops.get_clipboard_data;
    let lock_fn = ops.global_lock;
    let unlock_fn = ops.global_unlock;
    let size_fn = ops.global_size;

    if open_fn(ops.ctx, hwnd) == 0 {
        return ClipboardReadResult.err(ClipboardStatus.OpenFailed);
    }

    if avail_fn(ops.ctx, cf_unicodetext()) == 0 {
        let _ = close_fn(ops.ctx);
        return ClipboardReadResult.err(ClipboardStatus.NoTextFormat);
    }

    let hmem = get_fn(ops.ctx, cf_unicodetext());
    if hmem == c_null() {
        let _ = close_fn(ops.ctx);
        return ClipboardReadResult.err(ClipboardStatus.Unavailable);
    }

    let raw_size = i64(size_fn(ops.ctx, hmem));
    if raw_size <= 0 {
        let _ = close_fn(ops.ctx);
        return ClipboardReadResult.ok(Vec.new());
    }

    let max_u16 = clipboard_max_utf16_bytes();
    let copy_len = if raw_size <= max_u16 { raw_size } else { max_u16 };
    let locked = lock_fn(ops.ctx, hmem);
    if locked == c_null() {
        let _ = close_fn(ops.ctx);
        return ClipboardReadResult.err(ClipboardStatus.LockFailed);
    }

    var raw_u16 = alloc_zero_bytes(copy_len);
    var lock_h = locked;
    trust {
        let src = (lock_h.^&.cast.<u8^&>()).*;
        let dst = raw_u16.as_mut_slice();
        var i: i64 = 0;
        while i < copy_len {
            dst[i] = src.add(usize(i)).*;
            i += 1;
        }
    }
    let _ = unlock_fn(ops.ctx, hmem);
    let _ = close_fn(ops.ctx);

    let (dec_status, decoded) = win32_clipboard_decode_utf16_bounded(raw_u16.as_slice());
    if !dec_status.is_ok() {
        return ClipboardReadResult.err(dec_status);
    }
    return ClipboardReadResult.ok(decoded);
}

fn noop_clip_open(_ctx: c_handle, _hwnd: c_handle) -> i32 { return 0; }
fn noop_clip_close(_ctx: c_handle) -> i32 { return 0; }
fn noop_clip_empty(_ctx: c_handle) -> i32 { return 0; }
fn noop_clip_is_avail(_ctx: c_handle, _fmt: u32) -> i32 { return 0; }
fn noop_clip_get(_ctx: c_handle, _fmt: u32) -> c_handle { return c_null(); }
fn noop_clip_set(_ctx: c_handle, _fmt: u32, _h: c_handle) -> c_handle { return c_null(); }
fn noop_global_alloc(_ctx: c_handle, _flags: u32, _n: usize) -> c_handle { return c_null(); }
fn noop_global_lock(_ctx: c_handle, _h: c_handle) -> c_handle { return c_null(); }
fn noop_global_unlock(_ctx: c_handle, _h: c_handle) -> i32 { return 0; }
fn noop_global_free(_ctx: c_handle, _h: c_handle) -> c_handle { return c_null(); }
fn noop_global_size(_ctx: c_handle, _h: c_handle) -> usize { return 0usize; }

fn noop_win32_clipboard_ops() -> Win32ClipboardOps {
    return Win32ClipboardOps {
        ctx: c_null(),
        open_clipboard: noop_clip_open,
        close_clipboard: noop_clip_close,
        empty_clipboard: noop_clip_empty,
        is_format_available: noop_clip_is_avail,
        get_clipboard_data: noop_clip_get,
        set_clipboard_data: noop_clip_set,
        global_alloc: noop_global_alloc,
        global_lock: noop_global_lock,
        global_unlock: noop_global_unlock,
        global_free: noop_global_free,
        global_size: noop_global_size,
    };
}

// Portable clipboard abstraction for desktop apps & cross-platform tests:
// - `DesktopClipboard.new_in_memory()`: pure in-memory store with identical 1 MiB budget guard
// - `DesktopClipboard.from_win32_ops(ops, hwnd)`: native Win32 CF_UNICODETEXT backend
pub struct DesktopClipboard {
    has_win32_ops: bool,
    hwnd: c_handle,
    ops: Win32ClipboardOps,
    mem_utf8: Vec<u8>,
    mem_has_text: bool,
}

impl DesktopClipboard {
    pub fn new_in_memory() -> DesktopClipboard {
        return DesktopClipboard {
            has_win32_ops: false,
            hwnd: c_null(),
            ops: noop_win32_clipboard_ops(),
            mem_utf8: Vec.new(),
            mem_has_text: false,
        };
    }

    pub fn from_win32_ops(ops: Win32ClipboardOps, hwnd: c_handle) -> DesktopClipboard {
        return DesktopClipboard {
            has_win32_ops: true,
            hwnd: hwnd,
            ops: ops,
            mem_utf8: Vec.new(),
            mem_has_text: false,
        };
    }

    pub fn write_utf8(self~, text_utf8: [u8]^) -> ClipboardWriteResult {
        if self.has_win32_ops {
            return win32_clipboard_write_utf8_with_ops(self.ops^, self.hwnd, text_utf8);
        }
        let (st, wide) = win32_clipboard_encode_utf16_bounded(text_utf8);
        if !st.is_ok() {
            // Preserve previous in-memory clipboard content on over-cap rejection!
            return ClipboardWriteResult.err(st, text_utf8.len(), 0);
        }
        self.mem_utf8 = clone_bytes(text_utf8);
        self.mem_has_text = true;
        return ClipboardWriteResult.ok(text_utf8.len(), wide.len());
    }

    pub fn read_utf8(self^) -> ClipboardReadResult {
        if self.has_win32_ops {
            return win32_clipboard_read_utf8_with_ops(self.ops^, self.hwnd);
        }
        if !self.mem_has_text {
            return ClipboardReadResult.err(ClipboardStatus.NoTextFormat);
        }
        return ClipboardReadResult.ok(clone_bytes(self.mem_utf8.as_slice()));
    }
}

// ============================================================================
// 2. Win64 OPENFILENAMEW (152-Byte ABI) & File Open Dialog Abstraction
// ============================================================================

// Exact Win64 `OPENFILENAMEW` byte size & field offsets (x86_64 Windows SDK `commdlg.h`).
pub fn openfilenamew_win64_size() -> i64 { return 152; }
pub fn ofn_off_struct_size() -> i64 { return 0; }
pub fn ofn_off_hwnd_owner() -> i64 { return 8; }
pub fn ofn_off_hinstance() -> i64 { return 16; }
pub fn ofn_off_filter() -> i64 { return 24; }
pub fn ofn_off_custom_filter() -> i64 { return 32; }
pub fn ofn_off_max_cust_filter() -> i64 { return 40; }
pub fn ofn_off_filter_index() -> i64 { return 44; }
pub fn ofn_off_file() -> i64 { return 48; }
pub fn ofn_off_max_file() -> i64 { return 56; }
pub fn ofn_off_file_title() -> i64 { return 64; }
pub fn ofn_off_max_file_title() -> i64 { return 72; }
pub fn ofn_off_initial_dir() -> i64 { return 80; }
pub fn ofn_off_title() -> i64 { return 88; }
pub fn ofn_off_flags() -> i64 { return 96; }
pub fn ofn_off_file_offset() -> i64 { return 100; }
pub fn ofn_off_file_ext() -> i64 { return 102; }
pub fn ofn_off_def_ext() -> i64 { return 104; }
pub fn ofn_off_cust_data() -> i64 { return 112; }
pub fn ofn_off_hook() -> i64 { return 120; }
pub fn ofn_off_template_name() -> i64 { return 128; }
pub fn ofn_off_pv_reserved() -> i64 { return 136; }
pub fn ofn_off_dw_reserved() -> i64 { return 144; }
pub fn ofn_off_flags_ex() -> i64 { return 148; }

// Standard Win32 OFN_* flags
pub fn ofn_nochangedir() -> u32 { return 8u32; }          // 0x00000008
pub fn ofn_pathmustexist() -> u32 { return 2048u32; }     // 0x00000800
pub fn ofn_filemustexist() -> u32 { return 4096u32; }     // 0x00001000
pub fn ofn_explorer() -> u32 { return 524288u32; }        // 0x00080000
pub fn ofn_default_open_flags() -> u32 {
    return ofn_explorer() | ofn_filemustexist() | ofn_pathmustexist() | ofn_nochangedir();
}

pub struct FileDialogFilter {
    pub label_utf8: Vec<u8>,
    pub pattern_utf8: Vec<u8>,
}

impl FileDialogFilter {
    pub fn new(label_utf8: [u8]^, pattern_utf8: [u8]^) -> FileDialogFilter {
        return FileDialogFilter {
            label_utf8: clone_bytes(label_utf8),
            pattern_utf8: clone_bytes(pattern_utf8),
        };
    }
}

pub struct OpenFileRequest {
    pub title_utf8: Vec<u8>,
    pub initial_dir_utf8: Vec<u8>,
    pub default_ext_utf8: Vec<u8>,
    pub filters: Vec<FileDialogFilter>,
    pub filter_index: u32,
    pub flags: u32,
    pub max_path_chars: i64,
}

impl OpenFileRequest {
    pub fn new(title_utf8: [u8]^) -> OpenFileRequest {
        return OpenFileRequest {
            title_utf8: clone_bytes(title_utf8),
            initial_dir_utf8: Vec.new(),
            default_ext_utf8: Vec.new(),
            filters: Vec.new(),
            filter_index: 1u32,
            flags: ofn_default_open_flags(),
            max_path_chars: 4096,
        };
    }

    pub fn add_filter(self~, label_utf8: [u8]^, pattern_utf8: [u8]^) {
        self.filters.push(FileDialogFilter.new(label_utf8, pattern_utf8));
    }

    pub fn set_initial_dir(self~, dir_utf8: [u8]^) {
        self.initial_dir_utf8 = clone_bytes(dir_utf8);
    }

    pub fn set_default_ext(self~, ext_utf8: [u8]^) {
        self.default_ext_utf8 = clone_bytes(ext_utf8);
    }

    pub fn set_max_path_chars(self~, chars: i64) {
        if chars >= 260 && chars <= 32768 {
            self.max_path_chars = chars;
        }
    }
}

pub enum OpenFileStatus {
    Selected,
    Cancelled,
    Unavailable,
    DialogError,
}

impl OpenFileStatus {
    pub fn code(self^) -> i32 {
        return self.* match {
            OpenFileStatus.Selected => 0,
            OpenFileStatus.Cancelled => 1,
            OpenFileStatus.Unavailable => 2,
            OpenFileStatus.DialogError => 3,
        };
    }

    pub fn is_selected(self^) -> bool {
        return self.* match {
            OpenFileStatus.Selected => true,
            _ => false,
        };
    }

    pub fn is_cancelled(self^) -> bool {
        return self.* match {
            OpenFileStatus.Cancelled => true,
            _ => false,
        };
    }
}

pub struct OpenFileResult {
    pub status: OpenFileStatus,
    pub path_utf8: Vec<u8>,
    pub commdlg_error: u32,
}

impl OpenFileResult {
    pub fn selected(path_utf8: Vec<u8>) -> OpenFileResult {
        return OpenFileResult {
            status: OpenFileStatus.Selected,
            path_utf8: path_utf8,
            commdlg_error: 0u32,
        };
    }

    pub fn cancelled() -> OpenFileResult {
        return OpenFileResult {
            status: OpenFileStatus.Cancelled,
            path_utf8: Vec.new(),
            commdlg_error: 0u32,
        };
    }

    pub fn unavailable() -> OpenFileResult {
        return OpenFileResult {
            status: OpenFileStatus.Unavailable,
            path_utf8: Vec.new(),
            commdlg_error: 0u32,
        };
    }

    pub fn dialog_error(code: u32) -> OpenFileResult {
        return OpenFileResult {
            status: OpenFileStatus.DialogError,
            path_utf8: Vec.new(),
            commdlg_error: code,
        };
    }
}

// Encodes `(label, pattern)` filter entries into Win32 `OPENFILENAMEW.lpstrFilter` format:
//   UTF-16LE(label0) + 0x0000 + UTF-16LE(pattern0) + 0x0000 + ... + 0x0000 (double-NUL).
// Falls back to `"All Files (*.*)\0*.*\0\0"` when no non-empty filters are supplied.
pub fn encode_file_dialog_filters_utf16_le(filters: [FileDialogFilter]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var added: i64 = 0;
    var i: i64 = 0;
    while i < filters.len() {
        let lbl = filters[i].label_utf8.as_slice();
        let pat = filters[i].pattern_utf8.as_slice();
        if lbl.len() > 0 && pat.len() > 0 {
            append_utf16_le(out~, lbl);
            out.push(0u8);
            out.push(0u8);
            append_utf16_le(out~, pat);
            out.push(0u8);
            out.push(0u8);
            added += 1;
        }
        i += 1;
    }
    if added == 0 {
        append_utf16_le(out~, "All Files (*.*)");
        out.push(0u8);
        out.push(0u8);
        append_utf16_le(out~, "*.*");
        out.push(0u8);
        out.push(0u8);
    }
    // Final terminating NUL code unit (completing the double-NUL terminator).
    out.push(0u8);
    out.push(0u8);
    return out;
}

// Builds an exact 152-byte Win64 `OPENFILENAMEW` ABI struct in little-endian byte order.
// Using explicit offset writes guarantees 100% ABI parity with Windows x64 `commdlg.h`
// regardless of host compiler struct alignment rules, and enables direct Linux verification.
pub fn build_openfilenamew_win64_bytes(
    hwnd_owner_addr: u64,
    filter_ptr_addr: u64,
    filter_index: u32,
    file_buf_ptr_addr: u64,
    max_file_chars: u32,
    initial_dir_ptr_addr: u64,
    title_ptr_addr: u64,
    flags: u32,
    def_ext_ptr_addr: u64,
) -> Vec<u8> {
    var buf = alloc_zero_bytes(openfilenamew_win64_size());
    let s = buf.as_mut_slice();
    write_u32_le(s, ofn_off_struct_size(), u32(openfilenamew_win64_size()));
    write_u64_le(s, ofn_off_hwnd_owner(), hwnd_owner_addr);
    write_u64_le(s, ofn_off_filter(), filter_ptr_addr);
    write_u32_le(s, ofn_off_filter_index(), if filter_index > 0u32 { filter_index } else { 1u32 });
    write_u64_le(s, ofn_off_file(), file_buf_ptr_addr);
    write_u32_le(s, ofn_off_max_file(), max_file_chars);
    write_u64_le(s, ofn_off_initial_dir(), initial_dir_ptr_addr);
    write_u64_le(s, ofn_off_title(), title_ptr_addr);
    write_u32_le(s, ofn_off_flags(), flags);
    write_u64_le(s, ofn_off_def_ext(), def_ext_ptr_addr);
    return buf;
}

pub fn decode_openfilenamew_selected_path(file_buf_utf16: [u8]^) -> Vec<u8> {
    return decode_utf16_le_nul_service(file_buf_utf16);
}

pub struct Win32FileDialogOps {
    pub ctx: c_handle,
    pub get_open_file_name_w: fn(c_handle, c_handle) -> i32,
    pub comm_dlg_extended_error: fn(c_handle) -> u32,
}

pub fn open_file_dialog_with_ops(
    ops: Win32FileDialogOps^,
    hwnd: c_handle,
    req: OpenFileRequest^,
) -> OpenFileResult {
    let filter_u16 = encode_file_dialog_filters_utf16_le(req.filters.as_slice());
    let title_u16 = if req.title_utf8.len() > 0 {
        encode_utf16_le_nul_service(req.title_utf8.as_slice())
    } else {
        Vec.new()
    };
    let dir_u16 = if req.initial_dir_utf8.len() > 0 {
        encode_utf16_le_nul_service(req.initial_dir_utf8.as_slice())
    } else {
        Vec.new()
    };
    let ext_u16 = if req.default_ext_utf8.len() > 0 {
        encode_utf16_le_nul_service(req.default_ext_utf8.as_slice())
    } else {
        Vec.new()
    };

    let eff_chars = if req.max_path_chars >= 260 && req.max_path_chars <= 32768 {
        req.max_path_chars
    } else {
        4096
    };
    var file_buf = alloc_zero_bytes(eff_chars * 2);

    let hwnd_addr = handle_to_u64(hwnd);
    let filter_addr = slice_first_u64_addr(filter_u16.as_slice());
    let title_addr = slice_first_u64_addr(title_u16.as_slice());
    let dir_addr = slice_first_u64_addr(dir_u16.as_slice());
    let ext_addr = slice_first_u64_addr(ext_u16.as_slice());
    let file_addr = mut_slice_first_u64_addr(file_buf.as_mut_slice());

    var ofn_bytes = build_openfilenamew_win64_bytes(
        hwnd_addr,
        filter_addr,
        req.filter_index,
        file_addr,
        u32(eff_chars),
        dir_addr,
        title_addr,
        req.flags,
        ext_addr,
    );

    let ofn_handle = mut_slice_first_handle(ofn_bytes.as_mut_slice());
    let open_fn = ops.get_open_file_name_w;
    let err_fn = ops.comm_dlg_extended_error;
    let ok = open_fn(ops.ctx, ofn_handle);

    // Keep backing UTF-16 buffers alive strictly across the dialog invocation!
    let _keep_filter = filter_u16.len();
    let _keep_title = title_u16.len();
    let _keep_dir = dir_u16.len();
    let _keep_ext = ext_u16.len();

    if ok != 0 {
        let selected = decode_openfilenamew_selected_path(file_buf.as_slice());
        return OpenFileResult.selected(selected);
    }

    let err_code = err_fn(ops.ctx);
    if err_code == 0u32 {
        return OpenFileResult.cancelled();
    }
    return OpenFileResult.dialog_error(err_code);
}

// ============================================================================
// 3. WM_GETMINMAXINFO DPI-Scaled Min Window Track Size
// ============================================================================

// Win32 `MINMAXINFO` (40 bytes on x64: 5 x `POINT { x: i32, y: i32 }`):
//   offset 0..8   : ptReserved
//   offset 8..16  : ptMaxSize
//   offset 16..24 : ptMaxPosition
//   offset 24..32 : ptMinTrackSize (x at 24, y at 28)
//   offset 32..40 : ptMaxTrackSize
pub fn minmaxinfo_win64_size() -> i64 { return 40; }
pub fn minmaxinfo_min_track_x_offset() -> i64 { return 24; }
pub fn minmaxinfo_min_track_y_offset() -> i64 { return 28; }

pub fn compute_min_track_size_px(
    min_logical_w: i64,
    min_logical_h: i64,
    dpi: u32,
    nonclient_pad_w: i64,
    nonclient_pad_h: i64,
) -> (i32, i32) {
    let safe_dpi = if dpi >= 48u32 { dpi } else { 96u32 };
    let scale = f64(safe_dpi) / 96.0;
    let pad_w = if nonclient_pad_w > 0 { nonclient_pad_w } else { 0 };
    let pad_h = if nonclient_pad_h > 0 { nonclient_pad_h } else { 0 };
    let out_w = if min_logical_w > 0 {
        i32(i64(zui_abi.f64_round(f64(min_logical_w) * scale)) + pad_w)
    } else {
        0
    };
    let out_h = if min_logical_h > 0 {
        i32(i64(zui_abi.f64_round(f64(min_logical_h) * scale)) + pad_h)
    } else {
        0
    };
    return (out_w, out_h);
}

pub fn apply_minmaxinfo_bytes(
    mmi: [u8]~,
    min_logical_w: i64,
    min_logical_h: i64,
    dpi: u32,
    nonclient_pad_w: i64,
    nonclient_pad_h: i64,
) -> bool {
    if mmi.len() < minmaxinfo_win64_size() {
        return false;
    }
    let (px_w, px_h) = compute_min_track_size_px(
        min_logical_w,
        min_logical_h,
        dpi,
        nonclient_pad_w,
        nonclient_pad_h,
    );
    var applied = false;
    if px_w > 0 {
        write_i32_le(mmi, minmaxinfo_min_track_x_offset(), px_w);
        applied = true;
    }
    if px_h > 0 {
        write_i32_le(mmi, minmaxinfo_min_track_y_offset(), px_h);
        applied = true;
    }
    return applied;
}

// ============================================================================
// 4. WM_DROPFILES UTF-16LE Path Decoding, FIFO Queue & Shell32 Extraction
// ============================================================================

pub fn drag_query_file_count_index() -> u32 { return 4294967295u32; } // 0xFFFFFFFF
pub fn drop_file_max_utf16_chars() -> i64 { return 32768; }

pub fn decode_dropped_file_utf16(utf16_le: [u8]^) -> Vec<u8> {
    return decode_utf16_le_nul_service(utf16_le);
}

pub struct Win32DropFileQueue {
    pub paths: Vec<Vec<u8>>,
}

impl Win32DropFileQueue {
    pub fn new() -> Win32DropFileQueue {
        return Win32DropFileQueue { paths: Vec.new() };
    }

    pub fn len(self^) -> i64 {
        return self.paths.len();
    }

    pub fn is_empty(self^) -> bool {
        return self.paths.len() == 0;
    }

    pub fn clear(self~) {
        self.paths.clear();
    }

    pub fn push_utf8_path(self~, path_utf8: [u8]^) -> bool {
        if path_utf8.len() == 0 {
            return false;
        }
        self.paths.push(clone_bytes(path_utf8));
        return true;
    }

    pub fn push_utf16_path(self~, utf16_le: [u8]^) -> bool {
        let decoded = decode_dropped_file_utf16(utf16_le);
        if decoded.len() == 0 {
            return false;
        }
        self.paths.push(decoded);
        return true;
    }

    pub fn drain_all(self~) -> Vec<Vec<u8>> {
        var out: Vec<Vec<u8>> = Vec.new();
        let ps = self.paths.as_slice();
        let _ = out.reserve(ps.len());
        var i: i64 = 0;
        while i < ps.len() {
            out.push(clone_bytes(ps[i].as_slice()));
            i += 1;
        }
        self.paths.clear();
        return out;
    }
}

pub struct Win32ShellDropOps {
    pub ctx: c_handle,
    pub drag_query_file_w: fn(c_handle, c_handle, u32, c_handle, u32) -> u32,
    pub drag_finish: fn(c_handle, c_handle) -> (),
}

// Extracts all dropped files from an `HDROP` handle via `DragQueryFileW` and ALWAYS calls
// `DragFinish(hdrop)` before returning (preventing shell memory leaks even on 0 files).
pub fn extract_dropped_files_with_ops(
    ops: Win32ShellDropOps^,
    hdrop: c_handle,
    queue: Win32DropFileQueue~,
) -> i64 {
    if hdrop == c_null() {
        return 0;
    }
    let query_fn = ops.drag_query_file_w;
    let finish_fn = ops.drag_finish;

    let count = i64(query_fn(ops.ctx, hdrop, drag_query_file_count_index(), c_null(), 0u32));
    var added: i64 = 0;
    let max_chars = drop_file_max_utf16_chars();
    var idx: i64 = 0;
    while idx < count {
        let needed_chars = i64(query_fn(ops.ctx, hdrop, u32(idx), c_null(), 0u32));
        if needed_chars > 0 && needed_chars < max_chars {
            let buf_chars = needed_chars + 1;
            var u16_buf = alloc_zero_bytes(buf_chars * 2);
            let dst_h = mut_slice_first_handle(u16_buf.as_mut_slice());
            let copied = i64(query_fn(ops.ctx, hdrop, u32(idx), dst_h, u32(buf_chars)));
            if copied > 0 {
                let used_bytes = if copied * 2 <= u16_buf.len() { copied * 2 } else { u16_buf.len() };
                if queue.push_utf16_path(u16_buf.as_slice()[0..used_bytes]^) {
                    added += 1;
                }
            }
        }
        idx += 1;
    }

    finish_fn(ops.ctx, hdrop);
    return added;
}
