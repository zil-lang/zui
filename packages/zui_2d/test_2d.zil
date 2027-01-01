// Unit tests for zui_2d: DrawList + linear-light software rasterizer (v0.6.2 §5.4 + GM Rule #4).

import lib as zui_2d;
import zui_abi;
import std.fs as fs;

pub fn test_white_half_over_black_is_188() -> i32 {
    // v0.6.2 §5.4: white at 0.5 linear coverage over opaque black produces sRGB 188.
    var surf = zui_2d.SoftwareSurface.new(16, 16, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));

    var dl = zui_2d.DrawList.new();
    let white_half = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 0.5f32);
    dl.fill_rect(zui_abi.RectF.new(2.0, 2.0, 10.0, 10.0), zui_abi.CornerRadiiF.zero(), white_half);
    surf.rasterize(dl^);

    let px = surf.get_srgb8(5, 5);
    if px.r != 188u8 || px.g != 188u8 || px.b != 188u8 || px.a != 255u8 {
        return 1;
    }
    let bg = surf.get_srgb8(0, 0);
    if bg.r != 0u8 || bg.g != 0u8 || bg.b != 0u8 || bg.a != 255u8 {
        return 2;
    }
    return 0;
}

pub fn test_opacity_isolation_group_no_double_blend() -> i32 {
    // v0.6.2 §5.4: two overlapping opaque children inside PushOpacityGroup(0.5) MUST composite
    // ONCE at alpha=0.5 (overlap pixel alpha == 0.5, NOT 0.75!).
    var surf = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());

    let red = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    let blue = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);

    var dl = zui_2d.DrawList.new();
    dl.push_opacity_group(zui_abi.RectF.new(0.0, 0.0, 32.0, 32.0), 0.5f32);
    dl.fill_rect(zui_abi.RectF.new(2.0, 2.0, 16.0, 16.0), zui_abi.CornerRadiiF.zero(), red);
    dl.fill_rect(zui_abi.RectF.new(10.0, 10.0, 16.0, 16.0), zui_abi.CornerRadiiF.zero(), blue);
    dl.pop_opacity_group();

    surf.rasterize(dl^);

    // Overlap region (12, 12): blue completely covered red inside isolated group -> premul (0, 0, 0.5, 0.5).
    let overlap = surf.get_linear(12, 12);
    if overlap.a < 0.49f32 || overlap.a > 0.51f32 { return 1; }
    if overlap.r > 0.01f32 { return 2; }
    if overlap.b < 0.49f32 || overlap.b > 0.51f32 { return 3; }

    // Red-only region (4, 4): premul (0.5, 0, 0, 0.5).
    let red_only = surf.get_linear(4, 4);
    if red_only.a < 0.49f32 || red_only.a > 0.51f32 { return 4; }
    if red_only.r < 0.49f32 || red_only.r > 0.51f32 { return 5; }

    // Also test over opaque black background: overlap must be pure blue sRGB 188, red == 0.
    var surf_blk = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(2u64, 1u64));
    surf_blk.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));
    surf_blk.rasterize(dl^);
    let blk_ov = surf_blk.get_srgb8(12, 12);
    if blk_ov.r != 0u8 || blk_ov.g != 0u8 || blk_ov.b != 188u8 || blk_ov.a != 255u8 {
        return 6;
    }
    return 0;
}

pub fn test_fractional_dpi_adjacent_rects_zero_seam() -> i32 {
    // GM Rule #4: adjacent logical panels at 1.25x, 1.5x, and 2.625x MUST leave zero gap pixels.
    let scales = [1.25, 1.5, 2.625];
    let bg_color = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    let panel_a = zui_abi.LinearRgba.from_straight(0.0f32, 1.0f32, 0.0f32, 1.0f32);
    let panel_b = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);
    let panel_c = zui_abi.LinearRgba.from_straight(0.0f32, 1.0f32, 1.0f32, 1.0f32);

    var s_idx: i64 = 0;
    while s_idx < 3 {
        let scale = scales[s_idx];
        let phys_w = zui_abi.snap_edge(100.0, scale);
        let phys_h = zui_abi.snap_edge(20.0, scale);
        var surf = zui_2d.SoftwareSurface.new(phys_w, phys_h, scale, zui_abi.SurfaceId.new(10u64, 1u64));
        surf.clear(bg_color);

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 33.3, 20.0), zui_abi.CornerRadiiF.zero(), panel_a);
        dl.fill_rect(zui_abi.RectF.new(33.3, 0.0, 33.3, 20.0), zui_abi.CornerRadiiF.zero(), panel_b);
        dl.fill_rect(zui_abi.RectF.new(66.6, 0.0, 33.4, 20.0), zui_abi.CornerRadiiF.zero(), panel_c);
        surf.rasterize(dl^);

        // Scan the middle row: NO red background gap pixel may appear anywhere across [0, phys_w).
        let mid_y = phys_h / 2;
        var x: i64 = 0;
        while x < phys_w {
            let px = surf.get_srgb8(x, mid_y);
            if px.r > 0u8 {
                return 1 + i32(s_idx);
            }
            x += 1;
        }
        s_idx += 1;
    }
    return 0;
}

pub fn test_rounded_rect_sdf_and_stroke() -> i32 {
    var surf = zui_2d.SoftwareSurface.new(40, 40, 1.0, zui_abi.SurfaceId.new(3u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(zui_abi.RectF.new(4.0, 4.0, 32.0, 32.0), zui_abi.CornerRadiiF.all(10.0), white);
    surf.rasterize(dl^);

    // Outer corner of bounding box (4, 4) lies outside radius-10 arc -> must be transparent!
    let corner_out = surf.get_srgb8(4, 4);
    if corner_out.a != 0u8 { return 1; }
    // Interior center (20, 20) must be fully opaque white.
    let center = surf.get_srgb8(20, 20);
    if center.r != 255u8 || center.a != 255u8 { return 2; }

    // Stroke rect: center must remain transparent, border must be filled.
    var surf2 = zui_2d.SoftwareSurface.new(40, 40, 1.0, zui_abi.SurfaceId.new(4u64, 1u64));
    surf2.clear(zui_abi.LinearRgba.transparent());
    var dl2 = zui_2d.DrawList.new();
    dl2.stroke_rect(zui_abi.RectF.new(4.0, 4.0, 32.0, 32.0), zui_abi.CornerRadiiF.all(6.0), 2.0, white);
    surf2.rasterize(dl2^);
    if surf2.get_srgb8(20, 20).a != 0u8 { return 3; }
    if surf2.get_srgb8(20, 4).a != 255u8 { return 4; }
    return 0;
}

pub fn test_clip_stack_and_transform_stack() -> i32 {
    var surf = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(5u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());

    let green = zui_abi.LinearRgba.from_straight(0.0f32, 1.0f32, 0.0f32, 1.0f32);
    let blue = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);

    var dl = zui_2d.DrawList.new();
    dl.push_clip(zui_abi.RectF.new(8.0, 8.0, 12.0, 12.0), zui_abi.CornerRadiiF.zero());
    dl.push_transform(zui_abi.Transform2D.translate(4.0, 4.0));
    // Local (0,0,20,20) -> world (4,4,20,20), clipped to [8,20) x [8,20).
    dl.fill_rect(zui_abi.RectF.new(0.0, 0.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), green);
    dl.pop_transform();
    dl.pop_clip();
    // After pop_clip & pop_transform, draw at (1, 1) -> must NOT be clipped or shifted!
    dl.fill_rect(zui_abi.RectF.new(1.0, 1.0, 3.0, 3.0), zui_abi.CornerRadiiF.zero(), blue);

    surf.rasterize(dl^);

    // Clipped out pixel (5, 5) must remain transparent.
    if surf.get_srgb8(5, 5).a != 0u8 { return 1; }
    // Inside clip (10, 10) must be green.
    let inside = surf.get_srgb8(10, 10);
    if inside.g != 255u8 || inside.r != 0u8 { return 2; }
    // Post-pop pixel (2, 2) must be blue.
    let post = surf.get_srgb8(2, 2);
    if post.b != 255u8 || post.g != 0u8 { return 3; }
    return 0;
}

pub fn test_glyph_mask_line_and_external_surface() -> i32 {
    var surf = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(6u64, 1u64));
    surf.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));

    let font = zui_abi.FontFaceId.new(1u64, 1u64);
    var mask_px: Vec<u8> = Vec.new();
    // 2x2 grayscale coverage mask: [255, 128, 128, 255]
    mask_px.push(255u8);
    mask_px.push(128u8);
    mask_px.push(128u8);
    mask_px.push(255u8);
    let mask = zui_abi.GlyphMask {
        font: font,
        glyph_id: 65u32,
        pixel_size_q4: zui_abi.quantize_glyph_pixel_size_q4(14.0),
        width: 2,
        height: 2,
        bearing_x: 0,
        bearing_y: 0,
        pixels: mask_px,
    };

    var dl = zui_2d.DrawList.new();
    let _ = dl.push_mask(mask);
    let g_idx = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font,
        glyph_id: 65u32,
        codepoint: 65u32,
        x: 4.0,
        y: 4.0,
        advance: 8.0,
        byte_start: 0,
        byte_end: 1,
        font_size_px: 14.0f32,
    });
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.glyph_run(zui_abi.PointF.new(0.0, 0.0), g_idx, 1, white);
    dl.line(zui_abi.PointF.new(2.0, 20.0), zui_abi.PointF.new(14.0, 20.0), 2.0, white);
    dl.external_surface(
        zui_abi.RectF.new(16.0, 2.0, 14.0, 14.0),
        zui_abi.SurfaceId.new(99u64, 1u64),
        zui_abi.DeviceId.new(1u64, 1u64),
        1u64,
        true
    );

    surf.rasterize(dl^);

    // (4,4) full coverage -> 255; (5,4) 128/255 linear coverage -> sRGB ~188.
    let g0 = surf.get_srgb8(4, 4);
    let g1 = surf.get_srgb8(5, 4);
    if g0.r != 255u8 { return 1; }
    if g1.r < 186u8 || g1.r > 190u8 { return 2; }
    // Line pixel at (8, 20) must be bright.
    if surf.get_srgb8(8, 20).r < 200u8 { return 3; }
    // External surface checkerboard should have non-black border & interior.
    if surf.get_srgb8(16, 2).b < 200u8 { return 4; }
    return 0;
}

pub fn test_fragment_replay_and_rect_batch() -> i32 {
    let c1 = zui_abi.LinearRgba.from_straight(1.0f32, 0.5f32, 0.0f32, 1.0f32);
    let c2 = zui_abi.LinearRgba.from_straight(0.0f32, 0.5f32, 1.0f32, 1.0f32);

    var frag = zui_2d.OwnedDrawFragment.new(7u64, 1u64, zui_abi.RectF.new(0.0, 0.0, 10.0, 10.0));
    frag.fill_rect(zui_abi.RectF.new(0.0, 0.0, 8.0, 8.0), zui_abi.CornerRadiiF.zero(), c1);

    var dl_a = zui_2d.DrawList.new();
    dl_a.append_owned_fragment(frag^, zui_abi.PointF.new(4.0, 4.0));
    var batch: Vec<zui_2d.RectInstance> = Vec.new();
    batch.push(zui_2d.RectInstance.solid(zui_abi.RectF.new(16.0, 4.0, 8.0, 8.0), c2));
    dl_a.append_rect_batch(batch.as_slice());

    var dl_b = zui_2d.DrawList.new();
    dl_b.fill_rect(zui_abi.RectF.new(4.0, 4.0, 8.0, 8.0), zui_abi.CornerRadiiF.zero(), c1);
    dl_b.fill_rect(zui_abi.RectF.new(16.0, 4.0, 8.0, 8.0), zui_abi.CornerRadiiF.zero(), c2);

    var sa = zui_2d.SoftwareSurface.new(32, 16, 1.0, zui_abi.SurfaceId.new(7u64, 1u64));
    var sb = zui_2d.SoftwareSurface.new(32, 16, 1.0, zui_abi.SurfaceId.new(7u64, 1u64));
    sa.rasterize(dl_a^);
    sb.rasterize(dl_b^);
    if sa.checksum_u64() != sb.checksum_u64() { return 1; }
    return 0;
}

pub fn test_bgra_export_checksum_and_ppm() -> i32 {
    var surf = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(8u64, 1u64));
    let orange = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(220u8, 110u8, 40u8, 255u8));
    surf.clear(orange);

    let bgra = surf.to_bgra8();
    let bs = bgra.as_slice();
    if bs.len() != 64 { return 1; }
    // B=40, G=110, R=220, A=255
    if bs[0] != 40u8 || bs[1] != 110u8 || bs[2] != 220u8 || bs[3] != 255u8 { return 2; }

    let h1 = surf.checksum_u64();
    let h2 = surf.checksum_u64();
    if h1 != h2 { return 3; }

    // Mutate one pixel -> checksum MUST change.
    surf.set_linear(0, 0, zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32));
    if surf.checksum_u64() == h1 { return 4; }

    // Verify PPM encoding & write_ppm roundtrip.
    let ppm = surf.encode_ppm();
    let ps = ppm.as_slice();
    // "P6\n4 4\n255\n" = 11 bytes + 4*4*3 (48 bytes) = 59 bytes
    if ps.len() != 59 { return 5; }
    if ps[0] != 80u8 || ps[1] != 54u8 || ps[2] != 10u8 { return 6; }

    let path = "/tmp/zui_2d_test_snapshot.ppm";
    surf.write_ppm(path) match {
        .ok(_) => {}
        .err(_) => { return 7; }
    };
    fs.read_to_bytes(path) match {
        .ok(read_back) => {
            if read_back.len() != 59 { return 8; }
        }
        .err(_) => { return 9; }
    };
    return 0;
}

pub fn test_nested_opacity_rounded_clip_and_inlist_fragment() -> i32 {
    // Nested opacity isolation: 0.5 outer * 0.5 inner = 0.25 exact alpha!
    var surf = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(9u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());

    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    dl.push_opacity_group(zui_abi.RectF.new(0.0, 0.0, 32.0, 32.0), 0.5f32);
    dl.push_opacity_group(zui_abi.RectF.new(4.0, 4.0, 24.0, 24.0), 0.5f32);
    dl.fill_rect(zui_abi.RectF.new(4.0, 4.0, 20.0, 20.0), zui_abi.CornerRadiiF.zero(), white);
    dl.fill_rect(zui_abi.RectF.new(8.0, 8.0, 16.0, 16.0), zui_abi.CornerRadiiF.zero(), white);
    dl.pop_opacity_group();
    dl.pop_opacity_group();
    surf.rasterize(dl^);

    let nested = surf.get_linear(12, 12);
    if nested.a < 0.24f32 || nested.a > 0.26f32 { return 1; }

    // Rounded clip cuts out outer corner of a sharp filled rect.
    var surf_rc = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(10u64, 1u64));
    surf_rc.clear(zui_abi.LinearRgba.transparent());
    var dl_rc = zui_2d.DrawList.new();
    dl_rc.push_clip(zui_abi.RectF.new(2.0, 2.0, 28.0, 28.0), zui_abi.CornerRadiiF.all(10.0));
    dl_rc.fill_rect(zui_abi.RectF.new(0.0, 0.0, 32.0, 32.0), zui_abi.CornerRadiiF.zero(), white);
    dl_rc.pop_clip();
    surf_rc.rasterize(dl_rc^);
    if surf_rc.get_srgb8(2, 2).a != 0u8 { return 2; }
    if surf_rc.get_srgb8(16, 16).a != 255u8 { return 3; }

    // In-list begin_fragment / end_fragment / replay_fragment.
    var dl_f = zui_2d.DrawList.new();
    let fidx = dl_f.begin_fragment(1u64, 1u64, zui_abi.RectF.new(0.0, 0.0, 8.0, 8.0));
    dl_f.fill_rect(zui_abi.RectF.new(0.0, 0.0, 6.0, 6.0), zui_abi.CornerRadiiF.zero(), white);
    dl_f.end_fragment(fidx);
    let frag = dl_f.fragments.as_slice()[fidx];
    dl_f.replay_fragment(frag, zui_abi.PointF.new(12.0, 0.0));

    var surf_f = zui_2d.SoftwareSurface.new(24, 12, 1.0, zui_abi.SurfaceId.new(11u64, 1u64));
    surf_f.clear(zui_abi.LinearRgba.transparent());
    surf_f.rasterize(dl_f^);
    if surf_f.get_srgb8(2, 2).a != 255u8 { return 4; }
    if surf_f.get_srgb8(14, 2).a != 255u8 { return 5; }
    if surf_f.get_srgb8(9, 2).a != 0u8 { return 6; }
    return 0;
}

pub fn test_draw_list_and_raster_glyph_mask_size_keyed() -> i32 {
    let font = zui_abi.FontFaceId.new(2u64, 1u64);
    let q18 = zui_abi.quantize_glyph_pixel_size_q4(18.0);
    let q48 = zui_abi.quantize_glyph_pixel_size_q4(48.0);

    var px_small: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < 4 { px_small.push(255u8); i += 1; }
    var px_big: Vec<u8> = Vec.new();
    i = 0;
    while i < 36 { px_big.push(255u8); i += 1; }

    var dl = zui_2d.DrawList.new();
    let idx18 = dl.push_mask(zui_abi.GlyphMask {
        font: font, glyph_id: 90u32, pixel_size_q4: q18,
        width: 2, height: 2, bearing_x: 0, bearing_y: 2, pixels: px_small,
    });
    if dl.find_mask_index(font, 90u32, q18) != idx18 { return 1; }
    if dl.find_mask_index(font, 90u32, q48) >= 0 { return 2; }

    let idx48 = dl.push_mask(zui_abi.GlyphMask {
        font: font, glyph_id: 90u32, pixel_size_q4: q48,
        width: 6, height: 6, bearing_x: 0, bearing_y: 6, pixels: px_big,
    });
    if dl.find_mask_index(font, 90u32, q18) != idx18 { return 3; }
    if dl.find_mask_index(font, 90u32, q48) != idx48 { return 4; }

    let g1 = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 90u32, codepoint: 90u32,
        x: 2.0, y: 10.0, advance: 8.0, byte_start: 0, byte_end: 1, font_size_px: 18.0f32,
    });
    let g2 = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 90u32, codepoint: 90u32,
        x: 16.0, y: 10.0, advance: 20.0, byte_start: 1, byte_end: 2, font_size_px: 48.0f32,
    });
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.glyph_run(zui_abi.PointF.new(0.0, 0.0), g1, 2, white);

    var surf = zui_2d.SoftwareSurface.new(32, 16, 1.0, zui_abi.SurfaceId.new(12u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());
    surf.rasterize(dl^);

    // 18px mask covers (2..4, 8..10) -> 2x2 only (so (5, 8) is transparent)
    if surf.get_srgb8(2, 8).a != 255u8 || surf.get_srgb8(5, 8).a != 0u8 { return 5; }
    // 48px mask covers (16..22, 4..10) -> 6x6 (so (21, 5) is opaque)
    if surf.get_srgb8(16, 4).a != 255u8 || surf.get_srgb8(21, 5).a != 255u8 { return 6; }
    return 0;
}

pub fn test_collect_glyph_raster_demands_hidpi_and_nested_transform() -> i32 {
    let font = zui_abi.FontFaceId.new(7u64, 1u64);
    let bad_font = zui_abi.FontFaceId.invalid();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);

    let q_125 = zui_abi.quantize_glyph_pixel_size_q4(14.0 * 1.25);
    let q_250 = zui_abi.quantize_glyph_pixel_size_q4(14.0 * 1.25 * 2.0);
    if q_125 == q_250 { return 1; }

    var dl = zui_2d.DrawList.new();
    // Pre-populate glyph 67 at 1.25x so collect_glyph_raster_demands MUST skip it.
    var pre_px: Vec<u8> = Vec.new();
    pre_px.push(255u8);
    let _ = dl.push_mask(zui_abi.GlyphMask {
        font: font, glyph_id: 67u32, pixel_size_q4: q_125,
        width: 1, height: 1, bearing_x: 0, bearing_y: 1, pixels: pre_px,
    });

    // Run 1 at identity transform:
    //   - glyph 65 ('A') repeated twice (must dedup)
    //   - whitespace (32, 9, 10, 13) (must skip)
    //   - invalid font glyph 66 (must skip)
    //   - already-masked glyph 67 (must skip)
    let r1_start = dl.glyph_count();
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 65u32, codepoint: 65u32,
        x: 0.0, y: 14.0, advance: 8.0, byte_start: 0, byte_end: 1, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 65u32, codepoint: 65u32,
        x: 8.0, y: 14.0, advance: 8.0, byte_start: 1, byte_end: 2, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 1u32, codepoint: 32u32,
        x: 16.0, y: 14.0, advance: 4.0, byte_start: 2, byte_end: 3, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 2u32, codepoint: 9u32,
        x: 20.0, y: 14.0, advance: 4.0, byte_start: 3, byte_end: 4, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 3u32, codepoint: 10u32,
        x: 24.0, y: 14.0, advance: 4.0, byte_start: 4, byte_end: 5, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 4u32, codepoint: 13u32,
        x: 28.0, y: 14.0, advance: 4.0, byte_start: 5, byte_end: 6, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: bad_font, glyph_id: 66u32, codepoint: 66u32,
        x: 32.0, y: 14.0, advance: 8.0, byte_start: 6, byte_end: 7, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 67u32, codepoint: 67u32,
        x: 40.0, y: 14.0, advance: 8.0, byte_start: 7, byte_end: 8, font_size_px: 14.0f32,
    });
    dl.glyph_run(zui_abi.PointF.new(4.0, 4.0), r1_start, 8, white);

    // Run 2 under nested PushTransform(scale(2.0)): same glyph 65 -> distinct 35.0px demand (deduped)!
    dl.push_transform(zui_abi.Transform2D.scale(2.0, 2.0));
    let r2_start = dl.glyph_count();
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 65u32, codepoint: 65u32,
        x: 0.0, y: 14.0, advance: 8.0, byte_start: 0, byte_end: 1, font_size_px: 14.0f32,
    });
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 65u32, codepoint: 65u32,
        x: 8.0, y: 14.0, advance: 8.0, byte_start: 1, byte_end: 2, font_size_px: 14.0f32,
    });
    dl.glyph_run(zui_abi.PointF.new(4.0, 24.0), r2_start, 2, white);
    dl.pop_transform();

    // Run 3 back at identity transform: glyph 65 at 1.25x again -> MUST dedup against Run 1!
    let r3_start = dl.glyph_count();
    let _ = dl.push_glyph(zui_abi.PlacedGlyph {
        font: font, glyph_id: 65u32, codepoint: 65u32,
        x: 0.0, y: 14.0, advance: 8.0, byte_start: 0, byte_end: 1, font_size_px: 14.0f32,
    });
    dl.glyph_run(zui_abi.PointF.new(4.0, 60.0), r3_start, 1, white);

    let demands = zui_2d.collect_glyph_raster_demands(dl^, 1.25);
    let ds = demands.as_slice();
    if ds.len() != 2 { return 2; }
    if ds[0].glyph_id != 65u32 || ds[0].pixel_size_q4 != q_125 { return 3; }
    if zui_abi.f64_abs(ds[0].pixel_size_px - 17.5) > 0.01 { return 4; }
    if ds[1].glyph_id != 65u32 || ds[1].pixel_size_q4 != q_250 { return 5; }
    if zui_abi.f64_abs(ds[1].pixel_size_px - 35.0) > 0.01 { return 6; }

    // Verify DrawList.append_masks deduplicates (3 input masks with 1 duplicate -> +2 masks total).
    var batch: Vec<zui_abi.GlyphMask> = Vec.new();
    var p1: Vec<u8> = Vec.new(); p1.push(255u8);
    var p2: Vec<u8> = Vec.new(); p2.push(255u8);
    var p3: Vec<u8> = Vec.new(); p3.push(255u8);
    batch.push(zui_abi.GlyphMask {
        font: font, glyph_id: 65u32, pixel_size_q4: q_125,
        width: 1, height: 1, bearing_x: 0, bearing_y: 1, pixels: p1,
    });
    batch.push(zui_abi.GlyphMask {
        font: font, glyph_id: 65u32, pixel_size_q4: q_125,
        width: 1, height: 1, bearing_x: 0, bearing_y: 1, pixels: p2,
    });
    batch.push(zui_abi.GlyphMask {
        font: font, glyph_id: 65u32, pixel_size_q4: q_250,
        width: 1, height: 1, bearing_x: 0, bearing_y: 1, pixels: p3,
    });
    dl.append_masks(batch.as_slice());
    if dl.mask_count() != 3 { return 7; }

    // All demands are now satisfied -> second collection MUST return 0 demands!
    let demands_after = zui_2d.collect_glyph_raster_demands(dl^, 1.25);
    if demands_after.len() != 0 { return 8; }
    return 0;
}



