// ZUI Shared ABI: Narrow text/glyph handoff types so `zui_text`, `zui_2d`, and `zui_style`
// remain cleanly decoupled (v0.6.2 §0.3, §4.6, §5.4).

import geom;
import color;

pub struct FontFaceId {
    pub id: u64,
    pub rev: u64,
}

impl FontFaceId {
    pub fn invalid() -> FontFaceId { return FontFaceId { id: 0u64, rev: 0u64 }; }
    pub fn new(id: u64, rev: u64) -> FontFaceId { return FontFaceId { id: id, rev: rev }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.rev != 0u64; }
    pub fn eq(self^, other: FontFaceId) -> bool { return self.id == other.id && self.rev == other.rev; }
}

pub enum TextAlign {
    Start,
    Center,
    End,
}

pub enum TextWrap {
    NoWrap,
    WordWrap,
    CharWrap,
}

pub struct TextStyle {
    pub font_size: f64,
    pub line_height: f64,
    pub weight: u16,
    pub italic: bool,
    pub align: TextAlign,
    pub wrap: TextWrap,
    pub color: color.LinearRgba,
}

impl TextStyle {
    pub fn default_body() -> TextStyle {
        return TextStyle {
            font_size: 14.0,
            line_height: 20.0,
            weight: 400u16,
            italic: false,
            align: TextAlign.Start,
            wrap: TextWrap.WordWrap,
            color: color.LinearRgba.from_srgb8_straight(color.Srgb8.rgb(230u8, 234u8, 240u8)),
        };
    }
}

pub struct TextMetrics {
    pub width: f64,
    pub height: f64,
    pub first_baseline: f64,
    pub line_count: i64,
}

impl TextMetrics {
    pub fn zero() -> TextMetrics {
        return TextMetrics { width: 0.0, height: 0.0, first_baseline: 0.0, line_count: 0 };
    }
}

// Single positioned glyph passed from `zui_text` into `zui_2d` DrawList.
// `glyph_id` is only valid within `font`.
pub struct PlacedGlyph {
    pub font: FontFaceId,
    pub glyph_id: u32,
    pub codepoint: u32,
    pub x: f64,
    pub y: f64,
    pub advance: f64,
    pub byte_start: i64,
    pub byte_end: i64,
    pub font_size_px: f32,
}

// Rasterized single-channel grayscale coverage bitmap (alpha 0..255) produced by `zui_text`
// and consumed by `zui_2d` software renderer or `zui_gfx` atlas uploader.
pub struct GlyphMask {
    pub font: FontFaceId,
    pub glyph_id: u32,
    pub width: i64,
    pub height: i64,
    pub bearing_x: i64,
    pub bearing_y: i64,
    pub pixels: Vec<u8>,
}

impl GlyphMask {
    pub fn empty(font: FontFaceId, glyph_id: u32) -> GlyphMask {
        return GlyphMask {
            font: font,
            glyph_id: glyph_id,
            width: 0,
            height: 0,
            bearing_x: 0,
            bearing_y: 0,
            pixels: Vec.new(),
        };
    }
}
