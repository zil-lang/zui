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

fn push_u16_le_test(out: Vec<u8>~, v: u16) {
    out.push((v & 255u16):>u8);
    out.push(((v >> 8u16) & 255u16):>u8);
}

fn push_u32_le_test(out: Vec<u8>~, v: u32) {
    out.push((v & 255u32):>u8);
    out.push(((v >> 8u32) & 255u32):>u8);
    out.push(((v >> 16u32) & 255u32):>u8);
    out.push(((v >> 24u32) & 255u32):>u8);
}

fn make_quadrant_rgba_8x8() -> Vec<u8> {
    // 8x8 RGBA image:
    //   TL (0..4, 0..4) = Red   (255, 0, 0, 255)
    //   TR (4..8, 0..4) = Green (0, 255, 0, 255)
    //   BL (0..4, 4..8) = Blue  (0, 0, 255, 255)
    //   BR (4..8, 4..8) = White (255, 255, 255, 255)
    var rgba: Vec<u8> = Vec.new();
    var y: i64 = 0;
    while y < 8 {
        var x: i64 = 0;
        while x < 8 {
            if x < 4 && y < 4 {
                rgba.push(255u8); rgba.push(0u8); rgba.push(0u8); rgba.push(255u8);
            } else if x >= 4 && y < 4 {
                rgba.push(0u8); rgba.push(255u8); rgba.push(0u8); rgba.push(255u8);
            } else if x < 4 && y >= 4 {
                rgba.push(0u8); rgba.push(0u8); rgba.push(255u8); rgba.push(255u8);
            } else {
                rgba.push(255u8); rgba.push(255u8); rgba.push(255u8); rgba.push(255u8);
            }
            x += 1;
        }
        y += 1;
    }
    return rgba;
}

pub fn test_alpha_edged_icon_and_zero_dark_fringing() -> i32 {
    // Test 1: Alpha-edged SDF icon rendering over a colored background + zero dark fringing.
    var store = zui_2d.ImageStore.new();
    let icon0 = store.register_antialiased_icon_badge(32, 36u8, 168u8, 92u8, 0u32);
    let icon1 = store.register_antialiased_icon_badge(32, 56u8, 132u8, 224u8, 1u32);
    let icon2 = store.register_antialiased_icon_badge(32, 230u8, 152u8, 42u8, 2u32);
    let icon3 = store.register_antialiased_icon_badge(32, 176u8, 92u8, 220u8, 3u32);
    if !icon0.is_valid() || !icon1.is_valid() || !icon2.is_valid() || !icon3.is_valid() { return 1; }
    if store.count() != 4 { return 2; }
    if icon0.id == icon1.id || icon1.id == icon2.id || icon2.id == icon3.id { return 3; }

    // Verify SDF icon 1 (gear) has transparent corners (a == 0), opaque interior (a == 255),
    // and smooth anti-aliased edge pixels (0 < a < 255).
    let idx1 = store.find(icon1);
    if idx1 < 0 { return 4; }
    let img1 = store.images.as_slice()[idx1]^;
    if img1.get_srgb8(0, 0).a != 0u8 { return 5; }
    if img1.get_srgb8(31, 0).a != 0u8 { return 6; }
    if img1.get_srgb8(0, 31).a != 0u8 { return 7; }
    if img1.get_srgb8(16, 16).a != 255u8 { return 8; }

    var aa_x: i64 = -1;
    var aa_y: i64 = -1;
    var sy: i64 = 0;
    while sy < 32 {
        var sx: i64 = 0;
        while sx < 32 {
            let a = img1.get_srgb8(sx, sy).a;
            if a > 30u8 && a < 225u8 && aa_x < 0 {
                aa_x = sx;
                aa_y = sy;
            }
            sx += 1;
        }
        sy += 1;
    }
    if aa_x < 0 { return 9; }

    // Render icon1 (blue gear badge) over a distinct colored background (180, 40, 60) at offset (4, 4).
    let bg_srgb = zui_abi.Srgb8.rgb(180u8, 40u8, 60u8);
    let bg_lin = zui_abi.LinearRgba.from_srgb8_straight(bg_srgb);
    let white_tint = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);

    var surf = zui_2d.SoftwareSurface.new(40, 40, 1.0, zui_abi.SurfaceId.new(21u64, 1u64));
    surf.clear(bg_lin);
    var dl = zui_2d.DrawList.new();
    dl.image_rect_id(zui_abi.RectF.new(4.0, 4.0, 32.0, 32.0), zui_abi.RectF.zero(), icon1, white_tint);
    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    surf.render_with_images(dl^, empty_masks.as_slice(), store^);

    // Transparent corner of icon at (4, 4) MUST preserve exact background RGB!
    let corner_px = surf.get_srgb8(4, 4);
    if !corner_px.eq(bg_srgb) { return 10; }
    // Center opaque pixel (20, 20) inside gear hole must match icon's exact opaque center color!
    let src_center = img1.get_srgb8(16, 16);
    let dst_center = surf.get_srgb8(20, 20);
    if !dst_center.eq(src_center) { return 11; }
    // Anti-aliased edge pixel must blend smoothly between background (R=180, B=60) and badge (R=56, B=224).
    let edge_px = surf.get_srgb8(4 + aa_x, 4 + aa_y);
    if edge_px.r <= 56u8 || edge_px.r >= 180u8 { return 12; }
    if edge_px.b <= 60u8 || edge_px.b >= 224u8 { return 13; }

    // Verify colored tint modulation: red tint (1, 0, 0, 1) on icon0 zeroes G & B at opaque center.
    var surf_tint = zui_2d.SoftwareSurface.new(40, 40, 1.0, zui_abi.SurfaceId.new(22u64, 1u64));
    surf_tint.clear(zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32));
    var dl_tint = zui_2d.DrawList.new();
    let red_tint = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    dl_tint.image_rect_id(zui_abi.RectF.new(4.0, 4.0, 32.0, 32.0), zui_abi.RectF.zero(), icon0, red_tint);
    surf_tint.render_with_images(dl_tint^, empty_masks.as_slice(), store^);
    let tinted_center = surf_tint.get_srgb8(20, 20);
    if tinted_center.r == 0u8 || tinted_center.g != 0u8 || tinted_center.b != 0u8 { return 14; }

    // Verify ZERO dark fringing during bilinear upscaling across an opaque-red -> transparent-black boundary!
    // 2x1 image: left = (255, 0, 0, 255), right = (0, 0, 0, 0).
    // Upscaled to 8x2 over pure opaque red (255, 0, 0, 255): EVERY pixel MUST remain exact (255, 0, 0, 255)!
    var fringe_rgba: Vec<u8> = Vec.new();
    fringe_rgba.push(255u8); fringe_rgba.push(0u8); fringe_rgba.push(0u8); fringe_rgba.push(255u8);
    fringe_rgba.push(0u8); fringe_rgba.push(0u8); fringe_rgba.push(0u8); fringe_rgba.push(0u8);
    let fringe_id = store.register_rgba(2, 1, fringe_rgba.as_slice());
    if !fringe_id.is_valid() { return 15; }

    var surf_fringe = zui_2d.SoftwareSurface.new(8, 2, 1.0, zui_abi.SurfaceId.new(23u64, 1u64));
    let pure_red = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    surf_fringe.clear(pure_red);
    var dl_fringe = zui_2d.DrawList.new();
    dl_fringe.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 8.0, 2.0), zui_abi.RectF.zero(), fringe_id, white_tint);
    surf_fringe.render_with_images(dl_fringe^, empty_masks.as_slice(), store^);
    var fx: i64 = 0;
    while fx < 8 {
        let p = surf_fringe.get_srgb8(fx, 0);
        if p.r != 255u8 || p.g != 0u8 || p.b != 0u8 || p.a != 255u8 {
            return 16;
        }
        fx += 1;
    }
    return 0;
}

pub fn test_image_scaling_hidpi_crop_clip_opacity_and_zorder() -> i32 {
    // Test 2: 2x upscale, 0.5x downscale, 1.25x & 1.5x HiDPI, src sub-rect crop,
    // rounded PushClip, PushOpacityGroup 50%, and z-order stacking.
    var store = zui_2d.ImageStore.new();
    let quad_rgba = make_quadrant_rgba_8x8();
    let quad_id = store.register_rgba(8, 8, quad_rgba.as_slice());
    if !quad_id.is_valid() { return 1; }

    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    let black = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32);

    // 2a. Upscale 2x (8x8 -> 16x16) with Bilinear: quadrants pure, seam x=7..8 smoothly blended.
    var surf_up = zui_2d.SoftwareSurface.new(16, 16, 1.0, zui_abi.SurfaceId.new(30u64, 1u64));
    surf_up.clear(black);
    var dl_up = zui_2d.DrawList.new();
    dl_up.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 16.0, 16.0), zui_abi.RectF.zero(), quad_id, white);
    surf_up.render_with_images(dl_up^, empty_masks.as_slice(), store^);
    let tl = surf_up.get_srgb8(2, 2);
    let tr = surf_up.get_srgb8(13, 2);
    let bl = surf_up.get_srgb8(2, 13);
    let br = surf_up.get_srgb8(13, 13);
    if tl.r != 255u8 || tl.g != 0u8 || tl.b != 0u8 { return 2; }
    if tr.r != 0u8 || tr.g != 255u8 || tr.b != 0u8 { return 3; }
    if bl.r != 0u8 || bl.g != 0u8 || bl.b != 255u8 { return 4; }
    if br.r != 255u8 || br.g != 255u8 || br.b != 255u8 { return 5; }
    // Seam between Red (x=3) and Green (x=4) at dst x=7 should have BOTH R > 0 and G > 0 under Bilinear!
    let seam = surf_up.get_srgb8(7, 2);
    if seam.r == 0u8 || seam.g == 0u8 { return 6; }

    // 2b. Downscale 0.5x (8x8 -> 4x4): corners stay exact quadrant colors.
    var surf_dn = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(31u64, 1u64));
    surf_dn.clear(black);
    var dl_dn = zui_2d.DrawList.new();
    dl_dn.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), quad_id, white);
    surf_dn.render_with_images(dl_dn^, empty_masks.as_slice(), store^);
    if surf_dn.get_srgb8(0, 0).r != 255u8 || surf_dn.get_srgb8(0, 0).g != 0u8 { return 7; }
    if surf_dn.get_srgb8(3, 0).g != 255u8 || surf_dn.get_srgb8(3, 0).r != 0u8 { return 8; }
    if surf_dn.get_srgb8(0, 3).b != 255u8 || surf_dn.get_srgb8(0, 3).r != 0u8 { return 9; }
    if surf_dn.get_srgb8(3, 3).r != 255u8 || surf_dn.get_srgb8(3, 3).b != 255u8 { return 10; }

    // 2c. HiDPI 125% (1.25x) and 150% (1.5x): logical (4, 4, 16, 16) -> physical [5, 25) and [6, 30).
    var surf_125 = zui_2d.SoftwareSurface.new(32, 32, 1.25, zui_abi.SurfaceId.new(32u64, 1u64));
    surf_125.clear(black);
    var dl_dpi = zui_2d.DrawList.new();
    dl_dpi.image_rect_id(zui_abi.RectF.new(4.0, 4.0, 16.0, 16.0), zui_abi.RectF.zero(), quad_id, white);
    surf_125.render_with_images(dl_dpi^, empty_masks.as_slice(), store^);
    if surf_125.get_srgb8(4, 4).r != 0u8 { return 11; }
    if surf_125.get_srgb8(5, 5).r != 255u8 || surf_125.get_srgb8(5, 5).g != 0u8 { return 12; }
    if surf_125.get_srgb8(24, 5).g != 255u8 || surf_125.get_srgb8(24, 5).r != 0u8 { return 13; }
    if surf_125.get_srgb8(24, 24).r != 255u8 || surf_125.get_srgb8(24, 24).b != 255u8 { return 14; }
    if surf_125.get_srgb8(25, 25).r != 0u8 { return 15; }

    var surf_150 = zui_2d.SoftwareSurface.new(36, 36, 1.5, zui_abi.SurfaceId.new(33u64, 1u64));
    surf_150.clear(black);
    surf_150.render_with_images(dl_dpi^, empty_masks.as_slice(), store^);
    if surf_150.get_srgb8(5, 5).r != 0u8 { return 16; }
    if surf_150.get_srgb8(6, 6).r != 255u8 || surf_150.get_srgb8(6, 6).g != 0u8 { return 17; }
    if surf_150.get_srgb8(29, 29).r != 255u8 || surf_150.get_srgb8(29, 29).b != 255u8 { return 18; }
    if surf_150.get_srgb8(30, 30).r != 0u8 { return 19; }

    // 2d. Sub-rect cropping: both normalized UV (TR green) and pixel sub-rect (BR white) with ZERO bleed!
    var surf_crop = zui_2d.SoftwareSurface.new(20, 10, 1.0, zui_abi.SurfaceId.new(34u64, 1u64));
    surf_crop.clear(black);
    var dl_crop = zui_2d.DrawList.new();
    // Normalized UV for TR Green quadrant: (0.5, 0.0, 0.5, 0.5)
    dl_crop.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 8.0, 8.0), zui_abi.RectF.new(0.5, 0.0, 0.5, 0.5), quad_id, white);
    // Pixel-space sub-rect for BR White quadrant: (4.0, 4.0, 4.0, 4.0)
    dl_crop.image_rect_id(zui_abi.RectF.new(10.0, 0.0, 8.0, 8.0), zui_abi.RectF.new(4.0, 4.0, 4.0, 4.0), quad_id, white);
    surf_crop.render_with_images(dl_crop^, empty_masks.as_slice(), store^);
    var cy: i64 = 0;
    while cy < 8 {
        var cx: i64 = 0;
        while cx < 8 {
            let gp = surf_crop.get_srgb8(cx, cy);
            if gp.r != 0u8 || gp.g != 255u8 || gp.b != 0u8 { return 20; }
            let wp = surf_crop.get_srgb8(10 + cx, cy);
            if wp.r != 255u8 || wp.g != 255u8 || wp.b != 255u8 { return 21; }
            cx += 1;
        }
        cy += 1;
    }

    // 2e. Rounded PushClip clipping an image: outer corner of clip box must remain pure black!
    var surf_rc = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(35u64, 1u64));
    surf_rc.clear(black);
    var dl_rc = zui_2d.DrawList.new();
    dl_rc.push_clip(zui_abi.RectF.new(4.0, 4.0, 24.0, 24.0), zui_abi.CornerRadiiF.all(8.0));
    dl_rc.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 32.0, 32.0), zui_abi.RectF.zero(), quad_id, white);
    dl_rc.pop_clip();
    surf_rc.render_with_images(dl_rc^, empty_masks.as_slice(), store^);
    if surf_rc.get_srgb8(4, 4).r != 0u8 { return 22; }
    if surf_rc.get_srgb8(10, 10).r != 255u8 { return 23; }

    // 2f. PushOpacityGroup 50% translucent white image over black -> sRGB 188!
    var white_2x2: Vec<u8> = Vec.new();
    var wi: i64 = 0;
    while wi < 4 {
        white_2x2.push(255u8); white_2x2.push(255u8); white_2x2.push(255u8); white_2x2.push(255u8);
        wi += 1;
    }
    let white_img = store.register_rgba(2, 2, white_2x2.as_slice());
    var surf_op = zui_2d.SoftwareSurface.new(16, 16, 1.0, zui_abi.SurfaceId.new(36u64, 1u64));
    surf_op.clear(black);
    var dl_op = zui_2d.DrawList.new();
    dl_op.push_opacity_group(zui_abi.RectF.new(0.0, 0.0, 16.0, 16.0), 0.5f32);
    dl_op.image_rect_id(zui_abi.RectF.new(2.0, 2.0, 12.0, 12.0), zui_abi.RectF.zero(), white_img, white);
    dl_op.image_rect_id(zui_abi.RectF.new(4.0, 4.0, 8.0, 8.0), zui_abi.RectF.zero(), white_img, white);
    dl_op.pop_opacity_group();
    surf_op.render_with_images(dl_op^, empty_masks.as_slice(), store^);
    let op_px = surf_op.get_srgb8(6, 6);
    if op_px.r != 188u8 || op_px.g != 188u8 || op_px.b != 188u8 || op_px.a != 255u8 { return 24; }

    // 2g. Z-order stacking: Red rect behind alpha-edged Green badge behind Blue overlay rect.
    let green_badge = store.register_antialiased_icon_badge(24, 0u8, 220u8, 0u8, 1u32);
    var surf_z = zui_2d.SoftwareSurface.new(32, 32, 1.0, zui_abi.SurfaceId.new(37u64, 1u64));
    surf_z.clear(black);
    var dl_z = zui_2d.DrawList.new();
    let red = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    let blue = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);
    dl_z.fill_rect(zui_abi.RectF.new(2.0, 2.0, 28.0, 28.0), zui_abi.CornerRadiiF.zero(), red);
    dl_z.image_rect_id(zui_abi.RectF.new(4.0, 4.0, 24.0, 24.0), zui_abi.RectF.zero(), green_badge, white);
    dl_z.fill_rect(zui_abi.RectF.new(12.0, 12.0, 8.0, 8.0), zui_abi.CornerRadiiF.zero(), blue);
    surf_z.render_with_images(dl_z^, empty_masks.as_slice(), store^);
    // Transparent corner of green_badge at (4, 4) reveals underlying Red rect!
    let z_corner = surf_z.get_srgb8(4, 4);
    if z_corner.r != 255u8 || z_corner.g != 0u8 || z_corner.b != 0u8 { return 25; }
    // Opaque badge region outside blue overlay at (8, 16) is Green!
    let z_badge = surf_z.get_srgb8(8, 16);
    if z_badge.g < 180u8 || z_badge.r > 40u8 { return 26; }
    // Center covered by Blue overlay rect at (16, 16) is Blue!
    let z_over = surf_z.get_srgb8(16, 16);
    if z_over.b != 255u8 || z_over.g != 0u8 || z_over.r != 0u8 { return 27; }
    return 0;
}

pub fn test_bmp_rgba32_bmp24_and_ppm_p6_decode_roundtrip() -> i32 {
    // Test 3: Decode standard 40-byte BI_RGB 32-bit BGRX BMP (opaque), 24-bit padded BGR BMP, and PPM P6.
    var store = zui_2d.ImageStore.new();
    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);

    // 3a. Build a standard 2x2 bottom-up 40-byte BITMAPINFOHEADER BI_RGB 32-bit BGRX BMP
    // where reserved byte 3 is 0x00 (standard Windows/GDI BGRX — NOT alpha!):
    //   Top row (y=0, stored second):    Red (00 00 FF 00),       Green (00 FF 00 00)
    //   Bottom row (y=1, stored first):  Blue (FF 00 00 00),      White (FF FF FF 00)
    var bmp32: Vec<u8> = Vec.new();
    // BITMAPFILEHEADER (14 bytes)
    bmp32.push(66u8); bmp32.push(77u8); // "BM"
    push_u32_le_test(bmp32~, 70u32);    // file size = 54 + 16
    push_u16_le_test(bmp32~, 0u16);
    push_u16_le_test(bmp32~, 0u16);
    push_u32_le_test(bmp32~, 54u32);    // pixel offset
    // BITMAPINFOHEADER (40 bytes)
    push_u32_le_test(bmp32~, 40u32);    // header size
    push_u32_le_test(bmp32~, 2u32);     // width = 2
    push_u32_le_test(bmp32~, 2u32);     // height = +2 (bottom-up)
    push_u16_le_test(bmp32~, 1u16);     // planes = 1
    push_u16_le_test(bmp32~, 32u16);    // bpp = 32
    push_u32_le_test(bmp32~, 0u32);     // BI_RGB
    push_u32_le_test(bmp32~, 16u32);    // image size
    push_u32_le_test(bmp32~, 2835u32);
    push_u32_le_test(bmp32~, 2835u32);
    push_u32_le_test(bmp32~, 0u32);
    push_u32_le_test(bmp32~, 0u32);
    // Stored row 0 (bottom y=1): BGRX Blue (FF 00 00 00), BGRX White (FF FF FF 00)
    bmp32.push(255u8); bmp32.push(0u8); bmp32.push(0u8); bmp32.push(0u8);
    bmp32.push(255u8); bmp32.push(255u8); bmp32.push(255u8); bmp32.push(0u8);
    // Stored row 1 (top y=0): BGRX Red (00 00 FF 00), BGRX Green (00 FF 00 00)
    bmp32.push(0u8); bmp32.push(0u8); bmp32.push(255u8); bmp32.push(0u8);
    bmp32.push(0u8); bmp32.push(255u8); bmp32.push(0u8); bmp32.push(0u8);

    let bmp_id = store.register_bmp_rgba32(bmp32.as_slice());
    if !bmp_id.is_valid() { return 1; }

    // Render 2x2 BGRX BMP over contrasting dark blue (10, 20, 40) background at 1:1 scale.
    let bg_srgb = zui_abi.Srgb8.rgb(10u8, 20u8, 40u8);
    var surf_bmp = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(40u64, 1u64));
    surf_bmp.clear(zui_abi.LinearRgba.from_srgb8_straight(bg_srgb));
    var dl_bmp = zui_2d.DrawList.new();
    dl_bmp.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), bmp_id, white);
    surf_bmp.render_with_images(dl_bmp^, empty_masks.as_slice(), store^);

    // Every pixel MUST render opaque (A == 255), NOT invisible background blue!
    let p00 = surf_bmp.get_srgb8(1, 1);
    let p10 = surf_bmp.get_srgb8(2, 1);
    let p01 = surf_bmp.get_srgb8(1, 2);
    let p11 = surf_bmp.get_srgb8(2, 2);
    if p00.r != 255u8 || p00.g != 0u8 || p00.b != 0u8 || p00.a != 255u8 { return 2; }
    if p10.r != 0u8 || p10.g != 255u8 || p10.b != 0u8 || p10.a != 255u8 { return 3; }
    if p01.r != 0u8 || p01.g != 0u8 || p01.b != 255u8 || p01.a != 255u8 { return 4; }
    if p11.r != 255u8 || p11.g != 255u8 || p11.b != 255u8 || p11.a != 255u8 { return 5; }

    // 3b. 24-bit BGR BMP with non-4-aligned width = 3 (row stride = 12 bytes = 9 + 3 pad bytes), height = 1.
    var bmp24: Vec<u8> = Vec.new();
    bmp24.push(66u8); bmp24.push(77u8);
    push_u32_le_test(bmp24~, 66u32);
    push_u16_le_test(bmp24~, 0u16);
    push_u16_le_test(bmp24~, 0u16);
    push_u32_le_test(bmp24~, 54u32);
    push_u32_le_test(bmp24~, 40u32);
    push_u32_le_test(bmp24~, 3u32);  // width = 3
    push_u32_le_test(bmp24~, 1u32);  // height = 1
    push_u16_le_test(bmp24~, 1u16);
    push_u16_le_test(bmp24~, 24u16); // bpp = 24
    push_u32_le_test(bmp24~, 0u32);
    push_u32_le_test(bmp24~, 12u32);
    push_u32_le_test(bmp24~, 2835u32);
    push_u32_le_test(bmp24~, 2835u32);
    push_u32_le_test(bmp24~, 0u32);
    push_u32_le_test(bmp24~, 0u32);
    // Pixels in BGR order: (10, 20, 30), (40, 50, 60), (70, 80, 90) + 3 padding bytes
    bmp24.push(30u8); bmp24.push(20u8); bmp24.push(10u8);
    bmp24.push(60u8); bmp24.push(50u8); bmp24.push(40u8);
    bmp24.push(90u8); bmp24.push(80u8); bmp24.push(70u8);
    bmp24.push(0u8); bmp24.push(0u8); bmp24.push(0u8);
    let bmp24_id = store.register_bmp_rgba32(bmp24.as_slice());
    if !bmp24_id.is_valid() { return 6; }
    let idx24 = store.find(bmp24_id);
    let img24 = store.images.as_slice()[idx24]^;
    if !img24.get_srgb8(0, 0).eq(zui_abi.Srgb8.rgb(10u8, 20u8, 30u8)) { return 7; }
    if !img24.get_srgb8(2, 0).eq(zui_abi.Srgb8.rgb(70u8, 80u8, 90u8)) { return 8; }

    // 3c. PPM P6 encode -> decode -> render exact roundtrip!
    var surf_src = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(41u64, 1u64));
    surf_src.clear(zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(32u8, 64u8, 128u8)));
    surf_src.set_linear(1, 1, zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(240u8, 120u8, 20u8)));
    surf_src.set_linear(3, 2, zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(50u8, 210u8, 90u8)));
    let ppm_bytes = surf_src.encode_ppm();
    let ppm_id = store.register_ppm_p6(ppm_bytes.as_slice());
    if !ppm_id.is_valid() { return 9; }

    var surf_dst = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(42u64, 1u64));
    surf_dst.clear(zui_abi.LinearRgba.transparent());
    var dl_ppm = zui_2d.DrawList.new();
    dl_ppm.image_rect_id(zui_abi.RectF.new(0.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), ppm_id, white);
    surf_dst.render_with_images(dl_ppm^, empty_masks.as_slice(), store^);
    if surf_dst.checksum_u64() != surf_src.checksum_u64() { return 10; }

    // Invalid BMP & PPM inputs must fail cleanly with invalid ImageId.
    let bad: Vec<u8> = Vec.new();
    if store.register_bmp_rgba32(bad.as_slice()).is_valid() { return 11; }
    if store.register_bmp_bgra32_alpha(bad.as_slice()).is_valid() { return 12; }
    if store.register_ppm_p6(bad.as_slice()).is_valid() { return 13; }
    return 0;
}

fn push_bmp_v4_2x2_header(
    out: Vec<u8>~,
    compression: u32,
    mask_r: u32,
    mask_g: u32,
    mask_b: u32,
    mask_a: u32
) {
    // BITMAPFILEHEADER (14 bytes)
    out.push(66u8); out.push(77u8);       // "BM"
    push_u32_le_test(out, 138u32);        // file size = 14 + 108 + 16
    push_u16_le_test(out, 0u16);
    push_u16_le_test(out, 0u16);
    push_u32_le_test(out, 122u32);        // pixel offset = 14 + 108
    // BITMAPV4HEADER (108 bytes)
    push_u32_le_test(out, 108u32);        // dib_size = 108 (BITMAPV4HEADER)
    push_u32_le_test(out, 2u32);          // width = 2
    push_u32_le_test(out, 2u32);          // height = +2 (bottom-up)
    push_u16_le_test(out, 1u16);          // planes = 1
    push_u16_le_test(out, 32u16);         // bpp = 32
    push_u32_le_test(out, compression);   // BI_BITFIELDS (3) or BI_RGB (0)
    push_u32_le_test(out, 16u32);         // image size
    push_u32_le_test(out, 2835u32);
    push_u32_le_test(out, 2835u32);
    push_u32_le_test(out, 0u32);
    push_u32_le_test(out, 0u32);
    push_u32_le_test(out, mask_r);        // offset 54: bV4RedMask
    push_u32_le_test(out, mask_g);        // offset 58: bV4GreenMask
    push_u32_le_test(out, mask_b);        // offset 62: bV4BlueMask
    push_u32_le_test(out, mask_a);        // offset 66: bV4AlphaMask
    push_u32_le_test(out, 0x73524742u32); // offset 70: LCS_sRGB ("BGRs")
    // bV4Endpoints (36 bytes = 9 x u32) + bV4GammaRed/Green/Blue (12 bytes = 3 x u32)
    var zi: i64 = 0;
    while zi < 12 {
        push_u32_le_test(out, 0u32);
        zi += 1;
    }
}

pub fn test_bmp32_bgrx_opaque_v4_bitfields_and_explicit_bgra_alpha() -> i32 {
    // Regression test for BMP32 BGRX opaque semantics vs explicit alpha bitmasks & explicit BGRA entry point.
    var store = zui_2d.ImageStore.new();
    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    let bg_srgb = zui_abi.Srgb8.rgb(10u8, 20u8, 40u8);
    let bg_lin = zui_abi.LinearRgba.from_srgb8_straight(bg_srgb);
    let expected_semi_green = zui_abi.LinearRgba.from_srgb8_straight(
        zui_abi.Srgb8.rgba(0u8, 255u8, 0u8, 128u8)
    ).over(bg_lin).to_srgb8_straight();

    // 1. Standard 40-byte BI_RGB 32-bit BGRX (`00 00 FF 00` red with reserved byte 0x00)
    //    decoded via register_bmp_rgba32 -> MUST render opaque red (255, 0, 0), NOT dark blue!
    var bgrx: Vec<u8> = Vec.new();
    bgrx.push(66u8); bgrx.push(77u8);
    push_u32_le_test(bgrx~, 70u32);
    push_u16_le_test(bgrx~, 0u16);
    push_u16_le_test(bgrx~, 0u16);
    push_u32_le_test(bgrx~, 54u32);
    push_u32_le_test(bgrx~, 40u32); // BITMAPINFOHEADER
    push_u32_le_test(bgrx~, 2u32);
    push_u32_le_test(bgrx~, 2u32);
    push_u16_le_test(bgrx~, 1u16);
    push_u16_le_test(bgrx~, 32u16);
    push_u32_le_test(bgrx~, 0u32);  // BI_RGB
    push_u32_le_test(bgrx~, 16u32);
    push_u32_le_test(bgrx~, 2835u32);
    push_u32_le_test(bgrx~, 2835u32);
    push_u32_le_test(bgrx~, 0u32);
    push_u32_le_test(bgrx~, 0u32);
    // Stored row 0 (bottom y=1): BGRX Blue (FF 00 00 00), BGRX Red w/ non-zero reserved byte (00 00 FF 80)
    bgrx.push(255u8); bgrx.push(0u8); bgrx.push(0u8); bgrx.push(0u8);
    bgrx.push(0u8); bgrx.push(0u8); bgrx.push(255u8); bgrx.push(128u8);
    // Stored row 1 (top y=0): BGRX Red (00 00 FF 00), BGRX Green (00 FF 00 00)
    bgrx.push(0u8); bgrx.push(0u8); bgrx.push(255u8); bgrx.push(0u8);
    bgrx.push(0u8); bgrx.push(255u8); bgrx.push(0u8); bgrx.push(0u8);

    let bgrx_id = store.register_bmp_rgba32(bgrx.as_slice());
    if !bgrx_id.is_valid() { return 1; }
    var surf1 = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(43u64, 1u64));
    surf1.clear(bg_lin);
    var dl1 = zui_2d.DrawList.new();
    dl1.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), bgrx_id, white);
    surf1.render_with_images(dl1^, empty_masks.as_slice(), store^);

    // Top-left (1,1): opaque red (255, 0, 0), NOT dark blue (10, 20, 40)!
    let s1_tl = surf1.get_srgb8(1, 1);
    let s1_tr = surf1.get_srgb8(2, 1);
    let s1_bl = surf1.get_srgb8(1, 2);
    let s1_br = surf1.get_srgb8(2, 2);
    if s1_tl.r != 255u8 || s1_tl.g != 0u8 || s1_tl.b != 0u8 || s1_tl.a != 255u8 { return 2; }
    if s1_tr.r != 0u8 || s1_tr.g != 255u8 || s1_tr.b != 0u8 || s1_tr.a != 255u8 { return 3; }
    if s1_bl.r != 0u8 || s1_bl.g != 0u8 || s1_bl.b != 255u8 || s1_bl.a != 255u8 { return 4; }
    // Reserved byte 0x80 must also remain opaque red (255, 0, 0), NOT semi-transparent!
    if s1_br.r != 255u8 || s1_br.g != 0u8 || s1_br.b != 0u8 || s1_br.a != 255u8 { return 5; }
    // Outside image stays untouched background dark blue.
    if !surf1.get_srgb8(0, 0).eq(bg_srgb) { return 6; }

    // 2a. Explicit BITMAPV4HEADER (dib_size == 108) + BI_BITFIELDS (compression == 3)
    //     with explicit a_mask = 0xFF000000:
    //       TL: opaque red (255, 0, 0, 255)
    //       TR: semi-transparent green edge (0, 255, 0, 128)
    //       BL: fully transparent blue (0, 0, 255, 0) -> leaves dark blue bg untouched!
    //       BR: opaque white (255, 255, 255, 255)
    var v4_bf: Vec<u8> = Vec.new();
    push_bmp_v4_2x2_header(v4_bf~, 3u32, 0x00FF0000u32, 0x0000FF00u32, 0x000000FFu32, 0xFF000000u32);
    // Stored row 0 (bottom y=1): transparent blue (FF 00 00 00), opaque white (FF FF FF FF)
    v4_bf.push(255u8); v4_bf.push(0u8); v4_bf.push(0u8); v4_bf.push(0u8);
    v4_bf.push(255u8); v4_bf.push(255u8); v4_bf.push(255u8); v4_bf.push(255u8);
    // Stored row 1 (top y=0): opaque red (00 00 FF FF), semi-transparent green (00 FF 00 80)
    v4_bf.push(0u8); v4_bf.push(0u8); v4_bf.push(255u8); v4_bf.push(255u8);
    v4_bf.push(0u8); v4_bf.push(255u8); v4_bf.push(0u8); v4_bf.push(128u8);

    let v4_bf_id = store.register_bmp_rgba32(v4_bf.as_slice());
    if !v4_bf_id.is_valid() { return 7; }
    var surf2 = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(44u64, 1u64));
    surf2.clear(bg_lin);
    var dl2 = zui_2d.DrawList.new();
    dl2.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), v4_bf_id, white);
    surf2.render_with_images(dl2^, empty_masks.as_slice(), store^);

    let s2_tl = surf2.get_srgb8(1, 1);
    let s2_tr = surf2.get_srgb8(2, 1);
    let s2_bl = surf2.get_srgb8(1, 2);
    let s2_br = surf2.get_srgb8(2, 2);
    if s2_tl.r != 255u8 || s2_tl.g != 0u8 || s2_tl.b != 0u8 || s2_tl.a != 255u8 { return 8; }
    if !s2_tr.eq(expected_semi_green) { return 9; }
    if s2_tr.g < 180u8 || s2_tr.g > 195u8 || s2_tr.b <= 10u8 || s2_tr.b >= 40u8 { return 10; }
    if !s2_bl.eq(bg_srgb) { return 11; }
    if s2_br.r != 255u8 || s2_br.g != 255u8 || s2_br.b != 255u8 || s2_br.a != 255u8 { return 12; }

    // 2b. Explicit BITMAPV4HEADER (dib_size == 108) + BI_RGB (compression == 0) with a_mask = 0xFF000000
    //     MUST also preserve real alpha; whereas BITMAPV4HEADER with a_mask = 0 MUST decode opaque!
    var v4_rgb_alpha: Vec<u8> = Vec.new();
    push_bmp_v4_2x2_header(v4_rgb_alpha~, 0u32, 0u32, 0u32, 0u32, 0xFF000000u32);
    v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(0u8);
    v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(255u8);
    v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(255u8);
    v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(255u8); v4_rgb_alpha.push(0u8); v4_rgb_alpha.push(128u8);

    let v4_rgb_a_id = store.register_bmp_rgba32(v4_rgb_alpha.as_slice());
    if !v4_rgb_a_id.is_valid() { return 13; }
    var surf2b = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(45u64, 1u64));
    surf2b.clear(bg_lin);
    var dl2b = zui_2d.DrawList.new();
    dl2b.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), v4_rgb_a_id, white);
    surf2b.render_with_images(dl2b^, empty_masks.as_slice(), store^);
    if surf2b.get_srgb8(1, 1).r != 255u8 || surf2b.get_srgb8(1, 1).g != 0u8 || surf2b.get_srgb8(1, 1).b != 0u8 { return 14; }
    if !surf2b.get_srgb8(2, 1).eq(expected_semi_green) { return 15; }
    if !surf2b.get_srgb8(1, 2).eq(bg_srgb) { return 16; }

    var v4_no_alpha: Vec<u8> = Vec.new();
    push_bmp_v4_2x2_header(v4_no_alpha~, 3u32, 0x00FF0000u32, 0x0000FF00u32, 0x000000FFu32, 0u32);
    v4_no_alpha.push(255u8); v4_no_alpha.push(0u8); v4_no_alpha.push(0u8); v4_no_alpha.push(0u8);
    v4_no_alpha.push(255u8); v4_no_alpha.push(255u8); v4_no_alpha.push(255u8); v4_no_alpha.push(0u8);
    v4_no_alpha.push(0u8); v4_no_alpha.push(0u8); v4_no_alpha.push(255u8); v4_no_alpha.push(0u8);
    v4_no_alpha.push(0u8); v4_no_alpha.push(255u8); v4_no_alpha.push(0u8); v4_no_alpha.push(0u8);
    let v4_no_a_id = store.register_bmp_rgba32(v4_no_alpha.as_slice());
    if !v4_no_a_id.is_valid() { return 17; }
    var surf2c = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(46u64, 1u64));
    surf2c.clear(bg_lin);
    var dl2c = zui_2d.DrawList.new();
    dl2c.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), v4_no_a_id, white);
    surf2c.render_with_images(dl2c^, empty_masks.as_slice(), store^);
    if surf2c.get_srgb8(1, 1).r != 255u8 || surf2c.get_srgb8(1, 1).g != 0u8 || surf2c.get_srgb8(1, 1).b != 0u8 { return 18; }

    // 3. Dedicated register_bmp_bgra32_alpha with 40-byte BI_RGB 32-bit BGRA carrying
    //    opaque red (255), semi-transparent green (128), transparent blue (0), opaque yellow (255).
    var bgra: Vec<u8> = Vec.new();
    bgra.push(66u8); bgra.push(77u8);
    push_u32_le_test(bgra~, 70u32);
    push_u16_le_test(bgra~, 0u16);
    push_u16_le_test(bgra~, 0u16);
    push_u32_le_test(bgra~, 54u32);
    push_u32_le_test(bgra~, 40u32); // BITMAPINFOHEADER
    push_u32_le_test(bgra~, 2u32);
    push_u32_le_test(bgra~, 2u32);
    push_u16_le_test(bgra~, 1u16);
    push_u16_le_test(bgra~, 32u16);
    push_u32_le_test(bgra~, 0u32);  // BI_RGB
    push_u32_le_test(bgra~, 16u32);
    push_u32_le_test(bgra~, 2835u32);
    push_u32_le_test(bgra~, 2835u32);
    push_u32_le_test(bgra~, 0u32);
    push_u32_le_test(bgra~, 0u32);
    // Stored row 0 (bottom y=1): transparent blue (FF 00 00 00), opaque yellow (00 FF FF FF)
    bgra.push(255u8); bgra.push(0u8); bgra.push(0u8); bgra.push(0u8);
    bgra.push(0u8); bgra.push(255u8); bgra.push(255u8); bgra.push(255u8);
    // Stored row 1 (top y=0): opaque red (00 00 FF FF), semi-transparent green (00 FF 00 80)
    bgra.push(0u8); bgra.push(0u8); bgra.push(255u8); bgra.push(255u8);
    bgra.push(0u8); bgra.push(255u8); bgra.push(0u8); bgra.push(128u8);

    let bgra_id = store.register_bmp_bgra32_alpha(bgra.as_slice());
    if !bgra_id.is_valid() { return 19; }
    var surf3 = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(47u64, 1u64));
    surf3.clear(bg_lin);
    var dl3 = zui_2d.DrawList.new();
    dl3.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), bgra_id, white);
    surf3.render_with_images(dl3^, empty_masks.as_slice(), store^);

    let s3_tl = surf3.get_srgb8(1, 1);
    let s3_tr = surf3.get_srgb8(2, 1);
    let s3_bl = surf3.get_srgb8(1, 2);
    let s3_br = surf3.get_srgb8(2, 2);
    if s3_tl.r != 255u8 || s3_tl.g != 0u8 || s3_tl.b != 0u8 || s3_tl.a != 255u8 { return 20; }
    if !s3_tr.eq(expected_semi_green) { return 21; }
    if !s3_bl.eq(bg_srgb) { return 22; }
    if s3_br.r != 255u8 || s3_br.g != 255u8 || s3_br.b != 0u8 || s3_br.a != 255u8 { return 23; }

    // Decoding the EXACT SAME mixed-alpha 40-byte BI_RGB buffer via register_bmp_rgba32 MUST STILL
    // treat it as opaque BGRX (proving ZERO pixel-scanning heuristic!).
    let no_guess_id = store.register_bmp_rgba32(bgra.as_slice());
    if !no_guess_id.is_valid() { return 24; }
    var surf3_opaque = zui_2d.SoftwareSurface.new(4, 4, 1.0, zui_abi.SurfaceId.new(48u64, 1u64));
    surf3_opaque.clear(bg_lin);
    var dl3_opaque = zui_2d.DrawList.new();
    dl3_opaque.image_rect_id(zui_abi.RectF.new(1.0, 1.0, 2.0, 2.0), zui_abi.RectF.zero(), no_guess_id, white);
    surf3_opaque.render_with_images(dl3_opaque^, empty_masks.as_slice(), store^);
    let ng_tr = surf3_opaque.get_srgb8(2, 1);
    let ng_bl = surf3_opaque.get_srgb8(1, 2);
    if ng_tr.r != 0u8 || ng_tr.g != 255u8 || ng_tr.b != 0u8 || ng_tr.a != 255u8 { return 25; }
    if ng_bl.r != 0u8 || ng_bl.g != 0u8 || ng_bl.b != 255u8 || ng_bl.a != 255u8 { return 26; }
    return 0;
}

pub fn test_nested_scroll_viewport_clip_and_transform_stack() -> i32 {
    // Test 4: Nested scroll viewport clip stack:
    //   Outer PushClip [10, 80) x [10, 60)
    //     -> Outer scroll PushTransform(-12, -8)
    //       -> Inner PushClip (16, 12, 44, 36) => world [4, 48) x [4, 40)
    //          => intersection with outer clip is STRICTLY [10, 48) x [10, 40)!
    //         -> Inner scroll PushTransform(-6, -4) => cumulative translate(-18, -12)
    //           -> FillRect + ImageRect inside & overflowing both clips!
    var store = zui_2d.ImageStore.new();
    let quad_rgba = make_quadrant_rgba_8x8();
    let quad_id = store.register_rgba(8, 8, quad_rgba.as_slice());
    if !quad_id.is_valid() { return 1; }

    let bg_srgb = zui_abi.Srgb8.rgb(20u8, 24u8, 36u8);
    let bg_lin = zui_abi.LinearRgba.from_srgb8_straight(bg_srgb);
    let green = zui_abi.LinearRgba.from_straight(0.0f32, 0.8f32, 0.2f32, 1.0f32);
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    let cyan = zui_abi.LinearRgba.from_straight(0.0f32, 1.0f32, 1.0f32, 1.0f32);

    var surf = zui_2d.SoftwareSurface.new(100, 80, 1.0, zui_abi.SurfaceId.new(50u64, 1u64));
    surf.clear(bg_lin);

    var dl = zui_2d.DrawList.new();
    dl.push_clip(zui_abi.RectF.new(10.0, 10.0, 70.0, 50.0), zui_abi.CornerRadiiF.zero());
    dl.push_transform(zui_abi.Transform2D.translate(-12.0, -8.0));
    dl.push_clip(zui_abi.RectF.new(16.0, 12.0, 44.0, 36.0), zui_abi.CornerRadiiF.zero());
    dl.push_transform(zui_abi.Transform2D.translate(-6.0, -4.0));
    // FillRect local (20, 14, 70, 56) -> world [2, 72) x [2, 62), clipped strictly to [10, 48) x [10, 40).
    dl.fill_rect(zui_abi.RectF.new(20.0, 14.0, 70.0, 56.0), zui_abi.CornerRadiiF.zero(), green);
    // ImageRect 1 local (34, 24, 16, 16) -> world [16, 32) x [12, 28) (fully inside intersection).
    dl.image_rect_id(zui_abi.RectF.new(34.0, 24.0, 16.0, 16.0), zui_abi.RectF.zero(), quad_id, white);
    // ImageRect 2 local (58, 24, 20, 16) -> world [40, 60) x [12, 28) (right side [48, 60) clipped out by inner clip!).
    dl.image_rect_id(zui_abi.RectF.new(58.0, 24.0, 20.0, 16.0), zui_abi.RectF.zero(), quad_id, white);
    dl.pop_transform();
    dl.pop_clip();
    dl.pop_transform();
    dl.pop_clip();

    // Post-pop unclipped & unshifted marker at (2, 2, 4, 4).
    dl.fill_rect(zui_abi.RectF.new(2.0, 2.0, 4.0, 4.0), zui_abi.CornerRadiiF.zero(), cyan);

    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    surf.render_with_images(dl^, empty_masks.as_slice(), store^);

    // Exhaustively scan ALL 100x80 pixels: every pixel outside intersection [10,48)x[10,40)
    // and outside marker [2,6)x[2,6) MUST be strictly untouched sentinel background!
    var y: i64 = 0;
    while y < 80 {
        var x: i64 = 0;
        while x < 100 {
            let in_inter = x >= 10 && x < 48 && y >= 10 && y < 40;
            let in_marker = x >= 2 && x < 6 && y >= 2 && y < 6;
            if !in_inter && !in_marker {
                if !surf.get_srgb8(x, y).eq(bg_srgb) {
                    return 2;
                }
            }
            x += 1;
        }
        y += 1;
    }

    // Verify exact shifted coordinates of ImageRect 1 at world [16, 32) x [12, 28):
    // TL (18, 14) = Red, TR (29, 14) = Green, BL (18, 25) = Blue, BR (29, 25) = White.
    if surf.get_srgb8(18, 14).r != 255u8 || surf.get_srgb8(18, 14).g != 0u8 { return 3; }
    if surf.get_srgb8(29, 14).g != 255u8 || surf.get_srgb8(29, 14).r != 0u8 { return 4; }
    if surf.get_srgb8(18, 25).b != 255u8 || surf.get_srgb8(18, 25).r != 0u8 { return 5; }
    if surf.get_srgb8(29, 25).r != 255u8 || surf.get_srgb8(29, 25).b != 255u8 { return 6; }

    // Verify ImageRect 2 visible left half at (42, 14) is Red, and clipped pixel at (48, 14) is exact bg!
    if surf.get_srgb8(42, 14).r != 255u8 || surf.get_srgb8(42, 14).g != 0u8 { return 7; }
    if !surf.get_srgb8(48, 14).eq(bg_srgb) { return 8; }

    // Verify post-pop marker at (3, 3) is Cyan!
    let mk = surf.get_srgb8(3, 3);
    if mk.r != 0u8 || mk.g != 255u8 || mk.b != 255u8 { return 9; }
    return 0;
}

pub fn test_missing_and_removed_image_id_graceful_fallback() -> i32 {
    // Test 5: Missing / removed / wrong-rev ImageId gracefully falls back to tinted rect without panic/OOB.
    var store = zui_2d.ImageStore.new();
    var red_px: Vec<u8> = Vec.new();
    red_px.push(255u8); red_px.push(0u8); red_px.push(0u8); red_px.push(255u8);
    var green_px: Vec<u8> = Vec.new();
    green_px.push(0u8); green_px.push(255u8); green_px.push(0u8); green_px.push(255u8);

    let id1 = store.register_rgba(1, 1, red_px.as_slice());
    let id2 = store.register_rgba(1, 1, green_px.as_slice());
    if !id1.is_valid() || !id2.is_valid() { return 1; }
    if store.count() != 2 { return 2; }
    if store.find(id1) < 0 || store.find(id2) < 0 { return 3; }

    // Wrong rev must NOT match or remove!
    let wrong_rev = zui_2d.ImageId.new(id2.id, id2.rev + 77u64);
    if store.find(wrong_rev) >= 0 { return 4; }
    if store.remove(wrong_rev) { return 5; }

    // Remove id1 cleanly; double-remove returns false; id2 stays intact.
    if !store.remove(id1) { return 6; }
    if store.remove(id1) { return 7; }
    if store.count() != 1 { return 8; }
    if store.find(id1) >= 0 || store.find(id2) < 0 { return 9; }

    let fallback_tint = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(120u8, 80u8, 200u8));
    let white = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    var dl = zui_2d.DrawList.new();
    // Invalid ID (0), unknown ID (99999), removed id1, and live id2
    dl.image_rect(zui_abi.RectF.new(0.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), 0u64, fallback_tint);
    dl.image_rect(zui_abi.RectF.new(4.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), 99999u64, fallback_tint);
    dl.image_rect_id(zui_abi.RectF.new(8.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), id1, fallback_tint);
    dl.image_rect_id(zui_abi.RectF.new(12.0, 0.0, 4.0, 4.0), zui_abi.RectF.zero(), id2, white);

    var surf = zui_2d.SoftwareSurface.new(16, 4, 1.0, zui_abi.SurfaceId.new(60u64, 1u64));
    surf.clear(zui_abi.LinearRgba.transparent());
    let empty_masks: Vec<zui_abi.GlyphMask> = Vec.new();
    surf.render_with_images(dl^, empty_masks.as_slice(), store^);

    let expected_fb = zui_abi.Srgb8.rgb(120u8, 80u8, 200u8);
    if !surf.get_srgb8(1, 1).eq(expected_fb) { return 10; }
    if !surf.get_srgb8(5, 1).eq(expected_fb) { return 11; }
    if !surf.get_srgb8(9, 1).eq(expected_fb) { return 12; }
    // Live id2 renders its real green pixel!
    if !surf.get_srgb8(13, 1).eq(zui_abi.Srgb8.rgb(0u8, 255u8, 0u8)) { return 13; }

    // Backwards-compatible `render` without ImageStore renders graceful fallback tint for all ops.
    var surf_compat = zui_2d.SoftwareSurface.new(16, 4, 1.0, zui_abi.SurfaceId.new(61u64, 1u64));
    surf_compat.clear(zui_abi.LinearRgba.transparent());
    surf_compat.render(dl^, empty_masks.as_slice());
    if !surf_compat.get_srgb8(13, 1).eq(zui_abi.Srgb8.rgb(255u8, 255u8, 255u8)) { return 14; }
    return 0;
}



