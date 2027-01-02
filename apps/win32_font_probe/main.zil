// ZUI Real Windows x64 Live GDI32 System Font Verification Probe (`apps/win32_font_probe`).
//
// Zero `dlopen` / `dlsym` / `dlclose`, zero bundled TTF files, zero third-party DLLs.
// Links ONLY standard Windows `gdi32.dll` / `user32.dll` / `kernel32.dll`.
//
// What this live Windows x64 probe verifies & outputs honestly:
//   1. Runtime Win32 GDI32 struct ABI layouts (`LOGFONTW`=92B, `GLYPHMETRICS`=20B, `MAT2`=16B, `TEXTMETRICW`=60B).
//   2. Direct per-face GDI32 audit across the default 5-font chain (`Segoe UI`, `Microsoft YaHei UI`,
//      `Microsoft YaHei`, `SimSun`, `Consolas`) + extra Windows CJK/system candidates using real
//      `CreateFontIndirectW` + `GetTextFaceW` (detects silent substitution!) + `GetTextMetricsW` +
//      `GetGlyphIndicesW(GGI_MARK_NONEXISTING_GLYPHS)` + `GetGlyphOutlineW(GGO_GRAY8_BITMAP)`.
//      Honestly reports every installed and missing font on the Windows machine!
//   3. Production `gdi_fonts.create_native_win32_gdi_font_registry()` end-to-end verification:
//      English (`A`, `Z`, `1`, `0`) & Chinese (`保`, `存`, `设`, `置`, `渲`, `染`) real glyph hits,
//      non-placeholder 65-level antialiased alpha masks (`0 < alpha < 255`), monotonic HiDPI sizing
//      across 100% (16px) < 125% (20px) < 150% (24px), and O(1) `GlyphRasterCache` reuse.
//   4. Renders a crisp, readable 760x360 P6 PPM specimen (`--out-ppm <path>`, default
//      `win32_gdi_specimen.ppm`) via `zui_2d.SoftwareSurface` + `zui_text.FontRegistry` showing
//      100% (16px), 125% (20px), and 150% (24px) English + Chinese live bands and verifies
//      non-zero antialiased ink pixels in every band.

import std.env as env;
import std.io as io;
import zui_abi;
import zui_text;
import zui_2d;
import zui_win32_font as win_font;
import zui_win32_font.gdi32_win_bindings as gdi_fonts;

// ============================================================================
// Formatting & Pointer Utilities
// ============================================================================

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn push_bytes(out: Vec<u8>~, s: [u8]^) {
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
}

fn push_u64(out: Vec<u8>~, v: u64) {
    if v == 0u64 {
        out.push(48u8);
        return;
    }
    var digits: Vec<u8> = Vec.new();
    var n = v;
    while n > 0u64 {
        digits.push(u8(48u64 + (n % 10u64)));
        n = n / 10u64;
    }
    var i = digits.len() - 1;
    while i >= 0 {
        out.push(digits.as_slice()[i]);
        i -= 1;
    }
}

fn push_i64(out: Vec<u8>~, v: i64) {
    if v < 0 {
        out.push(45u8);
        push_u64(out, u64(-v));
    } else {
        push_u64(out, u64(v));
    }
}

fn push_hex_u32(out: Vec<u8>~, v: u32, min_digits: i64) {
    var digits: Vec<u8> = Vec.new();
    var n = v;
    while n > 0u32 || digits.len() < min_digits {
        let nib = u8(n & 0xFu32);
        let ch: u8 = if nib < 10u8 { 48u8 + nib } else { 55u8 + nib };
        digits.push(ch);
        n = n >> 4u32;
    }
    var i = digits.len() - 1;
    while i >= 0 {
        out.push(digits.as_slice()[i]);
        i -= 1;
    }
}

fn push_hex_u64(out: Vec<u8>~, v: u64) {
    push_bytes(out, "0x");
    var i: i64 = 15;
    while i >= 0 {
        let shift = u64(i * 4);
        let nib = u8((v >> shift) & 0xFu64);
        let ch: u8 = if nib < 10u8 { 48u8 + nib } else { 87u8 + nib };
        out.push(ch);
        i -= 1;
    }
}

fn push_csv_item(out: Vec<u8>~, item: [u8]^) {
    if out.len() > 0 {
        push_bytes(out, ", ");
    }
    push_bytes(out, item);
}

fn logfontw_ptr_to_handle(p: win_font.LOGFONTW^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn textmetricw_ptr_to_handle(p: win_font.TEXTMETRICW~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn glyphmetrics_ptr_to_handle(p: win_font.GLYPHMETRICS~&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn mat2_ptr_to_handle(p: win_font.MAT2^&) -> c_handle {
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

// ============================================================================
// Alpha Mask & Rendered Band Analysis Helpers
// ============================================================================

struct MaskStats {
    nonzero_px: i64,
    full_opaque_px: i64,
    mid_aa_px: i64,
    distinct_mid_levels: i64,
}

fn analyze_alpha_slice(alpha: [u8]^, union_hist: [u8; 256]~) -> MaskStats {
    var local_hist: [u8; 256] = [0u8; 256];
    var nonzero: i64 = 0;
    var full_opaque: i64 = 0;
    var mid_px: i64 = 0;
    var i: i64 = 0;
    while i < alpha.len() {
        let a = alpha[i];
        if a > 0u8 {
            nonzero += 1;
            if a == 255u8 {
                full_opaque += 1;
            } else {
                mid_px += 1;
                local_hist[i64(a)] = 1u8;
                union_hist.*[i64(a)] = 1u8;
            }
        }
        i += 1;
    }
    var distinct_mid: i64 = 0;
    var lv: i64 = 1;
    while lv < 255 {
        if local_hist[lv] != 0u8 {
            distinct_mid += 1;
        }
        lv += 1;
    }
    return MaskStats {
        nonzero_px: nonzero,
        full_opaque_px: full_opaque,
        mid_aa_px: mid_px,
        distinct_mid_levels: distinct_mid,
    };
}

fn count_mid_histogram_levels(hist: [u8; 256]^) -> i64 {
    var count: i64 = 0;
    var lv: i64 = 1;
    while lv < 255 {
        if hist.*[lv] != 0u8 {
            count += 1;
        }
        lv += 1;
    }
    return count;
}

struct BandPixelStats {
    ink_px: i64,
    aa_mid_px: i64,
    distinct_luma_levels: i64,
}

// Scans a band's white-card interior (`x0..x1`, `y0..y1`) to prove crisp antialiased text ink.
fn analyze_rendered_band(surf: zui_2d.SoftwareSurface^, x0: i64, y0: i64, x1: i64, y1: i64) -> BandPixelStats {
    var luma_hist: [u8; 256] = [0u8; 256];
    var ink: i64 = 0;
    var mid: i64 = 0;
    var y = y0;
    while y < y1 {
        var x = x0;
        while x < x1 {
            let px = surf.get_srgb8(x, y);
            let min_c = if px.r < px.g {
                if px.r < px.b { px.r } else { px.b }
            } else {
                if px.g < px.b { px.g } else { px.b }
            };
            luma_hist[i64(min_c)] = 1u8;
            if min_c < 245u8 {
                ink += 1;
                if min_c > 30u8 && min_c < 235u8 {
                    mid += 1;
                }
            }
            x += 1;
        }
        y += 1;
    }
    var distinct: i64 = 0;
    var i: i64 = 0;
    while i < 256 {
        if luma_hist[i] != 0u8 {
            distinct += 1;
        }
        i += 1;
    }
    return BandPixelStats {
        ink_px: ink,
        aa_mid_px: mid,
        distinct_luma_levels: distinct,
    };
}

// ============================================================================
// Stage 1: Direct Native Win32 GDI32 Per-Face Probe
// ============================================================================

struct FaceProbeResult {
    installed_exact: bool,
    en_hits: i64,
    zh_hits: i64,
    sample_ok: bool,
    sample_w: u32,
    sample_h: u32,
    sample_mid_aa: i64,
}

fn direct_has_glyph(gdi: win_font.Gdi32FunctionTable, mem_dc: c_handle, cp: u32) -> bool {
    var wch: u16 = u16(cp);
    var gi: u16 = 0xFFFFu16;
    var rc: u32 = win_font.gdi_error();
    trust {
        rc = (gdi.get_glyph_indices_w)(
            mem_dc,
            u16_const_ptr_to_handle(wch.^&),
            1,
            u16_mut_ptr_to_handle(gi.~&),
            win_font.ggi_mark_nonexisting_glyphs(),
        );
    }
    return rc != win_font.gdi_error() && rc == 1u32 && gi != 0xFFFFu16 && gi != 0u16;
}

fn probe_single_gdi_face(
    gdi: win_font.Gdi32FunctionTable,
    mem_dc: c_handle,
    group_tag: [u8]^,
    requested_name: [u8]^,
) -> FaceProbeResult {
    var lf = win_font.build_logfontw_struct(requested_name, 24u32, 400u16, false);
    var hf: c_handle = c_null();
    trust {
        hf = (gdi.create_font_indirect_w)(logfontw_ptr_to_handle(lf.^&));
    }
    if hf == c_null() {
        var line: Vec<u8> = Vec.new();
        push_bytes(line~, "  [");
        push_bytes(line~, group_tag);
        push_bytes(line~, "] requested=\"");
        push_bytes(line~, requested_name);
        push_bytes(line~, "\" status=CREATE_FONT_FAILED");
        let _ = io.println(line.as_slice());
        return FaceProbeResult {
            installed_exact: false,
            en_hits: 0,
            zh_hits: 0,
            sample_ok: false,
            sample_w: 0u32,
            sample_h: 0u32,
            sample_mid_aa: 0,
        };
    }

    var orig_font: c_handle = c_null();
    var tm = win_font.TEXTMETRICW.zero();
    var tm_ok: i32 = 0;
    trust {
        orig_font = (gdi.select_object)(mem_dc, hf);
        tm_ok = (gdi.get_text_metrics_w)(mem_dc, textmetricw_ptr_to_handle(tm.~&));
    }

    let realized = gdi_fonts.native_get_text_face_utf8(mem_dc);
    let exact_match = realized.len() > 0 && win_font.ascii_eq_ignore_case(requested_name, realized.as_slice());

    // Probe English ('A', 'Z', '1', '0') & Chinese ('保', '存', '设', '置', '渲', '染')
    let en_cps: [u32; 4] = [0x0041u32, 0x005Au32, 0x0031u32, 0x0030u32];
    let zh_cps: [u32; 6] = [0x4FDDu32, 0x5B58u32, 0x8BBEu32, 0x7F6Eu32, 0x6E32u32, 0x67D3u32];

    var en_hits: i64 = 0;
    var ei: i64 = 0;
    while ei < 4 {
        if direct_has_glyph(gdi, mem_dc, en_cps[ei]) {
            en_hits += 1;
        }
        ei += 1;
    }

    var zh_hits: i64 = 0;
    var zi: i64 = 0;
    while zi < 6 {
        if direct_has_glyph(gdi, mem_dc, zh_cps[zi]) {
            zh_hits += 1;
        }
        zi += 1;
    }

    // Sample real GGO_GRAY8_BITMAP rasterization (prefer Chinese '保' if covered, else 'A')
    let sample_cp: u32 = if zh_hits > 0 { 0x4FDDu32 } else { 0x0041u32 };
    var mat = win_font.MAT2.identity();
    var gm = win_font.GLYPHMETRICS.zero();
    var raw_bytes: u32 = win_font.gdi_error();
    trust {
        raw_bytes = (gdi.get_glyph_outline_w)(
            mem_dc,
            sample_cp,
            win_font.ggo_gray8_bitmap(),
            glyphmetrics_ptr_to_handle(gm.~&),
            0u32,
            c_null(),
            mat2_ptr_to_handle(mat.^&),
        );
    }

    var sample_ok = false;
    var sample_nonzero: i64 = 0;
    var sample_mid_aa: i64 = 0;
    var sample_w: u32 = 0u32;
    var sample_h: u32 = 0u32;

    if raw_bytes != win_font.gdi_error() && raw_bytes > 0u32 && gm.gm_black_box_x > 0u32 && gm.gm_black_box_y > 0u32 {
        let stride = win_font.gdi_row_stride_bytes(gm.gm_black_box_x);
        let min_raw = stride * i64(gm.gm_black_box_y);
        let raw_len = if i64(raw_bytes) > min_raw { i64(raw_bytes) } else { min_raw };
        if raw_len > 0 && raw_len <= 1048576 {
            var raw_buf: Vec<u8> = Vec.new();
            let _ = raw_buf.reserve(raw_len);
            var ri: i64 = 0;
            while ri < raw_len {
                raw_buf.push(0u8);
                ri += 1;
            }
            var rc_pix: u32 = win_font.gdi_error();
            trust {
                let raw_h = u8_mut_ptr_to_handle(raw_buf.as_mut_slice()[0].~&);
                rc_pix = (gdi.get_glyph_outline_w)(
                    mem_dc,
                    sample_cp,
                    win_font.ggo_gray8_bitmap(),
                    glyphmetrics_ptr_to_handle(gm.~&),
                    u32(raw_len),
                    raw_h,
                    mat2_ptr_to_handle(mat.^&),
                );
            }
            if rc_pix != win_font.gdi_error() {
                let unpacked = win_font.unpack_gdi_gray8_to_vec(
                    raw_buf.as_slice(),
                    gm.gm_black_box_x,
                    gm.gm_black_box_y,
                );
                var tmp_hist: [u8; 256] = [0u8; 256];
                let st = analyze_alpha_slice(unpacked.as_slice(), tmp_hist~);
                sample_w = gm.gm_black_box_x;
                sample_h = gm.gm_black_box_y;
                sample_nonzero = st.nonzero_px;
                sample_mid_aa = st.distinct_mid_levels;
                sample_ok = st.nonzero_px > 0;
            }
        }
    }

    // Strict Win32 GDI32 hygiene: restore stock font before DeleteObject
    trust {
        if orig_font != c_null() {
            let _ = (gdi.select_object)(mem_dc, orig_font);
        }
        let _ = (gdi.delete_object)(hf);
    }

    var line: Vec<u8> = Vec.new();
    push_bytes(line~, "  [");
    push_bytes(line~, group_tag);
    push_bytes(line~, "] requested=\"");
    push_bytes(line~, requested_name);
    push_bytes(line~, "\" realized=\"");
    if realized.len() > 0 {
        push_bytes(line~, realized.as_slice());
    } else {
        push_bytes(line~, "<empty>");
    }
    push_bytes(line~, "\" status=");
    if exact_match {
        push_bytes(line~, "INSTALLED");
    } else {
        push_bytes(line~, "MISSING(substituted)");
    }
    push_bytes(line~, " tm_ok=");
    push_i64(line~, i64(tm_ok));
    push_bytes(line~, " tm_h=");
    push_i64(line~, i64(tm.tm_height));
    push_bytes(line~, "(asc=");
    push_i64(line~, i64(tm.tm_ascent));
    push_bytes(line~, ",desc=");
    push_i64(line~, i64(tm.tm_descent));
    push_bytes(line~, ") en=");
    push_i64(line~, en_hits);
    push_bytes(line~, "/4 zh=");
    push_i64(line~, zh_hits);
    push_bytes(line~, "/6 sample=U+");
    push_hex_u32(line~, sample_cp, 4);
    push_bytes(line~, " box=");
    push_u64(line~, u64(sample_w));
    push_bytes(line~, "x");
    push_u64(line~, u64(sample_h));
    push_bytes(line~, " raw_bytes=");
    push_u64(line~, if raw_bytes == win_font.gdi_error() { 0u64 } else { u64(raw_bytes) });
    push_bytes(line~, " nonzero=");
    push_i64(line~, sample_nonzero);
    push_bytes(line~, " mid_aa=");
    push_i64(line~, sample_mid_aa);
    let _ = io.println(line.as_slice());

    return FaceProbeResult {
        installed_exact: exact_match,
        en_hits: en_hits,
        zh_hits: zh_hits,
        sample_ok: sample_ok,
        sample_w: sample_w,
        sample_h: sample_h,
        sample_mid_aa: sample_mid_aa,
    };
}

// ============================================================================
// Stage 3: Crisp 760x360 Live GDI32 Specimen Renderer
// ============================================================================

fn emit_band_card(
    dl: zui_2d.DrawList~,
    y_top: f64,
    band_h: f64,
    accent: zui_abi.LinearRgba,
) {
    let card_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(255u8, 255u8, 255u8));
    let card_border = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(203u8, 213u8, 225u8));
    let card_rect = zui_abi.RectF.new(14.0, y_top, 732.0, band_h);
    let radii = zui_abi.CornerRadiiF.all(6.0);
    dl.fill_rect(card_rect, radii, card_bg);
    dl.stroke_rect(card_rect, radii, 1.0, card_border);
    dl.fill_rect(zui_abi.RectF.new(14.0, y_top, 6.0, band_h), zui_abi.CornerRadiiF.zero(), accent);
}

fn layout_and_push_text(
    dl: zui_2d.DrawList~,
    fonts: zui_text.FontRegistry~,
    provider: zui_text.UnicodeProvider^,
    text: [u8]^,
    font_size: f64,
    origin_x: f64,
    origin_y: f64,
    max_width: f64,
    color: zui_abi.LinearRgba,
    doc_rev: u64,
) -> zui_text.ParagraphLayout {
    var st = zui_abi.TextStyle.default_body();
    st.font_size = font_size;
    st.line_height = font_size * 1.28;
    let lay = zui_text.layout_paragraph(text, doc_rev, st, max_width, zui_abi.TextDirection.Ltr, fonts, provider);
    if lay.glyphs.len() > 0 {
        dl.append_glyph_run(zui_abi.PointF.new(origin_x, origin_y), lay.glyphs.as_slice(), color);
    }
    return lay;
}

// ============================================================================
// Main Entrypoint
// ============================================================================

pub fn main() -> i32 {
    var out_ppm: Vec<u8> = Vec.new();
    push_bytes(out_ppm~, "win32_gdi_specimen.ppm");

    let argc = env.arg_count();
    var argi: i64 = 1;
    while argi < argc {
        env.arg(argi) match {
            Option.Some(a) => {
                if bytes_eq(a.as_slice(), "--out-ppm") && argi + 1 < argc {
                    argi += 1;
                    env.arg(argi) match {
                        Option.Some(v) => { out_ppm = v; }
                        Option.None() => {}
                    };
                }
            }
            Option.None() => {}
        };
        argi += 1;
    }

    let _ = io.println("=== ZUI Native Windows x64 GDI32 System Font Live Probe ===");

    // 0. Runtime Win32 GDI32 ABI layout verification on actual x86_64 Windows target
    if !win_font.verify_gdi32_abi_layouts() {
        let _ = io.println("FAIL: verify_gdi32_abi_layouts() returned false on Windows x64!");
        return 10;
    }
    let _ = io.println("abi_layouts: PASS (LOGFONTW=92B, POINT=8B, GLYPHMETRICS=20B, FIXED=4B, MAT2=16B, TEXTMETRICW=60B)");

    // 1. Direct per-face GDI32 inventory audit (chain + extra Windows CJK/system candidates)
    let gdi = gdi_fonts.native_win32_gdi32_table();
    var mem_dc: c_handle = c_null();
    trust {
        mem_dc = (gdi.create_compatible_dc)(c_null());
    }
    if mem_dc == c_null() {
        let _ = io.println("FAIL: CreateCompatibleDC(NULL) returned NULL!");
        return 11;
    }

    let _ = io.println("--- Direct Windows GDI32 Font Face Inventory (CreateFontIndirectW + GetTextFaceW + GetGlyphIndicesW + GGO_GRAY8_BITMAP) ---");
    let chain = win_font.win32_default_font_chain();
    var chain_installed: Vec<u8> = Vec.new();
    var chain_missing: Vec<u8> = Vec.new();
    var chain_en_installed: i64 = 0;
    var chain_zh_installed: i64 = 0;

    var ci: i64 = 0;
    while ci < chain.len() {
        let fam = chain.as_slice()[ci].family.as_slice();
        let res = probe_single_gdi_face(gdi, mem_dc, "chain", fam);
        if res.installed_exact {
            push_csv_item(chain_installed~, fam);
            if res.en_hits == 4 { chain_en_installed += 1; }
            if res.zh_hits == 6 { chain_zh_installed += 1; }
        } else {
            push_csv_item(chain_missing~, fam);
        }
        ci += 1;
    }

    // Extra diagnostic Windows system CJK / Unicode fonts (honest machine inventory)
    var extra_installed: Vec<u8> = Vec.new();
    var extra_missing: Vec<u8> = Vec.new();

    let r_yg_ui = probe_single_gdi_face(gdi, mem_dc, "extra", "Yu Gothic UI");
    if r_yg_ui.installed_exact { push_csv_item(extra_installed~, "Yu Gothic UI"); } else { push_csv_item(extra_missing~, "Yu Gothic UI"); }

    let r_yg = probe_single_gdi_face(gdi, mem_dc, "extra", "Yu Gothic");
    if r_yg.installed_exact { push_csv_item(extra_installed~, "Yu Gothic"); } else { push_csv_item(extra_missing~, "Yu Gothic"); }

    let r_msg = probe_single_gdi_face(gdi, mem_dc, "extra", "MS Gothic");
    if r_msg.installed_exact { push_csv_item(extra_installed~, "MS Gothic"); } else { push_csv_item(extra_missing~, "MS Gothic"); }

    let r_mg = probe_single_gdi_face(gdi, mem_dc, "extra", "Malgun Gothic");
    if r_mg.installed_exact { push_csv_item(extra_installed~, "Malgun Gothic"); } else { push_csv_item(extra_missing~, "Malgun Gothic"); }

    let r_jh = probe_single_gdi_face(gdi, mem_dc, "extra", "Microsoft JhengHei UI");
    if r_jh.installed_exact { push_csv_item(extra_installed~, "Microsoft JhengHei UI"); } else { push_csv_item(extra_missing~, "Microsoft JhengHei UI"); }

    let r_ni = probe_single_gdi_face(gdi, mem_dc, "extra", "Nirmala UI");
    if r_ni.installed_exact { push_csv_item(extra_installed~, "Nirmala UI"); } else { push_csv_item(extra_missing~, "Nirmala UI"); }

    trust {
        let _ = (gdi.delete_dc)(mem_dc);
    }

    var sum_ci: Vec<u8> = Vec.new();
    push_bytes(sum_ci~, "chain_installed_fonts: ");
    if chain_installed.len() > 0 { push_bytes(sum_ci~, chain_installed.as_slice()); } else { push_bytes(sum_ci~, "none"); }
    let _ = io.println(sum_ci.as_slice());

    var sum_cm: Vec<u8> = Vec.new();
    push_bytes(sum_cm~, "chain_missing_fonts: ");
    if chain_missing.len() > 0 { push_bytes(sum_cm~, chain_missing.as_slice()); } else { push_bytes(sum_cm~, "none"); }
    let _ = io.println(sum_cm.as_slice());

    var sum_ei: Vec<u8> = Vec.new();
    push_bytes(sum_ei~, "extra_installed_fonts: ");
    if extra_installed.len() > 0 { push_bytes(sum_ei~, extra_installed.as_slice()); } else { push_bytes(sum_ei~, "none"); }
    let _ = io.println(sum_ei.as_slice());

    var sum_em: Vec<u8> = Vec.new();
    push_bytes(sum_em~, "extra_missing_fonts: ");
    if extra_missing.len() > 0 { push_bytes(sum_em~, extra_missing.as_slice()); } else { push_bytes(sum_em~, "none"); }
    let _ = io.println(sum_em.as_slice());

    if chain_en_installed <= 0 {
        let _ = io.println("FAIL: No installed English font found in default Windows GDI32 font chain!");
        return 12;
    }
    if chain_zh_installed <= 0 {
        let _ = io.println("FAIL: No installed Simplified Chinese CJK font found in default Windows GDI32 font chain!");
        return 13;
    }

    // 2. Production `gdi_fonts.create_native_win32_gdi_font_registry()` end-to-end check
    let _ = io.println("--- Production create_native_win32_gdi_font_registry() Live Verification ---");
    var reg = gdi_fonts.create_native_win32_gdi_font_registry();
    if !reg.has_system_glyphs() || !reg.has_system_glyph_backend() {
        let _ = io.println("FAIL: create_native_win32_gdi_font_registry() did not activate system glyph backend!");
        return 20;
    }
    if reg.face_count() != chain.len() {
        let _ = io.println("FAIL: Unexpected registered system face count in Win32 GDI32 FontRegistry!");
        return 21;
    }

    // Verify real codepoint matching across English ('A','Z','1','0') & Chinese ('保','存','设','置','渲','染')
    let probe_cps: [u32; 10] = [
        0x0041u32, 0x005Au32, 0x0031u32, 0x0030u32,
        0x4FDDu32, 0x5B58u32, 0x8BBEu32, 0x7F6Eu32, 0x6E32u32, 0x67D3u32,
    ];
    var probe_faces: Vec<zui_abi.FontFaceId> = Vec.new();
    var pi: i64 = 0;
    while pi < 10 {
        let cp = probe_cps[pi];
        let fid_opt = reg.resolve_font_for_codepoint(cp, 400u16, false);
        let fid = fid_opt match {
            Option.Some(f) => f,
            Option.None() => zui_abi.FontFaceId.invalid(),
        };
        if !fid.is_valid() {
            let _ = io.println("FAIL: resolve_font_for_codepoint returned invalid FontFaceId!");
            return 22;
        }
        let gid = reg.glyph_index_for_codepoint(fid, cp);
        if gid == 0u32 {
            let _ = io.println("FAIL: Resolved font reported glyph_index == 0 (missing glyph / .notdef)!");
            return 23;
        }
        probe_faces.push(fid);
        pi += 1;
    }

    let f_en_a = probe_faces.as_slice()[0];
    let f_zh_bao = probe_faces.as_slice()[4];
    let en_face_name = reg.face_family_name(f_en_a);
    let zh_face_name = reg.face_family_name(f_zh_bao);

    var match_line: Vec<u8> = Vec.new();
    push_bytes(match_line~, "registry_face_hits: en('A','Z','1','0')=\"");
    push_bytes(match_line~, en_face_name.as_slice());
    push_bytes(match_line~, "\" zh('保','存','设','置','渲','染')=\"");
    push_bytes(match_line~, zh_face_name.as_slice());
    push_bytes(match_line~, "\" distinct_en_zh_faces=");
    push_bytes(match_line~, if !f_en_a.eq(f_zh_bao) { "true" } else { "false" });
    let _ = io.println(match_line.as_slice());

    // Rasterize all 10 English + Chinese probe glyphs at 16px (100%), 20px (125%), 24px (150%)
    var cache = zui_text.GlyphRasterCache.new(4 * 1024 * 1024);
    var union_alpha_hist: [u8; 256] = [0u8; 256];
    let dpis: [f64; 3] = [16.0, 20.0, 24.0];

    var a_w: [i64; 3] = [0, 0, 0];
    var a_h: [i64; 3] = [0, 0, 0];
    var a_mid24: i64 = 0;
    var zh_w: [i64; 3] = [0, 0, 0];
    var zh_h: [i64; 3] = [0, 0, 0];
    var zh_mid24: i64 = 0;
    var total_masks_verified: i64 = 0;

    var di: i64 = 0;
    while di < 3 {
        let px_f = dpis[di];
        var gi: i64 = 0;
        while gi < 10 {
            let cp = probe_cps[gi];
            let fid = probe_faces.as_slice()[gi];
            let mask = cache.get_or_rasterize(reg~, fid, cp, cp, px_f);
            if mask.width <= 0 || mask.height <= 0 || mask.pixels.len() != mask.width * mask.height {
                let _ = io.println("FAIL: Empty or malformed GlyphMask returned from native Win32 GDI32 backend!");
                return 24;
            }
            let ms = analyze_alpha_slice(mask.pixels.as_slice(), union_alpha_hist~);
            if ms.nonzero_px <= 0 {
                let _ = io.println("FAIL: GlyphMask has 0 non-zero pixels!");
                return 25;
            }
            if gi == 0 {
                a_w[di] = mask.width;
                a_h[di] = mask.height;
                if di == 2 { a_mid24 = ms.distinct_mid_levels; }
            }
            if gi == 4 {
                zh_w[di] = mask.width;
                zh_h[di] = mask.height;
                if di == 2 { zh_mid24 = ms.distinct_mid_levels; }
            }
            total_masks_verified += 1;
            gi += 1;
        }
        di += 1;
    }

    let total_mid_aa_levels = count_mid_histogram_levels(union_alpha_hist^);

    // Repeat-frame O(1) cache hit check across all 10 glyphs at 24px
    let hits_before = cache.hit_count();
    let misses_before = cache.miss_count();
    var rgi: i64 = 0;
    while rgi < 10 {
        let _ = cache.get_or_rasterize(reg~, probe_faces.as_slice()[rgi], probe_cps[rgi], probe_cps[rgi], 24.0);
        rgi += 1;
    }
    let repeat_hits = cache.hit_count() - hits_before;
    let repeat_misses = cache.miss_count() - misses_before;

    var gline: Vec<u8> = Vec.new();
    push_bytes(gline~, "hidpi_glyph_boxes: 'A'=");
    push_i64(gline~, a_w[0]); push_bytes(gline~, "x"); push_i64(gline~, a_h[0]);
    push_bytes(gline~, " -> ");
    push_i64(gline~, a_w[1]); push_bytes(gline~, "x"); push_i64(gline~, a_h[1]);
    push_bytes(gline~, " -> ");
    push_i64(gline~, a_w[2]); push_bytes(gline~, "x"); push_i64(gline~, a_h[2]);
    push_bytes(gline~, " (mid_aa@24="); push_i64(gline~, a_mid24);
    push_bytes(gline~, ") | '保'=");
    push_i64(gline~, zh_w[0]); push_bytes(gline~, "x"); push_i64(gline~, zh_h[0]);
    push_bytes(gline~, " -> ");
    push_i64(gline~, zh_w[1]); push_bytes(gline~, "x"); push_i64(gline~, zh_h[1]);
    push_bytes(gline~, " -> ");
    push_i64(gline~, zh_w[2]); push_bytes(gline~, "x"); push_i64(gline~, zh_h[2]);
    push_bytes(gline~, " (mid_aa@24="); push_i64(gline~, zh_mid24);
    push_bytes(gline~, ") | union_mid_aa_levels="); push_i64(gline~, total_mid_aa_levels);
    push_bytes(gline~, " | cache_repeat_hits="); push_u64(gline~, repeat_hits);
    push_bytes(gline~, "/10");
    let _ = io.println(gline.as_slice());

    // Strict non-placeholder & HiDPI scaling assertions
    if !(a_h[0] < a_h[1] && a_h[1] < a_h[2] && a_w[0] <= a_w[1] && a_w[1] <= a_w[2] && a_w[0] < a_w[2]) {
        let _ = io.println("FAIL: English glyph 'A' did not scale monotonically across 16px < 20px < 24px!");
        return 26;
    }
    if !(zh_w[0] < zh_w[1] && zh_w[1] < zh_w[2] && zh_h[0] < zh_h[1] && zh_h[1] < zh_h[2]) {
        let _ = io.println("FAIL: Chinese glyph '保' did not scale monotonically across 16px < 20px < 24px!");
        return 27;
    }
    if total_mid_aa_levels < 10 || a_mid24 < 3 || zh_mid24 < 3 {
        let _ = io.println("FAIL: Insufficient antialiased grayscale levels (0 < alpha < 255); expected real GDI32 GGO_GRAY8_BITMAP!");
        return 28;
    }
    if repeat_hits != 10u64 || repeat_misses != 0u64 {
        let _ = io.println("FAIL: GlyphRasterCache did not hit 10/10 on repeat frame!");
        return 29;
    }

    // 3. Render crisp, readable 760x360 P6 PPM specimen across 100% (16px), 125% (20px), 150% (24px)
    let _ = io.println("--- Rendering 760x360 Real Windows GDI32 Specimen PPM ---");
    let provider = zui_text.UnicodeProvider.builtin();
    var dl = zui_2d.DrawList.new();

    let page_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(241u8, 245u8, 249u8));
    let hdr_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(15u8, 23u8, 42u8));
    let hdr_fg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(248u8, 250u8, 252u8));
    let ink_fg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(15u8, 23u8, 42u8));
    let muted_fg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(71u8, 85u8, 105u8));
    let accent_100 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(37u8, 99u8, 235u8));
    let accent_125 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(5u8, 150u8, 105u8));
    let accent_150 = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(124u8, 58u8, 237u8));

    // Header strip
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 760.0, 42.0), zui_abi.CornerRadiiF.zero(), hdr_bg);
    let _ = layout_and_push_text(
        dl~, reg~, provider^,
        "ZUI Native Windows x64 GDI32 System Font Specimen — Zero FreeType / Zero dlopen",
        14.0, 18.0, 11.0, 724.0, hdr_fg, 1u64,
    );

    // Band 1: 100% DPI (16px) — y = 52..136 (84px)
    emit_band_card(dl~, 52.0, 84.0, accent_100);
    let lay100 = layout_and_push_text(
        dl~, reg~, provider^,
        "100% DPI (16px): ZUI Windows Native GDI32 — 保存设置 / 渲染 120Hz",
        16.0, 30.0, 66.0, 706.0, ink_fg, 2u64,
    );
    let _ = layout_and_push_text(
        dl~, reg~, provider^,
        "Faces: Segoe UI + Microsoft YaHei UI / SimSun | GGO_GRAY8_BITMAP 65-level AA",
        13.0, 30.0, 66.0 + lay100.metrics.height + 10.0, 706.0, muted_fg, 3u64,
    );

    // Band 2: 125% DPI (20px) — y = 146..236 (90px)
    emit_band_card(dl~, 146.0, 90.0, accent_125);
    let lay125 = layout_and_push_text(
        dl~, reg~, provider^,
        "125% DPI (20px): ZUI Windows Native GDI32 — 保存设置 / 渲染 120Hz",
        20.0, 30.0, 160.0, 706.0, ink_fg, 4u64,
    );
    let _ = layout_and_push_text(
        dl~, reg~, provider^,
        "English + 中文混合排版实测 | Native gdi32.dll CreateFontIndirectW + GetGlyphOutlineW",
        13.0, 30.0, 160.0 + lay125.metrics.height + 10.0, 706.0, muted_fg, 5u64,
    );

    // Band 3: 150% DPI (24px) — y = 246..348 (102px)
    emit_band_card(dl~, 246.0, 102.0, accent_150);
    let lay150 = layout_and_push_text(
        dl~, reg~, provider^,
        "150% DPI (24px): ZUI Windows Native GDI32 — 保存设置 / 渲染 120Hz",
        24.0, 28.0, 258.0, 710.0, ink_fg, 6u64,
    );

    if lay100.missing_glyph_count != 0 || lay125.missing_glyph_count != 0 || lay150.missing_glyph_count != 0 {
        let _ = io.println("FAIL: One or more specimen bands reported missing_glyph_count != 0!");
        return 30;
    }

    // Prepare real GDI32 glyph masks for all placed glyphs in the DrawList
    let demands = zui_2d.collect_glyph_raster_demands(dl^, 1.0);
    let masks = zui_text.rasterize_glyph_demands(demands.as_slice(), reg~, cache~);
    dl.append_masks(masks.as_slice());

    var surf = zui_2d.SoftwareSurface.new(760, 360, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(page_bg);
    surf.rasterize(dl^);

    // Strict per-band rendered pixel verification
    let b1 = analyze_rendered_band(surf^, 26, 56, 740, 132);
    let b2 = analyze_rendered_band(surf^, 26, 150, 740, 232);
    let b3 = analyze_rendered_band(surf^, 26, 250, 740, 344);

    var bline: Vec<u8> = Vec.new();
    push_bytes(bline~, "specimen_bands: band100(ink=");
    push_i64(bline~, b1.ink_px); push_bytes(bline~, ",aa="); push_i64(bline~, b1.aa_mid_px); push_bytes(bline~, ",luma="); push_i64(bline~, b1.distinct_luma_levels);
    push_bytes(bline~, ") band125(ink=");
    push_i64(bline~, b2.ink_px); push_bytes(bline~, ",aa="); push_i64(bline~, b2.aa_mid_px); push_bytes(bline~, ",luma="); push_i64(bline~, b2.distinct_luma_levels);
    push_bytes(bline~, ") band150(ink=");
    push_i64(bline~, b3.ink_px); push_bytes(bline~, ",aa="); push_i64(bline~, b3.aa_mid_px); push_bytes(bline~, ",luma="); push_i64(bline~, b3.distinct_luma_levels);
    push_bytes(bline~, ")");
    let _ = io.println(bline.as_slice());

    if b1.ink_px < 200 || b2.ink_px < 200 || b3.ink_px < 200 {
        let _ = io.println("FAIL: Rendered PPM band has insufficient ink pixels!");
        return 31;
    }
    if b1.aa_mid_px < 50 || b2.aa_mid_px < 50 || b3.aa_mid_px < 50 {
        let _ = io.println("FAIL: Rendered PPM band has insufficient antialiased edge pixels!");
        return 32;
    }
    if b1.distinct_luma_levels < 8 || b2.distinct_luma_levels < 8 || b3.distinct_luma_levels < 8 {
        let _ = io.println("FAIL: Rendered PPM band lacks smooth multi-level grayscale antialiasing!");
        return 33;
    }

    let cksum = surf.checksum_u64();
    let ppm_bytes = surf.encode_ppm();
    surf.write_ppm(out_ppm.as_slice()) match {
        .ok(_) => {}
        .err(_) => {
            let _ = io.println("FAIL: Could not write PPM specimen file!");
            return 34;
        }
    };

    var pline: Vec<u8> = Vec.new();
    push_bytes(pline~, "specimen_ppm: path=\"");
    push_bytes(pline~, out_ppm.as_slice());
    push_bytes(pline~, "\" size=760x360 bytes=");
    push_i64(pline~, ppm_bytes.len());
    push_bytes(pline~, " prepared_masks=");
    push_i64(pline~, masks.len());
    push_bytes(pline~, " probe_masks=");
    push_i64(pline~, total_masks_verified);
    push_bytes(pline~, " checksum_fnv1a64=");
    push_hex_u64(pline~, cksum);
    let _ = io.println(pline.as_slice());

    let _ = io.println("ZUI_WIN32_GDI_FONT_PROBE_PASS");
    return 0;
}
