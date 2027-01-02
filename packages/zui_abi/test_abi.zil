import lib as zui_abi;
// Unit tests for zui_abi frozen cross-platform contracts (v0.6.2 + 4 GM rules).


pub fn test_fractional_dpi_adjacent_edge_snapping() -> i32 {
    // GM Rule #4: at 125% (1.25) and 150% (1.5) and 262.5% (2.625), adjacent logical boxes
    // [0, 33.3] and [33.3, 66.6] and [66.6, 100.0] must snap with ZERO hairline gap or overlap.
    let scales = [1.25, 1.5, 2.625];
    var i: i64 = 0;
    while i < 3 {
        let s = scales[i];
        let a = zui_abi.snap_rect_physical(zui_abi.RectF.new(0.0, 0.0, 33.3, 19.7), s);
        let b = zui_abi.snap_rect_physical(zui_abi.RectF.new(33.3, 0.0, 33.3, 19.7), s);
        let c = zui_abi.snap_rect_physical(zui_abi.RectF.new(66.6, 0.0, 33.4, 19.7), s);
        if a.right() != b.x { return 1; }
        if b.right() != c.x { return 2; }
        if a.h != b.h || b.h != c.h { return 3; }
        i += 1;
    }
    return 0;
}

pub fn test_linear_srgb_half_coverage_is_188() -> i32 {
    // v0.6.2 §5.4: white at 0.5 linear coverage over opaque black -> sRGB ~188.
    let white_half = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 0.5f32);
    let black = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32);
    let out = white_half.over(black).to_srgb8_straight();
    if out.r != 188u8 || out.g != 188u8 || out.b != 188u8 || out.a != 255u8 {
        return 1;
    }
    return 0;
}

pub fn test_oklch_gamut_and_contrast() -> i32 {
    let fg = zui_abi.Oklch.new(0.95, 0.02, 240.0, 1.0).to_linear_rgba();
    let bg = zui_abi.Oklch.new(0.20, 0.03, 250.0, 1.0).to_linear_rgba();
    let cr = zui_abi.contrast_ratio(fg, bg);
    if cr < 10.0 { return 1; }
    // Extreme chroma must still map cleanly into [0, 1] linear sRGB.
    let vivid = zui_abi.Oklch.new(0.65, 0.50, 145.0, 1.0).to_linear_rgba();
    if vivid.r < 0.0f32 || vivid.r > 1.0f32 || vivid.g < 0.0f32 || vivid.g > 1.0f32 || vivid.b < 0.0f32 || vivid.b > 1.0f32 {
        return 2;
    }
    return 0;
}

pub fn test_layout_env_single_occlusion_deduction() -> i32 {
    // v0.6.2 §4.5 exact scenario: H=800, bottom safe bar=34, docked keyboard=300 containing the 34.
    var env = zui_abi.LayoutEnv.desktop(400.0, 800.0, 2.0, 1u64);
    env.safe_insets = zui_abi.EdgeInsetsF.new(0.0, 0.0, 34.0, 0.0);
    env.occlusions.push(zui_abi.OcclusionRect {
        rect: zui_abi.RectF.new(0.0, 500.0, 400.0, 300.0),
        kind: zui_abi.OcclusionKind.DockedKeyboard,
    });
    let avail = env.available_content_rect();
    if avail.h != 500.0 { return 1; }

    // If host already shrank viewport to 500 and consumed the 34 bar, no double deduction occurs.
    let env2 = zui_abi.LayoutEnv.desktop(400.0, 500.0, 2.0, 2u64);
    let avail2 = env2.available_content_rect();
    if avail2.h != 500.0 { return 2; }
    return 0;
}

pub fn test_non_wrapping_generation_and_store_distinction() -> i32 {
    let s1 = zui_abi.SlotHandle.new(zui_abi.StoreTag.new(1u64, 1u64), 0u32, 1u64);
    let s2 = zui_abi.SlotHandle.new(zui_abi.StoreTag.new(2u64, 1u64), 0u32, 1u64);
    if s1.eq(s2) { return 1; }
    let exhausted = zui_abi.next_gen(zui_abi.gen_max());
    exhausted match {
        Option.None() => {}
        Option.Some(_) => { return 2; }
    };
    return 0;
}

pub fn test_font_family_and_text_style_helpers() -> i32 {
    if zui_abi.font_family_tag(zui_abi.FontFamily.Ui) != 0u8 { return 1; }
    if zui_abi.font_family_tag(zui_abi.FontFamily.Mono) != 1u8 { return 2; }
    if !zui_abi.font_family_eq(zui_abi.FontFamily.Ui, zui_abi.FontFamily.Ui) { return 3; }
    if !zui_abi.font_family_eq(zui_abi.FontFamily.Mono, zui_abi.FontFamily.Mono) { return 4; }
    if zui_abi.font_family_eq(zui_abi.FontFamily.Ui, zui_abi.FontFamily.Mono) { return 5; }

    // Default body style MUST use FontFamily.Ui for 100% backward compatibility.
    let body = zui_abi.TextStyle.default_body();
    if !zui_abi.font_family_eq(body.font_family, zui_abi.FontFamily.Ui) { return 6; }

    // Builder helper preserves all other fields and switches family cleanly.
    let mono_body = body.with_font_family(zui_abi.FontFamily.Mono);
    if !zui_abi.font_family_eq(mono_body.font_family, zui_abi.FontFamily.Mono) { return 7; }
    if mono_body.font_size != body.font_size || mono_body.line_height != body.line_height || mono_body.weight != body.weight {
        return 8;
    }

    // Convenience constructor TextStyle.mono(size_px)
    let code13 = zui_abi.TextStyle.mono(13.0f32);
    if !zui_abi.font_family_eq(code13.font_family, zui_abi.FontFamily.Mono) { return 9; }
    if zui_abi.f64_abs(code13.font_size - 13.0) > 0.001 { return 10; }
    if code13.line_height <= code13.font_size { return 11; }

    let back_ui = code13.with_font_family(zui_abi.FontFamily.Ui);
    if !zui_abi.font_family_eq(back_ui.font_family, zui_abi.FontFamily.Ui) { return 12; }
    return 0;
}

