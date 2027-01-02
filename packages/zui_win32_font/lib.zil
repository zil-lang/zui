// ZUI Native Windows GDI32 System Font Adapter (`zui_win32_font`).
// Zero third-party DLLs (no FreeType/HarfBuzz needed on Windows) and ZERO `dlopen`/`dlsym`/`dlclose`.
//
// Architectural split (matching `zui_platform_win32` + `inspector_win32_live`):
//   - `lib.zil` (this file): 100% linkable on BOTH Linux AND Windows (zero Win32 `extern "C"` imports).
//     Provides:
//       1. Exact x86_64 Win32 `wingdi.h` C-ABI structs (`LOGFONTW`, `POINT`, `GLYPHMETRICS`,
//          `FIXED`, `MAT2`, `TEXTMETRICW`) + runtime ABI layout verifier.
//       2. Pure cross-platform GDI32 raster helpers (`gray8_level_to_alpha8`,
//          `gdi_row_stride_bytes`, `unpack_gdi_gray8_bitmap`, `utf8_to_utf16le_fixed_32`,
//          `build_logfontw_struct`, `win32_default_font_chain`).
//       3. Strongly-typed `Gdi32FunctionTable` + pooled `HFONT`/`TEXTMETRICW` GDI32 rasterizer
//          engine implementing `zui_text.SystemGlyphBackend` and `create_win32_gdi_font_registry`.
//   - `gdi32_win_bindings.zil`: Thin Windows-only module (imported ONLY by Windows targets)
//     declaring standard `gdi32.dll` `extern "C"` functions and constructing `Gdi32FunctionTable`.

import zui_abi;
import zui_text;

// Standard ISO C89 CRT allocation (present in glibc on Linux and UCRT/MSVCRT on Windows).
extern "C" fn calloc(nmemb: usize, size: usize) -> c_handle;
extern "C" fn free(ptr: c_handle);

pub fn win32_font_version() -> u32 {
    return 602u32;
}

// ============================================================================
// SECTION 1: Win32 GDI32 Constants (`wingdi.h`)
// ============================================================================

pub fn ggo_metrics() -> u32 { return 0u32; }
pub fn ggo_gray8_bitmap() -> u32 { return 6u32; }
pub fn ggo_glyph_index() -> u32 { return 0x0080u32; }
pub fn gdi_error() -> u32 { return 0xFFFFFFFFu32; }
pub fn ggi_mark_nonexisting_glyphs() -> u32 { return 0x0001u32; }

pub fn default_charset() -> u8 { return 1u8; }
pub fn out_default_precis() -> u8 { return 0u8; }
pub fn out_tt_precis() -> u8 { return 4u8; }
pub fn clip_default_precis() -> u8 { return 0u8; }
pub fn antialiased_quality() -> u8 { return 4u8; }
pub fn fw_normal() -> i32 { return 400; }
pub fn fw_bold() -> i32 { return 700; }

// ============================================================================
// SECTION 2: Exact Win32 x86_64 C-ABI Structs (`wingdi.h`, LLP64)
// ============================================================================

// Exact 92-byte Win32 `LOGFONTW` (align 4):
//   5 x i32 (20B) + 8 x u8 (8B) + [u16; 32] (64B) = 92B.
pub struct LOGFONTW {
    pub lf_height: i32,
    pub lf_width: i32,
    pub lf_escapement: i32,
    pub lf_orientation: i32,
    pub lf_weight: i32,
    pub lf_italic: u8,
    pub lf_underline: u8,
    pub lf_strike_out: u8,
    pub lf_char_set: u8,
    pub lf_out_precision: u8,
    pub lf_clip_precision: u8,
    pub lf_quality: u8,
    pub lf_pitch_and_family: u8,
    pub lf_face_name: [u16; 32],
}

// Exact 8-byte Win32 `POINT` (align 4).
pub struct POINT {
    pub x: i32,
    pub y: i32,
}

// Exact 20-byte Win32 `GLYPHMETRICS` (align 4):
//   gmBlackBoxX@0(u32), gmBlackBoxY@4(u32), gmptGlyphOrigin@8(POINT),
//   gmCellIncX@16(i16), gmCellIncY@18(i16).
pub struct GLYPHMETRICS {
    pub gm_black_box_x: u32,
    pub gm_black_box_y: u32,
    pub gm_pt_glyph_origin: POINT,
    pub gm_cell_inc_x: i16,
    pub gm_cell_inc_y: i16,
}

impl GLYPHMETRICS {
    pub fn zero() -> GLYPHMETRICS {
        return GLYPHMETRICS {
            gm_black_box_x: 0u32,
            gm_black_box_y: 0u32,
            gm_pt_glyph_origin: POINT { x: 0, y: 0 },
            gm_cell_inc_x: 0i16,
            gm_cell_inc_y: 0i16,
        };
    }
}

// Exact 4-byte Win32 `FIXED` (align 2): 16.16 fixed point (fract@0 u16, value@2 i16).
pub struct FIXED {
    pub fract: u16,
    pub value: i16,
}

// Exact 16-byte Win32 `MAT2` (align 2).
pub struct MAT2 {
    pub e_m11: FIXED,
    pub e_m12: FIXED,
    pub e_m21: FIXED,
    pub e_m22: FIXED,
}

impl MAT2 {
    pub fn identity() -> MAT2 {
        return MAT2 {
            e_m11: FIXED { fract: 0u16, value: 1i16 },
            e_m12: FIXED { fract: 0u16, value: 0i16 },
            e_m21: FIXED { fract: 0u16, value: 0i16 },
            e_m22: FIXED { fract: 0u16, value: 1i16 },
        };
    }
}

// Exact 60-byte Win32 `TEXTMETRICW` (align 4):
//   11 x i32 (44B) + 4 x u16 (8B) + 5 x u8 (5B) + 3B tail pad = 60B.
pub struct TEXTMETRICW {
    pub tm_height: i32,
    pub tm_ascent: i32,
    pub tm_descent: i32,
    pub tm_internal_leading: i32,
    pub tm_external_leading: i32,
    pub tm_ave_char_width: i32,
    pub tm_max_char_width: i32,
    pub tm_weight: i32,
    pub tm_overhang: i32,
    pub tm_digitized_aspect_x: i32,
    pub tm_digitized_aspect_y: i32,
    pub tm_first_char: u16,
    pub tm_last_char: u16,
    pub tm_default_char: u16,
    pub tm_break_char: u16,
    pub tm_italic: u8,
    pub tm_underlined: u8,
    pub tm_struck_out: u8,
    pub tm_pitch_and_family: u8,
    pub tm_char_set: u8,
    pub _pad0: u8,
    pub _pad1: u8,
    pub _pad2: u8,
}

impl TEXTMETRICW {
    pub fn zero() -> TEXTMETRICW {
        return TEXTMETRICW {
            tm_height: 0,
            tm_ascent: 0,
            tm_descent: 0,
            tm_internal_leading: 0,
            tm_external_leading: 0,
            tm_ave_char_width: 0,
            tm_max_char_width: 0,
            tm_weight: 0,
            tm_overhang: 0,
            tm_digitized_aspect_x: 0,
            tm_digitized_aspect_y: 0,
            tm_first_char: 0u16,
            tm_last_char: 0u16,
            tm_default_char: 0u16,
            tm_break_char: 0u16,
            tm_italic: 0u8,
            tm_underlined: 0u8,
            tm_struck_out: 0u8,
            tm_pitch_and_family: 0u8,
            tm_char_set: 0u8,
            _pad0: 0u8,
            _pad1: 0u8,
            _pad2: 0u8,
        };
    }
}

// Runtime C-ABI verification of every Win32 GDI32 struct size and critical field offset.
pub fn verify_gdi32_abi_layouts() -> bool {
    let lf0 = build_logfontw_struct("Segoe UI", 16u32, 400u16, false);
    var lfs: [LOGFONTW; 2] = [lf0, lf0];
    var pts: [POINT; 2] = [POINT { x: 0, y: 0 }, POINT { x: 0, y: 0 }];
    var gms: [GLYPHMETRICS; 2] = [GLYPHMETRICS.zero(), GLYPHMETRICS.zero()];
    var fxs: [FIXED; 2] = [FIXED { fract: 0u16, value: 0i16 }, FIXED { fract: 0u16, value: 0i16 }];
    var mats: [MAT2; 2] = [MAT2.identity(), MAT2.identity()];
    var tms: [TEXTMETRICW; 2] = [TEXTMETRICW.zero(), TEXTMETRICW.zero()];

    var sz_lf: u64 = 0u64;
    var off_lf_name: u64 = 0u64;
    var sz_pt: u64 = 0u64;
    var sz_gm: u64 = 0u64;
    var off_gm_inc_x: u64 = 0u64;
    var sz_fx: u64 = 0u64;
    var sz_mat: u64 = 0u64;
    var sz_tm: u64 = 0u64;
    var off_tm_charset: u64 = 0u64;

    trust {
        var lp0 = lfs[0].^&;
        var lp1 = lfs[1].^&;
        var lpn = lfs[0].lf_face_name[0].^&;
        let la0 = (lp0.^&.cast.<u64>()).*;
        let la1 = (lp1.^&.cast.<u64>()).*;
        let lan = (lpn.^&.cast.<u64>()).*;
        sz_lf = la1 - la0;
        off_lf_name = lan - la0;

        var pp0 = pts[0].^&;
        var pp1 = pts[1].^&;
        sz_pt = (pp1.^&.cast.<u64>()).* - (pp0.^&.cast.<u64>()).*;

        var gp0 = gms[0].^&;
        var gp1 = gms[1].^&;
        var gpi = gms[0].gm_cell_inc_x.^&;
        let ga0 = (gp0.^&.cast.<u64>()).*;
        sz_gm = (gp1.^&.cast.<u64>()).* - ga0;
        off_gm_inc_x = (gpi.^&.cast.<u64>()).* - ga0;

        var fp0 = fxs[0].^&;
        var fp1 = fxs[1].^&;
        sz_fx = (fp1.^&.cast.<u64>()).* - (fp0.^&.cast.<u64>()).*;

        var mp0 = mats[0].^&;
        var mp1 = mats[1].^&;
        sz_mat = (mp1.^&.cast.<u64>()).* - (mp0.^&.cast.<u64>()).*;

        var tp0 = tms[0].^&;
        var tp1 = tms[1].^&;
        var tpc = tms[0].tm_char_set.^&;
        let ta0 = (tp0.^&.cast.<u64>()).*;
        sz_tm = (tp1.^&.cast.<u64>()).* - ta0;
        off_tm_charset = (tpc.^&.cast.<u64>()).* - ta0;
    }

    if sz_lf != 92u64 || off_lf_name != 28u64 { return false; }
    if sz_pt != 8u64 { return false; }
    if sz_gm != 20u64 || off_gm_inc_x != 16u64 { return false; }
    if sz_fx != 4u64 || sz_mat != 16u64 { return false; }
    if sz_tm != 60u64 || off_tm_charset != 56u64 { return false; }
    return true;
}

// ============================================================================
// SECTION 3: Pure Cross-Platform GDI32 Bitmap, UTF-16LE & Font Chain Core
// ============================================================================

// Exact Win32 `GGO_GRAY8_BITMAP` coverage conversion:
// `0..=64` (65 levels inclusive) -> `0..=255` linear-to-coverage 8-bit alpha.
pub fn gray8_level_to_alpha8(level: u8) -> u8 {
    if level >= 64u8 {
        return 255u8;
    }
    return u8((u32(level) * 255u32 + 32u32) / 64u32);
}

// Exact Win32 4-byte DWORD-aligned bitmap row pitch: `((black_box_x + 3) & ~3)`.
pub fn gdi_row_stride_bytes(black_box_x: u32) -> i64 {
    let w = i64(black_box_x);
    if w <= 0 {
        return 0;
    }
    return ((w + 3) / 4) * 4;
}

// Unpacks DWORD-padded Win32 `GGO_GRAY8_BITMAP` bytes into tightly packed `w * h`
// 8-bit antialiased alpha bytes (`0..=255`). Returns `w * h` on success, `-1` on bounds error.
pub fn unpack_gdi_gray8_bitmap(
    raw_gray8: [u8]^,
    black_box_x: u32,
    black_box_y: u32,
    out_alpha: [u8]~,
) -> i64 {
    let w = i64(black_box_x);
    let h = i64(black_box_y);
    if w <= 0 || h <= 0 {
        return 0;
    }
    let stride = gdi_row_stride_bytes(black_box_x);
    let needed_raw = stride * h;
    let needed_out = w * h;
    if raw_gray8.len() < needed_raw || out_alpha.len() < needed_out {
        return -1;
    }
    var r: i64 = 0;
    while r < h {
        let src_row = r * stride;
        let dst_row = r * w;
        var c: i64 = 0;
        while c < w {
            out_alpha[dst_row + c] = gray8_level_to_alpha8(raw_gray8[src_row + c]);
            c += 1;
        }
        r += 1;
    }
    return needed_out;
}

// Convenience allocating variant of `unpack_gdi_gray8_bitmap`.
pub fn unpack_gdi_gray8_to_vec(
    raw_gray8: [u8]^,
    black_box_x: u32,
    black_box_y: u32,
) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let w = i64(black_box_x);
    let h = i64(black_box_y);
    if w <= 0 || h <= 0 {
        return out;
    }
    let total = w * h;
    let _ = out.reserve(total);
    var i: i64 = 0;
    while i < total {
        out.push(0u8);
        i += 1;
    }
    let rc = unpack_gdi_gray8_bitmap(raw_gray8, black_box_x, black_box_y, out.as_mut_slice());
    if rc < 0 {
        out.clear();
    }
    return out;
}

// Encodes UTF-8 font face name into `LOGFONTW.lfFaceName[32]` (`[u16; 32]`, NUL-terminated).
// Truncates safely at max 31 UTF-16 code units without splitting surrogate pairs.
pub fn utf8_to_utf16le_fixed_32(utf8_name: [u8]^) -> [u16; 32] {
    var out: [u16; 32] = [0u16; 32];
    var pos: i64 = 0;
    var wi: i64 = 0;
    let n = utf8_name.len();
    while pos < n && wi < 31 {
        let dec = zui_text.decode_utf8(utf8_name, pos);
        let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
        let cp = dec.cp;
        if cp == 0u32 {
            break;
        }
        if cp <= 0xFFFFu32 {
            out[wi] = u16(cp);
            wi += 1;
        } else if cp <= 0x10FFFFu32 {
            if wi + 2 > 31 {
                break;
            }
            let v = cp - 0x10000u32;
            let hi = u16(0xD800u32 + (v >> 10u32));
            let lo = u16(0xDC00u32 + (v & 0x3FFu32));
            out[wi] = hi;
            out[wi + 1] = lo;
            wi += 2;
        }
        pos += step;
    }
    out[wi] = 0u16;
    out[31] = 0u16;
    return out;
}

fn push_utf8_cp(out: Vec<u8>~, cp: u32) {
    if cp <= 0x7Fu32 {
        out.push(u8(cp));
    } else if cp <= 0x7FFu32 {
        out.push(u8(0xC0u32 | (cp >> 6u32)));
        out.push(u8(0x80u32 | (cp & 0x3Fu32)));
    } else if cp <= 0xFFFFu32 {
        out.push(u8(0xE0u32 | (cp >> 12u32)));
        out.push(u8(0x80u32 | ((cp >> 6u32) & 0x3Fu32)));
        out.push(u8(0x80u32 | (cp & 0x3Fu32)));
    } else if cp <= 0x10FFFFu32 {
        out.push(u8(0xF0u32 | (cp >> 18u32)));
        out.push(u8(0x80u32 | ((cp >> 12u32) & 0x3Fu32)));
        out.push(u8(0x80u32 | ((cp >> 6u32) & 0x3Fu32)));
        out.push(u8(0x80u32 | (cp & 0x3Fu32)));
    }
}

// Decodes NUL-terminated or length-bounded UTF-16LE code units (e.g. from `GetTextFaceW`)
// into UTF-8 bytes without losing BMP/supplementary characters.
pub fn utf16le_to_utf8(units: [u16]^, max_units: i64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let lim = if max_units < units.len() { max_units } else { units.len() };
    var i: i64 = 0;
    while i < lim {
        let u = units[i];
        if u == 0u16 {
            break;
        }
        let u32_val = u32(u);
        if u32_val >= 0xD800u32 && u32_val <= 0xDBFFu32 && i + 1 < lim {
            let lo = u32(units[i + 1]);
            if lo >= 0xDC00u32 && lo <= 0xDFFFu32 {
                let cp = 0x10000u32 + ((u32_val - 0xD800u32) << 10u32) + (lo - 0xDC00u32);
                push_utf8_cp(out~, cp);
                i += 2;
                continue;
            }
        }
        push_utf8_cp(out~, u32_val);
        i += 1;
    }
    return out;
}

// Case-insensitive ASCII comparison for comparing requested vs realized Win32 font face names.
pub fn ascii_eq_ignore_case(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        var ca = a[i];
        var cb = b[i];
        if ca >= 65u8 && ca <= 90u8 { ca += 32u8; }
        if cb >= 65u8 && cb <= 90u8 { cb += 32u8; }
        if ca != cb {
            return false;
        }
        i += 1;
    }
    return true;
}

// Builds exact 92-byte Win32 `LOGFONTW` with negative `lfHeight = -i32(px_size)`
// (exact character em-height matching CSS/FreeType px!), `ANTIALIASED_QUALITY` (4),
// and `DEFAULT_CHARSET` (1).
pub fn build_logfontw_struct(
    family_utf8: [u8]^,
    px_size: u32,
    weight: u16,
    italic: bool,
) -> LOGFONTW {
    let clamped_px = if px_size < 6u32 {
        6u32
    } else if px_size > 256u32 {
        256u32
    } else {
        px_size
    };
    let w = if weight == 0u16 { fw_normal() } else { i32(weight) };
    return LOGFONTW {
        lf_height: -i32(clamped_px),
        lf_width: 0,
        lf_escapement: 0,
        lf_orientation: 0,
        lf_weight: w,
        lf_italic: if italic { 1u8 } else { 0u8 },
        lf_underline: 0u8,
        lf_strike_out: 0u8,
        lf_char_set: default_charset(),
        lf_out_precision: out_tt_precis(),
        lf_clip_precision: clip_default_precis(),
        lf_quality: antialiased_quality(),
        lf_pitch_and_family: 0u8,
        lf_face_name: utf8_to_utf16le_fixed_32(family_utf8),
    };
}

pub struct Win32FontSlotSpec {
    pub slot: u32,
    pub family: Vec<u8>,
    pub weight: u16,
    pub italic: bool,
    pub font_family: zui_abi.FontFamily,
}

fn clone_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(s.len());
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

impl Win32FontSlotSpec {
    pub fn new(slot: u32, family: [u8]^, weight: u16, italic: bool) -> Win32FontSlotSpec {
        return Win32FontSlotSpec {
            slot: slot,
            family: clone_bytes(family),
            weight: weight,
            italic: italic,
            font_family: zui_abi.FontFamily.Ui,
        };
    }

    pub fn new_for_family(
        slot: u32,
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        weight: u16,
        italic: bool,
    ) -> Win32FontSlotSpec {
        return Win32FontSlotSpec {
            slot: slot,
            family: clone_bytes(family),
            weight: weight,
            italic: italic,
            font_family: font_family,
        };
    }
}

// Ordered Windows 10/11 preinstalled system font chain (zero bundled font files needed!):
//   Slot 0: "Segoe UI"            (FontFamily.Ui   — Latin UI)
//   Slot 1: "Microsoft YaHei UI"  (FontFamily.Ui   — Simplified Chinese UI, preinstalled on Windows 10/11)
//   Slot 2: "Microsoft YaHei"     (FontFamily.Ui   — Fallback CJK)
//   Slot 3: "SimSun"              (FontFamily.Ui   — Universal Windows CJK fallback)
//   Slot 4: "Consolas"            (FontFamily.Mono — Primary Windows monospace)
//   Slot 5: "Cascadia Mono"       (FontFamily.Mono — Modern Windows 11 monospace fallback)
//   Slot 6: "Courier New"         (FontFamily.Mono — Universal Windows monospace fallback)
pub fn win32_default_font_chain() -> Vec<Win32FontSlotSpec> {
    var chain: Vec<Win32FontSlotSpec> = Vec.new();
    chain.push(Win32FontSlotSpec.new_for_family(0u32, zui_abi.FontFamily.Ui, "Segoe UI", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(1u32, zui_abi.FontFamily.Ui, "Microsoft YaHei UI", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(2u32, zui_abi.FontFamily.Ui, "Microsoft YaHei", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(3u32, zui_abi.FontFamily.Ui, "SimSun", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(4u32, zui_abi.FontFamily.Mono, "Consolas", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(5u32, zui_abi.FontFamily.Mono, "Cascadia Mono", 400u16, false));
    chain.push(Win32FontSlotSpec.new_for_family(6u32, zui_abi.FontFamily.Mono, "Courier New", 400u16, false));
    return chain;
}

// ============================================================================
// SECTION 4: Typed GDI32 Dispatch Table & Pooled HFONT SystemGlyphBackend
// ============================================================================

// Strongly-typed `extern "C" fn` dispatch table for Win32 `gdi32.dll` font APIs.
// Pointer arguments are passed as `c_handle` (exact 64-bit `void*` on x86_64 Windows/Linux)
// so BOTH native Win32 bindings (`gdi32_win_bindings.zil`) AND Linux mock unit tests can
// supply callbacks cleanly via `c_callback(...)` with ZERO `dlopen`!
pub struct Gdi32FunctionTable {
    pub create_compatible_dc: extern "C" fn(c_handle) -> c_handle,
    pub delete_dc: extern "C" fn(c_handle) -> i32,
    pub create_font_indirect_w: extern "C" fn(c_handle) -> c_handle,
    pub select_object: extern "C" fn(c_handle, c_handle) -> c_handle,
    pub delete_object: extern "C" fn(c_handle) -> i32,
    pub get_text_metrics_w: extern "C" fn(c_handle, c_handle) -> i32,
    pub get_glyph_outline_w: extern "C" fn(c_handle, u32, u32, c_handle, u32, c_handle, c_handle) -> u32,
    pub get_glyph_indices_w: extern "C" fn(c_handle, c_handle, i32, c_handle, u32) -> u32,
}

fn state_magic() -> u32 { return 0x5A474449u32; } // "ZGDI"

struct Win32FontSlotConfig {
    weight: i32,
    italic: u8,
    active: u8,
    _pad0: u8,
    _pad1: u8,
    face_name_utf16: [u16; 32],
}

impl Win32FontSlotConfig {
    fn zero() -> Win32FontSlotConfig {
        return Win32FontSlotConfig {
            weight: 400,
            italic: 0u8,
            active: 0u8,
            _pad0: 0u8,
            _pad1: 0u8,
            face_name_utf16: [0u16; 32],
        };
    }
}

struct Win32CachedHFont {
    valid: u8,
    _pad0: u8,
    _pad1: u8,
    _pad2: u8,
    face_slot: u32,
    px_size: u32,
    last_use_tick: u32,
    hfont: c_handle,
    tm_valid: u32,
    _pad3: u32,
    tm: TEXTMETRICW,
    _pad4: u32,
}

impl Win32CachedHFont {
    fn zero() -> Win32CachedHFont {
        return Win32CachedHFont {
            valid: 0u8,
            _pad0: 0u8,
            _pad1: 0u8,
            _pad2: 0u8,
            face_slot: 0u32,
            px_size: 0u32,
            last_use_tick: 0u32,
            hfont: c_null(),
            tm_valid: 0u32,
            _pad3: 0u32,
            tm: TEXTMETRICW.zero(),
            _pad4: 0u32,
        };
    }
}

struct Win32GdiFontState {
    magic: u32,
    slot_count: u32,
    gdi: Gdi32FunctionTable,
    mem_dc: c_handle,
    orig_font: c_handle,
    current_hfont: c_handle,
    cache_tick: u32,
    created_hfonts_count: u32,
    deleted_hfonts_count: u32,
    _pad0: u32,
    slots: [Win32FontSlotConfig; 8],
    hfont_cache: [Win32CachedHFont; 32],
}

// Dummy callbacks used ONLY to compute exact compiler `sizeof(Win32GdiFontState)` cleanly.
fn dummy_create_dc(h: c_handle) -> c_handle { let _ = h; return c_null(); }
fn dummy_delete_dc(h: c_handle) -> i32 { let _ = h; return 0; }
fn dummy_create_font(p: c_handle) -> c_handle { let _ = p; return c_null(); }
fn dummy_select_obj(d: c_handle, o: c_handle) -> c_handle { let _ = d; let _ = o; return c_null(); }
fn dummy_delete_obj(o: c_handle) -> i32 { let _ = o; return 0; }
fn dummy_get_tm(d: c_handle, p: c_handle) -> i32 { let _ = d; let _ = p; return 0; }
fn dummy_get_outline(d: c_handle, c: u32, f: u32, g: c_handle, n: u32, b: c_handle, m: c_handle) -> u32 {
    let _ = d; let _ = c; let _ = f; let _ = g; let _ = n; let _ = b; let _ = m;
    return 0u32;
}
fn dummy_get_indices(d: c_handle, s: c_handle, c: i32, p: c_handle, f: u32) -> u32 {
    let _ = d; let _ = s; let _ = c; let _ = p; let _ = f;
    return 0u32;
}

fn win32_gdi_state_byte_size() -> usize {
    let dummy_tbl = trust {
        Gdi32FunctionTable {
            create_compatible_dc: c_callback(dummy_create_dc),
            delete_dc: c_callback(dummy_delete_dc),
            create_font_indirect_w: c_callback(dummy_create_font),
            select_object: c_callback(dummy_select_obj),
            delete_object: c_callback(dummy_delete_obj),
            get_text_metrics_w: c_callback(dummy_get_tm),
            get_glyph_outline_w: c_callback(dummy_get_outline),
            get_glyph_indices_w: c_callback(dummy_get_indices),
        }
    };
    let z = Win32GdiFontState {
        magic: 0u32,
        slot_count: 0u32,
        gdi: dummy_tbl,
        mem_dc: c_null(),
        orig_font: c_null(),
        current_hfont: c_null(),
        cache_tick: 0u32,
        created_hfonts_count: 0u32,
        deleted_hfonts_count: 0u32,
        _pad0: 0u32,
        slots: [Win32FontSlotConfig.zero(); 8],
        hfont_cache: [Win32CachedHFont.zero(); 32],
    };
    var arr: [Win32GdiFontState; 2] = [z, z];
    trust {
        var p0 = arr[0].^&;
        var p1 = arr[1].^&;
        return usize((p1.^&.cast.<u64>()).* - (p0.^&.cast.<u64>()).*);
    }
}

fn logfontw_ptr_to_handle(p: LOGFONTW^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn textmetricw_ptr_to_handle(p: TEXTMETRICW~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn glyphmetrics_ptr_to_handle(p: GLYPHMETRICS~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn mat2_ptr_to_handle(p: MAT2^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn u16_const_ptr_to_handle(p: u16^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn u16_mut_ptr_to_handle(p: u16~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn u8_mut_ptr_to_handle(p: u8~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

// Select or lazily create/cache an `HFONT` + `TEXTMETRICW` for `(face_slot, px_size)` in `state.mem_dc`.
fn gdi_select_cached_hfont(
    state_h: c_handle,
    face_slot: u32,
    px_size: u32,
    out_tm: TEXTMETRICW~,
) -> bool {
    if state_h == c_null() {
        return false;
    }
    let px = if px_size < 6u32 {
        6u32
    } else if px_size > 256u32 {
        256u32
    } else {
        px_size
    };

    var sh = state_h;
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        if st.*.magic != state_magic() || st.*.mem_dc == c_null() {
            return false;
        }
        if face_slot >= st.*.slot_count || face_slot >= 8u32 {
            return false;
        }
        let slot_i = i64(face_slot);
        if st.*.slots[slot_i].active == 0u8 {
            return false;
        }

        st.*.cache_tick += 1u32;
        let now = st.*.cache_tick;

        // 1. O(1)-bounded 32-slot cache hit lookup
        var free_idx: i64 = -1;
        var lru_idx: i64 = 0;
        var oldest_tick: u32 = 4294967295u32;
        var ci: i64 = 0;
        while ci < 32 {
            if st.*.hfont_cache[ci].valid != 0u8 {
                if st.*.hfont_cache[ci].face_slot == face_slot && st.*.hfont_cache[ci].px_size == px {
                    st.*.hfont_cache[ci].last_use_tick = now;
                    let hf = st.*.hfont_cache[ci].hfont;
                    if st.*.current_hfont != hf {
                        let _ = (st.*.gdi.select_object)(st.*.mem_dc, hf);
                        st.*.current_hfont = hf;
                    }
                    out_tm.* = st.*.hfont_cache[ci].tm;
                    return true;
                }
                if st.*.hfont_cache[ci].last_use_tick < oldest_tick {
                    oldest_tick = st.*.hfont_cache[ci].last_use_tick;
                    lru_idx = ci;
                }
            } else if free_idx < 0 {
                free_idx = ci;
            }
            ci += 1;
        }

        // 2. Cache miss: create exact negative-height antialiased LOGFONTW
        var lf = LOGFONTW {
            lf_height: -i32(px),
            lf_width: 0,
            lf_escapement: 0,
            lf_orientation: 0,
            lf_weight: st.*.slots[slot_i].weight,
            lf_italic: st.*.slots[slot_i].italic,
            lf_underline: 0u8,
            lf_strike_out: 0u8,
            lf_char_set: default_charset(),
            lf_out_precision: out_tt_precis(),
            lf_clip_precision: clip_default_precis(),
            lf_quality: antialiased_quality(),
            lf_pitch_and_family: 0u8,
            lf_face_name: st.*.slots[slot_i].face_name_utf16,
        };
        let hf = (st.*.gdi.create_font_indirect_w)(logfontw_ptr_to_handle(lf.^&));
        if hf == c_null() {
            return false;
        }
        st.*.created_hfonts_count += 1u32;

        let prev = (st.*.gdi.select_object)(st.*.mem_dc, hf);
        if st.*.orig_font == c_null() && prev != c_null() {
            st.*.orig_font = prev;
        }
        st.*.current_hfont = hf;

        var tm = TEXTMETRICW.zero();
        let tm_ok = (st.*.gdi.get_text_metrics_w)(st.*.mem_dc, textmetricw_ptr_to_handle(tm.~&));

        // 3. Store into free slot or evict LRU HFONT cleanly
        let target_idx = if free_idx >= 0 { free_idx } else { lru_idx };
        if free_idx < 0 && st.*.hfont_cache[target_idx].valid != 0u8 {
            let old_hf = st.*.hfont_cache[target_idx].hfont;
            if old_hf != c_null() && old_hf != hf {
                let _ = (st.*.gdi.delete_object)(old_hf);
                st.*.deleted_hfonts_count += 1u32;
            }
        }

        st.*.hfont_cache[target_idx] = Win32CachedHFont {
            valid: 1u8,
            _pad0: 0u8,
            _pad1: 0u8,
            _pad2: 0u8,
            face_slot: face_slot,
            px_size: px,
            last_use_tick: now,
            hfont: hf,
            tm_valid: if tm_ok != 0 { 1u32 } else { 0u32 },
            _pad3: 0u32,
            tm: tm,
            _pad4: 0u32,
        };

        out_tm.* = tm;
        return true;
    }
}

fn win32_gdi_has_glyph_cb(ctx: c_handle, face_slot: u32, codepoint: u32) -> i32 {
    // GDI32 `GetGlyphIndicesW` / `GetGlyphOutlineW` operate on BMP UTF-16 code units (0x0001..=0xFFFF).
    if ctx == c_null() || codepoint == 0u32 || codepoint > 0xFFFFu32 {
        return 0;
    }
    var tm = TEXTMETRICW.zero();
    if !gdi_select_cached_hfont(ctx, face_slot, 16u32, tm~) {
        return 0;
    }
    var wch: u16 = u16(codepoint);
    var gi: u16 = 0xFFFFu16;
    var sh = ctx;
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        let rc = (st.*.gdi.get_glyph_indices_w)(
            st.*.mem_dc,
            u16_const_ptr_to_handle(wch.^&),
            1,
            u16_mut_ptr_to_handle(gi.~&),
            ggi_mark_nonexisting_glyphs(),
        );
        if rc == gdi_error() || rc != 1u32 || gi == 0xFFFFu16 || gi == 0u16 {
            return 0;
        }
    }
    return 1;
}

fn win32_gdi_measure_and_rasterize_cb(
    ctx: c_handle,
    face_slot: u32,
    codepoint: u32,
    px_size: u32,
    out_metrics_h: c_handle,
    out_alpha_h: c_handle,
    out_alpha_cap: i64,
) -> i32 {
    if ctx == c_null() || out_metrics_h == c_null() || codepoint == 0u32 || codepoint > 0xFFFFu32 {
        return zui_text.system_glyph_not_found();
    }
    var tm = TEXTMETRICW.zero();
    if !gdi_select_cached_hfont(ctx, face_slot, px_size, tm~) {
        return zui_text.system_glyph_not_found();
    }

    var mat = MAT2.identity();
    var gm = GLYPHMETRICS.zero();
    var sh = ctx;
    var mh = out_metrics_h;
    var ah = out_alpha_h;

    let asc_q6 = if tm.tm_ascent > 0 { tm.tm_ascent * 64 } else { i32(px_size) * 52 };
    let desc_raw = if tm.tm_descent >= 0 { tm.tm_descent } else { -tm.tm_descent };
    let desc_q6 = if desc_raw > 0 { desc_raw * 64 } else { i32(px_size) * 14 };
    let tm_total = tm.tm_height + tm.tm_external_leading;
    let sum_ad = (asc_q6 + desc_q6) / 64;
    let lh_px = if tm_total > sum_ad { tm_total } else { sum_ad };
    let lh_q6 = lh_px * 64;

    // 1. Metrics-only mode (`out_alpha_buf == null` or `cap <= 0`): skip bitmap allocation completely.
    if ah == c_null() || out_alpha_cap <= 0 {
        var rc_m: u32 = gdi_error();
        trust {
            let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
            rc_m = (st.*.gdi.get_glyph_outline_w)(
                st.*.mem_dc,
                codepoint,
                ggo_metrics(),
                glyphmetrics_ptr_to_handle(gm.~&),
                0u32,
                c_null(),
                mat2_ptr_to_handle(mat.^&),
            );
        }
        if rc_m == gdi_error() {
            return zui_text.system_glyph_not_found();
        }
        let needed = i64(gm.gm_black_box_x) * i64(gm.gm_black_box_y);
        trust {
            let m = (mh.^&.cast.<zui_text.SystemGlyphMetrics~&>()).*;
            m.*.valid = 1u32;
            m.*.width = gm.gm_black_box_x;
            m.*.height = gm.gm_black_box_y;
            m.*.bearing_x = gm.gm_pt_glyph_origin.x;
            m.*.bearing_y = gm.gm_pt_glyph_origin.y;
            m.*.advance_px_q6 = i32(gm.gm_cell_inc_x) * 64;
            m.*.ascent_px_q6 = asc_q6;
            m.*.descent_px_q6 = desc_q6;
            m.*.line_height_px_q6 = lh_q6;
            m.*.needed_bytes = needed;
        }
        return zui_text.system_glyph_ok();
    }

    // 2. Full rasterize mode: first query raw GGO_GRAY8_BITMAP byte size + GLYPHMETRICS.
    var raw_bytes: u32 = gdi_error();
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        raw_bytes = (st.*.gdi.get_glyph_outline_w)(
            st.*.mem_dc,
            codepoint,
            ggo_gray8_bitmap(),
            glyphmetrics_ptr_to_handle(gm.~&),
            0u32,
            c_null(),
            mat2_ptr_to_handle(mat.^&),
        );
    }
    if raw_bytes == gdi_error() {
        return zui_text.system_glyph_not_found();
    }

    let w = gm.gm_black_box_x;
    let h = gm.gm_black_box_y;
    let packed_bytes = i64(w) * i64(h);

    // Empty outline (e.g., space character): valid metrics, 0 alpha bytes.
    if raw_bytes == 0u32 || w == 0u32 || h == 0u32 {
        trust {
            let m = (mh.^&.cast.<zui_text.SystemGlyphMetrics~&>()).*;
            m.*.valid = 1u32;
            m.*.width = 0u32;
            m.*.height = 0u32;
            m.*.bearing_x = gm.gm_pt_glyph_origin.x;
            m.*.bearing_y = gm.gm_pt_glyph_origin.y;
            m.*.advance_px_q6 = i32(gm.gm_cell_inc_x) * 64;
            m.*.ascent_px_q6 = asc_q6;
            m.*.descent_px_q6 = desc_q6;
            m.*.line_height_px_q6 = lh_q6;
            m.*.needed_bytes = 0;
        }
        return zui_text.system_glyph_ok();
    }

    // Populate metrics before checking caller output capacity so caller knows exact `needed_bytes`.
    trust {
        let m = (mh.^&.cast.<zui_text.SystemGlyphMetrics~&>()).*;
        m.*.valid = 1u32;
        m.*.width = w;
        m.*.height = h;
        m.*.bearing_x = gm.gm_pt_glyph_origin.x;
        m.*.bearing_y = gm.gm_pt_glyph_origin.y;
        m.*.advance_px_q6 = i32(gm.gm_cell_inc_x) * 64;
        m.*.ascent_px_q6 = asc_q6;
        m.*.descent_px_q6 = desc_q6;
        m.*.line_height_px_q6 = lh_q6;
        m.*.needed_bytes = packed_bytes;
    }

    if packed_bytes > out_alpha_cap {
        return zui_text.system_glyph_buffer_too_small();
    }

    // Allocate DWORD-aligned scratch buffer, rasterize GGO_GRAY8_BITMAP, and unpack into caller alpha buffer.
    let stride = gdi_row_stride_bytes(w);
    let min_raw = stride * i64(h);
    let raw_len = if i64(raw_bytes) > min_raw { i64(raw_bytes) } else { min_raw };
    if raw_len <= 0 || raw_len > 2097152 {
        return zui_text.system_glyph_not_found();
    }

    var raw_buf: Vec<u8> = Vec.new();
    let _ = raw_buf.reserve(raw_len);
    var ri: i64 = 0;
    while ri < raw_len {
        raw_buf.push(0u8);
        ri += 1;
    }

    var rc_pix: u32 = gdi_error();
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        let raw_h = u8_mut_ptr_to_handle(raw_buf.as_mut_slice()[0].~&);
        rc_pix = (st.*.gdi.get_glyph_outline_w)(
            st.*.mem_dc,
            codepoint,
            ggo_gray8_bitmap(),
            glyphmetrics_ptr_to_handle(gm.~&),
            u32(raw_len),
            raw_h,
            mat2_ptr_to_handle(mat.^&),
        );
    }
    if rc_pix == gdi_error() {
        return zui_text.system_glyph_not_found();
    }

    // Unpack DWORD-padded 0..64 gray8 rows directly into tightly packed 0..255 caller alpha buffer.
    let raw_sl = raw_buf.as_slice();
    let wi = i64(w);
    let hi = i64(h);
    trust {
        let dst = (ah.^&.cast.<u8~&>()).*;
        var r: i64 = 0;
        while r < hi {
            let src_row = r * stride;
            let dst_row = r * wi;
            var c: i64 = 0;
            while c < wi {
                let alpha = gray8_level_to_alpha8(raw_sl[src_row + c]);
                dst.add(usize(dst_row + c)).* = alpha;
                c += 1;
            }
            r += 1;
        }
    }

    return zui_text.system_glyph_ok();
}

fn win32_gdi_destroy_cb(ctx: c_handle) {
    if ctx == c_null() {
        return;
    }
    var sh = ctx;
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        if st.*.magic != state_magic() {
            return;
        }
        // Restore original stock HFONT before deleting cached HFONTs (strict Win32 GDI32 hygiene).
        if st.*.mem_dc != c_null() && st.*.orig_font != c_null() {
            let _ = (st.*.gdi.select_object)(st.*.mem_dc, st.*.orig_font);
            st.*.current_hfont = st.*.orig_font;
        }
        var ci: i64 = 0;
        while ci < 32 {
            if st.*.hfont_cache[ci].valid != 0u8 && st.*.hfont_cache[ci].hfont != c_null() {
                let _ = (st.*.gdi.delete_object)(st.*.hfont_cache[ci].hfont);
                st.*.hfont_cache[ci].hfont = c_null();
                st.*.hfont_cache[ci].valid = 0u8;
                st.*.deleted_hfonts_count += 1u32;
            }
            ci += 1;
        }
        if st.*.mem_dc != c_null() {
            let _ = (st.*.gdi.delete_dc)(st.*.mem_dc);
            st.*.mem_dc = c_null();
        }
        st.*.magic = 0u32;
        free(ctx);
    }
}

// Create a standalone `zui_text.SystemGlyphBackend` backed by `gdi`, ordered font `chain`,
// and optional reference `HDC` (`c_null()` uses the primary Windows display DC).
// Returns `SystemGlyphBackend.empty()` if `CreateCompatibleDC(ref_dc)` fails or `chain` is empty.
pub fn create_win32_gdi_system_backend_for_dc(
    gdi: Gdi32FunctionTable,
    chain: [Win32FontSlotSpec]^,
    ref_dc: c_handle,
) -> zui_text.SystemGlyphBackend {
    if chain.len() == 0 {
        return zui_text.SystemGlyphBackend.empty();
    }
    var mem_dc: c_handle = c_null();
    trust {
        mem_dc = (gdi.create_compatible_dc)(ref_dc);
    }
    if mem_dc == c_null() {
        return zui_text.SystemGlyphBackend.empty();
    }

    let state_bytes = win32_gdi_state_byte_size();
    var state_h: c_handle = c_null();
    trust {
        state_h = calloc(1usize, state_bytes);
    }
    if state_h == c_null() {
        trust { let _ = (gdi.delete_dc)(mem_dc); }
        return zui_text.SystemGlyphBackend.empty();
    }

    let count = if chain.len() > 8 { 8 } else { chain.len() };
    var sh = state_h;
    trust {
        let st = (sh.^&.cast.<Win32GdiFontState~&>()).*;
        st.*.magic = state_magic();
        st.*.slot_count = u32(count);
        st.*.gdi = gdi;
        st.*.mem_dc = mem_dc;
        st.*.orig_font = c_null();
        st.*.current_hfont = c_null();
        st.*.cache_tick = 0u32;
        st.*.created_hfonts_count = 0u32;
        st.*.deleted_hfonts_count = 0u32;

        var i: i64 = 0;
        while i < count {
            let sp = chain[i]^;
            let w = if sp.weight == 0u16 { fw_normal() } else { i32(sp.weight) };
            st.*.slots[i] = Win32FontSlotConfig {
                weight: w,
                italic: if sp.italic { 1u8 } else { 0u8 },
                active: 1u8,
                _pad0: 0u8,
                _pad1: 0u8,
                face_name_utf16: utf8_to_utf16le_fixed_32(sp.family.as_slice()),
            };
            i += 1;
        }
    }

    return trust {
        zui_text.SystemGlyphBackend.new(
            state_h,
            c_callback(win32_gdi_measure_and_rasterize_cb),
            c_callback(win32_gdi_has_glyph_cb),
            Option.<extern "C" fn(c_handle) -> ()>.Some(c_callback(win32_gdi_destroy_cb)),
        )
    };
}

// Create a standalone `zui_text.SystemGlyphBackend` backed by `gdi` and ordered font `chain`
// using the primary screen reference DC (`c_null()`).
pub fn create_win32_gdi_system_backend(
    gdi: Gdi32FunctionTable,
    chain: [Win32FontSlotSpec]^,
) -> zui_text.SystemGlyphBackend {
    return create_win32_gdi_system_backend_for_dc(gdi, chain, c_null());
}

// Build a `zui_text.FontRegistry` wired to Windows GDI32 with a custom ordered font chain
// and explicit reference `HDC` (`c_null()` uses the primary display DC).
pub fn create_win32_gdi_font_registry_for_dc(
    gdi: Gdi32FunctionTable,
    chain: [Win32FontSlotSpec]^,
    allow_system_fallback: bool,
    ref_dc: c_handle,
) -> zui_text.FontRegistry {
    var reg = zui_text.FontRegistry.new(allow_system_fallback);
    let backend = create_win32_gdi_system_backend_for_dc(gdi, chain, ref_dc);
    if !backend.is_active() {
        if allow_system_fallback {
            let pf = reg.register_procedural_font("ZUI Win32 Procedural Fallback", 400u16, false);
            reg.add_fallback(pf);
        }
        return reg;
    }

    reg.set_system_glyph_backend(backend);
    let count = if chain.len() > 8 { 8 } else { chain.len() };
    var i: i64 = 0;
    while i < count {
        let sp = chain[i]^;
        let fid = reg.register_external_system_font_for_family(
            sp.font_family,
            sp.family.as_slice(),
            sp.weight,
            sp.italic,
            u32(i),
        );
        reg.add_fallback_for_family(sp.font_family, fid);
        i += 1;
    }
    return reg;
}

// Build a `zui_text.FontRegistry` wired to Windows GDI32 with a custom ordered font chain.
pub fn create_win32_gdi_font_registry_with_chain(
    gdi: Gdi32FunctionTable,
    chain: [Win32FontSlotSpec]^,
    allow_system_fallback: bool,
) -> zui_text.FontRegistry {
    return create_win32_gdi_font_registry_for_dc(gdi, chain, allow_system_fallback, c_null());
}

// Primary Win32 GDI32 system font registry factory:
// Registers Ui chain (Segoe UI -> Microsoft YaHei UI -> Microsoft YaHei -> SimSun) and
// Mono chain (Consolas -> Cascadia Mono -> Courier New) with zero third-party DLLs and zero `dlopen`!
pub fn create_win32_gdi_font_registry(gdi: Gdi32FunctionTable) -> zui_text.FontRegistry {
    let chain = win32_default_font_chain();
    return create_win32_gdi_font_registry_with_chain(gdi, chain.as_slice(), true);
}
