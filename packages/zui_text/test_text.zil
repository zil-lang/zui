// Comprehensive test suite for `zui_text` (v0.6.2 Shared Text Engine + GM Rule #3).

import std.env as env;
import std.io as io;
import zui_abi;
import lib as zui_text;

// Test-only Linux dynamic loader for FreeType + HarfBuzz (NEVER compiled into library consumers like Win64!).
extern "C" fn dlopen(filename: u8^&, flags: i32) -> c_handle;
extern "C" fn dlsym(handle: c_handle, symbol: u8^&) -> c_handle;

fn test_make_cstr(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
}

fn test_dlopen_str(name: [u8]^) -> c_handle {
    let cs = test_make_cstr(name);
    let sl = cs.as_slice();
    trust { return dlopen(sl[0].^&, 1); }
}

fn test_dlsym_str(lib: c_handle, sym: [u8]^) -> c_handle {
    if lib == c_null() { return c_null(); }
    let cs = test_make_cstr(sym);
    let sl = cs.as_slice();
    trust { return dlsym(lib, sl[0].^&); }
}

fn load_linux_ft_hb_libs() -> zui_text.NativeFontLibTable {
    let ft_dl = test_dlopen_str("libfreetype.so.6");
    let hb_dl = test_dlopen_str("libharfbuzz.so.0");
    let cs_close = test_make_cstr("dlclose");
    let sl_close = cs_close.as_slice();
    var sym_close: c_handle = c_null();
    trust { sym_close = dlsym(c_null(), sl_close[0].^&); }
    return zui_text.NativeFontLibTable {
        ft_dl: ft_dl,
        hb_dl: hb_dl,
        sym_close_lib: sym_close,
        sym_ft_init: test_dlsym_str(ft_dl, "FT_Init_FreeType"),
        sym_ft_done: test_dlsym_str(ft_dl, "FT_Done_FreeType"),
        sym_ft_new_face: test_dlsym_str(ft_dl, "FT_New_Face"),
        sym_ft_done_face: test_dlsym_str(ft_dl, "FT_Done_Face"),
        sym_ft_set_pixel_sizes: test_dlsym_str(ft_dl, "FT_Set_Pixel_Sizes"),
        sym_ft_get_char_index: test_dlsym_str(ft_dl, "FT_Get_Char_Index"),
        sym_ft_load_glyph: test_dlsym_str(ft_dl, "FT_Load_Glyph"),
        sym_ft_get_kerning: test_dlsym_str(ft_dl, "FT_Get_Kerning"),
        sym_hb_ft_font_create: test_dlsym_str(hb_dl, "hb_ft_font_create_referenced"),
        sym_hb_font_destroy: test_dlsym_str(hb_dl, "hb_font_destroy"),
        sym_hb_buf_create: test_dlsym_str(hb_dl, "hb_buffer_create"),
        sym_hb_buf_destroy: test_dlsym_str(hb_dl, "hb_buffer_destroy"),
        sym_hb_buf_add_utf8: test_dlsym_str(hb_dl, "hb_buffer_add_utf8"),
        sym_hb_buf_guess: test_dlsym_str(hb_dl, "hb_buffer_guess_segment_properties"),
        sym_hb_buf_set_dir: test_dlsym_str(hb_dl, "hb_buffer_set_direction"),
        sym_hb_shape: test_dlsym_str(hb_dl, "hb_shape"),
        sym_hb_get_infos: test_dlsym_str(hb_dl, "hb_buffer_get_glyph_infos"),
        sym_hb_get_pos: test_dlsym_str(hb_dl, "hb_buffer_get_glyph_positions"),
    };
}

// Helper to build byte slices with explicit UTF-8 codepoints when needed.
fn push_bytes(dst: Vec<u8>~, s: [u8]^) {
    var i: i64 = 0;
    while i < s.len() {
        dst.push(s[i]);
        i += 1;
    }
}

fn try_register_font(fonts: zui_text.FontRegistry~, family: [u8]^, path: [u8]^, weight: u16) -> Option<zui_abi.FontFaceId> {
    return fonts.register_font_file(family, path, weight, false) match {
        .ok(id) => Option.Some(id),
        .err(_) => Option.None(),
    };
}

// Discover and register a real system Latin sans font (never procedural, never silent skip).
// Checks ZUI_LATIN_FONT first, then falls back across standard Linux distribution paths.
fn register_portable_latin_sans(fonts: zui_text.FontRegistry~) -> Option<zui_abi.FontFaceId> {
    env.get("ZUI_LATIN_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                try_register_font(fonts, "ZUI Latin (env)", p.as_slice(), 400u16) match {
                    Option.Some(id) => { return Option.Some(id); },
                    Option.None() => {},
                };
            }
        },
        Option.None() => {},
    };

    try_register_font(fonts, "DejaVu Sans", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans", "/usr/share/fonts/TTF/DejaVuSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans", "/usr/share/fonts/dejavu/DejaVuSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans", "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Sans", "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Sans", "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Sans", "/usr/share/fonts/liberation-sans/LiberationSans-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans", "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans", "/usr/share/fonts/noto/NotoSans-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "FreeSans", "/usr/share/fonts/truetype/freefont/FreeSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "FreeSans", "/usr/share/fonts/gnu-free/FreeSans.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    return Option.None();
}

// Discover and register a real system Latin monospace font, falling back to Latin sans if no mono exists.
fn register_portable_latin_mono(fonts: zui_text.FontRegistry~) -> Option<zui_abi.FontFaceId> {
    try_register_font(fonts, "DejaVu Sans Mono", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans Mono", "/usr/share/fonts/TTF/DejaVuSansMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans Mono", "/usr/share/fonts/dejavu/DejaVuSansMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "DejaVu Sans Mono", "/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Mono", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Mono", "/usr/share/fonts/truetype/liberation2/LiberationMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Liberation Mono", "/usr/share/fonts/liberation-mono/LiberationMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans Mono", "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "FreeMono", "/usr/share/fonts/truetype/freefont/FreeMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    return register_portable_latin_sans(fonts);
}

fn try_noto_and_source_han_cjk(fonts: zui_text.FontRegistry~, prefer_bold: bool) -> Option<zui_abi.FontFaceId> {
    if prefer_bold {
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
    }
    try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK SC", "/usr/share/fonts/opentype/noto/NotoSansCJKsc-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Sans CJK SC", "/usr/share/fonts/noto-cjk/NotoSansCJKsc-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    if !prefer_bold {
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
        try_register_font(fonts, "Noto Sans CJK", "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Bold.ttc", 700u16) match {
            Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
        };
    }
    try_register_font(fonts, "Noto Serif CJK", "/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Noto Serif CJK", "/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc", 700u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Source Han Sans SC", "/usr/share/fonts/opentype/adobe-source-han-sans/SourceHanSansSC-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Source Han Sans SC", "/usr/share/fonts/adobe-source-han-sans/SourceHanSansSC-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Source Han Sans CN", "/usr/share/fonts/adobe-source-han-sans/SourceHanSansCN-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Source Han Sans SC", "/usr/share/fonts/OTF/SourceHanSansSC-Regular.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    return Option.None();
}

fn try_wqy_and_fallback_cjk(fonts: zui_text.FontRegistry~) -> Option<zui_abi.FontFaceId> {
    try_register_font(fonts, "WenQuanYi Zen Hei", "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "WenQuanYi Zen Hei", "/usr/share/fonts/wqy-zenhei/wqy-zenhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "WenQuanYi Zen Hei", "/usr/share/fonts/wenquanyi/wqy-zenhei/wqy-zenhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "WenQuanYi Micro Hei", "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "WenQuanYi Micro Hei", "/usr/share/fonts/wqy-microhei/wqy-microhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "WenQuanYi Micro Hei", "/usr/share/fonts/wenquanyi/wqy-microhei/wqy-microhei.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Droid Sans Fallback", "/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Droid Sans Fallback", "/usr/share/fonts/truetype/droid/DroidSansFallback.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "Droid Sans Fallback", "/usr/share/fonts/droid/DroidSansFallbackFull.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "AR PL UMing", "/usr/share/fonts/truetype/arphic/uming.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "AR PL UKai", "/usr/share/fonts/truetype/arphic/ukai.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "AR PL UMing", "/usr/share/fonts/cjkuni-uming/uming.ttc", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "GNU Unifont", "/usr/share/fonts/opentype/unifont/unifont.otf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font(fonts, "GNU Unifont", "/usr/share/fonts/truetype/unifont/unifont.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    return Option.None();
}

// Discover and register a real system CJK font (never procedural, never silent skip).
// Checks ZUI_CJK_FONT first, then falls back across standard Linux CJK fonts.
fn register_portable_cjk_font(fonts: zui_text.FontRegistry~, prefer_otf: bool) -> Option<zui_abi.FontFaceId> {
    env.get("ZUI_CJK_FONT") match {
        Option.Some(p) => {
            if p.len() > 0 {
                let w: u16 = if prefer_otf { 700u16 } else { 400u16 };
                try_register_font(fonts, "ZUI CJK (env)", p.as_slice(), w) match {
                    Option.Some(id) => { return Option.Some(id); },
                    Option.None() => {
                        let _ = io.eprintln("WARN: ZUI_CJK_FONT set but failed to load; trying standard Linux CJK font paths");
                    },
                };
            }
        },
        Option.None() => {},
    };

    if prefer_otf {
        try_noto_and_source_han_cjk(fonts, true) match {
            Option.Some(id) => { return Option.Some(id); },
            Option.None() => {},
        };
        return try_wqy_and_fallback_cjk(fonts);
    }

    try_wqy_and_fallback_cjk(fonts) match {
        Option.Some(id) => { return Option.Some(id); },
        Option.None() => {},
    };
    return try_noto_and_source_han_cjk(fonts, false);
}

fn ensure_portable_default_fonts() -> zui_text.FontRegistry {
    var fonts = zui_text.FontRegistry.with_native_libs(true, load_linux_ft_hb_libs());
    register_portable_latin_sans(fonts~) match {
        Option.Some(id) => { fonts.add_fallback(id); },
        Option.None() => {},
    };
    register_portable_cjk_font(fonts~, false) match {
        Option.Some(id) => { fonts.add_fallback(id); },
        Option.None() => {},
    };
    if fonts.face_count() == 0 {
        let pf = fonts.register_procedural_font("ZUI Procedural", 400u16, false);
        fonts.add_fallback(pf);
    }
    return fonts;
}

// Test 1: Exact v0.6.2 §5.6 test vector `"A😀中"` + mid-UTF-8 / mid-surrogate rejection.
pub fn test_offset_map_v062_vector_and_boundaries() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    let text = "A😀中"; // 'A'(1B,1u16), '😀'(4B,2u16), '中'(3B,1u16) => total 8B, 4u16, 3 scalars, 3 graphemes
    let om = zui_text.OffsetMap.build(text, 7u64, provider^) match {
        .ok(m) => m,
        .err(_) => { return 1; }
    };

    if om.doc_rev != 7u64 { return 2; }
    if om.byte_len != 8 || om.utf16_len != 4 || om.scalar_len != 3 || om.grapheme_len != 3 { return 3; }

    // Exact v0.6.2 §5.6 check: after emoji -> UTF-8 byte = 5, UTF-16 = 3, Unicode scalar = 2!
    let after_emoji = om.from_utf8_byte(5) match {
        .ok(c) => c,
        .err(_) => { return 4; }
    };
    if after_emoji.utf8_byte != 5 || after_emoji.utf16_unit != 3 || after_emoji.scalar_index != 2 || after_emoji.grapheme_index != 2 {
        return 5;
    }

    // Round-trip via UTF-16 and scalar and grapheme
    let b_from_u16 = om.utf16_to_utf8(3) match { .ok(v) => v, .err(_) => { return 6; } };
    let u16_from_b = om.utf8_to_utf16(5) match { .ok(v) => v, .err(_) => { return 7; } };
    let b_from_sc = om.scalar_to_utf8(2) match { .ok(v) => v, .err(_) => { return 8; } };
    let b_from_gr = om.grapheme_to_utf8(2) match { .ok(v) => v, .err(_) => { return 9; } };
    if b_from_u16 != 5 || u16_from_b != 3 || b_from_sc != 5 || b_from_gr != 5 { return 10; }

    // Reject slicing mid-codepoint (inside 4-byte emoji at bytes 2,3,4 and inside 3-byte '中' at bytes 6,7)
    let bad_bytes = [2, 3, 4, 6, 7];
    var i: i64 = 0;
    while i < 5 {
        let bb = bad_bytes[i];
        if om.is_utf8_boundary(bb) { return 11; }
        let res = om.from_utf8_byte(bb);
        let rejected = res match {
            .ok(_) => false,
            .err(e) => e match { zui_text.OffsetError.NotUtf8Boundary => true, _ => false },
        };
        if !rejected { return 12; }
        i += 1;
    }

    // Reject mid-surrogate UTF-16 offset (2 is middle of '😀' surrogate pair [1..3))
    let bad_u16 = om.from_utf16(2) match {
        .ok(_) => false,
        .err(e) => e match { zui_text.OffsetError.InvalidIndex => true, _ => false },
    };
    if !bad_u16 { return 13; }

    // Reject out-of-bounds
    let oob = om.from_utf8_byte(9) match {
        .ok(_) => false,
        .err(e) => e match { zui_text.OffsetError.OutOfBounds => true, _ => false },
    };
    if !oob { return 14; }

    return 0;
}

// Test 2: UAX #29 Grapheme Cluster Segmentation (ASCII, CJK, CRLF, combining mark, Emoji ZWJ, RI pair, Hangul) + caret motion.
pub fn test_uax29_grapheme_clusters_and_caret_motion() -> i32 {
    let p = zui_text.UnicodeProvider.builtin();

    // 1. ASCII "abc" -> 3 clusters [0, 1, 2, 3]
    let g_ascii = p.grapheme_boundaries("abc");
    if g_ascii.len() != 4 || g_ascii.as_slice()[1] != 1 || g_ascii.as_slice()[2] != 2 || g_ascii.as_slice()[3] != 3 {
        return 1;
    }

    // 2. CJK "中文" -> 2 clusters [0, 3, 6]
    let g_cjk = p.grapheme_boundaries("中文");
    if g_cjk.len() != 3 || g_cjk.as_slice()[1] != 3 || g_cjk.as_slice()[2] != 6 {
        return 2;
    }

    // 3. CRLF "a\r\nb" -> 3 clusters [0, 1, 3, 4] (CR+LF never split!)
    var crlf: Vec<u8> = Vec.new();
    crlf.push(97u8); // 'a'
    crlf.push(13u8); // '\r'
    crlf.push(10u8); // '\n'
    crlf.push(98u8); // 'b'
    let g_crlf = p.grapheme_boundaries(crlf.as_slice());
    if g_crlf.len() != 4 || g_crlf.as_slice()[1] != 1 || g_crlf.as_slice()[2] != 3 || g_crlf.as_slice()[3] != 4 {
        return 3;
    }

    // 4. Combining acute accent "e\u{0301}x" (e = 0x65, U+0301 = 0xCC 0x81, x = 0x78) -> 2 clusters [0, 3, 4]
    var comb: Vec<u8> = Vec.new();
    comb.push(0x65u8);
    comb.push(0xCCu8);
    comb.push(0x81u8);
    comb.push(0x78u8);
    let g_comb = p.grapheme_boundaries(comb.as_slice());
    if g_comb.len() != 3 || g_comb.as_slice()[1] != 3 || g_comb.as_slice()[2] != 4 {
        return 4;
    }

    // 5. Emoji ZWJ family "👨‍👩‍👧" (18 UTF-8 bytes) -> 1 single grapheme cluster [0, 18]!
    let family = "👨‍👩‍👧";
    let g_fam = p.grapheme_boundaries(family);
    if family.len() != 18 { return 5; }
    if g_fam.len() != 2 || g_fam.as_slice()[0] != 0 || g_fam.as_slice()[1] != 18 {
        return 6;
    }

    // 6. Regional Indicator pair "🇯🇵" (8 bytes) -> 1 cluster [0, 8]
    let flag = "🇯🇵";
    let g_flag = p.grapheme_boundaries(flag);
    if g_flag.len() != 2 || g_flag.as_slice()[1] != 8 {
        return 7;
    }

    // 7. Caret grapheme movement over "e\u{0301}👨‍👩‍👧中" (3 clusters: [0..3], [3..21], [21..24])
    var seq: Vec<u8> = Vec.new();
    seq.push(0x65u8); seq.push(0xCCu8); seq.push(0x81u8); // e + combining acute (3B)
    push_bytes(seq~, family);                              // 👨‍👩‍👧 (18B)
    push_bytes(seq~, "中");                                // 中 (3B)
    let sl = seq.as_slice();
    if zui_text.move_caret_grapheme(sl, 0, 1, p^) != 3 { return 8; }
    if zui_text.move_caret_grapheme(sl, 3, 1, p^) != 21 { return 9; }
    if zui_text.move_caret_grapheme(sl, 21, 1, p^) != 24 { return 10; }
    if zui_text.move_caret_grapheme(sl, 24, -1, p^) != 21 { return 11; }
    if zui_text.move_caret_grapheme(sl, 21, -1, p^) != 3 { return 12; }
    if zui_text.move_caret_grapheme(sl, 3, -1, p^) != 0 { return 13; }

    return 0;
}

// Test 3: UAX #24 Script runs (Inherited/Common context resolution) & GM Rule #3 UnicodeProvider seam.
pub fn test_uax24_script_runs_and_provider_seam() -> i32 {
    let builtin = zui_text.UnicodeProvider.builtin();
    if builtin.is_external_icu() { return 1; }
    let icu_seam = zui_text.UnicodeProvider.external_icu(12345u64);
    if !icu_seam.is_external_icu() { return 2; }

    // "Hi 世界\u{0301} שלום" -> Latin("Hi "), Han("世界\u{0301} "), Hebrew("שלום")
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, "Hi 世界");
    buf.push(0xCCu8); buf.push(0x81u8); // combining acute (Inherited) attaches to Han!
    push_bytes(buf~, " שלום");

    let runs = builtin.script_runs(buf.as_slice());
    if runs.len() != 3 { return 3; }
    if !zui_text.script_eq(runs.as_slice()[0].script, zui_text.Script.Latin) { return 4; }
    if !zui_text.script_eq(runs.as_slice()[1].script, zui_text.Script.Han) { return 5; }
    if !zui_text.script_eq(runs.as_slice()[2].script, zui_text.Script.Hebrew) { return 6; }
    // Verify the combining mark (bytes 9..11) stayed inside the Han run [3..12)
    if runs.as_slice()[1].byte_start != 3 || runs.as_slice()[1].byte_end != 12 { return 7; }

    return 0;
}

// Test 4: UAX #14 CJK + Latin line wrapping & CJK kinsoku rules (`。`, `，`, `（`).
pub fn test_uax14_cjk_wrapping_and_kinsoku() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = zui_text.FontRegistry.new(true);
    let pf = fonts.register_procedural_font("Deterministic", 400u16, false);
    fonts.add_fallback(pf);

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0; // Each CJK char = 16.0 px in procedural metrics
    style.line_height = 22.0;
    style.wrap = zui_abi.TextWrap.WordWrap;

    // Case A: "测试文本。下一句" at max_width = 68.0 (fits 4 CJK chars = 64px, 5th char '。' = 80px overflows!)
    // Kinsoku rule: '。' MUST NOT start Line 2, so Line 1 must break BEFORE '本' -> Line 1="测试文", Line 2="本。下一", Line 3="句"!
    let text_kinsoku = "测试文本。下一句";
    let lay = zui_text.layout_paragraph(text_kinsoku, 1u64, style, 68.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.lines.len() < 2 { return 1; }
    // Check first codepoint of Line 2 is NOT '。' (U+3002)
    let line2_bs = lay.lines.as_slice()[1].byte_start;
    let line2_first_cp = zui_text.decode_utf8(text_kinsoku, line2_bs).cp;
    if line2_first_cp == 0x3002u32 { return 2; } // Kinsoku violation!
    // Line 1 should end at byte 9 ("测试文"), pulling "本。" onto Line 2!
    if lay.lines.as_slice()[0].byte_end != 9 { return 3; }

    // Case B: Opening bracket kinsoku: "测试（内容）" at max_width = 50.0 (fits 3 chars = 48px: "测试（")
    // Because breaking after '（' is forbidden, Line 1 MUST break before '（' -> Line 1="测试", Line 2="（内容）"!
    let text_open = "测试（内容）";
    let lay2 = zui_text.layout_paragraph(text_open, 2u64, style, 50.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay2.lines.len() < 2 { return 4; }
    let line2_open_cp = zui_text.decode_utf8(text_open, lay2.lines.as_slice()[1].byte_start).cp;
    if line2_open_cp != 0xFF08u32 { return 5; } // '（' must move to start of Line 2, never stranded at end of Line 1!

    // Case C: Latin word cohesion: "hello world" wraps cleanly at space
    let text_latin = "hello world";
    let lay3 = zui_text.layout_paragraph(text_latin, 3u64, style, 65.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay3.lines.len() != 2 { return 6; }
    if lay3.lines.as_slice()[1].byte_start != 6 { return 7; } // "world" starts at byte 6

    return 0;
}

// Test 5: UAX #9 BiDi visual reordering (mixed English + Hebrew + Arabic + digits).
pub fn test_uax9_bidi_visual_reordering() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = zui_text.FontRegistry.new(true);
    let pf = fonts.register_procedural_font("BiDiMono", 400u16, false);
    fonts.add_fallback(pf);

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    style.wrap = zui_abi.TextWrap.NoWrap;

    // Mixed LTR paragraph with Hebrew RTL + embedded digits: "Hi שלום 42!"
    // Visual left-to-right order MUST be: "Hi " -> "42" -> " םולש" (RTL reversed!) -> "!"
    let mixed = "Hi שלום 42!";
    let lay = zui_text.layout_paragraph(mixed, 1u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.lines.len() != 1 { return 1; }

    var x_h: f64 = -1.0;
    var x_4: f64 = -1.0;
    var x_2: f64 = -1.0;
    var x_shin: f64 = -1.0; // 'ש' (U+05E9, first logical Hebrew char -> rightmost visually!)
    var x_mem: f64 = -1.0;  // 'ם' (U+05DD, last logical Hebrew char -> leftmost visually!)
    var x_bang: f64 = -1.0;

    let gs = lay.glyphs.as_slice();
    var i: i64 = 0;
    while i < gs.len() {
        let g = gs[i];
        if g.codepoint == 0x0048u32 { x_h = g.x; }
        else if g.codepoint == 0x0034u32 { x_4 = g.x; }
        else if g.codepoint == 0x0032u32 { x_2 = g.x; }
        else if g.codepoint == 0x05E9u32 { x_shin = g.x; }
        else if g.codepoint == 0x05DDu32 { x_mem = g.x; }
        else if g.codepoint == 0x0021u32 { x_bang = g.x; }
        i += 1;
    }

    if x_h < 0.0 || x_4 < 0.0 || x_2 < 0.0 || x_shin < 0.0 || x_mem < 0.0 || x_bang < 0.0 { return 2; }
    // Digits remain LTR: x('4') < x('2')
    if !(x_4 < x_2) { return 3; }
    // Hebrew letters are visually reversed (RTL): x('ם') < x('ש')!
    if !(x_mem < x_shin) { return 4; }
    // Visual run order: "Hi" < "42" < "שלום" < "!"
    if !(x_h < x_4 && x_2 < x_mem && x_shin < x_bang) { return 5; }

    // RTL Arabic paragraph with embedded digits: "مرحبا 123"
    let ar = "مرحبا 123";
    let dir = provider.detect_paragraph_direction(ar);
    let is_rtl = dir match { zui_abi.TextDirection.Rtl => true, zui_abi.TextDirection.Ltr => false };
    if !is_rtl { return 6; }

    let lay_ar = zui_text.layout_paragraph(ar, 2u64, style, 400.0, dir, fonts~, provider^);
    var x_1: f64 = -1.0;
    var x_3: f64 = -1.0;
    var x_meem: f64 = -1.0; // 'م' (U+0645, first Arabic letter -> rightmost!)
    var x_alef: f64 = -1.0; // 'ا' (U+0627, last Arabic letter -> left of 'م'!)
    i = 0;
    while i < lay_ar.glyphs.len() {
        let g = lay_ar.glyphs.as_slice()[i];
        if g.codepoint == 0x0031u32 { x_1 = g.x; }
        else if g.codepoint == 0x0033u32 { x_3 = g.x; }
        else if g.codepoint == 0x0645u32 { x_meem = g.x; }
        else if g.codepoint == 0x0627u32 { x_alef = g.x; }
        i += 1;
    }
    if x_1 < 0.0 || x_3 < 0.0 || x_meem < 0.0 || x_alef < 0.0 { return 7; }
    // In RTL base: "123" appears to the LEFT of Arabic, and '1' is left of '3', while 'ا' is left of 'م'!
    if !(x_1 < x_3 && x_3 < x_alef && x_alef < x_meem) { return 8; }

    return 0;
}

// Test 6: Real FreeType + HarfBuzz loading portable system Latin & CJK fonts, shaping & rasterizing "搜索事件 42".
pub fn test_freetype_harfbuzz_cjk_shaping_and_rasterization() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = zui_text.FontRegistry.with_native_libs(true, load_linux_ft_hb_libs());
    if !fonts.has_freetype() { return 1; }
    if !fonts.has_harfbuzz() { return 2; }

    let latin_font = register_portable_latin_sans(fonts~) match {
        Option.Some(id) => id,
        Option.None() => {
            let _ = io.eprintln("ERROR: No Latin font found; install fonts-dejavu-core or fonts-liberation or set ZUI_LATIN_FONT");
            return 3;
        },
    };
    let cjk_font = register_portable_cjk_font(fonts~, false) match {
        Option.Some(id) => id,
        Option.None() => {
            let _ = io.eprintln("ERROR: No CJK font found; install fonts-wqy-zenhei or fonts-noto-cjk or set ZUI_CJK_FONT");
            return 4;
        },
    };
    fonts.add_fallback(latin_font);
    fonts.add_fallback(cjk_font);

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    style.line_height = 24.0;
    style.wrap = zui_abi.TextWrap.NoWrap;

    let sample = "搜索事件 42";
    let lay = zui_text.layout_paragraph(sample, 10u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.missing_glyph_count != 0 { return 5; }
    if lay.glyphs.len() != 7 { return 6; }
    if lay.metrics.width <= 40.0 { return 7; }

    // Verify CJK glyphs resolved to the system CJK font and ASCII digits resolved to the Latin font!
    if !lay.glyphs.as_slice()[0].font.eq(cjk_font) { return 8; }
    if !lay.glyphs.as_slice()[5].font.eq(latin_font) { return 9; }

    // Rasterize every non-space glyph and verify real non-zero anti-aliased grayscale bitmaps!
    var i: i64 = 0;
    while i < lay.glyphs.len() {
        let g = lay.glyphs.as_slice()[i];
        if g.codepoint != 0x0020u32 {
            if g.glyph_id == 0u32 { return 10; }
            if g.advance <= 0.0 { return 11; }
            let mask = fonts.rasterize_glyph(g.font, g.glyph_id, g.codepoint, 16.0);
            if mask.width <= 0 || mask.height <= 0 { return 12; }
            if mask.pixels.len() != mask.width * mask.height { return 13; }
            var nz: i64 = 0;
            var p: i64 = 0;
            while p < mask.pixels.len() {
                if mask.pixels.as_slice()[p] > 0u8 { nz += 1; }
                p += 1;
            }
            if nz < 10 { return 14; }
        }
        i += 1;
    }

    return 0;
}

// Test 7: Strict v0.6.2 §4.6 fixed-replay mode NEVER silently substitutes missing fonts.
pub fn test_fixed_replay_no_silent_font_fallback() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = zui_text.FontRegistry.fixed_replay_with_libs(load_linux_ft_hb_libs());
    let latin_font = register_portable_latin_sans(fonts~) match {
        Option.Some(id) => id,
        Option.None() => {
            let _ = io.eprintln("ERROR: No Latin font found; install fonts-dejavu-core or fonts-liberation or set ZUI_LATIN_FONT");
            return 1;
        },
    };
    fonts.add_fallback(latin_font);

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    // 'A' exists in the Latin font, '搜' does NOT -> MUST report missing glyph, never substitute!
    let lay = zui_text.layout_paragraph("A搜", 1u64, style, 200.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.missing_glyph_count != 1 { return 2; }
    if fonts.missing_font_count() < 1 { return 3; }
    if !lay.glyphs.as_slice()[0].font.eq(latin_font) { return 4; }
    if lay.glyphs.as_slice()[1].font.is_valid() { return 5; }
    return 0;
}

// Test 8: ParagraphLayout hit-test round-trip, caret_rect affinity, and multi-line + BiDi selection_rects.
pub fn test_hittest_caret_and_selection_geometry() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = ensure_portable_default_fonts();

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    style.line_height = 24.0;
    style.wrap = zui_abi.TextWrap.WordWrap;

    let text = "Hello world\n搜索事件\nLine three";
    let lay = zui_text.layout_paragraph(text, 42u64, style, 500.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.doc_rev != 42u64 { return 1; }
    if lay.font_rev != fonts.revision() { return 2; }
    if lay.metrics.line_count != 3 { return 3; }

    // Round-trip caret_rect -> hit_test across all 3 lines
    let probe_offsets = [0, 2, 5, 12, 15, 18, 25, 29];
    var i: i64 = 0;
    while i < 8 {
        let off = probe_offsets[i];
        let cr = zui_text.caret_rect(lay^, off, false);
        if cr.h < 16.0 { return 4; }
        let hit = zui_text.hit_test(lay^, cr.x + 0.25, cr.y + cr.h * 0.5);
        if hit.byte_offset != off { return 5; }
        i += 1;
    }

    // Soft-wrap affinity check (upstream vs downstream at soft wrap boundary)
    let soft_text = "alpha beta";
    let soft_lay = zui_text.layout_paragraph(soft_text, 43u64, style, 52.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if soft_lay.lines.len() != 2 { return 6; }
    let wrap_off = soft_lay.lines.as_slice()[1].byte_start;
    let r_up = zui_text.caret_rect(soft_lay^, wrap_off, true);
    let r_dn = zui_text.caret_rect(soft_lay^, wrap_off, false);
    if !(r_up.y < r_dn.y && r_up.x > r_dn.x) { return 7; }

    // Multi-line selection spanning line 0 ("world"), all of line 1 ("搜索事件"), and line 2 ("Line")
    let sel = zui_text.selection_rects(lay^, 6, 29);
    if sel.len() != 3 { return 8; }
    if !(sel.as_slice()[0].y < sel.as_slice()[1].y && sel.as_slice()[1].y < sel.as_slice()[2].y) { return 9; }
    if sel.as_slice()[0].w <= 0.0 || sel.as_slice()[1].w <= 0.0 || sel.as_slice()[2].w <= 0.0 { return 10; }

    // Empty selection -> 0 rects
    let empty_sel = zui_text.selection_rects(lay^, 5, 5);
    if empty_sel.len() != 0 { return 11; }

    // Discontinuous BiDi selection: in "Hi שלום 42!", visual order is "Hi " | "42" | " םולש" | "!"
    // Selecting logical bytes [0..7) ("Hi של") covers "Hi " (leftmost) and "לש" (rightmost inside Hebrew),
    // skipping "42" and "םו" in the middle -> MUST produce 2 distinct visual rects on the same line!
    var proc_fonts = zui_text.FontRegistry.new(true);
    let pf = proc_fonts.register_procedural_font("BiDiSel", 400u16, false);
    proc_fonts.add_fallback(pf);
    let bidi_lay = zui_text.layout_paragraph("Hi שלום 42!", 44u64, style, 400.0, zui_abi.TextDirection.Ltr, proc_fonts~, provider^);
    let bidi_sel = zui_text.selection_rects(bidi_lay^, 0, 7);
    if bidi_sel.len() != 2 { return 12; }
    if !(bidi_sel.as_slice()[0].x + bidi_sel.as_slice()[0].w < bidi_sel.as_slice()[1].x) { return 13; }

    return 0;
}

// Test 9: Bounded LRU GlyphRasterCache hit/miss/eviction & budget invariant.
pub fn test_bounded_glyph_raster_cache_eviction() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = ensure_portable_default_fonts();

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    let lay = zui_text.layout_paragraph("搜索事件 42", 1u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);

    // Budget of 900 bytes fits ~2-3 rasterized 16px CJK glyphs (~300B each), forcing LRU evictions across 6 glyphs!
    var cache = zui_text.GlyphRasterCache.new(900);
    var i: i64 = 0;
    while i < lay.glyphs.len() {
        let g = lay.glyphs.as_slice()[i];
        if g.codepoint != 0x0020u32 {
            let m = cache.get_or_rasterize(fonts~, g.font, g.glyph_id, g.codepoint, 16.0);
            if m.width <= 0 || m.height <= 0 { return 1; }
            if cache.used() > cache.budget() { return 2; }
        }
        i += 1;
    }

    if cache.miss_count() != 6u64 { return 3; }
    if cache.eviction_count() == 0u64 { return 4; }
    if cache.used() > cache.budget() { return 5; }

    // Re-fetching the last glyph MUST hit the cache!
    let last_g = lay.glyphs.as_slice()[lay.glyphs.len() - 1];
    let hit_mask = cache.get_or_rasterize(fonts~, last_g.font, last_g.glyph_id, last_g.codepoint, 16.0);
    if hit_mask.width <= 0 { return 6; }
    if cache.hit_count() != 1u64 { return 7; }

    // Invalidate font evicts remaining entries for that face
    cache.invalidate_font(last_g.font);
    if cache.used() > cache.budget() { return 8; }

    // Clear resets used_bytes and live_count to 0
    cache.clear();
    if cache.len() != 0 || cache.used() != 0 { return 9; }

    return 0;
}

// Test 10: Empty text, trailing newline caret placement, and Center/End alignment.
pub fn test_empty_trailing_newline_and_alignment() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = ensure_portable_default_fonts();

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    style.line_height = 24.0;

    // Empty text
    let empty_lay = zui_text.layout_paragraph("", 1u64, style, 200.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if empty_lay.metrics.line_count != 1 { return 1; }
    let eh = zui_text.hit_test(empty_lay^, 10.0, 5.0);
    if eh.byte_offset != 0 || eh.line_index != 0 { return 2; }
    let ec = zui_text.caret_rect(empty_lay^, 0, false);
    if ec.h < 16.0 { return 3; }

    // Trailing newline "abc\n" -> 2 lines, caret at byte 4 sits on line 1
    let nl_lay = zui_text.layout_paragraph("abc\n", 2u64, style, 200.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if nl_lay.metrics.line_count != 2 { return 4; }
    let c0 = zui_text.caret_rect(nl_lay^, 0, false);
    let c4 = zui_text.caret_rect(nl_lay^, 4, false);
    if !(c4.y > c0.y) { return 5; }

    // Center vs End alignment
    var style_center = style;
    style_center.align = zui_abi.TextAlign.Center;
    let lay_c = zui_text.layout_paragraph("Hi", 3u64, style_center, 300.0, zui_abi.TextDirection.Ltr, fonts~, provider^);

    var style_end = style;
    style_end.align = zui_abi.TextAlign.End;
    let lay_e = zui_text.layout_paragraph("Hi", 4u64, style_end, 300.0, zui_abi.TextDirection.Ltr, fonts~, provider^);

    let cx = lay_c.lines.as_slice()[0].x;
    let ex = lay_e.lines.as_slice()[0].x;
    if !(cx > 50.0 && ex > cx + 50.0) { return 6; }

    return 0;
}

// Test 11: Real FreeType + HarfBuzz OpenType/CFF CJK (preferring NotoSansCJK/SourceHanSans) + Latin monospace.
pub fn test_noto_cjk_otf_and_dejavu_mono_real_rasterization() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();
    var fonts = zui_text.FontRegistry.with_native_libs(true, load_linux_ft_hb_libs());
    let mono = register_portable_latin_mono(fonts~) match {
        Option.Some(id) => id,
        Option.None() => {
            let _ = io.eprintln("ERROR: No Latin monospace/sans font found; install fonts-dejavu-core or fonts-liberation or set ZUI_LATIN_FONT");
            return 1;
        },
    };
    let noto = register_portable_cjk_font(fonts~, true) match {
        Option.Some(id) => id,
        Option.None() => {
            let _ = io.eprintln("ERROR: No CJK font found; install fonts-wqy-zenhei or fonts-noto-cjk or set ZUI_CJK_FONT");
            return 2;
        },
    };
    fonts.add_fallback(mono);
    fonts.add_fallback(noto);

    var style = zui_abi.TextStyle.default_body();
    style.font_size = 18.0;
    let lay = zui_text.layout_paragraph("测试 123", 1u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.missing_glyph_count != 0 { return 3; }
    if lay.glyphs.len() != 6 { return 4; }
    // Verify '测' came from the CJK font and '1' came from the Latin monospace font
    if !lay.glyphs.as_slice()[0].font.eq(noto) { return 5; }
    if !lay.glyphs.as_slice()[3].font.eq(mono) { return 6; }

    let m_cjk = fonts.rasterize_glyph(noto, lay.glyphs.as_slice()[0].glyph_id, 0x6D4Bu32, 18.0);
    let m_num = fonts.rasterize_glyph(mono, lay.glyphs.as_slice()[3].glyph_id, 0x0031u32, 18.0);
    if m_cjk.width <= 0 || m_cjk.height <= 0 || m_num.width <= 0 || m_num.height <= 0 { return 7; }

    var nz_cjk: i64 = 0;
    var i: i64 = 0;
    while i < m_cjk.pixels.len() {
        if m_cjk.pixels.as_slice()[i] > 0u8 { nz_cjk += 1; }
        i += 1;
    }
    if nz_cjk < 20 { return 8; }
    return 0;
}

// --- Test 12 & 13: Platform-Neutral External System Glyph Backend Hook ---

struct MockSysBackendState {
    has_glyph_calls: i32,
    measure_calls: i32,
    raster_calls: i32,
    retry_triggered: i32,
    destroy_calls: i32,
    last_px: u32,
}

fn mock_sys_has_glyph(ctx: c_handle, face_slot: u32, cp: u32) -> i32 {
    if ctx == c_null() { return 0; }
    var h = ctx;
    trust {
        let st = (h.^&.cast.<MockSysBackendState~&>()).*;
        st.*.has_glyph_calls += 1;
    }
    // Slot 0 = Segoe UI (ASCII/Latin only, 0x0020..=0x024F)
    if face_slot == 0u32 {
        return if cp >= 0x0020u32 && cp <= 0x024Fu32 { 1 } else { 0 };
    }
    // Slot 1 = Microsoft YaHei UI (CJK Unified Ideographs 0x4E00..=0x9FFF + CJK punct)
    if face_slot == 1u32 {
        return if (cp >= 0x4E00u32 && cp <= 0x9FFFu32) || (cp >= 0x3000u32 && cp <= 0x303Fu32) { 1 } else { 0 };
    }
    return 0;
}

fn mock_sys_measure_and_rasterize(
    ctx: c_handle,
    face_slot: u32,
    cp: u32,
    px_size: u32,
    out_metrics_h: c_handle,
    out_alpha_h: c_handle,
    out_alpha_cap: i64,
) -> i32 {
    if ctx == c_null() || out_metrics_h == c_null() {
        return zui_text.system_glyph_not_found();
    }
    let supported = if face_slot == 0u32 {
        cp >= 0x0020u32 && cp <= 0x024Fu32
    } else if face_slot == 1u32 {
        (cp >= 0x4E00u32 && cp <= 0x9FFFu32) || (cp >= 0x3000u32 && cp <= 0x303Fu32)
    } else {
        false
    };
    if !supported {
        return zui_text.system_glyph_not_found();
    }

    // Special codepoint 0x0057 ('W') at px_size == 16 tests buffer-too-small retry cleanly:
    // claim a 40x20 = 800-byte bitmap (> init_cap 512 at 16px) so FontRegistry must resize & retry.
    let is_wide_retry = face_slot == 0u32 && cp == 0x0057u32 && px_size == 16u32;
    let w: u32 = if is_wide_retry {
        40u32
    } else if face_slot == 1u32 {
        px_size
    } else {
        let half = (px_size * 3u32) / 5u32;
        if half > 2u32 { half } else { 2u32 }
    };
    let h: u32 = if is_wide_retry {
        20u32
    } else {
        let gh = (px_size * 4u32) / 5u32;
        if gh > 2u32 { gh } else { 2u32 }
    };
    let needed: i64 = if cp == 0x0020u32 { 0 } else { i64(w) * i64(h) };
    let adv_px_q6: i32 = if face_slot == 1u32 {
        i32(px_size) * 64
    } else if cp == 0x0020u32 {
        i32(px_size) * 20
    } else {
        i32(px_size) * 40
    };

    var ch = ctx;
    var mh = out_metrics_h;
    var ah = out_alpha_h;
    trust {
        let st = (ch.^&.cast.<MockSysBackendState~&>()).*;
        st.*.last_px = px_size;
        let m = (mh.^&.cast.<zui_text.SystemGlyphMetrics~&>()).*;
        m.*.valid = 1u32;
        m.*.width = if cp == 0x0020u32 { 0u32 } else { w };
        m.*.height = if cp == 0x0020u32 { 0u32 } else { h };
        m.*.bearing_x = 1;
        m.*.bearing_y = i32(h) - 1;
        m.*.advance_px_q6 = adv_px_q6;
        m.*.ascent_px_q6 = i32(px_size) * 56;
        m.*.descent_px_q6 = i32(px_size) * 16;
        m.*.line_height_px_q6 = i32(px_size) * 84;
        m.*.needed_bytes = needed;

        if ah == c_null() || out_alpha_cap <= 0 {
            st.*.measure_calls += 1;
            return zui_text.system_glyph_ok();
        }
        if needed > out_alpha_cap {
            st.*.retry_triggered += 1;
            return zui_text.system_glyph_buffer_too_small();
        }
        st.*.raster_calls += 1;
        let dst = (ah.^&.cast.<u8~&>()).*;
        var i: i64 = 0;
        while i < needed {
            // Smooth antialiased gradient distinguishing slot 0 vs slot 1 and px_size
            let val = u8(((i64(face_slot + 1u32) * 37 + i64(px_size) * 3 + i) % 240) + 15);
            dst.add(usize(i)).* = val;
            i += 1;
        }
    }
    return zui_text.system_glyph_ok();
}

fn mock_sys_destroy(ctx: c_handle) {
    if ctx == c_null() { return; }
    var h = ctx;
    trust {
        let st = (h.^&.cast.<MockSysBackendState~&>()).*;
        st.*.destroy_calls += 1;
    }
}

pub fn test_external_system_glyph_backend_fallback_hidpi_and_retry() -> i32 {
    // Verify SystemGlyphMetrics natural C11 layout (48 bytes, needed_bytes @ offset 40)
    var arr: [zui_text.SystemGlyphMetrics; 2] = [zui_text.SystemGlyphMetrics.zero(), zui_text.SystemGlyphMetrics.zero()];
    var stride: u64 = 0u64;
    var off_needed: u64 = 0u64;
    trust {
        var p0 = arr[0].^&;
        var p1 = arr[1].^&;
        var pn = arr[0].needed_bytes.^&;
        let a0 = (p0.^&.cast.<u64>()).*;
        let a1 = (p1.^&.cast.<u64>()).*;
        let an = (pn.^&.cast.<u64>()).*;
        stride = a1 - a0;
        off_needed = an - a0;
    }
    if stride != 48u64 || off_needed != 40u64 { return 1; }

    var state = MockSysBackendState {
        has_glyph_calls: 0,
        measure_calls: 0,
        raster_calls: 0,
        retry_triggered: 0,
        destroy_calls: 0,
        last_px: 0u32,
    };
    var ctx_h: c_handle = c_null();
    trust {
        var sp = state.~&;
        ctx_h = (sp.^&.cast.<c_handle>()).*;
    }

    var fonts = zui_text.FontRegistry.new(true);
    if fonts.has_system_glyphs() { return 2; }
    if fonts.has_system_glyph_backend() { return 3; }

    let backend = trust {
        zui_text.SystemGlyphBackend.new(
            ctx_h,
            c_callback(mock_sys_measure_and_rasterize),
            c_callback(mock_sys_has_glyph),
            Option.<extern "C" fn(c_handle) -> ()>.None(),
        )
    };
    fonts.set_system_glyph_backend(backend);
    if !fonts.has_system_glyph_backend() { return 4; }
    if fonts.has_system_glyphs() { return 5; } // No ExternalSystem face registered yet

    let segoe = fonts.register_external_system_font("Segoe UI", 400u16, false, 0u32);
    let yahei = fonts.register_external_system_font("Microsoft YaHei UI", 400u16, false, 1u32);
    fonts.add_fallback(segoe);
    fonts.add_fallback(yahei);
    if !fonts.has_system_glyphs() { return 6; }

    // Multi-font fallback in shape_text and layout_paragraph: "Hi中文"
    let shaped = fonts.shape_text("Hi中文", 16.0, false);
    if shaped.len() != 4 { return 7; }
    if !shaped.as_slice()[0].font.eq(segoe) || !shaped.as_slice()[1].font.eq(segoe) { return 8; }
    if !shaped.as_slice()[2].font.eq(yahei) || !shaped.as_slice()[3].font.eq(yahei) { return 9; }
    // Verify exact OS advance_px_q6: Latin 16*40/64 = 10.0, CJK 16*64/64 = 16.0
    if shaped.as_slice()[0].x_advance < 9.9 || shaped.as_slice()[0].x_advance > 10.1 { return 10; }
    if shaped.as_slice()[2].x_advance < 15.9 || shaped.as_slice()[2].x_advance > 16.1 { return 11; }

    let provider = zui_text.UnicodeProvider.builtin();
    var style = zui_abi.TextStyle.default_body();
    style.font_size = 16.0;
    let lay = zui_text.layout_paragraph("Hi中文", 1u64, style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay.missing_glyph_count != 0 || lay.glyphs.len() != 4 { return 12; }
    if !lay.glyphs.as_slice()[0].font.eq(segoe) || !lay.glyphs.as_slice()[2].font.eq(yahei) { return 13; }

    // Verify font_metrics comes from OS backend (ascent = 16*56/64 = 14.0, descent = 4.0, lh = 21.0)
    let fm = fonts.font_metrics(segoe, 16.0);
    if fm.ascent < 13.9 || fm.ascent > 14.1 || fm.descent < 3.9 || fm.descent > 4.1 { return 14; }
    if fm.line_height < 20.9 || fm.line_height > 21.1 { return 15; }

    // Verify measure_glyph returns exact metrics without rasterizing
    let rc_before = state.raster_calls;
    let mg = fonts.measure_glyph(yahei, 0x4E2Du32, 24.0);
    if mg.valid != 1u32 || mg.advance_px_q6 != 24 * 64 || state.raster_calls != rc_before { return 16; }

    // Verify buffer-too-small resize retry on 'W' at 16px (needed 800 > init_cap 512)
    let m_wide = fonts.rasterize_glyph(segoe, 0x0057u32, 0x0057u32, 16.0);
    if state.retry_triggered != 1 { return 17; }
    if m_wide.width != 40 || m_wide.height != 20 || m_wide.pixels.len() != 800 { return 18; }

    // Verify HiDPI 100% (16px), 125% (20px), 150% (24px) caching with O(1) cache hits on repeat frames
    var cache = zui_text.GlyphRasterCache.new(1024 * 1024);
    let r_start = state.raster_calls;
    let m100 = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 16.0);
    let m125 = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 20.0);
    let m150 = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 24.0);
    if m100.width != 16 || m125.width != 20 || m150.width != 24 { return 19; }
    if state.raster_calls != r_start + 3 { return 20; }

    // Repeat frame at all 3 DPIs: 100% cache hit, 0 extra backend raster calls!
    let _ = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 16.0);
    let _ = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 20.0);
    let _ = cache.get_or_rasterize(fonts~, yahei, 0x4E2Du32, 0x4E2Du32, 24.0);
    if state.raster_calls != r_start + 3 { return 21; }
    if cache.hit_count() != 3u64 || cache.miss_count() != 3u64 { return 22; }

    return 0;
}

pub fn test_external_system_backend_destroy_and_fixed_replay_strictness() -> i32 {
    var state = MockSysBackendState {
        has_glyph_calls: 0,
        measure_calls: 0,
        raster_calls: 0,
        retry_triggered: 0,
        destroy_calls: 0,
        last_px: 0u32,
    };
    var ctx_h: c_handle = c_null();
    trust {
        var sp = state.~&;
        ctx_h = (sp.^&.cast.<c_handle>()).*;
    }

    {
        var fonts = zui_text.FontRegistry.fixed_replay();
        let b1 = trust {
            zui_text.SystemGlyphBackend.new(
                ctx_h,
                c_callback(mock_sys_measure_and_rasterize),
                c_callback(mock_sys_has_glyph),
                Option.<extern "C" fn(c_handle) -> ()>.Some(c_callback(mock_sys_destroy)),
            )
        };
        fonts.set_system_glyph_backend(b1);

        // Replacing backend destroys the first backend cleanly
        let b2 = trust {
            zui_text.SystemGlyphBackend.new(
                ctx_h,
                c_callback(mock_sys_measure_and_rasterize),
                c_callback(mock_sys_has_glyph),
                Option.<extern "C" fn(c_handle) -> ()>.Some(c_callback(mock_sys_destroy)),
            )
        };
        fonts.set_system_glyph_backend(b2);
        if state.destroy_calls != 1 { return 1; }

        let segoe = fonts.register_external_system_font("Segoe UI", 400u16, false, 0u32);
        fonts.add_fallback(segoe);

        // Fixed-replay mode: 'A' resolves to segoe, but '中' is NOT covered by slot 0 -> strict None!
        let r_latin = fonts.resolve_font_for_codepoint(0x0041u32, 400u16, false) match {
            Option.Some(fid) => fid.eq(segoe),
            Option.None() => false,
        };
        if !r_latin { return 2; }
        let r_cjk = fonts.resolve_font_for_codepoint(0x4E2Du32, 400u16, false) match {
            Option.Some(_) => true,
            Option.None() => false,
        };
        if r_cjk { return 3; }
        if fonts.missing_font_count() != 1 { return 4; }
    }

    // Leaving scope triggered FontRegistry.drop -> second destroy_fn call!
    if state.destroy_calls != 2 { return 5; }
    return 0;
}

fn try_register_font_for_family(
    fonts: zui_text.FontRegistry~,
    font_family: zui_abi.FontFamily,
    family: [u8]^,
    path: [u8]^,
    weight: u16,
) -> Option<zui_abi.FontFaceId> {
    fonts.register_font_for_family(font_family, family, path, weight, false) match {
        .ok(id) => { return Option.Some(id); }
        .err(_) => { return Option.None(); }
    };
}

fn register_portable_mono_font(fonts: zui_text.FontRegistry~) -> Option<zui_abi.FontFaceId> {
    try_register_font_for_family(fonts, zui_abi.FontFamily.Mono, "DejaVu Sans Mono", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font_for_family(fonts, zui_abi.FontFamily.Mono, "Liberation Mono", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font_for_family(fonts, zui_abi.FontFamily.Mono, "Noto Sans Mono", "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    try_register_font_for_family(fonts, zui_abi.FontFamily.Mono, "Ubuntu Mono", "/usr/share/fonts/truetype/ubuntu/UbuntuMono-R.ttf", 400u16) match {
        Option.Some(id) => { return Option.Some(id); }, Option.None() => {},
    };
    return Option.None();
}

// JL-02: Single FontRegistry resolves Ui vs Mono distinctly, falls back cleanly from Mono -> CJK Ui,
// and keeps identical strings ("abc" @ 16px) collision-free in GlyphRasterCache!
pub fn test_jl02_font_family_ui_vs_mono_cjk_fallback_and_cache_isolation() -> i32 {
    let provider = zui_text.UnicodeProvider.builtin();

    // 1. Procedural fallback mode: distinct Ui & Mono faces, uniform Mono advances ('i' == 'm')
    {
        var proc_fonts = zui_text.FontRegistry.with_procedural_fallback();
        let pf_ui = proc_fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Ui, 0x0041u32, 400u16, false) match {
            Option.Some(f) => f,
            Option.None() => { return 1; }
        };
        let pf_mono = proc_fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x0041u32, 400u16, false) match {
            Option.Some(f) => f,
            Option.None() => { return 2; }
        };
        if pf_ui.eq(pf_mono) { return 3; }

        let mono_st = zui_abi.TextStyle.mono(16.0f32);
        let play = zui_text.layout_paragraph("im", 1u64, mono_st, 400.0, zui_abi.TextDirection.Ltr, proc_fonts~, provider^);
        if play.glyphs.len() != 2 { return 4; }
        if !play.glyphs.as_slice()[0].font.eq(pf_mono) { return 5; }
        if zui_abi.f64_abs(play.glyphs.as_slice()[0].advance - play.glyphs.as_slice()[1].advance) > 0.001 {
            return 6;
        }
    }

    // 2. Real Linux FreeType + HarfBuzz FontRegistry with Ui (Sans + CJK) AND Mono registered in ONE registry
    var fonts = zui_text.FontRegistry.with_native_libs(true, load_linux_ft_hb_libs());
    if !fonts.has_freetype() {
        return 0;
    }

    let ui_latin_id = register_portable_latin_sans(fonts~) match {
        Option.Some(id) => id,
        Option.None() => { return 7; }
    };
    fonts.add_fallback_for_family(zui_abi.FontFamily.Ui, ui_latin_id);

    let ui_cjk_id = register_portable_cjk_font(fonts~, false) match {
        Option.Some(id) => id,
        Option.None() => { return 8; }
    };
    fonts.add_fallback_for_family(zui_abi.FontFamily.Ui, ui_cjk_id);

    let mono_id = register_portable_mono_font(fonts~) match {
        Option.Some(id) => id,
        Option.None() => { return 9; }
    };
    fonts.add_fallback_for_family(zui_abi.FontFamily.Mono, mono_id);

    // 2a. Verify exact per-family resolution within the SAME FontRegistry:
    //     'A' under Ui -> ui_latin_id (NEVER mono_id!)
    //     'A' under Mono -> mono_id (NEVER ui_latin_id!)
    //     '中' & '渲染' under Mono -> ui_cjk_id (clean CJK fallback!)
    let r_ui_a = fonts.resolve_font_for_codepoint(0x0041u32, 400u16, false) match {
        Option.Some(f) => f,
        Option.None() => { return 10; }
    };
    let r_mono_a = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x0041u32, 400u16, false) match {
        Option.Some(f) => f,
        Option.None() => { return 11; }
    };
    let r_mono_zhong = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x4E2Du32, 400u16, false) match {
        Option.Some(f) => f,
        Option.None() => { return 12; }
    };
    let r_mono_xuan = fonts.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Mono, 0x6E32u32, 400u16, false) match {
        Option.Some(f) => f,
        Option.None() => { return 13; }
    };

    if !r_ui_a.eq(ui_latin_id) { return 14; }
    if !r_mono_a.eq(mono_id) { return 15; }
    if r_ui_a.eq(r_mono_a) { return 16; }
    if !r_mono_zhong.eq(ui_cjk_id) { return 17; }
    if !r_mono_xuan.eq(ui_cjk_id) { return 18; }

    // 2b. Mixed ASCII JSON + CJK paragraph in Mono style routes ASCII -> Mono and CJK -> UI CJK in ONE pass!
    let json_style = zui_abi.TextStyle.mono(16.0f32);
    let json_lay = zui_text.layout_paragraph("{\"k\":\"中渲染\"}", 1u64, json_style, 600.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if json_lay.missing_glyph_count != 0 || json_lay.glyphs.len() != 11 { return 19; }
    // '{' (idx 0) and 'k' (idx 2) -> mono_id; '中' (idx 6), '渲' (idx 7), '染' (idx 8) -> ui_cjk_id; '}' (idx 10) -> mono_id
    if !json_lay.glyphs.as_slice()[0].font.eq(mono_id) { return 20; }
    if !json_lay.glyphs.as_slice()[2].font.eq(mono_id) { return 21; }
    if !json_lay.glyphs.as_slice()[6].font.eq(ui_cjk_id) { return 22; }
    if !json_lay.glyphs.as_slice()[7].font.eq(ui_cjk_id) { return 23; }
    if !json_lay.glyphs.as_slice()[8].font.eq(ui_cjk_id) { return 24; }
    if !json_lay.glyphs.as_slice()[10].font.eq(mono_id) { return 25; }

    // 2c. Identical string "abc" at identical 16px size under Ui vs Mono MUST produce distinct FontFaceIds
    //     and ZERO cache collision in GlyphRasterCache / rasterize_glyph_demands!
    var st_ui = zui_abi.TextStyle.default_body();
    st_ui.font_size = 16.0;
    let st_mono = st_ui.with_font_family(zui_abi.FontFamily.Mono);

    let lay_ui = zui_text.layout_paragraph("abc", 2u64, st_ui, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    let lay_mono = zui_text.layout_paragraph("abc", 3u64, st_mono, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    if lay_ui.glyphs.len() != 3 || lay_mono.glyphs.len() != 3 { return 26; }

    var demands: Vec<zui_abi.GlyphRasterDemand> = Vec.new();
    let q4 = zui_abi.quantize_glyph_pixel_size_q4(16.0);
    var i: i64 = 0;
    while i < 3 {
        let gu = lay_ui.glyphs.as_slice()[i];
        let gm = lay_mono.glyphs.as_slice()[i];
        if !gu.font.eq(ui_latin_id) || !gm.font.eq(mono_id) { return 27; }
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
    if masks.len() != 6 { return 28; }
    if cache.len() != 6 || cache.miss_count() != 6u64 || cache.hit_count() != 0u64 { return 29; }

    // Every pair (Ui, Mono) must have non-empty pixels and distinct FontFaceIds
    i = 0;
    while i < 3 {
        let mu = masks.as_slice()[i * 2]^;
        let mm = masks.as_slice()[i * 2 + 1]^;
        if !mu.font.eq(ui_latin_id) || !mm.font.eq(mono_id) { return 30; }
        if mu.width <= 0 || mu.height <= 0 || mm.width <= 0 || mm.height <= 0 { return 31; }
        i += 1;
    }

    // Repeat demand pass hits 6/6 with ZERO extra misses
    let _ = zui_text.rasterize_glyph_demands(demands.as_slice(), fonts~, cache~);
    if cache.hit_count() != 6u64 || cache.miss_count() != 6u64 { return 32; }

    return 0;
}


