import lib as zui_style;
import zui_abi;

fn approx_eq(a: f64, b: f64, eps: f64) -> bool {
    return zui_abi.f64_abs(a - b) <= eps;
}

pub fn test_theme_oklch_ramps_and_wcag_contrast() -> i32 {
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let hc_dark = zui_style.Theme.high_contrast_dark();
    let hc_light = zui_style.Theme.high_contrast_light();

    // WCAG 2.x AA contrast >= 4.5 for primary ink on Back and Fore
    if !dark.verify_wcag_aa() { return 1; }
    if !light.verify_wcag_aa() { return 2; }
    if !hc_dark.verify_wcag_aa() { return 3; }
    if !hc_light.verify_wcag_aa() { return 4; }
    if hc_dark.ink_on_back_contrast() < 10.0 { return 5; }
    if hc_light.ink_on_back_contrast() < 10.0 { return 6; }

    // Perceptual OKLCH shades 500 (default), 600 (hover), 700 (active) must be distinct and in-gamut
    let m500 = dark.main.default_shade();
    let m600 = dark.main.hover_shade();
    let m700 = dark.main.active_shade();
    if zui_style.linear_rgba_approx_eq(m500, m600, 0.005) { return 7; }
    if zui_style.linear_rgba_approx_eq(m600, m700, 0.005) { return 8; }
    if m500.r < 0.0f32 || m500.r > 1.0f32 || m500.g < 0.0f32 || m500.g > 1.0f32 || m500.b < 0.0f32 || m500.b > 1.0f32 {
        return 9;
    }

    // Pluggable custom OKLCH shade generator
    let custom_ramp = zui_style.generate_oklch_ramp_custom(
        zui_abi.Oklch.new(0.60, 0.15, 200.0, 1.0),
        true,
        (seed: zui_abi.Oklch, idx: i32, _dark: bool) => {
            let l = zui_abi.f64_clamp(0.90 - f64(idx) * 0.09, 0.08, 0.96);
            return zui_abi.Oklch.new(l, seed.c, seed.h_deg, 1.0);
        },
    );
    if custom_ramp.shade(100u16).luminance() <= custom_ramp.shade(900u16).luminance() {
        return 10;
    }

    // ThemeRegistry custom registration, revision tracking, and Forced HighContrast policy
    var reg = zui_style.ThemeRegistry.new();
    let rev0 = reg.active_rev();
    var ocean = zui_style.Theme.dark();
    ocean.main = zui_style.generate_oklch_ramp(zui_abi.Oklch.new(0.62, 0.18, 210.0, 1.0), true);
    let ocean_id = reg.register_theme("ocean", ocean);
    if !reg.set_active_by_id(ocean_id) { return 11; }
    if reg.active_rev() <= rev0 { return 12; }
    let rev1 = reg.active_rev();

    reg.set_high_contrast(zui_abi.HighContrast.Forced);
    if reg.active_rev() <= rev1 { return 13; }
    let eff = reg.effective_theme(zui_abi.HighContrast.Standard);
    if !zui_style.high_contrast_is_forced(eff.high_contrast) { return 14; }
    if eff.ink_on_back_contrast() < 10.0 { return 15; }

    return 0;
}

pub fn test_zss_rem_scaling_16_vs_20() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st = zui_style.StyleState.normal(true, false);

    // At root_font_px = 16.0: p-16 -> 16.0, w-16 -> 16.0, gap-8 -> 8.0, fs-16 -> 16.0
    let r16 = reg.resolve_tokens("p-16 gap-8 w-16 h-32 fs-16 lh-24 r-8 bw-1", theme^, 16.0, st, empty_ov^);
    if !approx_eq(r16.padding.top, 16.0, 0.001) { return 1; }
    if !approx_eq(r16.padding.left, 16.0, 0.001) { return 2; }
    if !approx_eq(r16.gap, 8.0, 0.001) { return 3; }
    if !approx_eq(r16.width, 16.0, 0.001) { return 4; }
    if !approx_eq(r16.height, 32.0, 0.001) { return 5; }
    if !approx_eq(r16.font_size, 16.0, 0.001) { return 6; }
    if !approx_eq(r16.line_height, 24.0, 0.001) { return 7; }
    if !approx_eq(r16.border_width, 1.0, 0.001) { return 8; }

    // At root_font_px = 20.0: p-16 -> 20.0, w-16 -> 20.0, gap-8 -> 10.0, fs-16 -> 20.0
    let r20 = reg.resolve_tokens("p-16 gap-8 w-16 h-32 fs-16 lh-24 r-8 bw-1", theme^, 20.0, st, empty_ov^);
    if !approx_eq(r20.padding.top, 20.0, 0.001) { return 9; }
    if !approx_eq(r20.padding.right, 20.0, 0.001) { return 10; }
    if !approx_eq(r20.gap, 10.0, 0.001) { return 11; }
    if !approx_eq(r20.width, 20.0, 0.001) { return 12; }
    if !approx_eq(r20.height, 40.0, 0.001) { return 13; }
    if !approx_eq(r20.font_size, 20.0, 0.001) { return 14; }
    if !approx_eq(r20.line_height, 30.0, 0.001) { return 15; }

    // Shorthand expansion (§4.1): `Act px-16` overrides only left/right padding; vertical stays py-8 from Act.
    let btn = reg.resolve_tokens("Act px-16", theme^, 16.0, st, empty_ov^);
    if !approx_eq(btn.padding.left, 16.0, 0.001) || !approx_eq(btn.padding.right, 16.0, 0.001) { return 16; }
    if !approx_eq(btn.padding.top, 8.0, 0.001) || !approx_eq(btn.padding.bottom, 8.0, 0.001) { return 17; }

    return 0;
}

pub fn test_zss_intent_first_tone_vs_explicit_bg() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();

    // 1. `Act tone-err`: switches local tone to Err while keeping recipe hover/active shade progression!
    var st_idle = zui_style.StyleState.normal(true, false);
    var st_hov = zui_style.StyleState.normal(true, false);
    st_hov.hovered = true;
    var st_act = zui_style.StyleState.normal(true, false);
    st_act.hovered = true;
    st_act.active = true;

    let tone_idle = reg.resolve_tokens("Act tone-err", theme^, 16.0, st_idle, empty_ov^);
    let tone_hov = reg.resolve_tokens("Act tone-err", theme^, 16.0, st_hov, empty_ov^);
    let tone_act = reg.resolve_tokens("Act tone-err", theme^, 16.0, st_act, empty_ov^);

    if !zui_style.linear_rgba_approx_eq(tone_idle.bg_color, theme.err.default_shade(), 0.001) { return 1; }
    if !zui_style.linear_rgba_approx_eq(tone_hov.bg_color, theme.err.hover_shade(), 0.001) { return 2; }
    if !zui_style.linear_rgba_approx_eq(tone_act.bg_color, theme.err.active_shade(), 0.001) { return 3; }

    // Local tone MUST NOT leak globally to another button using plain `Act`.
    let sibling = reg.resolve_tokens("Act", theme^, 16.0, st_idle, empty_ov^);
    if !zui_style.linear_rgba_approx_eq(sibling.bg_color, theme.main.default_shade(), 0.001) { return 4; }

    // 2. `Act bg-err`: caller explicit `bg-err` overrides recipe `bg-tone` AND MUST NOT be overridden
    // by recipe `hov:bg-tone-600` (would otherwise turn blue Main-600 on hover!).
    let fixed_idle = reg.resolve_tokens("Act bg-err", theme^, 16.0, st_idle, empty_ov^);
    let fixed_hov = reg.resolve_tokens("Act bg-err", theme^, 16.0, st_hov, empty_ov^);
    let fixed_act = reg.resolve_tokens("Act bg-err", theme^, 16.0, st_act, empty_ov^);

    if !zui_style.linear_rgba_approx_eq(fixed_idle.bg_color, theme.err.default_shade(), 0.001) { return 5; }
    if !zui_style.linear_rgba_approx_eq(fixed_hov.bg_color, theme.err.default_shade(), 0.001) { return 6; }
    if !zui_style.linear_rgba_approx_eq(fixed_act.bg_color, theme.err.default_shade(), 0.001) { return 7; }

    // 3. Caller interactive `hov:bg-err-600` beats caller base `bg-err`!
    let caller_hov = reg.resolve_tokens("Act bg-err hov:bg-err-600", theme^, 16.0, st_hov, empty_ov^);
    if !zui_style.linear_rgba_approx_eq(caller_hov.bg_color, theme.err.hover_shade(), 0.001) { return 8; }

    return 0;
}

pub fn test_zss_disabled_protection_and_clear_exact_spec_scenario() -> i32 {
    // Exact v0.6.2 §4.2 scenario:
    // Delete button shows temporary dynamic orange on hover, then becomes disabled.
    // Recipe specifies disabled gray (`dis:bg-mut dis:op-50`) -> immediately shows gray (orange protected out).
    // While disabled: clear orange, switch theme Dark -> Light -> shows Light's disabled gray.
    // Re-enable while hovered -> resolves against pointer state & Light theme (Err-600).
    var reg = zui_style.StyleRegistry.new();
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let orange = zui_abi.Oklch.new(0.72, 0.19, 55.0, 1.0).to_linear_rgba();

    var ov = zui_style.DynamicOverrides.new();
    ov.set_color(zui_style.StyleProp.BgColor, orange, zui_style.DynamicVariant.Normal);

    // Step 1: Enabled + Hovered + dynamic orange -> displays orange.
    var st = zui_style.StyleState.normal(true, false);
    st.hovered = true;
    let r1 = reg.resolve_tokens("Act tone-err", dark^, 16.0, st, ov^);
    if !zui_style.linear_rgba_approx_eq(r1.bg_color, orange, 0.001) { return 1; }

    // Step 2: Disabled (still hovered, dynamic orange still active!) -> `dis:bg-mut` protects BgColor!
    st.disabled = true;
    let r2 = reg.resolve_tokens("Act tone-err", dark^, 16.0, st, ov^);
    if !zui_style.linear_rgba_approx_eq(r2.bg_color, dark.muted.default_shade(), 0.001) { return 2; }
    if !approx_eq(r2.opacity, 0.5, 0.001) { return 3; }

    // Step 3: Caller `dis:bg-line` overrides recipe `dis:bg-mut` and still protects against normal orange.
    let r3 = reg.resolve_tokens("Act tone-err dis:bg-line", dark^, 16.0, st, ov^);
    if !zui_style.linear_rgba_approx_eq(r3.bg_color, dark.line.default_shade(), 0.001) { return 4; }

    // Step 4: While disabled, clear normal orange and switch theme Dark -> Light -> shows Light's dis:bg-mut.
    ov.clear(zui_style.StyleProp.BgColor);
    st.dark = false;
    let r4 = reg.resolve_tokens("Act tone-err", light^, 16.0, st, ov^);
    if !zui_style.linear_rgba_approx_eq(r4.bg_color, light.muted.default_shade(), 0.001) { return 5; }
    if zui_style.linear_rgba_approx_eq(r4.bg_color, dark.muted.default_shade(), 0.01) { return 6; }

    // Step 5: Re-enable while still hovered under Light theme -> shows Light's Err-600 (hover shade).
    st.disabled = false;
    let r5 = reg.resolve_tokens("Act tone-err", light^, 16.0, st, ov^);
    if !zui_style.linear_rgba_approx_eq(r5.bg_color, light.err.hover_shade(), 0.001) { return 7; }
    if !approx_eq(r5.opacity, 1.0, 0.001) { return 8; }

    // Step 6: Explicit DynamicVariant.Disabled CAN override disabled background when requested (§4.2).
    var ov_dis = zui_style.DynamicOverrides.new();
    ov_dis.set_color(zui_style.StyleProp.BgColor, orange, zui_style.DynamicVariant.Disabled);
    st.disabled = true;
    let r6 = reg.resolve_tokens("Act tone-err", light^, 16.0, st, ov_dis^);
    if !zui_style.linear_rgba_approx_eq(r6.bg_color, orange, 0.001) { return 9; }

    return 0;
}

pub fn test_zss_recipes_cache_and_invalidation() -> i32 {
    var reg = zui_style.StyleRegistry.with_cache_capacity(2);
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st = zui_style.StyleState.normal(true, false);

    // Non-recursive recipe enforcement (§4.1): self-recursion and nested recipes must be rejected!
    let v_before = reg.version();
    if reg.define_recipe("BadSelf", "p-8 BadSelf") { return 1; }
    if reg.define_recipe("BadNest", "p-8 Act") { return 2; }
    if reg.version() != v_before { return 3; }

    // Valid custom rule registration
    if !reg.add_rule("card-pad", "px-16 py-12") { return 4; }
    if reg.version() != v_before + 1u64 { return 5; }
    let r_cr = reg.resolve_tokens("card-pad", theme^, 16.0, st, empty_ov^);
    if !approx_eq(r_cr.padding.left, 16.0, 0.001) || !approx_eq(r_cr.padding.top, 12.0, 0.001) { return 6; }

    // Bounded parse cache hits, misses, and capacity cap (cap = 2)
    let _ = reg.parse_cached_index("p-8 bg-back");
    let _ = reg.parse_cached_index("p-8 bg-back");
    if reg.cache_hits() < 1u64 { return 7; }
    let _ = reg.parse_cached_index("p-16 bg-fore");
    let _ = reg.parse_cached_index("p-24 bg-main");
    if reg.cache_len() > 2 { return 8; }

    // Invalidation classification (§4.4): color-only -> PaintOnly, padding -> Layout, both -> Full
    let a = reg.resolve_tokens("p-8 bg-back", theme^, 16.0, st, empty_ov^);
    let b = reg.resolve_tokens("p-8 bg-fore", theme^, 16.0, st, empty_ov^);
    let c = reg.resolve_tokens("p-16 bg-back", theme^, 16.0, st, empty_ov^);
    let d = reg.resolve_tokens("p-16 bg-fore", theme^, 16.0, st, empty_ov^);

    zui_style.diff_resolved_style(a^, a^) match {
        zui_style.InvalidationScope.None => {}
        _ => { return 9; }
    };
    zui_style.diff_resolved_style(a^, b^) match {
        zui_style.InvalidationScope.PaintOnly => {}
        _ => { return 10; }
    };
    zui_style.diff_resolved_style(a^, c^) match {
        zui_style.InvalidationScope.Layout => {}
        _ => { return 11; }
    };
    zui_style.diff_resolved_style(a^, d^) match {
        zui_style.InvalidationScope.Full => {}
        _ => { return 12; }
    };

    return 0;
}

pub fn test_layout_flex_row_min_max_clamping_and_shrink() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st = zui_style.StyleState.normal(true, false);
    let env = zui_abi.LayoutEnv.desktop(400.0, 100.0, 1.0, 1u64);

    // Row width=400, gap=10 -> 3 items => total_gap=20, avail=380.
    // Item 0: fixed w-80 -> 80
    // Item 1: flex-1 max-w-100 -> would take 150, clamps to 100
    // Item 2: flex-1 -> redistributed remainder = 380 - 80 - 100 = 200!
    var tree = zui_style.LayoutTree.new();
    let row_st = reg.resolve_tokens("row gap-10 items-stretch", theme^, 16.0, st, empty_ov^);
    let c0_st = reg.resolve_tokens("w-80", theme^, 16.0, st, empty_ov^);
    let c1_st = reg.resolve_tokens("flex-1 max-w-100", theme^, 16.0, st, empty_ov^);
    let c2_st = reg.resolve_tokens("flex-1", theme^, 16.0, st, empty_ov^);

    let root = tree.add_node(zui_style.LayoutKind.Row, row_st);
    let n0 = tree.add_leaf(c0_st, zui_abi.SizeF.new(80.0, 20.0), 16.0);
    let n1 = tree.add_leaf(c1_st, zui_abi.SizeF.new(40.0, 20.0), 16.0);
    let n2 = tree.add_leaf(c2_st, zui_abi.SizeF.new(40.0, 20.0), 16.0);
    tree.append_child(root, n0);
    tree.append_child(root, n1);
    tree.append_child(root, n2);

    let _ = zui_style.layout_tree(tree~, root, env^);
    let r0 = tree.result_of(n0).rect;
    let r1 = tree.result_of(n1).rect;
    let r2 = tree.result_of(n2).rect;

    if !approx_eq(r0.x, 0.0, 0.01) || !approx_eq(r0.w, 80.0, 0.01) { return 1; }
    if !approx_eq(r1.x, 90.0, 0.01) || !approx_eq(r1.w, 100.0, 0.01) { return 2; }
    if !approx_eq(r2.x, 200.0, 0.01) || !approx_eq(r2.w, 200.0, 0.01) { return 3; }
    if !approx_eq(r2.h, 100.0, 0.01) { return 4; }

    // Negative slack: Row width=200, child A w-150 shrink-0, child B w-150 shrink-1 min-w-40 ->
    // A stays 150, B shrinks to 50!
    var tree2 = zui_style.LayoutTree.new();
    let env2 = zui_abi.LayoutEnv.desktop(200.0, 60.0, 1.0, 2u64);
    let r_st2 = reg.resolve_tokens("row", theme^, 16.0, st, empty_ov^);
    let a_st = reg.resolve_tokens("w-150 shrink-0", theme^, 16.0, st, empty_ov^);
    let b_st = reg.resolve_tokens("w-150 min-w-40", theme^, 16.0, st, empty_ov^);
    let root2 = tree2.add_node(zui_style.LayoutKind.Row, r_st2);
    let na = tree2.add_leaf(a_st, zui_abi.SizeF.new(150.0, 20.0), 16.0);
    let nb = tree2.add_leaf(b_st, zui_abi.SizeF.new(150.0, 20.0), 16.0);
    tree2.append_child(root2, na);
    tree2.append_child(root2, nb);
    let _ = zui_style.layout_tree(tree2~, root2, env2^);
    if !approx_eq(tree2.result_of(na).rect.w, 150.0, 0.01) { return 5; }
    if !approx_eq(tree2.result_of(nb).rect.w, 50.0, 0.01) { return 6; }

    return 0;
}

pub fn test_layout_unbounded_axis_guard() -> i32 {
    // §4.3: Under an unbounded main axis, `flex-1` and `w-full` MUST NOT expand to infinity!
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st = zui_style.StyleState.normal(true, false);
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);

    var tree = zui_style.LayoutTree.new();
    let row_st = reg.resolve_tokens("row gap-10", theme^, 16.0, st, empty_ov^);
    let flex_st = reg.resolve_tokens("flex-1", theme^, 16.0, st, empty_ov^);
    let full_st = reg.resolve_tokens("w-full", theme^, 16.0, st, empty_ov^);

    let root = tree.add_node(zui_style.LayoutKind.Row, row_st);
    let n0 = tree.add_leaf(flex_st, zui_abi.SizeF.new(120.0, 30.0), 20.0);
    let n1 = tree.add_leaf(full_st, zui_abi.SizeF.new(80.0, 30.0), 20.0);
    tree.append_child(root, n0);
    tree.append_child(root, n1);

    let res = zui_style.layout_node_with_constraints(
        tree~,
        root,
        zui_style.Constraints.unbounded_width(0.0, 200.0),
        env^,
    );
    // Expected finite intrinsic width = 120 + 10 + 80 = 210.0 (never huge/infinite)
    if !approx_eq(res.rect.w, 210.0, 0.01) { return 1; }
    if !approx_eq(tree.result_of(n0).rect.w, 120.0, 0.01) { return 2; }
    if !approx_eq(tree.result_of(n1).rect.w, 80.0, 0.01) { return 3; }

    return 0;
}

pub fn test_layout_split_pane_exact_600_drag_and_clamp() -> i32 {
    // Exact v0.6.2 §4.3: net width 600, ratio 0.5, drag +60 -> 360 & 240
    var cfg = zui_style.SplitConfig.horizontal(0.5);
    cfg.drag_delta = 60.0;
    let p1 = zui_style.compute_split_panes(600.0, cfg);
    if !approx_eq(p1.first_extent, 360.0, 0.001) { return 1; }
    if !approx_eq(p1.second_extent, 240.0, 0.001) { return 2; }

    // Clamp by first_max = 320 -> 320 & 280
    cfg.has_first_max = true;
    cfg.first_max = 320.0;
    let p2 = zui_style.compute_split_panes(600.0, cfg);
    if !approx_eq(p2.first_extent, 320.0, 0.001) { return 3; }
    if !approx_eq(p2.second_extent, 280.0, 0.001) { return 4; }

    // Clamp by second_min = 260 (with first_max disabled) -> 340 & 260
    cfg.has_first_max = false;
    cfg.second_min = 260.0;
    let p3 = zui_style.compute_split_panes(600.0, cfg);
    if !approx_eq(p3.first_extent, 340.0, 0.001) { return 5; }
    if !approx_eq(p3.second_extent, 260.0, 0.001) { return 6; }

    // Full LayoutTree Split node with 4px divider in 604px container -> net 600 -> 360 | 4 | 240
    var tree = zui_style.LayoutTree.new();
    let theme = zui_style.Theme.dark();
    let def = zui_style.ResolvedStyle.defaults(theme^, 16.0);
    var tree_cfg = zui_style.SplitConfig.horizontal(0.5);
    tree_cfg.drag_delta = 60.0;
    tree_cfg.divider_thickness = 4.0;
    let sp = tree.add_split(def, tree_cfg);
    let left = tree.add_leaf(def, zui_abi.SizeF.zero(), 0.0);
    let right = tree.add_leaf(def, zui_abi.SizeF.zero(), 0.0);
    tree.append_child(sp, left);
    tree.append_child(sp, right);

    let env = zui_abi.LayoutEnv.desktop(604.0, 400.0, 1.0, 1u64);
    let _ = zui_style.layout_tree(tree~, sp, env^);
    let rl = tree.result_of(left).rect;
    let rr = tree.result_of(right).rect;
    if !approx_eq(rl.w, 360.0, 0.001) || !approx_eq(rl.x, 0.0, 0.001) { return 7; }
    if !approx_eq(rr.w, 240.0, 0.001) || !approx_eq(rr.x, 364.0, 0.001) { return 8; }

    return 0;
}

pub fn test_layout_occlusion_and_high_precision_scroll() -> i32 {
    // §4.5 single-deduction occlusion integration: H=800, safe_bottom=34, docked kbd=300 -> avail H=500.
    var env = zui_abi.LayoutEnv.desktop(400.0, 800.0, 2.0, 7u64);
    env.safe_insets = zui_abi.EdgeInsetsF.new(0.0, 0.0, 34.0, 0.0);
    env.occlusions.push(zui_abi.OcclusionRect {
        rect: zui_abi.RectF.new(0.0, 500.0, 400.0, 300.0),
        kind: zui_abi.OcclusionKind.DockedKeyboard,
    });

    var tree = zui_style.LayoutTree.new();
    let theme = zui_style.Theme.dark();
    let def = zui_style.ResolvedStyle.defaults(theme^, 16.0);
    let root = tree.add_leaf(def, zui_abi.SizeF.zero(), 0.0);
    let res = zui_style.layout_tree(tree~, root, env^);
    if !approx_eq(res.rect.h, 500.0, 0.001) { return 1; }
    if res.env_rev != 7u64 { return 2; }
    if !env.is_rect_occluded(zui_abi.RectF.new(20.0, 520.0, 2.0, 20.0)) { return 3; }
    if env.is_rect_occluded(zui_abi.RectF.new(20.0, 420.0, 2.0, 20.0)) { return 4; }

    // §4.3 High-precision f64 scroll offset subtraction before GPU f32 cast:
    // At scroll_y = 10_000_000.0, item at 10_000_123.5 must map to exact 123.5f32!
    var scroll = zui_style.ScrollState.zero();
    scroll.scroll_y = 10000000.0;
    let gpu_pt = scroll.content_to_gpu_xy(12.25, 10000123.5);
    if !approx_eq(f64(gpu_pt.x), 12.25, 0.0001) { return 5; }
    if !approx_eq(f64(gpu_pt.y), 123.5, 0.0001) { return 6; }

    return 0;
}

pub fn test_layout_viewport_demand_two_pass_and_convergence() -> i32 {
    let theme = zui_style.Theme.dark();
    let def = zui_style.ResolvedStyle.defaults(theme^, 16.0);
    let env = zui_abi.LayoutEnv.desktop(400.0, 360.0, 1.0, 3u64);

    // VirtualList: 1000 items, item_h=32, sticky_header=40 -> body_h = 320 (10 visible rows).
    // scroll_y = 320 -> required visible range is [10, 20), prefetch [8, 22). Initially materialized [0, 0).
    var tree = zui_style.LayoutTree.new();
    var vcfg = zui_style.VirtualListConfig.new(42u64, 1000, 32.0);
    vcfg.sticky_header_height = 40.0;
    vcfg.scroll_offset_y = 320.0;
    vcfg.prefetch_before = 64.0;
    vcfg.prefetch_after = 64.0;
    let vlist_id = tree.add_virtual_list(def, vcfg);

    // Case A: Projection callback fulfills the demand -> converges cleanly in 2 passes!
    var seen_req_start: i64 = -1;
    var seen_req_end: i64 = -1;
    let rep = zui_style.layout_tree_with_demands(
        tree~,
        vlist_id,
        env^,
        2,
        (t: zui_style.LayoutTree~, demands: [zui_style.ViewportDemand]^) => {
            if demands.len() == 0 { return false; }
            let d = demands[0];
            seen_req_start = d.required_start;
            seen_req_end = d.required_end;
            t.set_vlist_materialized(d.list_node_id, d.prefetch_start, d.prefetch_end);
            return true;
        },
    );
    if seen_req_start != 10 || seen_req_end != 20 { return 1; }
    if !rep.converged || rep.pass_count != 2 || rep.stopped_no_progress { return 2; }
    if rep.demands.len() != 0 { return 3; }

    // Case B: Already materialized -> converges immediately in 1 pass without invoking fulfill!
    var calls: i32 = 0;
    let rep_cached = zui_style.layout_tree_with_demands(
        tree~,
        vlist_id,
        env^,
        2,
        (_t: zui_style.LayoutTree~, _demands: [zui_style.ViewportDemand]^) => {
            calls += 1;
            return false;
        },
    );
    if !rep_cached.converged || rep_cached.pass_count != 1 || calls != 0 { return 4; }

    // Case C: Scroll to unmaterialized region and fulfill makes NO progress -> stops cleanly without spinning!
    tree.set_vlist_scroll(vlist_id, 3200.0);
    let rep_stall = zui_style.layout_tree_with_demands(
        tree~,
        vlist_id,
        env^,
        4,
        (_t: zui_style.LayoutTree~, _demands: [zui_style.ViewportDemand]^) => {
            return false;
        },
    );
    if rep_stall.converged || !rep_stall.stopped_no_progress || rep_stall.pass_count != 2 { return 5; }
    if rep_stall.demands.len() != 1 || !rep_stall.demands.as_slice()[0].has_gap() { return 6; }

    return 0;
}

pub fn test_popup_anchor_gm_rule_1_in_surface_fallbacks() -> i32 {
    // GM Rule #1: strictly parent-surface relative (ZERO screen global coordinates!).
    // Surface 800x600; anchor button at bottom-right corner (720, 560, 70, 30); popup 200x150.
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.5, 1u64);
    let anchor_rect = zui_abi.RectF.new(720.0, 560.0, 70.0, 30.0);
    let pop_size = zui_abi.SizeF.new(200.0, 150.0);

    // 1. Flip: flips Bottom -> Top (y = 560 - 4 - 150 = 406) and Start -> End (x = 790 - 200 = 590)
    var a_flip = zui_abi.PopupAnchor.below(anchor_rect);
    a_flip.fallback = zui_abi.PopupFallback.Flip;
    let r_flip = zui_style.resolve_popup_in_surface(a_flip, pop_size, env^);
    if !approx_eq(r_flip.x, 590.0, 0.01) || !approx_eq(r_flip.y, 406.0, 0.01) { return 1; }
    if r_flip.right() > 800.0 || r_flip.bottom() > 600.0 || r_flip.x < 0.0 || r_flip.y < 0.0 { return 2; }

    // 2. Slide: clamps strictly into [0, 800] x [0, 600] -> (600, 450, 200, 150)
    var a_slide = zui_abi.PopupAnchor.below(anchor_rect);
    a_slide.fallback = zui_abi.PopupFallback.Slide;
    let r_slide = zui_style.resolve_popup_in_surface(a_slide, pop_size, env^);
    if !approx_eq(r_slide.x, 600.0, 0.01) || !approx_eq(r_slide.y, 450.0, 0.01) { return 3; }
    if !approx_eq(r_slide.w, 200.0, 0.01) || !approx_eq(r_slide.h, 150.0, 0.01) { return 4; }

    // 3. Resize: shrinks to fit remaining space inside bounds (x=720 -> w=80; y=594 -> h=6)
    var a_resize = zui_abi.PopupAnchor.below(anchor_rect);
    a_resize.fallback = zui_abi.PopupFallback.Resize;
    let r_resize = zui_style.resolve_popup_in_surface(a_resize, pop_size, env^);
    if !approx_eq(r_resize.x, 720.0, 0.01) || !approx_eq(r_resize.w, 80.0, 0.01) { return 5; }
    if !approx_eq(r_resize.y, 594.0, 0.01) || !approx_eq(r_resize.h, 6.0, 0.01) { return 6; }

    // 4. FlipThenSlide: flips above anchor (y=406), fits strictly within surface bounds!
    var a_fts = zui_abi.PopupAnchor.below(anchor_rect);
    a_fts.fallback = zui_abi.PopupFallback.FlipThenSlide;
    let r_fts = zui_style.resolve_popup_in_surface(a_fts, pop_size, env^);
    if !approx_eq(r_fts.y, 406.0, 0.01) { return 7; }
    if r_fts.right() > 800.0 || r_fts.bottom() > 600.0 || r_fts.x < 0.0 || r_fts.y < 0.0 { return 8; }

    // 5. Occlusion-aware popup placement: docked keyboard reduces available height from 800 -> 500;
    // anchor at y=460 must flip ABOVE anchor instead of falling behind the keyboard!
    var env_kbd = zui_abi.LayoutEnv.desktop(400.0, 800.0, 2.0, 2u64);
    env_kbd.safe_insets = zui_abi.EdgeInsetsF.new(0.0, 0.0, 34.0, 0.0);
    env_kbd.occlusions.push(zui_abi.OcclusionRect {
        rect: zui_abi.RectF.new(0.0, 500.0, 400.0, 300.0),
        kind: zui_abi.OcclusionKind.DockedKeyboard,
    });
    let kbd_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(20.0, 460.0, 100.0, 30.0));
    let r_kbd = zui_style.resolve_popup_in_surface(kbd_anchor, zui_abi.SizeF.new(180.0, 120.0), env_kbd^);
    if r_kbd.bottom() > 500.0 { return 9; }
    if !approx_eq(r_kbd.y, 336.0, 0.01) { return 10; }

    return 0;
}

pub fn test_zss_dark_hc_focus_and_explicit_none() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let hc_dark = zui_style.Theme.high_contrast_dark();
    let empty_ov = zui_style.DynamicOverrides.new();

    // `Ctl` recipe: foc:bd-main activates on focus, bg-none produces explicit transparent alpha=0.
    var st_foc = zui_style.StyleState.normal(true, false);
    st_foc.focused = true;
    let ctl = reg.resolve_tokens("Ctl bg-none bold", dark^, 16.0, st_foc, empty_ov^);
    if !approx_eq(f64(ctl.bg_color.a), 0.0, 0.0001) { return 1; }
    if !zui_style.linear_rgba_approx_eq(ctl.border_color, dark.main.default_shade(), 0.001) { return 2; }
    if ctl.font_weight != 700u16 { return 3; }

    let ts = ctl.to_text_style();
    if ts.weight != 700u16 || !approx_eq(ts.font_size, 14.0, 0.01) { return 4; }

    // `dk:` and `hc:` qualifiers match theme/env flags cleanly.
    var st_light = zui_style.StyleState.normal(false, false);
    var st_dark = zui_style.StyleState.normal(true, false);
    var st_hc = zui_style.StyleState.normal(true, true);

    let r_l = reg.resolve_tokens("bg-back dk:bg-fore hc:bg-main", light^, 16.0, st_light, empty_ov^);
    let r_d = reg.resolve_tokens("bg-back dk:bg-fore hc:bg-main", dark^, 16.0, st_dark, empty_ov^);
    let r_h = reg.resolve_tokens("bg-back dk:bg-fore hc:bg-main", hc_dark^, 16.0, st_hc, empty_ov^);

    if !zui_style.linear_rgba_approx_eq(r_l.bg_color, light.back.default_shade(), 0.001) { return 5; }
    if !zui_style.linear_rgba_approx_eq(r_d.bg_color, dark.fore.default_shade(), 0.001) { return 6; }
    if !zui_style.linear_rgba_approx_eq(r_h.bg_color, hc_dark.main.default_shade(), 0.001) { return 7; }

    // `Panel` and `Event` recipes parse cleanly with zero unknown tokens.
    let p_pack = reg.parse_uncached("Panel Event clip scroll-y trunc");
    if p_pack.unknown_token_count != 0 { return 8; }

    return 0;
}

pub fn test_layout_col_text_wrap_stack_scroll_and_popup_tree() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st = zui_style.StyleState.normal(true, false);
    let env = zui_abi.LayoutEnv.desktop(300.0, 200.0, 1.0, 1u64);

    // 1. Col with justify-between + items-center
    var tree = zui_style.LayoutTree.new();
    let col_st = reg.resolve_tokens("col justify-between items-center p-10", theme^, 16.0, st, empty_ov^);
    let item_st = reg.resolve_tokens("w-100 h-30", theme^, 16.0, st, empty_ov^);
    let root = tree.add_node(zui_style.LayoutKind.Col, col_st);
    let top_item = tree.add_leaf(item_st, zui_abi.SizeF.new(100.0, 30.0), 20.0);
    let bot_item = tree.add_leaf(item_st, zui_abi.SizeF.new(100.0, 30.0), 20.0);
    tree.append_child(root, top_item);
    tree.append_child(root, bot_item);
    let _ = zui_style.layout_tree(tree~, root, env^);

    // Inner box is (10, 10, 280, 180): centered X = 10 + (280-100)/2 = 100; top Y = 10; bot Y = 10 + 180 - 30 = 160.
    let rt = tree.result_of(top_item).rect;
    let rb = tree.result_of(bot_item).rect;
    if !approx_eq(rt.x, 100.0, 0.01) || !approx_eq(rt.y, 10.0, 0.01) { return 1; }
    if !approx_eq(rb.x, 100.0, 0.01) || !approx_eq(rb.y, 160.0, 0.01) { return 2; }

    // 2. Text cross-axis width -> height wrap vs `trunc`
    var t_tree = zui_style.LayoutTree.new();
    let wrap_st = reg.resolve_tokens("lh-20", theme^, 16.0, st, empty_ov^);
    let trunc_st = reg.resolve_tokens("lh-20 trunc", theme^, 16.0, st, empty_ov^);
    let tw = t_tree.add_text(wrap_st, 250.0, 20.0, 16.0);
    let tt = t_tree.add_text(trunc_st, 250.0, 20.0, 16.0);
    let r_wrap = zui_style.layout_node_with_constraints(t_tree~, tw, zui_style.Constraints.loose(100.0, 500.0), env^);
    let r_trunc = zui_style.layout_node_with_constraints(t_tree~, tt, zui_style.Constraints.loose(100.0, 500.0), env^);
    // 250px wide text in 100px constraint wraps to ceil(250/100) = 3 lines -> height 60.0!
    if !approx_eq(r_wrap.rect.h, 60.0, 0.01) { return 3; }
    // Truncated text stays 1 line -> height 20.0 and marks overflow_x!
    if !approx_eq(r_trunc.rect.h, 20.0, 0.01) || !r_trunc.overflow_x { return 4; }

    // 3. ScrollViewport with scroll-y containing an unbounded-height Col with flex-1 children
    var s_tree = zui_style.LayoutTree.new();
    let sv_st = reg.resolve_tokens("scroll-y", theme^, 16.0, st, empty_ov^);
    let sc_col = reg.resolve_tokens("col gap-10", theme^, 16.0, st, empty_ov^);
    let sc_item = reg.resolve_tokens("flex-1", theme^, 16.0, st, empty_ov^);
    var sstate = zui_style.ScrollState.zero();
    sstate.scroll_y = 50.0;
    let sv = s_tree.add_scroll(sv_st, sstate);
    let scol = s_tree.add_node(zui_style.LayoutKind.Col, sc_col);
    let si0 = s_tree.add_leaf(sc_item, zui_abi.SizeF.new(100.0, 150.0), 20.0);
    let si1 = s_tree.add_leaf(sc_item, zui_abi.SizeF.new(100.0, 150.0), 20.0);
    s_tree.append_child(scol, si0);
    s_tree.append_child(scol, si1);
    s_tree.append_child(sv, scol);
    let r_sv = zui_style.layout_tree(s_tree~, sv, env^);
    // Content height = 150 + 10 + 150 = 310 > 200 viewport -> overflow_y = true, first item translated by -50!
    if !r_sv.overflow_y || !approx_eq(r_sv.content_size.h, 310.0, 0.01) { return 5; }
    if !approx_eq(s_tree.result_of(si0).rect.y, -50.0, 0.01) { return 6; }

    return 0;
}

pub fn test_muted_contrast_wcag_aa_dark_and_light() -> i32 {
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let hc_dark = zui_style.Theme.high_contrast_dark();
    let hc_light = zui_style.Theme.high_contrast_light();

    // Dark theme muted ink: >= 5.0 on back and >= 4.5 on fore (readable placeholder/secondary text).
    let dm_back = zui_abi.contrast_ratio(dark.muted.default_shade(), dark.back.default_shade());
    let dm_fore = zui_abi.contrast_ratio(dark.muted.default_shade(), dark.fore.default_shade());
    if dm_back < 5.0 { return 1; }
    if dm_fore < 4.5 { return 2; }
    if !approx_eq(dm_back, dark.muted_on_back_contrast(), 0.001) { return 3; }
    if !approx_eq(dm_fore, dark.muted_on_fore_contrast(), 0.001) { return 4; }

    // Light theme muted ink: >= 4.5 on both back and fore.
    let lm_back = zui_abi.contrast_ratio(light.muted.default_shade(), light.back.default_shade());
    let lm_fore = zui_abi.contrast_ratio(light.muted.default_shade(), light.fore.default_shade());
    if lm_back < 4.5 { return 5; }
    if lm_fore < 4.5 { return 6; }

    // High-contrast themes also pass >= 4.5 on back and fore.
    if hc_dark.muted_on_back_contrast() < 5.0 || hc_dark.muted_on_fore_contrast() < 4.5 { return 7; }
    if hc_light.muted_on_back_contrast() < 4.5 || hc_light.muted_on_fore_contrast() < 4.5 { return 8; }

    // Muted remains perceptually softer than primary ink in both themes.
    if zui_style.linear_rgba_approx_eq(dark.muted.default_shade(), dark.ink.default_shade(), 0.05) { return 9; }
    if zui_style.linear_rgba_approx_eq(light.muted.default_shade(), light.ink.default_shade(), 0.03) { return 10; }

    return 0;
}

pub fn test_button_and_tab_hierarchy_recipes() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st_idle = zui_style.StyleState.normal(true, false);
    var st_hov = zui_style.StyleState.normal(true, false);
    st_hov.hovered = true;
    let st_light = zui_style.StyleState.normal(false, false);

    // Zero unknown tokens on all four button/tab hierarchy recipes.
    if reg.parse_uncached("Act").unknown_token_count != 0 { return 1; }
    if reg.parse_uncached("Sec").unknown_token_count != 0 { return 2; }
    if reg.parse_uncached("TabAct").unknown_token_count != 0 { return 3; }
    if reg.parse_uncached("TabIdle").unknown_token_count != 0 { return 4; }

    let act = reg.resolve_tokens("Act", dark^, 16.0, st_idle, empty_ov^);
    let sec = reg.resolve_tokens("Sec", dark^, 16.0, st_idle, empty_ov^);
    let sec_hov = reg.resolve_tokens("Sec", dark^, 16.0, st_hov, empty_ov^);
    let tab_act = reg.resolve_tokens("TabAct", dark^, 16.0, st_idle, empty_ov^);
    let tab_idle = reg.resolve_tokens("TabIdle", dark^, 16.0, st_idle, empty_ov^);
    let tab_idle_hov = reg.resolve_tokens("TabIdle", dark^, 16.0, st_hov, empty_ov^);

    // Act = primary CTA bright blue fill + bright ink.
    if !zui_style.linear_rgba_approx_eq(act.bg_color, dark.main.default_shade(), 0.001) { return 5; }
    if !zui_style.linear_rgba_approx_eq(act.text_color, dark.ink.default_shade(), 0.001) { return 6; }

    // Act in light mode uses bright back (white) text on blue CTA for crisp contrast.
    let act_l = reg.resolve_tokens("Act", light^, 16.0, st_light, empty_ov^);
    if !zui_style.linear_rgba_approx_eq(act_l.bg_color, light.main.default_shade(), 0.001) { return 7; }
    if !zui_style.linear_rgba_approx_eq(act_l.text_color, light.back.default_shade(), 0.001) { return 8; }

    // Sec = subtle elevated surface (`fore`) + crisp 1px `line` border + `ink` text + `hov:bg-line`.
    if !zui_style.linear_rgba_approx_eq(sec.bg_color, dark.fore.default_shade(), 0.001) { return 9; }
    if !zui_style.linear_rgba_approx_eq(sec.border_color, dark.line.default_shade(), 0.001) { return 10; }
    if !approx_eq(sec.border_width, 1.0, 0.001) { return 11; }
    if !zui_style.linear_rgba_approx_eq(sec.text_color, dark.ink.default_shade(), 0.001) { return 12; }
    if !zui_style.linear_rgba_approx_eq(sec_hov.bg_color, dark.line.default_shade(), 0.001) { return 13; }
    if zui_style.linear_rgba_approx_eq(sec.bg_color, act.bg_color, 0.05) { return 14; }

    // TabAct = elevated surface (`fore`) + `ink` text + 2px `main` border.
    if !zui_style.linear_rgba_approx_eq(tab_act.bg_color, dark.fore.default_shade(), 0.001) { return 15; }
    if !zui_style.linear_rgba_approx_eq(tab_act.text_color, dark.ink.default_shade(), 0.001) { return 16; }
    if !zui_style.linear_rgba_approx_eq(tab_act.border_color, dark.main.default_shade(), 0.001) { return 17; }
    if !approx_eq(tab_act.border_width, 2.0, 0.001) { return 18; }

    // TabIdle = flat `back` fill + `muted` text + 1px `line` border + `hov:bg-fore`.
    if !zui_style.linear_rgba_approx_eq(tab_idle.bg_color, dark.back.default_shade(), 0.001) { return 19; }
    if !zui_style.linear_rgba_approx_eq(tab_idle.text_color, dark.muted.default_shade(), 0.001) { return 20; }
    if !zui_style.linear_rgba_approx_eq(tab_idle.border_color, dark.line.default_shade(), 0.001) { return 21; }
    if !approx_eq(tab_idle.border_width, 1.0, 0.001) { return 22; }
    if !zui_style.linear_rgba_approx_eq(tab_idle_hov.bg_color, dark.fore.default_shade(), 0.001) { return 23; }

    return 0;
}

pub fn test_compact_and_regular_toolbar_metrics_and_style_tokens() -> i32 {
    // 1. Density classification threshold (< 780.0 => Compact, >= 780.0 => Regular)
    let d_640 = zui_style.density_for_width(640.0);
    let d_779 = zui_style.density_for_width(779.9);
    let d_780 = zui_style.density_for_width(780.0);
    let d_960 = zui_style.density_for_width(960.0);
    if !d_640.is_compact() || !d_779.is_compact() { return 1; }
    if d_780.is_compact() || d_960.is_compact() { return 2; }
    if !d_640.eq(d_779) || !d_780.eq(d_960) { return 3; }
    if d_640.eq(d_960) { return 4; }

    // 2. Compact 640px toolbar metrics: exact sum & strict fit inside 640.0px with >= 120px badge room
    let m640 = zui_style.compute_toolbar_metrics(640.0);
    if !m640.is_compact() || !m640.density.eq(zui_style.ChromeDensity.Compact) { return 5; }
    if !approx_eq(m640.margin_x, 10.0, 0.001) || !approx_eq(m640.control_gap, 4.0, 0.001) { return 6; }
    if !approx_eq(m640.button_pad_x, 6.0, 0.001) || !approx_eq(m640.font_size, 12.0, 0.001) { return 7; }
    if !approx_eq(m640.search_w, 124.0, 0.001) || !approx_eq(m640.btn_filter_w, 42.0, 0.001) { return 8; }
    if !approx_eq(m640.btn_locate_w, 54.0, 0.001) || !approx_eq(m640.btn_swap_w, 46.0, 0.001) { return 9; }
    if !approx_eq(m640.btn_copy_w, 46.0, 0.001) || !approx_eq(m640.btn_theme_w, 46.0, 0.001) || !approx_eq(m640.btn_popup_w, 46.0, 0.001) {
        return 10;
    }
    // 10 + 124 + 4 + 42 + 4 + 54 + 4 + 46 + 4 + 46 + 4 + 46 + 4 + 46 == 438.0
    let ctrl_span_640 = m640.toolbar_controls_width();
    if !approx_eq(ctrl_span_640, 438.0, 0.001) { return 11; }
    let badge_avail_640 = m640.badge_avail_width(640.0);
    if !approx_eq(badge_avail_640, 188.0, 0.001) || badge_avail_640 < 120.0 { return 12; }
    // Total width including minimum 120px badge + gap + right margin fits strictly inside 640.0px
    let total_with_min_badge = ctrl_span_640 + m640.control_gap + 120.0 + m640.margin_x;
    if total_with_min_badge > 640.0 { return 13; }

    // Filter-bar checkboxes fit compact 3-CJK labels ("仅差异"/"仅标记"/"仅失败") with >= 400px left for hint
    if !approx_eq(m640.checkbox_diff_w, 80.0, 0.001) || !approx_eq(m640.checkbox_fail_w, 80.0, 0.001) { return 14; }
    let hint_avail_640 = m640.filter_hint_avail_width(640.0);
    if hint_avail_640 < 400.0 || !approx_eq(hint_avail_640, 452.0, 0.001) { return 15; }

    // 3. Regular 960px toolbar metrics preserve comfortable desktop widths
    let m960 = zui_style.compute_toolbar_metrics(960.0);
    if m960.is_compact() || !m960.density.eq(zui_style.ChromeDensity.Regular) { return 16; }
    if !approx_eq(m960.search_w, 200.0, 0.001) || !approx_eq(m960.btn_filter_w, 64.0, 0.001) { return 17; }
    if !approx_eq(m960.btn_locate_w, 84.0, 0.001) || !approx_eq(m960.btn_swap_w, 74.0, 0.001) { return 18; }
    if !approx_eq(m960.btn_copy_w, 84.0, 0.001) || !approx_eq(m960.btn_theme_w, 84.0, 0.001) || !approx_eq(m960.btn_popup_w, 84.0, 0.001) {
        return 19;
    }
    if !approx_eq(m960.checkbox_diff_w, 112.0, 0.001) || !approx_eq(m960.checkbox_fail_w, 104.0, 0.001) { return 20; }
    if !approx_eq(m960.font_size, 13.0, 0.001) || !approx_eq(m960.control_gap, 6.0, 0.001) { return 21; }
    if m960.badge_avail_width(960.0) < 120.0 { return 22; }

    // 4. Generated compact & regular ZSS tokens parse cleanly with ZERO unknown tokens and resolve exact style values
    var reg = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    let st = zui_style.StyleState.normal(true, false);
    let empty_ov = zui_style.DynamicOverrides.new();

    let c_btn_tok = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_copy_w, m640.toolbar_h);
    let r_btn_tok = zui_style.format_sized_tokens(m960.button_style_prefix(true), m960.btn_locate_w, m960.toolbar_h);
    let c_chk_tok = zui_style.format_sized_tokens(m640.checkbox_style_prefix(), m640.checkbox_diff_w, 24.0);
    let r_chk_tok = zui_style.format_sized_tokens(m960.checkbox_style_prefix(), m960.checkbox_diff_w, 24.0);

    if reg.parse_uncached(c_btn_tok.as_slice()).unknown_token_count != 0 { return 23; }
    if reg.parse_uncached(r_btn_tok.as_slice()).unknown_token_count != 0 { return 24; }
    if reg.parse_uncached(c_chk_tok.as_slice()).unknown_token_count != 0 { return 25; }
    if reg.parse_uncached(r_chk_tok.as_slice()).unknown_token_count != 0 { return 26; }
    if reg.parse_uncached(m640.toolbar_row_tokens()).unknown_token_count != 0 { return 27; }
    if reg.parse_uncached(m960.toolbar_row_tokens()).unknown_token_count != 0 { return 28; }
    if reg.parse_uncached(m640.filter_bar_row_tokens()).unknown_token_count != 0 { return 29; }
    if reg.parse_uncached(m960.filter_bar_row_tokens()).unknown_token_count != 0 { return 30; }

    let rs_c_btn = reg.resolve_tokens(c_btn_tok.as_slice(), theme^, 16.0, st, empty_ov^);
    if !approx_eq(rs_c_btn.padding.left, 6.0, 0.001) || !approx_eq(rs_c_btn.font_size, 12.0, 0.001) { return 31; }
    if !approx_eq(rs_c_btn.width, 46.0, 0.001) || !approx_eq(rs_c_btn.height, 32.0, 0.001) { return 32; }

    let rs_r_btn = reg.resolve_tokens(r_btn_tok.as_slice(), theme^, 16.0, st, empty_ov^);
    if !approx_eq(rs_r_btn.padding.left, 10.0, 0.001) || !approx_eq(rs_r_btn.font_size, 13.0, 0.001) { return 33; }
    if !approx_eq(rs_r_btn.width, 84.0, 0.001) || !approx_eq(rs_r_btn.height, 36.0, 0.001) { return 34; }

    let rs_c_row = reg.resolve_tokens(m640.toolbar_row_tokens(), theme^, 16.0, st, empty_ov^);
    let rs_r_row = reg.resolve_tokens(m960.toolbar_row_tokens(), theme^, 16.0, st, empty_ov^);
    if !approx_eq(rs_c_row.gap, 4.0, 0.001) || !approx_eq(rs_r_row.gap, 6.0, 0.001) { return 35; }

    return 0;
}

pub fn test_selection_and_accent_wcag_aa_contrast() -> i32 {
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let hc_dark = zui_style.Theme.high_contrast_dark();
    let hc_light = zui_style.Theme.high_contrast_light();

    // 1. Semantic selection tokens exceed WCAG AA (>= 4.5:1; >= 6.0:1 on standard dark/light, >= 7.0:1 on HC).
    if dark.selected_contrast() < 6.0 { return 1; }
    if light.selected_contrast() < 6.0 { return 2; }
    if hc_dark.selected_contrast() < 7.0 { return 3; }
    if hc_light.selected_contrast() < 7.0 { return 4; }

    // 2. Semantic accent foreground tokens also exceed WCAG AA (>= 4.5:1) across all 4 built-in themes.
    if dark.accent_contrast() < 4.5 { return 5; }
    if light.accent_contrast() < 4.5 { return 6; }
    if hc_dark.accent_contrast() < 7.0 { return 7; }
    if hc_light.accent_contrast() < 7.0 { return 8; }

    // 3. Theme.verify_wcag_aa() enforces ink/muted AND selected/accent contrast on all 4 themes.
    if !dark.verify_wcag_aa() { return 9; }
    if !light.verify_wcag_aa() { return 10; }
    if !hc_dark.verify_wcag_aa() { return 11; }
    if !hc_light.verify_wcag_aa() { return 12; }

    // 4. Built-in button & tab recipes (Act, Sec, TabAct, TabIdle) all pass >= 4.5:1 in dark, light, and HC themes.
    var reg = zui_style.StyleRegistry.new();
    let empty_ov = zui_style.DynamicOverrides.new();
    let st_dark = zui_style.StyleState.normal(true, false);
    let st_light = zui_style.StyleState.normal(false, false);
    let st_hc_dark = zui_style.StyleState.normal(true, true);
    let st_hc_light = zui_style.StyleState.normal(false, true);

    let act_d = reg.resolve_tokens("Act", dark^, 16.0, st_dark, empty_ov^);
    let act_l = reg.resolve_tokens("Act", light^, 16.0, st_light, empty_ov^);
    let act_hcd = reg.resolve_tokens("Act", hc_dark^, 16.0, st_hc_dark, empty_ov^);
    let act_hcl = reg.resolve_tokens("Act", hc_light^, 16.0, st_hc_light, empty_ov^);
    if zui_abi.contrast_ratio(act_d.text_color, act_d.bg_color) < 4.5 { return 13; }
    if zui_abi.contrast_ratio(act_l.text_color, act_l.bg_color) < 4.5 { return 14; }
    if zui_abi.contrast_ratio(act_hcd.text_color, act_hcd.bg_color) < 7.0 { return 15; }
    if zui_abi.contrast_ratio(act_hcl.text_color, act_hcl.bg_color) < 7.0 { return 16; }

    let sec_l = reg.resolve_tokens("Sec", light^, 16.0, st_light, empty_ov^);
    let tab_act_l = reg.resolve_tokens("TabAct", light^, 16.0, st_light, empty_ov^);
    let tab_idle_l = reg.resolve_tokens("TabIdle", light^, 16.0, st_light, empty_ov^);
    if zui_abi.contrast_ratio(sec_l.text_color, sec_l.bg_color) < 4.5 { return 17; }
    if zui_abi.contrast_ratio(tab_act_l.text_color, tab_act_l.bg_color) < 4.5 { return 18; }
    if zui_abi.contrast_ratio(tab_idle_l.text_color, tab_idle_l.bg_color) < 4.5 { return 19; }

    // 5. ResolvedStyle accurately tracks explicit bg/text overrides (`has_bg_color`, `has_text_color`).
    let plain_ev = reg.resolve_tokens("Event py-2", light^, 16.0, st_light, empty_ov^);
    if plain_ev.has_bg_color || plain_ev.has_text_color { return 20; }
    let explicit_tx = reg.resolve_tokens("Event tx-warn", light^, 16.0, st_light, empty_ov^);
    if explicit_tx.has_bg_color || !explicit_tx.has_text_color { return 21; }
    if !act_l.has_bg_color || !act_l.has_text_color { return 22; }

    return 0;
}

// W1: Continuous typed DynamicStyleParams (ZERO ZSS re-parse during 20-step drag)
// AND strict `dis:` precedence over dynamic bg/fg/opacity overrides & hover/active states!
pub fn test_w1_dynamic_style_params_zero_reparse_and_dis_precedence() -> i32 {
    var reg = zui_style.StyleRegistry.new();
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let rule = "Sec px-8 py-4 hov:bg-main act:bg-err dis:bg-mut dis:tx-mut dis:op-50";

    var params = zui_style.DynamicStyleParams.with_size(120.0, 32.0);
    let custom_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(220u8, 60u8, 40u8));
    let custom_fg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(240u8, 250u8, 120u8));
    params.has_bg_override = true;
    params.bg_override = custom_bg;
    params.has_fg_override = true;
    params.fg_override = custom_fg;
    params.has_opacity = true;
    params.opacity = 0.92f32;

    var st_norm = zui_style.StyleState.normal(true, false);
    let rs0 = reg.resolve_tokens_with_params(rule, dark^, 16.0, st_norm, params^);
    let parses_after_first = reg.zss_parse_count();
    if parses_after_first != 1u64 { return 1; }
    if zui_style.size_mode_id(rs0.width_mode) != zui_style.size_mode_id(zui_style.SizeMode.Fixed) { return 2; }
    if !approx_eq(rs0.width, 120.0, 0.001) || !approx_eq(rs0.height, 32.0, 0.001) { return 3; }
    if !zui_style.linear_rgba_approx_eq(rs0.bg_color, custom_bg, 0.001) { return 4; }
    if !zui_style.linear_rgba_approx_eq(rs0.text_color, custom_fg, 0.001) { return 5; }
    if !approx_eq(rs0.opacity, 0.92, 0.001) { return 6; }

    // 20-step continuous drag + theme switch: ZERO ZSS re-parses!
    var step: i64 = 1;
    while step <= 20 {
        params.width = 120.0 + f64(step) * 8.5;
        params.height = 32.0 + f64(step) * 0.5;
        let rs_step = reg.resolve_tokens_with_params(rule, dark^, 16.0, st_norm, params^);
        if !approx_eq(rs_step.width, params.width, 0.001) { return 7; }
        if !approx_eq(rs_step.height, params.height, 0.001) { return 8; }
        step += 1;
    }
    let st_light = zui_style.StyleState.normal(false, false);
    let _ = reg.resolve_tokens_with_params(rule, light^, 16.0, st_light, params^);
    if reg.zss_parse_count() != parses_after_first { return 9; }

    // Strict `dis:` precedence + readability invariant:
    // Disabled + hovered + active + bg_override/fg_override/opacity ->
    // 1. Even legacy `dis:bg-mut dis:tx-mut` MUST beat dynamic overrides AND NEVER collapse text onto bg (>= 3.0:1 contrast in dark & light!).
    var st_dis = zui_style.StyleState.normal(true, false);
    st_dis.disabled = true;
    st_dis.hovered = true;
    st_dis.active = true;
    let rs_dis = reg.resolve_tokens_with_params(rule, dark^, 16.0, st_dis, params^);
    if !zui_style.linear_rgba_approx_eq(rs_dis.bg_color, dark.muted.default_shade(), 0.001) { return 10; }
    if zui_style.linear_rgba_approx_eq(rs_dis.text_color, rs_dis.bg_color, 0.01) { return 11; }
    if zui_abi.contrast_ratio(rs_dis.text_color, rs_dis.bg_color) < 3.0 { return 11; }
    if !approx_eq(rs_dis.opacity, 0.5, 0.001) { return 12; }
    if zui_style.linear_rgba_approx_eq(rs_dis.bg_color, custom_bg, 0.01) { return 13; }
    if zui_style.linear_rgba_approx_eq(rs_dis.text_color, custom_fg, 0.01) { return 14; }
    // Light theme disabled contrast guard as well:
    var st_dis_light = zui_style.StyleState.normal(false, false);
    st_dis_light.disabled = true;
    let rs_dis_light = reg.resolve_tokens_with_params(rule, light^, 16.0, st_dis_light, params^);
    if zui_abi.contrast_ratio(rs_dis_light.text_color, rs_dis_light.bg_color) < 3.0 { return 19; }
    // And still ZERO ZSS re-parses!
    if reg.zss_parse_count() != parses_after_first { return 15; }

    // 2. Dedicated `dis:bg-dis dis:tx-dis dis:bd-dis` tokens resolve to high-readability disabled surface/fg/border
    //    (>= 4.5:1 contrast in BOTH dark and light themes) AND strictly override normal dynamic overrides!
    let dis_rule = "Sec px-8 py-4 hov:bg-main act:bg-err dis:bg-dis dis:tx-dis dis:bd-dis";
    let rs_dis_tok_dark = reg.resolve_tokens_with_params(dis_rule, dark^, 16.0, st_dis, params^);
    if !zui_style.linear_rgba_approx_eq(rs_dis_tok_dark.bg_color, dark.disabled_bg_color(), 0.001) { return 20; }
    if !zui_style.linear_rgba_approx_eq(rs_dis_tok_dark.text_color, dark.disabled_fg_color(), 0.001) { return 21; }
    if !zui_style.linear_rgba_approx_eq(rs_dis_tok_dark.border_color, dark.disabled_border_color(), 0.001) { return 22; }
    if zui_abi.contrast_ratio(rs_dis_tok_dark.text_color, rs_dis_tok_dark.bg_color) < 4.5 { return 23; }
    let rs_dis_tok_light = reg.resolve_tokens_with_params(dis_rule, light^, 16.0, st_dis_light, params^);
    if !zui_style.linear_rgba_approx_eq(rs_dis_tok_light.bg_color, light.disabled_bg_color(), 0.001) { return 24; }
    if !zui_style.linear_rgba_approx_eq(rs_dis_tok_light.text_color, light.disabled_fg_color(), 0.001) { return 25; }
    if zui_abi.contrast_ratio(rs_dis_tok_light.text_color, rs_dis_tok_light.bg_color) < 4.5 { return 26; }

    // Re-enabling restores dynamic overrides cleanly
    st_dis.disabled = false;
    let rs_reenabled = reg.resolve_tokens_with_params(rule, dark^, 16.0, st_dis, params^);
    if !zui_style.linear_rgba_approx_eq(rs_reenabled.bg_color, custom_bg, 0.001) { return 16; }
    if !zui_style.linear_rgba_approx_eq(rs_reenabled.text_color, custom_fg, 0.001) { return 17; }
    if reg.zss_parse_count() != parses_after_first + 1u64 { return 18; }

    return 0;
}

pub fn test_w1_style_registry_128bit_digest_and_invalidation_requires_layout() -> i32 {
    var reg_a = zui_style.StyleRegistry.new();
    var reg_a2 = zui_style.StyleRegistry.new();
    var reg_b = zui_style.StyleRegistry.new();
    var reg_c = zui_style.StyleRegistry.new();

    if !reg_a.define_recipe("Act", "min-w-96 bg-ok") { return 1; }
    if !reg_a2.define_recipe("Act", "min-w-96 bg-ok") { return 2; }
    if !reg_b.define_recipe("Act", "min-w-160 bg-ok") { return 3; }
    if !reg_c.define_recipe("Act", "min-w-160 bg-err") { return 4; }

    if reg_a.rules_rev() != reg_b.rules_rev() || reg_b.rules_rev() != reg_c.rules_rev() { return 5; }

    let st_a = reg_a.identity_stamp();
    let st_a2 = reg_a2.identity_stamp();
    let st_b = reg_b.identity_stamp();
    let st_c = reg_c.identity_stamp();

    // Deterministic equality across independent registries with identical mutations
    if !st_a.eq(st_a2) { return 6; }
    if st_a.digest_lo != reg_a.rules_fingerprint() || st_a.digest_hi != reg_a.rules_digest_hi() { return 7; }

    // Both independent 64-bit digest lanes differ across distinct rule bodies with identical rules_rev
    if st_a.eq(st_b) || st_b.eq(st_c) || st_a.eq(st_c) { return 8; }
    if st_a.digest_lo == st_b.digest_lo || st_a.digest_hi == st_b.digest_hi { return 9; }
    if st_b.digest_lo == st_c.digest_lo || st_b.digest_hi == st_c.digest_hi { return 10; }

    // Verify `add_rule` also folds both lanes independently
    if !reg_a.add_rule("custom-chip", "px-8 bg-ok") { return 11; }
    if !reg_b.add_rule("custom-chip", "px-12 bg-ok") { return 12; }
    let st_a_post = reg_a.identity_stamp();
    let st_b_post = reg_b.identity_stamp();
    if st_a_post.digest_lo == st_a.digest_lo || st_a_post.digest_hi == st_a.digest_hi { return 13; }
    if st_a_post.digest_lo == st_b_post.digest_lo || st_a_post.digest_hi == st_b_post.digest_hi { return 14; }

    // Verify `diff_resolved_style` + `invalidation_requires_layout` on min-w / color transitions
    let theme = zui_style.Theme.light();
    let st = zui_style.StyleState.normal(false, false);
    let empty_ov = zui_style.DynamicOverrides.new();
    let rs_a = reg_a.resolve_tokens("Act px-10 py-6", theme^, 16.0, st, empty_ov^);
    let rs_b = reg_b.resolve_tokens("Act px-10 py-6", theme^, 16.0, st, empty_ov^);
    let rs_c = reg_c.resolve_tokens("Act px-10 py-6", theme^, 16.0, st, empty_ov^);

    if zui_style.invalidation_requires_layout(zui_style.diff_resolved_style(rs_a^, rs_a^)) { return 15; }
    if !zui_style.invalidation_requires_layout(zui_style.diff_resolved_style(rs_a^, rs_b^)) { return 16; }
    if zui_style.invalidation_requires_layout(zui_style.diff_resolved_style(rs_b^, rs_c^)) { return 17; }
    if !zui_style.invalidation_requires_layout(zui_style.diff_resolved_style(rs_a^, rs_c^)) { return 18; }

    return 0;
}

