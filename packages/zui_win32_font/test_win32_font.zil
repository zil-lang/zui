// Comprehensive cross-platform tests for `zui_win32_font` (GDI32 System Font Adapter).
// Exercises the FULL `zui_text.FontRegistry` -> `SystemGlyphBackend` -> `Gdi32FunctionTable` ->
// `CreateFontIndirectW` / `GetTextMetricsW` / `GetGlyphIndicesW` / `GetGlyphOutlineW(GGO_GRAY8_BITMAP)`
// -> DWORD unpack -> `GlyphMask` -> HiDPI 100%/125%/150% caching & CJK fallback pipeline on Linux & Windows!

import zui_abi;
import zui_text;
import lib as win_font;

extern "C" fn calloc(nmemb: usize, size: usize) -> c_handle;
extern "C" fn free(ptr: c_handle);

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// ============================================================================
// Test 1: Win32 GDI32 C-ABI Struct Layouts, LOGFONTW & UTF-16LE Encoding
// ============================================================================

pub fn test_gdi32_abi_layouts_and_logfontw_encoding() -> i32 {
    if win_font.win32_font_version() != 602u32 { return 1; }
    if !win_font.verify_gdi32_abi_layouts() { return 2; }

    // Verify LOGFONTW fields for "Microsoft YaHei UI" at 24px (150% DPI), bold, italic
    let lf = win_font.build_logfontw_struct("Microsoft YaHei UI", 24u32, 700u16, true);
    if lf.lf_height != -24 { return 3; }
    if lf.lf_weight != 700 { return 4; }
    if lf.lf_italic != 1u8 { return 5; }
    if lf.lf_char_set != 1u8 { return 6; } // DEFAULT_CHARSET
    if lf.lf_quality != 4u8 { return 7; }  // ANTIALIASED_QUALITY
    // "Microsoft YaHei UI" has 18 ASCII chars -> exact UTF-16LE + NUL at [18]
    if lf.lf_face_name[0] != 0x004Du16 || lf.lf_face_name[17] != 0x0049u16 || lf.lf_face_name[18] != 0u16 {
        return 8;
    }

    // Verify UTF-16LE encoding + decoding roundtrip for ASCII and Chinese face names
    let cn = win_font.utf8_to_utf16le_fixed_32("微软雅黑");
    if cn[0] != 0x5FAEu16 || cn[1] != 0x8F6Fu16 || cn[2] != 0x96C5u16 || cn[3] != 0x9ED1u16 || cn[4] != 0u16 {
        return 9;
    }
    let cn_back = win_font.utf16le_to_utf8(cn[0..32]^, 32);
    if !bytes_eq(cn_back.as_slice(), "微软雅黑") {
        return 17;
    }
    let en_back = win_font.utf16le_to_utf8(lf.lf_face_name[0..32]^, 32);
    if !bytes_eq(en_back.as_slice(), "Microsoft YaHei UI") {
        return 18;
    }
    if !win_font.ascii_eq_ignore_case(en_back.as_slice(), "microsoft yahei ui") {
        return 19;
    }
    if win_font.ascii_eq_ignore_case(en_back.as_slice(), "Arial") {
        return 20;
    }

    // Verify truncation at 31 UTF-16 code units never overflows and always NUL-terminates [31]
    let long_name = win_font.utf8_to_utf16le_fixed_32("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_EXTRA");
    if long_name[0] != 0x0041u16 || long_name[30] != 0x0034u16 || long_name[31] != 0u16 {
        return 10;
    }

    // Verify default Windows 10/11 system font chain order & Ui/Mono FontFamily tags
    let chain = win_font.win32_default_font_chain();
    if chain.len() != 7 { return 11; }
    if !bytes_eq(chain.as_slice()[0].family.as_slice(), "Segoe UI") { return 12; }
    if !bytes_eq(chain.as_slice()[1].family.as_slice(), "Microsoft YaHei UI") { return 13; }
    if !bytes_eq(chain.as_slice()[2].family.as_slice(), "Microsoft YaHei") { return 14; }
    if !bytes_eq(chain.as_slice()[3].family.as_slice(), "SimSun") { return 15; }
    if !bytes_eq(chain.as_slice()[4].family.as_slice(), "Consolas") { return 16; }
    if !bytes_eq(chain.as_slice()[5].family.as_slice(), "Cascadia Mono") { return 21; }
    if !bytes_eq(chain.as_slice()[6].family.as_slice(), "Courier New") { return 22; }
    if !zui_abi.font_family_eq(chain.as_slice()[0].font_family, zui_abi.FontFamily.Ui) { return 23; }
    if !zui_abi.font_family_eq(chain.as_slice()[1].font_family, zui_abi.FontFamily.Ui) { return 24; }
    if !zui_abi.font_family_eq(chain.as_slice()[3].font_family, zui_abi.FontFamily.Ui) { return 25; }
    if !zui_abi.font_family_eq(chain.as_slice()[4].font_family, zui_abi.FontFamily.Mono) { return 26; }
    if !zui_abi.font_family_eq(chain.as_slice()[5].font_family, zui_abi.FontFamily.Mono) { return 27; }
    if !zui_abi.font_family_eq(chain.as_slice()[6].font_family, zui_abi.FontFamily.Mono) { return 28; }

    return 0;
}

// ============================================================================
// Test 2: GGO_GRAY8_BITMAP 0..64 -> 0..255 Alpha & DWORD-Aligned Row Unpack
// ============================================================================

pub fn test_gray8_conversion_stride_and_dword_unpack() -> i32 {
    // Exact endpoint & midpoint checks
    if win_font.gray8_level_to_alpha8(0u8) != 0u8 { return 1; }
    if win_font.gray8_level_to_alpha8(1u8) != 4u8 { return 2; }
    if win_font.gray8_level_to_alpha8(32u8) != 128u8 { return 3; }
    if win_font.gray8_level_to_alpha8(63u8) != 251u8 { return 4; }
    if win_font.gray8_level_to_alpha8(64u8) != 255u8 { return 5; }
    if win_font.gray8_level_to_alpha8(255u8) != 255u8 { return 6; }

    // Monotonicity across 0..=64
    var prev: u8 = 0u8;
    var lv: u32 = 0u32;
    while lv <= 64u32 {
        let a = win_font.gray8_level_to_alpha8(u8(lv));
        if a < prev { return 7; }
        prev = a;
        lv += 1u32;
    }

    // Exact DWORD 4-byte row stride
    if win_font.gdi_row_stride_bytes(0u32) != 0 { return 8; }
    if win_font.gdi_row_stride_bytes(1u32) != 4 { return 9; }
    if win_font.gdi_row_stride_bytes(4u32) != 4 { return 10; }
    if win_font.gdi_row_stride_bytes(5u32) != 8 { return 11; }
    if win_font.gdi_row_stride_bytes(7u32) != 8 { return 12; }
    if win_font.gdi_row_stride_bytes(8u32) != 8 { return 13; }
    if win_font.gdi_row_stride_bytes(9u32) != 12 { return 14; }
    if win_font.gdi_row_stride_bytes(13u32) != 16 { return 15; }

    // Unpack a 5x3 DWORD-padded (stride=8) GGO_GRAY8_BITMAP with poison 0xAA/0xBB/0xCC in padding cols 5..7
    var raw: [u8; 24] = [
        // Row 0: [0, 16, 32, 48, 64] + 3 poison pad bytes
        0u8, 16u8, 32u8, 48u8, 64u8, 0xAAu8, 0xAAu8, 0xAAu8,
        // Row 1: [64, 32, 0, 32, 64] + 3 poison pad bytes
        64u8, 32u8, 0u8, 32u8, 64u8, 0xBBu8, 0xBBu8, 0xBBu8,
        // Row 2: [8, 24, 40, 56, 64] + 3 poison pad bytes
        8u8, 24u8, 40u8, 56u8, 64u8, 0xCCu8, 0xCCu8, 0xCCu8,
    ];
    let unpacked = win_font.unpack_gdi_gray8_to_vec(raw[0..24]^, 5u32, 3u32);
    if unpacked.len() != 15 { return 16; }
    let us = unpacked.as_slice();
    // Row 0 checks (0->0, 16->64, 32->128, 48->191 [48*255/64=191.25], 64->255)
    if us[0] != 0u8 || us[1] != 64u8 || us[2] != 128u8 || us[3] != 191u8 || us[4] != 255u8 { return 17; }
    // Row 1 checks (proves zero padding leak from Row 0 cols 5..7!)
    if us[5] != 255u8 || us[6] != 128u8 || us[7] != 0u8 || us[8] != 128u8 || us[9] != 255u8 { return 18; }
    // Row 2 checks
    if us[10] != 32u8 || us[14] != 255u8 { return 19; }

    // Too-small output buffer cleanly returns -1
    var small_out: [u8; 4] = [0u8; 4];
    let rc_err = win_font.unpack_gdi_gray8_bitmap(raw[0..24]^, 5u32, 3u32, small_out[0..4]~);
    if rc_err != -1 { return 20; }

    return 0;
}

// ============================================================================
// Test 3 & 4: Stateless/Reentrant Mock GDI32 Driver (ZERO Globals!)
//   `ref_dc` carries `&MockGdiStats` as the synthetic `HDC` handle; each created
//   `MockHFont` attaches to `MockGdiStats` on `SelectObject` and reports cleanup
//   on `DeleteObject`.
// ============================================================================

fn u64_to_handle(v: u64) -> c_handle {
    var x = v;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn mock_stock_hfont() -> c_handle { return u64_to_handle(0x0000000000007777u64); }

struct MockHFont {
    magic: u32,
    kind: u32,      // 1=Segoe UI, 2=Microsoft YaHei UI, 3=Microsoft YaHei, 4=SimSun, 5=Consolas
    px_size: u32,
    quality: u32,
    attached: u32,
    _pad0: u32,
    stats_h: c_handle,
}

fn mock_hfont_byte_size() -> usize {
    let z = MockHFont {
        magic: 0u32, kind: 0u32, px_size: 0u32, quality: 0u32,
        attached: 0u32, _pad0: 0u32, stats_h: c_null(),
    };
    var arr: [MockHFont; 2] = [z, z];
    trust {
        var p0 = arr[0].^&;
        var p1 = arr[1].^&;
        return usize((p1.^&.cast.<u64>()).* - (p0.^&.cast.<u64>()).*);
    }
}

struct MockGdiStats {
    dc_created: i32,
    dc_deleted: i32,
    hfonts_created: i32,
    hfonts_deleted: i32,
    stock_restored: i32,
    selected_hfont: c_handle,
    metrics_queries: i32,
    gray8_size_queries: i32,
    gray8_pixel_draws: i32,
    glyph_index_queries: i32,
    saw_px_16: i32,
    saw_px_20: i32,
    saw_px_24: i32,
    saw_non_aa_err: i32,
}

fn mock_utf16_starts_with(name: [u16; 32], ascii: [u8]^) -> bool {
    var i: i64 = 0;
    while i < ascii.len() && i < 32 {
        if name[i] != u16(ascii[i]) {
            return false;
        }
        i += 1;
    }
    return true;
}

fn mock_gdi_create_compatible_dc(ref_dc: c_handle) -> c_handle {
    if ref_dc == c_null() { return c_null(); }
    var h = ref_dc;
    trust {
        let st = (h.^&.cast.<MockGdiStats~&>()).*;
        st.*.dc_created += 1;
        st.*.selected_hfont = mock_stock_hfont();
    }
    return ref_dc;
}

fn mock_gdi_create_dc_fail(ref_dc: c_handle) -> c_handle {
    let _ = ref_dc;
    return c_null();
}

fn mock_gdi_delete_dc(hdc: c_handle) -> i32 {
    if hdc == c_null() { return 0; }
    var h = hdc;
    trust {
        let st = (h.^&.cast.<MockGdiStats~&>()).*;
        st.*.dc_deleted += 1;
    }
    return 1;
}

fn mock_gdi_create_font_indirect_w(lplf_h: c_handle) -> c_handle {
    if lplf_h == c_null() { return c_null(); }
    var h = lplf_h;
    var lf = win_font.build_logfontw_struct("", 16u32, 400u16, false);
    trust {
        let p = (h.^&.cast.<win_font.LOGFONTW^&>()).*;
        lf = p.*;
    }
    // Enforce exact Win32 negative lfHeight contract (character cell height matching FreeType px)
    if lf.lf_height >= 0 {
        return c_null();
    }
    let px = u32(-lf.lf_height);

    var kind: u32 = 1u32;
    if mock_utf16_starts_with(lf.lf_face_name, "Segoe UI") {
        kind = 1u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "Microsoft YaHei UI") {
        kind = 2u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "Microsoft YaHei") {
        kind = 3u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "SimSun") {
        kind = 4u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "Consolas") {
        kind = 5u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "Cascadia Mono") {
        kind = 6u32;
    } else if mock_utf16_starts_with(lf.lf_face_name, "Courier New") {
        kind = 7u32;
    }

    var hf_h: c_handle = c_null();
    trust {
        hf_h = calloc(1usize, mock_hfont_byte_size());
        if hf_h != c_null() {
            let hf = (hf_h.^&.cast.<MockHFont~&>()).*;
            hf.*.magic = 0x48464E54u32;
            hf.*.kind = kind;
            hf.*.px_size = px;
            hf.*.quality = u32(lf.lf_quality);
            hf.*.attached = 0u32;
            hf.*.stats_h = c_null();
        }
    }
    return hf_h;
}

fn mock_gdi_select_object(hdc: c_handle, obj: c_handle) -> c_handle {
    if hdc == c_null() || obj == c_null() { return c_null(); }
    var dh = hdc;
    var oh = obj;
    var prev: c_handle = c_null();
    trust {
        let st = (dh.^&.cast.<MockGdiStats~&>()).*;
        prev = st.*.selected_hfont;
        st.*.selected_hfont = obj;
        if obj == mock_stock_hfont() {
            st.*.stock_restored += 1;
        } else {
            let hf = (oh.^&.cast.<MockHFont~&>()).*;
            if hf.*.magic == 0x48464E54u32 && hf.*.attached == 0u32 {
                hf.*.attached = 1u32;
                hf.*.stats_h = hdc;
                st.*.hfonts_created += 1;
                if hf.*.px_size == 16u32 { st.*.saw_px_16 += 1; }
                if hf.*.px_size == 20u32 { st.*.saw_px_20 += 1; }
                if hf.*.px_size == 24u32 { st.*.saw_px_24 += 1; }
                if hf.*.quality != u32(win_font.antialiased_quality()) {
                    st.*.saw_non_aa_err += 1;
                }
            }
        }
    }
    return prev;
}

fn mock_gdi_delete_object(obj: c_handle) -> i32 {
    if obj == c_null() || obj == mock_stock_hfont() { return 0; }
    var oh = obj;
    trust {
        let hf = (oh.^&.cast.<MockHFont~&>()).*;
        if hf.*.magic != 0x48464E54u32 { return 0; }
        var sh = hf.*.stats_h;
        if sh != c_null() {
            let st = (sh.^&.cast.<MockGdiStats~&>()).*;
            st.*.hfonts_deleted += 1;
        }
        hf.*.magic = 0u32;
        free(obj);
    }
    return 1;
}

fn mock_gdi_get_text_metrics_w(hdc: c_handle, lptm_h: c_handle) -> i32 {
    if hdc == c_null() || lptm_h == c_null() { return 0; }
    var dh = hdc;
    var th = lptm_h;
    var px: i32 = 0;
    trust {
        let st = (dh.^&.cast.<MockGdiStats~&>()).*;
        var fh = st.*.selected_hfont;
        if fh == c_null() || fh == mock_stock_hfont() { return 0; }
        let hf = (fh.^&.cast.<MockHFont^&>()).*;
        if hf.*.magic != 0x48464E54u32 { return 0; }
        px = i32(hf.*.px_size);
    }
    if px <= 0 { return 0; }
    let asc = (px * 82 + 50) / 100;
    let desc = (px * 22 + 50) / 100;
    trust {
        let tm = (th.^&.cast.<win_font.TEXTMETRICW~&>()).*;
        tm.*.tm_ascent = asc;
        tm.*.tm_descent = desc;
        tm.*.tm_height = asc + desc;
        tm.*.tm_external_leading = 2;
    }
    return 1;
}

fn mock_font_covers_cp(kind: u32, cp: u32) -> bool {
    // Segoe UI (1), Consolas (5), Cascadia Mono (6), Courier New (7): Latin/ASCII only (NO CJK!)
    if kind == 1u32 || kind == 5u32 || kind == 6u32 || kind == 7u32 {
        return cp >= 0x0020u32 && cp <= 0x024Fu32;
    }
    // Microsoft YaHei UI (2), Microsoft YaHei (3), SimSun (4): full CJK + Latin
    if kind == 2u32 || kind == 3u32 || kind == 4u32 {
        if cp >= 0x0020u32 && cp <= 0x024Fu32 { return true; }
        if cp >= 0x4E00u32 && cp <= 0x9FFFu32 { return true; }
        if cp >= 0x3000u32 && cp <= 0x303Fu32 { return true; }
        if cp >= 0xFF00u32 && cp <= 0xFFEFu32 { return true; }
    }
    return false;
}

fn mock_gdi_get_glyph_indices_w(hdc: c_handle, lpstr_h: c_handle, count: i32, pgi_h: c_handle, fl: u32) -> u32 {
    let _ = fl;
    if hdc == c_null() || lpstr_h == c_null() || pgi_h == c_null() || count != 1 {
        return win_font.gdi_error();
    }
    var dh = hdc;
    var sh = lpstr_h;
    var gh = pgi_h;
    var kind: u32 = 0u32;
    trust {
        let st = (dh.^&.cast.<MockGdiStats~&>()).*;
        st.*.glyph_index_queries += 1;
        var fh = st.*.selected_hfont;
        if fh == c_null() || fh == mock_stock_hfont() { return win_font.gdi_error(); }
        let hf = (fh.^&.cast.<MockHFont^&>()).*;
        if hf.*.magic != 0x48464E54u32 { return win_font.gdi_error(); }
        kind = hf.*.kind;

        let wch = (sh.^&.cast.<u16^&>()).*.*;
        let out_gi = (gh.^&.cast.<u16~&>()).*;
        if mock_font_covers_cp(kind, u32(wch)) {
            out_gi.* = if wch == 0xFFFFu16 { 1u16 } else { u16((u32(wch) % 60000u32) + 1u32) };
        } else {
            out_gi.* = 0xFFFFu16; // GGI_MARK_NONEXISTING_GLYPHS sentinel
        }
    }
    return 1u32;
}

fn mock_gdi_get_glyph_outline_w(
    hdc: c_handle,
    u_char: u32,
    fu_format: u32,
    lpgm_h: c_handle,
    cj_buffer: u32,
    pv_buffer_h: c_handle,
    lpmat2_h: c_handle,
) -> u32 {
    if hdc == c_null() || lpgm_h == c_null() || lpmat2_h == c_null() {
        return win_font.gdi_error();
    }
    var dh = hdc;
    var kind: u32 = 0u32;
    var px: u32 = 0u32;
    trust {
        let st = (dh.^&.cast.<MockGdiStats~&>()).*;
        var fh = st.*.selected_hfont;
        if fh == c_null() || fh == mock_stock_hfont() { return win_font.gdi_error(); }
        let hf = (fh.^&.cast.<MockHFont^&>()).*;
        if hf.*.magic != 0x48464E54u32 { return win_font.gdi_error(); }
        kind = hf.*.kind;
        px = hf.*.px_size;
    }
    if px == 0u32 || !mock_font_covers_cp(kind, u_char) {
        return win_font.gdi_error();
    }

    // Odd black-box widths deliberately exercise DWORD 4-byte row padding!
    // Latin at 16px: width=9 (stride=12); at 20px: width=11 (stride=12); at 24px: width=13 (stride=16)
    // CJK at 16px: width=15 (stride=16); at 20px: width=19 (stride=20); at 24px: width=23 (stride=24)
    let is_space = u_char == 0x0020u32;
    let is_cjk = u_char >= 0x3000u32;
    let bw: u32 = if is_space {
        0u32
    } else if is_cjk {
        px - 1u32
    } else {
        (px / 2u32) + 1u32
    };
    let bh: u32 = if is_space { 0u32 } else { (px * 3u32) / 4u32 };
    let adv: i16 = if is_space {
        i16(px / 3u32)
    } else if is_cjk {
        i16(px)
    } else {
        i16((px * 58u32 + 50u32) / 100u32)
    };

    var gmh = lpgm_h;
    trust {
        let gm = (gmh.^&.cast.<win_font.GLYPHMETRICS~&>()).*;
        gm.*.gm_black_box_x = bw;
        gm.*.gm_black_box_y = bh;
        gm.*.gm_pt_glyph_origin = win_font.POINT { x: 1, y: i32(bh) - 1 };
        gm.*.gm_cell_inc_x = adv;
        gm.*.gm_cell_inc_y = 0i16;
    }

    if fu_format == win_font.ggo_metrics() {
        trust {
            let st = (dh.^&.cast.<MockGdiStats~&>()).*;
            st.*.metrics_queries += 1;
        }
        return 0u32;
    }

    if fu_format != win_font.ggo_gray8_bitmap() {
        return win_font.gdi_error();
    }
    if is_space || bw == 0u32 || bh == 0u32 {
        return 0u32;
    }

    let stride = win_font.gdi_row_stride_bytes(bw);
    let raw_bytes = u32(stride * i64(bh));
    if pv_buffer_h == c_null() || cj_buffer == 0u32 {
        trust {
            let st = (dh.^&.cast.<MockGdiStats~&>()).*;
            st.*.gray8_size_queries += 1;
        }
        return raw_bytes;
    }
    if cj_buffer < raw_bytes {
        return win_font.gdi_error();
    }

    var pvh = pv_buffer_h;
    trust {
        let st = (dh.^&.cast.<MockGdiStats~&>()).*;
        st.*.gray8_pixel_draws += 1;
        let dst = (pvh.^&.cast.<u8~&>()).*;
        var r: i64 = 0;
        let hi = i64(bh);
        let wi = i64(bw);
        while r < hi {
            var c: i64 = 0;
            while c < stride {
                if c < wi {
                    // Realistic 0..=64 antialiased stroke ramp (bright interior, soft edge)
                    let edge = r == 0 || r == hi - 1 || c == 0 || c == wi - 1;
                    let level: u8 = if edge {
                        24u8
                    } else if is_cjk && ((r + c) % 2 == 0) {
                        64u8
                    } else {
                        56u8
                    };
                    dst.add(usize(r * stride + c)).* = level;
                } else {
                    // Poison DWORD padding bytes to prove unpacker skips them cleanly!
                    dst.add(usize(r * stride + c)).* = 0xEEu8;
                }
                c += 1;
            }
            r += 1;
        }
    }
    return raw_bytes;
}

fn make_mock_gdi32_table() -> win_font.Gdi32FunctionTable {
    return trust {
        win_font.Gdi32FunctionTable {
            create_compatible_dc: c_callback(mock_gdi_create_compatible_dc),
            delete_dc: c_callback(mock_gdi_delete_dc),
            create_font_indirect_w: c_callback(mock_gdi_create_font_indirect_w),
            select_object: c_callback(mock_gdi_select_object),
            delete_object: c_callback(mock_gdi_delete_object),
            get_text_metrics_w: c_callback(mock_gdi_get_text_metrics_w),
            get_glyph_outline_w: c_callback(mock_gdi_get_glyph_outline_w),
            get_glyph_indices_w: c_callback(mock_gdi_get_glyph_indices_w),
        }
    };
}

pub fn test_mock_gdi32_end_to_end_cjk_fallback_and_hidpi_caching() -> i32 {
    var stats = MockGdiStats {
        dc_created: 0,
        dc_deleted: 0,
        hfonts_created: 0,
        hfonts_deleted: 0,
        stock_restored: 0,
        selected_hfont: c_null(),
        metrics_queries: 0,
        gray8_size_queries: 0,
        gray8_pixel_draws: 0,
        glyph_index_queries: 0,
        saw_px_16: 0,
        saw_px_20: 0,
        saw_px_24: 0,
        saw_non_aa_err: 0,
    };
    var stats_h: c_handle = c_null();
    trust {
        var sp = stats.~&;
        stats_h = (sp.^&.cast.<c_handle>()).*;
    }

    let provider = zui_text.UnicodeProvider.builtin();
    let chain = win_font.win32_default_font_chain();

    {
        var fonts = win_font.create_win32_gdi_font_registry_for_dc(
            make_mock_gdi32_table(),
            chain.as_slice(),
            true,
            stats_h,
        );
        if !fonts.has_system_glyphs() { return 1; }
        if !fonts.has_system_glyph_backend() { return 2; }
        if fonts.face_count() != 7 { return 3; }

        // 1. Layout mixed English + Chinese at 100% DPI (16px)
        var style100 = zui_abi.TextStyle.default_body();
        style100.font_size = 16.0;
        let lay100 = zui_text.layout_paragraph("ZUI 设置 150%", 1u64, style100, 600.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
        if lay100.missing_glyph_count != 0 || lay100.glyphs.len() != 11 { return 4; }

        // Verify exact multi-font fallback: 'Z' (idx 0) -> Slot 0 (Segoe UI), '设' (idx 4) -> Slot 1 (Microsoft YaHei UI)!
        let f_latin = lay100.glyphs.as_slice()[0].font;
        let f_cjk = lay100.glyphs.as_slice()[4].font;
        if f_latin.eq(f_cjk) { return 5; }
        if !bytes_eq(fonts.face_family_name(f_latin).as_slice(), "Segoe UI") { return 23; }
        if !bytes_eq(fonts.face_family_name(f_cjk).as_slice(), "Microsoft YaHei UI") { return 24; }
        // '1' (idx 7) routes back to Segoe UI, '置' (idx 5) stays on Microsoft YaHei UI
        if !lay100.glyphs.as_slice()[7].font.eq(f_latin) { return 6; }
        if !lay100.glyphs.as_slice()[5].font.eq(f_cjk) { return 7; }

        // 2. Rasterize at 100% (16px), 125% (20px), 150% (24px) through GlyphRasterCache
        var cache = zui_text.GlyphRasterCache.new(1024 * 1024);

        let m_lat_100 = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 16.0);
        let m_lat_125 = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 20.0);
        let m_lat_150 = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 24.0);
        let m_cjk_100 = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 16.0);
        let m_cjk_125 = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 20.0);
        let m_cjk_150 = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 24.0);

        // Verify odd DWORD-padded bitmap widths unpacked cleanly to exact tight dimensions!
        // Latin: (16/2+1)=9, (20/2+1)=11, (24/2+1)=13
        if m_lat_100.width != 9 || m_lat_125.width != 11 || m_lat_150.width != 13 { return 8; }
        // CJK: 15, 19, 23
        if m_cjk_100.width != 15 || m_cjk_125.width != 19 || m_cjk_150.width != 23 { return 9; }

        // Verify exact smooth antialiased alpha values (edge=24 -> 96, interior=56 -> 223, cjk peak=64 -> 255)
        // AND verify ZERO poison padding byte leak!
        if m_lat_100.pixels.as_slice()[0] != win_font.gray8_level_to_alpha8(24u8) { return 10; }
        if m_lat_100.pixels.as_slice()[1 * 9 + 1] != win_font.gray8_level_to_alpha8(56u8) { return 11; }
        if m_cjk_150.pixels.as_slice()[0] != win_font.gray8_level_to_alpha8(24u8) { return 12; }
        if m_cjk_150.pixels.as_slice()[1 * 23 + 1] != 255u8 { return 13; }

        // Verify exact HiDPI sizes were requested with negative lfHeight and ANTIALIASED_QUALITY
        if stats.saw_px_16 < 2 || stats.saw_px_20 < 2 || stats.saw_px_24 < 2 { return 14; }
        if stats.saw_non_aa_err != 0 { return 15; }

        // Verify O(1) cache hits on repeat frame across all 6 (font, dpi) combinations (ZERO extra GDI calls!)
        let draws_before = stats.gray8_pixel_draws;
        let hfonts_before = stats.hfonts_created;
        let _ = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 16.0);
        let _ = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 20.0);
        let _ = cache.get_or_rasterize(fonts~, f_latin, 0x005Au32, 0x005Au32, 24.0);
        let _ = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 16.0);
        let _ = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 20.0);
        let _ = cache.get_or_rasterize(fonts~, f_cjk, 0x8BBEu32, 0x8BBEu32, 24.0);
        if stats.gray8_pixel_draws != draws_before { return 16; }
        if stats.hfonts_created != hfonts_before { return 17; }
        if cache.hit_count() != 6u64 || cache.miss_count() != 6u64 { return 18; }

        // Verify HFONT pooling: 2 active fonts x 3 DPIs = at most 6 HFONTs total across entire test!
        if stats.hfonts_created > 6 { return 19; }
    }

    // Scope exited -> FontRegistry.drop -> Win32GdiFontState destroyed cleanly with ZERO GDI leaks!
    if stats.dc_created != 1 || stats.dc_deleted != 1 { return 20; }
    if stats.stock_restored < 1 { return 21; }
    if stats.hfonts_created <= 0 || stats.hfonts_deleted != stats.hfonts_created { return 22; }

    return 0;
}

pub fn test_mock_gdi32_graceful_dc_failure_fallback() -> i32 {
    let fail_tbl = trust {
        win_font.Gdi32FunctionTable {
            create_compatible_dc: c_callback(mock_gdi_create_dc_fail),
            delete_dc: c_callback(mock_gdi_delete_dc),
            create_font_indirect_w: c_callback(mock_gdi_create_font_indirect_w),
            select_object: c_callback(mock_gdi_select_object),
            delete_object: c_callback(mock_gdi_delete_object),
            get_text_metrics_w: c_callback(mock_gdi_get_text_metrics_w),
            get_glyph_outline_w: c_callback(mock_gdi_get_glyph_outline_w),
            get_glyph_indices_w: c_callback(mock_gdi_get_glyph_indices_w),
        }
    };
    var fonts = win_font.create_win32_gdi_font_registry(fail_tbl);
    if fonts.has_system_glyphs() { return 1; }
    if fonts.face_count() != 1 { return 2; } // Degraded cleanly to procedural fallback
    let provider = zui_text.UnicodeProvider.builtin();
    let lay = zui_text.layout_paragraph("Fallback OK", 1u64, zui_abi.TextStyle.default_body(), 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.glyphs.len() != 11 { return 3; }
    return 0;
}

pub fn test_jl02_mock_gdi32_ui_vs_mono_family_and_cjk_fallback() -> i32 {
    var stats = MockGdiStats {
        dc_created: 0,
        dc_deleted: 0,
        hfonts_created: 0,
        hfonts_deleted: 0,
        stock_restored: 0,
        selected_hfont: c_null(),
        metrics_queries: 0,
        gray8_size_queries: 0,
        gray8_pixel_draws: 0,
        glyph_index_queries: 0,
        saw_px_16: 0,
        saw_px_20: 0,
        saw_px_24: 0,
        saw_non_aa_err: 0,
    };
    var stats_h: c_handle = c_null();
    trust {
        var sp = stats.~&;
        stats_h = (sp.^&.cast.<c_handle>()).*;
    }

    let provider = zui_text.UnicodeProvider.builtin();
    let chain = win_font.win32_default_font_chain();

    {
        var fonts = win_font.create_win32_gdi_font_registry_for_dc(
            make_mock_gdi32_table(),
            chain.as_slice(),
            true,
            stats_h,
        );

        // 1. Same FontRegistry resolves:
        //    - 'A' under Ui   -> "Segoe UI"
        //    - 'A' under Mono -> "Consolas"
        //    - '中' under Mono -> "Microsoft YaHei UI" (clean CJK fallback!)
        let f_ui_a = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Ui, 0x0041u32, 400u16, false) match {
            Option.Some(fid) => fid,
            Option.None() => { return 1; }
        };
        let f_mono_a = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x0041u32, 400u16, false) match {
            Option.Some(fid) => fid,
            Option.None() => { return 2; }
        };
        let f_mono_cjk = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x4E2Du32, 400u16, false) match {
            Option.Some(fid) => fid,
            Option.None() => { return 3; }
        };

        if f_ui_a.eq(f_mono_a) { return 4; }
        if !bytes_eq(fonts.face_family_name(f_ui_a).as_slice(), "Segoe UI") { return 5; }
        if !bytes_eq(fonts.face_family_name(f_mono_a).as_slice(), "Consolas") { return 6; }
        if !bytes_eq(fonts.face_family_name(f_mono_cjk).as_slice(), "Microsoft YaHei UI") { return 7; }
        if !zui_abi.font_family_eq(fonts.face_font_family(f_ui_a), zui_abi.FontFamily.Ui) { return 8; }
        if !zui_abi.font_family_eq(fonts.face_font_family(f_mono_a), zui_abi.FontFamily.Mono) { return 9; }
        if !zui_abi.font_family_eq(fonts.face_font_family(f_mono_cjk), zui_abi.FontFamily.Ui) { return 10; }

        // 2. Mixed JSON + CJK in Mono style routes ASCII -> Consolas and CJK ('渲','染') -> Microsoft YaHei UI!
        let mono_st = zui_abi.TextStyle.mono(16.0f32);
        let lay_json = zui_text.layout_paragraph("{\"v\":\"渲染\"}", 1u64, mono_st, 500.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
        if lay_json.missing_glyph_count != 0 || lay_json.glyphs.len() != 10 { return 11; }
        if !lay_json.glyphs.as_slice()[0].font.eq(f_mono_a) { return 12; }
        if !lay_json.glyphs.as_slice()[2].font.eq(f_mono_a) { return 13; }
        if !lay_json.glyphs.as_slice()[6].font.eq(f_mono_cjk) { return 14; }
        if !lay_json.glyphs.as_slice()[7].font.eq(f_mono_cjk) { return 15; }
        if !lay_json.glyphs.as_slice()[9].font.eq(f_mono_a) { return 16; }

        // 3. Same string "abc" at identical 16px under Ui vs Mono -> distinct FontFaceIds & ZERO cache collision!
        var ui_st = zui_abi.TextStyle.default_body();
        ui_st.font_size = 16.0;
        let lay_ui = zui_text.layout_paragraph("abc", 2u64, ui_st, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
        let lay_mono = zui_text.layout_paragraph("abc", 3u64, mono_st, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
        if lay_ui.glyphs.len() != 3 || lay_mono.glyphs.len() != 3 { return 17; }

        var demands: Vec<zui_abi.GlyphRasterDemand> = Vec.new();
        let q4 = zui_abi.quantize_glyph_pixel_size_q4(16.0);
        var i: i64 = 0;
        while i < 3 {
            let gu = lay_ui.glyphs.as_slice()[i];
            let gm = lay_mono.glyphs.as_slice()[i];
            if !gu.font.eq(f_ui_a) || !gm.font.eq(f_mono_a) { return 18; }
            demands.push(zui_abi.GlyphRasterDemand {
                font: gu.font, glyph_id: gu.glyph_id, codepoint: gu.codepoint, pixel_size_px: 16.0, pixel_size_q4: q4,
            });
            demands.push(zui_abi.GlyphRasterDemand {
                font: gm.font, glyph_id: gm.glyph_id, codepoint: gm.codepoint, pixel_size_px: 16.0, pixel_size_q4: q4,
            });
            i += 1;
        }

        var cache = zui_text.GlyphRasterCache.new(1048576);
        let masks = zui_text.rasterize_glyph_demands(demands.as_slice(), fonts~, cache~);
        if masks.len() != 6 { return 19; }
        if cache.len() != 6 || cache.miss_count() != 6u64 || cache.hit_count() != 0u64 { return 20; }
        let draws_after_first = stats.gray8_pixel_draws;
        let _ = zui_text.rasterize_glyph_demands(demands.as_slice(), fonts~, cache~);
        if cache.hit_count() != 6u64 || stats.gray8_pixel_draws != draws_after_first { return 21; }
    }

    // Zero GDI leaks on FontRegistry.drop!
    if stats.dc_created != 1 || stats.dc_deleted != 1 { return 22; }
    if stats.hfonts_created <= 0 || stats.hfonts_deleted != stats.hfonts_created { return 23; }
    return 0;
}

