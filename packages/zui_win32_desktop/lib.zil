// ZUI Reusable Win32 2D Desktop Host Library (`packages/zui_win32_desktop/lib.zil`).
// 100% cross-platform linkable on BOTH Linux and Windows for unit tests:
//   - ZERO `dlopen` / `dlsym` / `dlclose`
//   - ZERO direct Win32 `extern "C"` symbols (isolated in `win32_hwnd_runner.zil`)
//   - ZERO dependency on `zui_platform_win32` or `zui_inspector_core`
//
// Business apps import `zui_win32_desktop` for shared window config, unified input events,
// frame stats, BGRA32 top-down DIB packing, DPI coordinate transforms, UTF-16 surrogate
// decoding, and scripted smoke automation. The native Win32 HWND loop lives in
// `zui_win32_desktop.win32_hwnd_runner`.

import std.utf8;
import zui_abi;
import zui_2d;
import zui_text;
import win32_wake;
import win32_platform_services;

pub fn package_version() -> u32 {
    return 100u32;
}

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

// ============================================================================
// 1. Desktop Window Config, Input Events, Frame Stats & Callbacks Contract
// ============================================================================

pub struct DesktopWindowConfig {
    pub title: Vec<u8>,
    pub class_name: Vec<u8>,
    pub initial_width: i64,
    pub initial_height: i64,
    pub min_width: i64,
    pub min_height: i64,
    pub min_logical_width: i64,
    pub min_logical_height: i64,
    pub accept_drop_files: bool,
    pub smoke_hwnd: bool,
    pub out_ppm_path: Vec<u8>,
    pub dpi_scale_override: f64,
}

impl DesktopWindowConfig {
    pub fn new(title: [u8]^, initial_width: i64, initial_height: i64) -> DesktopWindowConfig {
        let w = if initial_width >= 320 { initial_width } else { 1024 };
        let h = if initial_height >= 240 { initial_height } else { 680 };
        return DesktopWindowConfig {
            title: clone_bytes(title),
            class_name: clone_bytes("ZUI.Win32DesktopHost.v1"),
            initial_width: w,
            initial_height: h,
            min_width: 640,
            min_height: 420,
            min_logical_width: 0,
            min_logical_height: 0,
            accept_drop_files: false,
            smoke_hwnd: false,
            out_ppm_path: Vec.new(),
            dpi_scale_override: 0.0,
        };
    }

    pub fn default_desktop(title: [u8]^) -> DesktopWindowConfig {
        return DesktopWindowConfig.new(title, 1024, 680);
    }

    pub fn set_min_size(self~, min_w: i64, min_h: i64) {
        self.min_width = if min_w >= 200 { min_w } else { 200 };
        self.min_height = if min_h >= 160 { min_h } else { 160 };
    }

    // Configure DPI-scaled WM_GETMINMAXINFO minimum logical window size (0 = unconstrained).
    pub fn set_min_logical_size(self~, min_w: i64, min_h: i64) {
        self.min_logical_width = if min_w > 0 { min_w } else { 0 };
        self.min_logical_height = if min_h > 0 { min_h } else { 0 };
    }

    // Opt in to Win32 WM_DROPFILES delivery via dynamic shell32.dll DragAcceptFiles.
    pub fn set_accept_drop_files(self~, enabled: bool) {
        self.accept_drop_files = enabled;
    }

    pub fn set_class_name(self~, class_name: [u8]^) {
        if class_name.len() > 0 {
            self.class_name = clone_bytes(class_name);
        }
    }

    pub fn set_smoke_hwnd(self~, enabled: bool) {
        self.smoke_hwnd = enabled;
    }

    pub fn set_out_ppm_path(self~, path: [u8]^) {
        self.out_ppm_path = clone_bytes(path);
    }

    pub fn set_dpi_scale_override(self~, scale: f64) {
        if scale >= 0.5 && scale <= 4.0 {
            self.dpi_scale_override = scale;
        }
    }

    pub fn clamped_width(self^, raw_w: i64) -> i64 {
        return if raw_w < self.min_width { self.min_width } else { raw_w };
    }

    pub fn clamped_height(self^, raw_h: i64) -> i64 {
        return if raw_h < self.min_height { self.min_height } else { raw_h };
    }
}

fn slice_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn parse_dpi_test_scale_arg(raw: [u8]^) -> f64 {
    if slice_eq(raw, "1") || slice_eq(raw, "1.0") || slice_eq(raw, "1.00") || slice_eq(raw, "100") || slice_eq(raw, "100%") {
        return 1.0;
    }
    if slice_eq(raw, "1.25") || slice_eq(raw, "125") || slice_eq(raw, "125%") {
        return 1.25;
    }
    if slice_eq(raw, "1.5") || slice_eq(raw, "1.50") || slice_eq(raw, "150") || slice_eq(raw, "150%") {
        return 1.5;
    }
    if slice_eq(raw, "1.75") || slice_eq(raw, "175") || slice_eq(raw, "175%") {
        return 1.75;
    }
    if slice_eq(raw, "2") || slice_eq(raw, "2.0") || slice_eq(raw, "2.00") || slice_eq(raw, "200") || slice_eq(raw, "200%") {
        return 2.0;
    }
    return 0.0;
}

// Unified cross-platform-ready desktop input event enum delivered to business apps.
pub enum DesktopInputEvent {
    PointerMove(f64, f64, u32, zui_abi.Modifiers),
    PointerDown(f64, f64, u32, zui_abi.Modifiers),
    PointerUp(f64, f64, u32, zui_abi.Modifiers),
    Wheel(f64, f64, f64, f64, zui_abi.Modifiers),
    KeyDown(zui_abi.KeyEvent, u64),
    TextInput(Vec<u8>),
    Resize(i64, i64),
    DpiChanged(u32, f64, i64, i64),
    CloseRequested,
    FocusChanged(bool),
    ImePreedit(Vec<u8>, i64),
    ImeCommit(Vec<u8>),
    ImeCancel,
    Wake,
    DropFile(Vec<u8>),
}

pub fn desktop_input_event_tag(ev: DesktopInputEvent^) -> i32 {
    ev.* match {
        DesktopInputEvent.PointerMove(_, _, _, _) => { return 0; }
        DesktopInputEvent.PointerDown(_, _, _, _) => { return 1; }
        DesktopInputEvent.PointerUp(_, _, _, _) => { return 2; }
        DesktopInputEvent.Wheel(_, _, _, _, _) => { return 3; }
        DesktopInputEvent.KeyDown(_, _) => { return 4; }
        DesktopInputEvent.TextInput(_) => { return 5; }
        DesktopInputEvent.Resize(_, _) => { return 6; }
        DesktopInputEvent.DpiChanged(_, _, _, _) => { return 7; }
        DesktopInputEvent.CloseRequested => { return 8; }
        DesktopInputEvent.FocusChanged(_) => { return 9; }
        DesktopInputEvent.ImePreedit(_, _) => { return 10; }
        DesktopInputEvent.ImeCommit(_) => { return 11; }
        DesktopInputEvent.ImeCancel => { return 12; }
        DesktopInputEvent.Wake => { return 13; }
        DesktopInputEvent.DropFile(_) => { return 14; }
    };
}

pub struct DesktopEventOutcome {
    pub needs_redraw: bool,
    pub should_close: bool,
}

impl DesktopEventOutcome {
    pub fn ignored() -> DesktopEventOutcome {
        return DesktopEventOutcome { needs_redraw: false, should_close: false };
    }

    pub fn redraw() -> DesktopEventOutcome {
        return DesktopEventOutcome { needs_redraw: true, should_close: false };
    }

    pub fn close() -> DesktopEventOutcome {
        return DesktopEventOutcome { needs_redraw: false, should_close: true };
    }
}

pub struct DesktopRenderOutput {
    pub surface: zui_2d.SoftwareSurface,
    pub layout_runs: u64,
    pub style_evals: u64,
    pub title_override: Vec<u8>,
    pub ime_caret_active: bool,
    pub ime_caret_x: f64,
    pub ime_caret_y: f64,
}

impl DesktopRenderOutput {
    pub fn new(surface: zui_2d.SoftwareSurface, layout_runs: u64, style_evals: u64) -> DesktopRenderOutput {
        return DesktopRenderOutput {
            surface: surface,
            layout_runs: layout_runs,
            style_evals: style_evals,
            title_override: Vec.new(),
            ime_caret_active: false,
            ime_caret_x: 0.0,
            ime_caret_y: 0.0,
        };
    }

    pub fn with_title(
        surface: zui_2d.SoftwareSurface,
        layout_runs: u64,
        style_evals: u64,
        title: [u8]^,
    ) -> DesktopRenderOutput {
        return DesktopRenderOutput {
            surface: surface,
            layout_runs: layout_runs,
            style_evals: style_evals,
            title_override: clone_bytes(title),
            ime_caret_active: false,
            ime_caret_x: 0.0,
            ime_caret_y: 0.0,
        };
    }

    pub fn set_ime_caret(self~, active: bool, logical_x: f64, logical_y: f64) {
        self.ime_caret_active = active;
        self.ime_caret_x = logical_x;
        self.ime_caret_y = logical_y;
    }
}

pub struct DesktopFrameStats {
    pub frames_presented: u64,
    pub layout_runs: u64,
    pub style_evals: u64,
    pub idle_waits: u64,
    pub last_dpi_scale: f64,
    pub width_px: i64,
    pub height_px: i64,
    pub clean_shutdown: bool,
}

impl DesktopFrameStats {
    pub fn new(width_px: i64, height_px: i64, dpi_scale: f64) -> DesktopFrameStats {
        let eff_scale = if dpi_scale > 0.0 { dpi_scale } else { 1.0 };
        return DesktopFrameStats {
            frames_presented: 0u64,
            layout_runs: 0u64,
            style_evals: 0u64,
            idle_waits: 0u64,
            last_dpi_scale: eff_scale,
            width_px: width_px,
            height_px: height_px,
            clean_shutdown: false,
        };
    }

    pub fn record_present(
        self~,
        width_px: i64,
        height_px: i64,
        dpi_scale: f64,
        layout_runs: u64,
        style_evals: u64,
    ) {
        self.frames_presented += 1u64;
        self.width_px = width_px;
        self.height_px = height_px;
        if dpi_scale > 0.0 {
            self.last_dpi_scale = dpi_scale;
        }
        self.layout_runs = layout_runs;
        self.style_evals = style_evals;
    }

    pub fn record_idle_wait(self~) {
        self.idle_waits += 1u64;
    }

    pub fn mark_clean_shutdown(self~) {
        self.clean_shutdown = true;
    }
}

// ============================================================================
// 2. Top-Down BGRA32 DIB Packing (for Win32 StretchDIBits / BitBlt)
// ============================================================================

pub struct Win32Bgra32Dib {
    pub width: i64,
    pub height: i64,
    pub bi_size: u32,
    pub bi_width: i32,
    pub bi_height: i32, // negative = top-down origin matching ZUI coordinates
    pub bi_planes: u16,
    pub bi_bit_count: u16,
    pub bi_compression: u32,
    pub bi_size_image: u32,
    pub bgra_bytes: Vec<u8>,
    pub checksum: u64,
}

impl Win32Bgra32Dib {
    pub fn is_valid_top_down(self^) -> bool {
        if self.width <= 0 || self.height <= 0 {
            return false;
        }
        return self.bi_size == 40u32
            && self.bi_width == i32(self.width)
            && self.bi_height == (0 - i32(self.height))
            && self.bi_planes == 1u16
            && self.bi_bit_count == 32u16
            && self.bi_compression == 0u32
            && self.bgra_bytes.len() == self.width * self.height * 4;
    }
}

pub fn pack_surface_to_win32_bgra32(surface: zui_2d.SoftwareSurface^) -> Win32Bgra32Dib {
    let bgra = surface.to_bgra8();
    let csum = surface.checksum_u64();
    return Win32Bgra32Dib {
        width: surface.width,
        height: surface.height,
        bi_size: 40u32,
        bi_width: i32(surface.width),
        bi_height: 0 - i32(surface.height),
        bi_planes: 1u16,
        bi_bit_count: 32u16,
        bi_compression: 0u32,
        bi_size_image: u32(bgra.len()),
        bgra_bytes: bgra,
        checksum: csum,
    };
}

// ============================================================================
// 3. DPI & Coordinate Conversion Helpers
// ============================================================================

pub fn dpi_to_scale(dpi: u32) -> f64 {
    let safe_dpi = if dpi < 48u32 { 96u32 } else { dpi };
    return f64(safe_dpi) / 96.0;
}

pub fn client_px_to_logical(px: i64, py: i64, dpi_scale: f64) -> zui_abi.PointF {
    let s = if dpi_scale > 0.0 { dpi_scale } else { 1.0 };
    return zui_abi.PointF.new(f64(px) / s, f64(py) / s);
}

pub fn logical_to_client_px(lx: f64, ly: f64, dpi_scale: f64) -> (i64, i64) {
    let s = if dpi_scale > 0.0 { dpi_scale } else { 1.0 };
    let px = i64(zui_abi.f64_round(lx * s));
    let py = i64(zui_abi.f64_round(ly * s));
    return (px, py);
}

pub fn client_size_to_logical(width_px: i64, height_px: i64, dpi_scale: f64) -> zui_abi.SizeF {
    let s = if dpi_scale > 0.0 { dpi_scale } else { 1.0 };
    let w = if width_px > 0 { f64(width_px) / s } else { 0.0 };
    let h = if height_px > 0 { f64(height_px) / s } else { 0.0 };
    return zui_abi.SizeF.new(w, h);
}

// ============================================================================
// 4. UTF-16LE Encoder & Surrogate-Pair Decoder (ASCII, CJK, Supplementary)
// ============================================================================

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
    out.push(0u8);
    out.push(0u8);
    return out;
}

// Stateful UTF-16 code-unit decoder for Win32 WM_CHAR streams:
// buffers high surrogates (0xD800..0xDBFF) and pairs them with low surrogates (0xDC00..0xDFFF)
// into valid 4-byte UTF-8 supplementary code points (e.g. emoji, CJK Extension B).
pub struct Utf16SurrogateDecoder {
    pub pending_high: u32,
}

impl Utf16SurrogateDecoder {
    pub fn new() -> Utf16SurrogateDecoder {
        return Utf16SurrogateDecoder { pending_high: 0u32 };
    }

    pub fn reset(self~) {
        self.pending_high = 0u32;
    }

    pub fn feed_utf16_unit(self~, code_unit: u32) -> Option<Vec<u8>> {
        // High surrogate (0xD800..=0xDBFF)
        if code_unit >= 55296u32 && code_unit <= 56319u32 {
            self.pending_high = code_unit;
            return Option.<Vec<u8>>.None();
        }

        // Low surrogate (0xDC00..=0xDFFF)
        if code_unit >= 56320u32 && code_unit <= 57343u32 {
            if self.pending_high >= 55296u32 && self.pending_high <= 56319u32 {
                let hi = self.pending_high - 55296u32;
                let lo = code_unit - 56320u32;
                self.pending_high = 0u32;
                let cp = 65536u32 + ((hi << 10u32) | lo);
                var out: Vec<u8> = Vec.new();
                if push_utf8_scalar(out~, cp) {
                    return Option.<Vec<u8>>.Some(out);
                }
            }
            self.pending_high = 0u32;
            return Option.<Vec<u8>>.None();
        }

        // Any non-surrogate clears a dangling high surrogate.
        self.pending_high = 0u32;

        // Ignore ASCII control characters (< 0x20) and DEL (0x7F); command keys arrive via WM_KEYDOWN.
        if code_unit < 32u32 || code_unit == 127u32 || code_unit > 65535u32 {
            return Option.<Vec<u8>>.None();
        }
        var out: Vec<u8> = Vec.new();
        if push_utf8_scalar(out~, code_unit) {
            return Option.<Vec<u8>>.Some(out);
        }
        return Option.<Vec<u8>>.None();
    }
}

// Decodes a raw UTF-16LE byte buffer (such as from Win32 `ImmGetCompositionStringW`) into UTF-8.
// Stops at embedded NUL (0x0000) if present and handles BMP, CJK, and UTF-16 surrogate pairs cleanly.
pub fn decode_utf16_le_bytes(utf16_le: [u8]^) -> Vec<u8> {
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

// Converts a Win32 `GCS_CURSORPOS` UTF-16 code-unit index into the corresponding valid UTF-8 byte offset.
pub fn utf16_units_to_utf8_byte_offset(utf16_le: [u8]^, utf16_cursor_units: i64) -> i64 {
    if utf16_cursor_units <= 0 {
        return 0;
    }
    let unit_count = utf16_le.len() / 2;
    let limit = if utf16_cursor_units < unit_count { utf16_cursor_units } else { unit_count };
    var utf8_bytes: i64 = 0;
    var i: i64 = 0;
    while i < limit {
        let u = u32(utf16_le[i * 2]) | (u32(utf16_le[i * 2 + 1]) << 8u32);
        if u == 0u32 {
            break;
        }
        if u >= 55296u32 && u <= 56319u32 {
            if i + 1 < unit_count {
                let lo = u32(utf16_le[(i + 1) * 2]) | (u32(utf16_le[(i + 1) * 2 + 1]) << 8u32);
                if lo >= 56320u32 && lo <= 57343u32 {
                    if i + 2 <= limit {
                        utf8_bytes += 4;
                    }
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
        if u <= 127u32 {
            utf8_bytes += 1;
        } else if u <= 2047u32 {
            utf8_bytes += 2;
        } else {
            utf8_bytes += 3;
        }
        i += 1;
    }
    return utf8_bytes;
}

// ============================================================================
// 5. Win32 Message Constants & Cross-Platform Translators
// ============================================================================

pub fn wm_destroy() -> i32 { return 2; }
pub fn wm_size() -> i32 { return 5; }
pub fn wm_setfocus() -> i32 { return 7; }
pub fn wm_killfocus() -> i32 { return 8; }
pub fn wm_paint() -> i32 { return 15; }
pub fn wm_close() -> i32 { return 16; }
pub fn wm_quit() -> i32 { return 18; }
pub fn wm_erasebkgnd() -> i32 { return 20; }
pub fn wm_getminmaxinfo() -> i32 { return 36; } // 0x0024
pub fn wm_keydown() -> i32 { return 256; }
pub fn wm_keyup() -> i32 { return 257; }
pub fn wm_char() -> i32 { return 258; }
pub fn wm_ime_startcomposition() -> i32 { return 269; } // 0x010D
pub fn wm_ime_endcomposition() -> i32 { return 270; }   // 0x010E
pub fn wm_ime_composition() -> i32 { return 271; }      // 0x010F
pub fn wm_timer() -> i32 { return 275; }
pub fn wm_mousemove() -> i32 { return 512; }
pub fn wm_lbuttondown() -> i32 { return 513; }
pub fn wm_lbuttonup() -> i32 { return 514; }
pub fn wm_rbuttondown() -> i32 { return 516; }
pub fn wm_rbuttonup() -> i32 { return 517; }
pub fn wm_mousewheel() -> i32 { return 522; }
pub fn wm_dropfiles() -> i32 { return 563; }    // 0x0233
pub fn wm_dpichanged() -> i32 { return 736; }   // 0x02E0

// Win32 IME & Window-Long constants
pub fn gcs_compstr() -> u32 { return 8u32; }        // 0x0008
pub fn gcs_cursorpos() -> u32 { return 128u32; }    // 0x0080
pub fn gcs_resultstr() -> u32 { return 2048u32; }   // 0x0800
pub fn cfs_point() -> u32 { return 2u32; }          // 0x0002
pub fn gwlp_userdata() -> i32 { return -21; }       // GWLP_USERDATA
pub fn vk_processkey() -> i64 { return 229; }       // 0xE5

// Private app messages forwarded from synchronous WndProc callbacks to the main loop.
pub fn wm_app_resize() -> i32 { return 32769; }     // WM_APP + 1
pub fn wm_app_close() -> i32 { return 32770; }      // WM_APP + 2
pub fn wm_app_dpi() -> i32 { return 32771; }        // WM_APP + 3
pub fn wm_app_focus() -> i32 { return 32772; }      // WM_APP + 4
pub fn wm_app_ime_event() -> i32 { return 32773; }  // WM_APP + 5
pub fn wm_app_wake() -> i32 { return 32774; }       // WM_APP + 6 (distinct from WM_APP_CLOSE!)
pub fn wm_app_dropfiles() -> i32 { return 32775; }  // WM_APP + 7

pub fn dib_rgb_colors() -> u32 { return 0u32; }
pub fn srccopy_rop() -> u32 { return 13369376u32; } // 0x00CC0020

pub fn unpack_lparam_signed_xy(lparam: i64) -> (i64, i64) {
    let raw_x = lparam & 65535;
    let raw_y = (lparam >> 16) & 65535;
    let x = if raw_x >= 32768 { raw_x - 65536 } else { raw_x };
    let y = if raw_y >= 32768 { raw_y - 65536 } else { raw_y };
    return (x, y);
}

pub fn pack_lparam_xy(x: i64, y: i64) -> i64 {
    return ((y & 65535) << 16) | (x & 65535);
}

pub fn unpack_size_lparam(lparam: i64) -> (i64, i64) {
    return (lparam & 65535, (lparam >> 16) & 65535);
}

pub fn unpack_wheel_delta(wparam: i64) -> i64 {
    let v = (wparam >> 16) & 65535;
    return if v >= 32768 { v - 65536 } else { v };
}

pub fn unpack_dpi_wparam(wparam: i64) -> u32 {
    let lo = wparam & 65535;
    return if lo >= 48 { u32(lo) } else { 96u32 };
}

pub fn mouse_modifiers_from_wparam(wparam: i64) -> zui_abi.Modifiers {
    return zui_abi.Modifiers.new(
        (wparam & 4) != 0, // MK_SHIFT
        (wparam & 8) != 0, // MK_CONTROL
        false,
        false,
    );
}

pub fn mouse_buttons_from_wparam(wparam: i64) -> u32 {
    var buttons: u32 = 0u32;
    if (wparam & 1) != 0 { buttons = buttons | 1u32; }  // MK_LBUTTON
    if (wparam & 2) != 0 { buttons = buttons | 2u32; }  // MK_RBUTTON
    if (wparam & 16) != 0 { buttons = buttons | 4u32; } // MK_MBUTTON
    return buttons;
}

pub fn translate_vk_to_key_event(
    vk: i64,
    lparam: i64,
    pressed: bool,
    mods: zui_abi.Modifiers,
    timestamp_ns: u64,
) -> (zui_abi.KeyEvent, u64) {
    let repeat = pressed && ((lparam & 1073741824) != 0);
    var intent = zui_abi.KeyIntent.None;
    var keysym: u64 = if vk >= 0 { u64(vk) } else { 0u64 };

    if mods.ctrl || mods.meta {
        if vk == 70 { intent = zui_abi.KeyIntent.Find; keysym = 102u64; }
        else if vk == 67 { intent = zui_abi.KeyIntent.Copy; keysym = 99u64; }
        else if vk == 88 { intent = zui_abi.KeyIntent.Cut; keysym = 120u64; }
        else if vk == 86 { intent = zui_abi.KeyIntent.Paste; keysym = 118u64; }
        else if vk == 65 { intent = zui_abi.KeyIntent.SelectAll; keysym = 97u64; }
        else if vk == 90 { intent = zui_abi.KeyIntent.Undo; keysym = 122u64; }
        else if vk == 89 { intent = zui_abi.KeyIntent.Redo; keysym = 121u64; }
    } else if vk == 27 { intent = zui_abi.KeyIntent.Cancel; }
    else if vk == 13 { intent = zui_abi.KeyIntent.Confirm; }
    else if vk == 32 { intent = zui_abi.KeyIntent.Space; }
    else if vk == 8 { intent = zui_abi.KeyIntent.Backspace; }
    else if vk == 46 { intent = zui_abi.KeyIntent.Delete; }
    else if vk == 9 { intent = if mods.shift { zui_abi.KeyIntent.TabPrev } else { zui_abi.KeyIntent.TabNext }; }
    else if vk == 38 { intent = zui_abi.KeyIntent.ArrowUp; }
    else if vk == 40 { intent = zui_abi.KeyIntent.ArrowDown; }
    else if vk == 37 { intent = zui_abi.KeyIntent.ArrowLeft; }
    else if vk == 39 { intent = zui_abi.KeyIntent.ArrowRight; }
    else if vk == 33 { intent = zui_abi.KeyIntent.PageUp; }
    else if vk == 34 { intent = zui_abi.KeyIntent.PageDown; }
    else if vk == 36 { intent = zui_abi.KeyIntent.Home; }
    else if vk == 35 { intent = zui_abi.KeyIntent.End; }

    let ke = zui_abi.KeyEvent {
        intent: intent,
        physical_key: if vk >= 0 { u32(vk) } else { 0u32 },
        pressed: pressed,
        repeat: repeat,
        modifiers: mods,
        timestamp_ns: timestamp_ns,
    };
    return (ke, keysym);
}

// ============================================================================
// 6. Reusable Scripted Smoke Step Runner (Shared by Tests & Win32 HWND Smoke)
// ============================================================================

pub enum SmokeAction {
    ClickLogical(f64, f64),
    TypeTextUtf8(Vec<u8>),
    PressVirtualKey(i64),
    WheelAt(f64, f64, i64), // logical x, y, raw Win32 wheel delta (+120 up / -120 down)
    RequestClose,
}

pub struct SmokeStep {
    pub after_frame: u64,
    pub label: Vec<u8>,
    pub kind_tag: i32, // 0=ClickLogical, 1=TypeTextUtf8, 2=PressVirtualKey, 3=WheelAt, 4=RequestClose
    pub x: f64,
    pub y: f64,
    pub param_i64: i64,
    pub text_utf8: Vec<u8>,
}

impl SmokeStep {
    pub fn click(after_frame: u64, label: [u8]^, lx: f64, ly: f64) -> SmokeStep {
        return SmokeStep {
            after_frame: after_frame,
            label: clone_bytes(label),
            kind_tag: 0,
            x: lx,
            y: ly,
            param_i64: 0,
            text_utf8: Vec.new(),
        };
    }

    pub fn type_text(after_frame: u64, label: [u8]^, utf8_text: [u8]^) -> SmokeStep {
        return SmokeStep {
            after_frame: after_frame,
            label: clone_bytes(label),
            kind_tag: 1,
            x: 0.0,
            y: 0.0,
            param_i64: 0,
            text_utf8: clone_bytes(utf8_text),
        };
    }

    pub fn press_vk(after_frame: u64, label: [u8]^, vk: i64) -> SmokeStep {
        return SmokeStep {
            after_frame: after_frame,
            label: clone_bytes(label),
            kind_tag: 2,
            x: 0.0,
            y: 0.0,
            param_i64: vk,
            text_utf8: Vec.new(),
        };
    }

    pub fn wheel(after_frame: u64, label: [u8]^, lx: f64, ly: f64, delta: i64) -> SmokeStep {
        return SmokeStep {
            after_frame: after_frame,
            label: clone_bytes(label),
            kind_tag: 3,
            x: lx,
            y: ly,
            param_i64: delta,
            text_utf8: Vec.new(),
        };
    }

    pub fn close(after_frame: u64, label: [u8]^) -> SmokeStep {
        return SmokeStep {
            after_frame: after_frame,
            label: clone_bytes(label),
            kind_tag: 4,
            x: 0.0,
            y: 0.0,
            param_i64: 0,
            text_utf8: Vec.new(),
        };
    }
}

pub struct SmokeScriptRunner {
    pub steps: Vec<SmokeStep>,
    pub cursor: i64,
    pub dispatched_count: i64,
}

impl SmokeScriptRunner {
    pub fn new() -> SmokeScriptRunner {
        return SmokeScriptRunner {
            steps: Vec.new(),
            cursor: 0,
            dispatched_count: 0,
        };
    }

    pub fn push(self~, step: SmokeStep) {
        self.steps.push(step);
    }

    pub fn total_steps(self^) -> i64 {
        return self.steps.len();
    }

    pub fn is_complete(self^) -> bool {
        return self.cursor >= self.steps.len();
    }

    pub fn has_due_step(self^, frames_presented: u64) -> bool {
        if self.cursor >= self.steps.len() {
            return false;
        }
        return frames_presented >= self.steps.as_slice()[self.cursor].after_frame;
    }

    pub fn peek_due_action(self^, frames_presented: u64) -> Option<SmokeAction> {
        if !self.has_due_step(frames_presented) {
            return Option.<SmokeAction>.None();
        }
        let st = self.steps.as_slice()[self.cursor]^;
        if st.kind_tag == 0 {
            return Option.<SmokeAction>.Some(SmokeAction.ClickLogical(st.x, st.y));
        }
        if st.kind_tag == 1 {
            return Option.<SmokeAction>.Some(SmokeAction.TypeTextUtf8(clone_bytes(st.text_utf8.as_slice())));
        }
        if st.kind_tag == 2 {
            return Option.<SmokeAction>.Some(SmokeAction.PressVirtualKey(st.param_i64));
        }
        if st.kind_tag == 3 {
            return Option.<SmokeAction>.Some(SmokeAction.WheelAt(st.x, st.y, st.param_i64));
        }
        return Option.<SmokeAction>.Some(SmokeAction.RequestClose);
    }

    pub fn advance(self~) {
        if self.cursor < self.steps.len() {
            self.cursor += 1;
            self.dispatched_count += 1;
        }
    }
}

// ============================================================================
// 7. Ordered FIFO Win32 IME Event Queue (Arbitrary-Length UTF-16LE, Zero Overwrite)
// ============================================================================

pub fn win32_ime_max_utf16_bytes() -> i64 {
    return 262144; // 256 KiB safety ceiling (131,072 UTF-16 code units; no 1024B truncation!)
}

pub struct QueuedImeEvent {
    pub kind: i32, // 0 = Commit, 1 = Preedit, 2 = Cancel
    pub text_utf8: Vec<u8>,
    pub cursor_byte: i64,
}

impl QueuedImeEvent {
    pub fn to_desktop_event(self^) -> DesktopInputEvent {
        if self.kind == 0 {
            return DesktopInputEvent.ImeCommit(clone_bytes(self.text_utf8.as_slice()));
        }
        if self.kind == 1 {
            return DesktopInputEvent.ImePreedit(clone_bytes(self.text_utf8.as_slice()), self.cursor_byte);
        }
        return DesktopInputEvent.ImeCancel;
    }
}

pub struct Win32ImeEventQueue {
    pub events: Vec<QueuedImeEvent>,
}

impl Win32ImeEventQueue {
    pub fn new() -> Win32ImeEventQueue {
        return Win32ImeEventQueue { events: Vec.new() };
    }

    pub fn len(self^) -> i64 {
        return self.events.len();
    }

    pub fn is_empty(self^) -> bool {
        return self.events.len() == 0;
    }

    pub fn clear(self~) {
        self.events.clear();
    }

    // Decodes an arbitrary-length UTF-16LE byte slice (no 1024B cap) and enqueues `ImeCommit`
    // in strict FIFO order so rapid back-to-back IME commits never overwrite each other.
    pub fn push_commit_utf16(self~, utf16_bytes: [u8]^) -> bool {
        let even_len = (utf16_bytes.len() / 2) * 2;
        if even_len < 2 {
            return false;
        }
        let decoded = decode_utf16_le_bytes(utf16_bytes[0..even_len]^);
        if decoded.len() == 0 {
            return false;
        }
        self.events.push(QueuedImeEvent { kind: 0, text_utf8: decoded, cursor_byte: 0 });
        return true;
    }

    // Decodes an arbitrary-length UTF-16LE preedit buffer + UTF-16 cursor offset and enqueues
    // `ImePreedit` in strict FIFO order.
    pub fn push_preedit_utf16(self~, utf16_bytes: [u8]^, cursor_u16: i64) -> bool {
        let even_len = (utf16_bytes.len() / 2) * 2;
        if even_len < 2 {
            self.events.push(QueuedImeEvent { kind: 2, text_utf8: Vec.new(), cursor_byte: 0 });
            return true;
        }
        let pre_slice = utf16_bytes[0..even_len]^;
        let decoded = decode_utf16_le_bytes(pre_slice);
        let cur_utf8 = utf16_units_to_utf8_byte_offset(pre_slice, cursor_u16);
        self.events.push(QueuedImeEvent { kind: 1, text_utf8: decoded, cursor_byte: cur_utf8 });
        return true;
    }

    pub fn push_cancel(self~) {
        self.events.push(QueuedImeEvent { kind: 2, text_utf8: Vec.new(), cursor_byte: 0 });
    }

    pub fn drain_all(self~) -> Vec<QueuedImeEvent> {
        var out: Vec<QueuedImeEvent> = Vec.new();
        let evs = self.events.as_slice();
        let _ = out.reserve(evs.len());
        var i: i64 = 0;
        while i < evs.len() {
            out.push(QueuedImeEvent {
                kind: evs[i].kind,
                text_utf8: clone_bytes(evs[i].text_utf8.as_slice()),
                cursor_byte: evs[i].cursor_byte,
            });
            i += 1;
        }
        self.events.clear();
        return out;
    }
}

// ============================================================================
// 8. Win64-Pure Fallback Font Registry Factory (Zero dlopen / dlsym / dlclose)
// ============================================================================

// Creates a pure cross-platform / headless fallback FontRegistry without any OS font bindings.
// Real Windows x64 apps wire `zui_win32_font.gdi32_win_bindings.create_native_win32_gdi_font_registry()`
// directly at their Windows entrypoint while keeping shared page code 100% platform-neutral.
pub fn create_desktop_font_registry() -> zui_text.FontRegistry {
    return zui_text.FontRegistry.with_procedural_fallback();
}

// ============================================================================
// 9. Re-Exported Wake & Platform Service Helpers (JL-04 & JL-01)
// ============================================================================

pub fn new_wake_state() -> win32_wake.WakeState {
    return win32_wake.WakeState.new();
}

pub fn new_in_memory_clipboard() -> win32_platform_services.DesktopClipboard {
    return win32_platform_services.DesktopClipboard.new_in_memory();
}

pub fn new_open_file_request(title_utf8: [u8]^) -> win32_platform_services.OpenFileRequest {
    return win32_platform_services.OpenFileRequest.new(title_utf8);
}

pub fn compute_min_track_size_px(
    min_logical_w: i64,
    min_logical_h: i64,
    dpi: u32,
    nonclient_pad_w: i64,
    nonclient_pad_h: i64,
) -> (i32, i32) {
    return win32_platform_services.compute_min_track_size_px(
        min_logical_w,
        min_logical_h,
        dpi,
        nonclient_pad_w,
        nonclient_pad_h,
    );
}

pub fn decode_dropped_file_utf16(utf16_le: [u8]^) -> Vec<u8> {
    return win32_platform_services.decode_dropped_file_utf16(utf16_le);
}


