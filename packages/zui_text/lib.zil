// ZUI Shared Text Engine (`zui_text`) — v0.6.2 Architecture + GM Rule #3.
// Canonical single-module root (`import zui_text;`) so all downstream packages share one ModuleId.
//
// Sections:
//   1. UnicodeProvider (GM Rule #3) + UTF-8 + UAX #29 / #14 / #24 / #9
//   2. OffsetMap (Same-snapshot UTF-8 / UTF-16 / Scalar / Grapheme Coordinate Conversion, v0.6.2 §5.6)
//   3. FontRegistry & Dynamic FreeType 2.13 + HarfBuzz 8.3 C ABI Bridge (all `trust` FFI isolated here)
//   4. ParagraphLayout Shared Layout Engine, BiDi Visual Reordering, Caret, Hit-Test, Selection Geometry
//   5. GlyphRasterCache Bounded LRU Glyph Raster Cache

import zui_abi;

pub fn text_engine_version() -> u32 {
    return 602u32;
}

// ============================================================================
// SECTION 1: GM Rule #3 `UnicodeProvider` & Pure-ZIL Unicode Core
// ============================================================================

pub enum UnicodeBackend {
    BuiltinTable,
    ExternalIcu,
}

pub struct UnicodeProvider {
    pub backend: UnicodeBackend,
    pub icu_handle: u64,
}

impl UnicodeProvider {
    pub fn builtin() -> UnicodeProvider {
        return UnicodeProvider {
            backend: UnicodeBackend.BuiltinTable,
            icu_handle: 0u64,
        };
    }

    pub fn external_icu(handle: u64) -> UnicodeProvider {
        return UnicodeProvider {
            backend: UnicodeBackend.ExternalIcu,
            icu_handle: handle,
        };
    }

    pub fn is_external_icu(self^) -> bool {
        self.backend match {
            UnicodeBackend.ExternalIcu => { return self.icu_handle != 0u64; }
            UnicodeBackend.BuiltinTable => { return false; }
        };
    }

    pub fn next_grapheme(self^, bytes: [u8]^, byte_offset: i64) -> i64 {
        return builtin_next_grapheme(bytes, byte_offset);
    }

    pub fn prev_grapheme(self^, bytes: [u8]^, byte_offset: i64) -> i64 {
        return builtin_prev_grapheme(bytes, byte_offset);
    }

    pub fn grapheme_boundaries(self^, bytes: [u8]^) -> Vec<i64> {
        return builtin_grapheme_boundaries(bytes);
    }

    pub fn line_break_opportunities(self^, bytes: [u8]^) -> Vec<LineBreakOpp> {
        return builtin_line_break_opportunities(bytes);
    }

    pub fn script_runs(self^, bytes: [u8]^) -> Vec<ScriptRun> {
        return builtin_script_runs(bytes);
    }

    pub fn detect_paragraph_direction(self^, bytes: [u8]^) -> zui_abi.TextDirection {
        return builtin_detect_paragraph_direction(bytes);
    }

    pub fn bidi_analyze(self^, bytes: [u8]^, base_dir: zui_abi.TextDirection) -> BidiParagraph {
        return builtin_bidi_analyze(bytes, base_dir);
    }

    pub fn bidi_reorder_visual_runs(self^, levels: [u8]^, start_idx: i64, end_idx: i64) -> Vec<BidiVisualRun> {
        return builtin_bidi_reorder_visual_runs(levels, start_idx, end_idx);
    }
}

// --- UTF-8 decoding & boundary helpers ---

pub struct DecodedChar {
    pub cp: u32,
    pub byte_len: i64,
    pub valid: bool,
}

pub fn decode_utf8(bytes: [u8]^, pos: i64) -> DecodedChar {
    let n = bytes.len();
    if pos < 0 || pos >= n {
        return DecodedChar { cp: 0u32, byte_len: 0, valid: false };
    }
    let b0 = u32(bytes[pos]);
    if b0 < 0x80u32 {
        return DecodedChar { cp: b0, byte_len: 1, valid: true };
    }
    if b0 >= 0xC2u32 && b0 <= 0xDFu32 {
        if pos + 1 >= n {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let b1 = u32(bytes[pos + 1]);
        if (b1 & 0xC0u32) != 0x80u32 {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let cp = ((b0 & 0x1Fu32) << 6u32) | (b1 & 0x3Fu32);
        return DecodedChar { cp: cp, byte_len: 2, valid: true };
    }
    if b0 >= 0xE0u32 && b0 <= 0xEFu32 {
        if pos + 2 >= n {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let b1 = u32(bytes[pos + 1]);
        let b2 = u32(bytes[pos + 2]);
        if (b1 & 0xC0u32) != 0x80u32 || (b2 & 0xC0u32) != 0x80u32 {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        if (b0 == 0xE0u32 && b1 < 0xA0u32) || (b0 == 0xEDu32 && b1 >= 0xA0u32) {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let cp = ((b0 & 0x0Fu32) << 12u32) | ((b1 & 0x3Fu32) << 6u32) | (b2 & 0x3Fu32);
        return DecodedChar { cp: cp, byte_len: 3, valid: true };
    }
    if b0 >= 0xF0u32 && b0 <= 0xF4u32 {
        if pos + 3 >= n {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let b1 = u32(bytes[pos + 1]);
        let b2 = u32(bytes[pos + 2]);
        let b3 = u32(bytes[pos + 3]);
        if (b1 & 0xC0u32) != 0x80u32 || (b2 & 0xC0u32) != 0x80u32 || (b3 & 0xC0u32) != 0x80u32 {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        if (b0 == 0xF0u32 && b1 < 0x90u32) || (b0 == 0xF4u32 && b1 > 0x8Fu32) {
            return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
        }
        let cp = ((b0 & 0x07u32) << 18u32)
            | ((b1 & 0x3Fu32) << 12u32)
            | ((b2 & 0x3Fu32) << 6u32)
            | (b3 & 0x3Fu32);
        return DecodedChar { cp: cp, byte_len: 4, valid: true };
    }
    return DecodedChar { cp: 0xFFFDu32, byte_len: 1, valid: false };
}

pub fn is_utf8_boundary(bytes: [u8]^, pos: i64) -> bool {
    let n = bytes.len();
    if pos < 0 || pos > n {
        return false;
    }
    if pos == 0 || pos == n {
        return true;
    }
    return (bytes[pos] & 0xC0u8) != 0x80u8;
}

pub fn is_cjk_wide(cp: u32) -> bool {
    if cp >= 0x1100u32 && cp <= 0x115Fu32 { return true; }
    if cp >= 0x2E80u32 && cp <= 0x303Eu32 { return true; }
    if cp >= 0x3040u32 && cp <= 0xA4CFu32 { return true; }
    if cp >= 0xAC00u32 && cp <= 0xD7A3u32 { return true; }
    if cp >= 0xF900u32 && cp <= 0xFAFFu32 { return true; }
    if cp >= 0xFE10u32 && cp <= 0xFE19u32 { return true; }
    if cp >= 0xFE30u32 && cp <= 0xFE6Bu32 { return true; }
    if cp >= 0xFF01u32 && cp <= 0xFF60u32 { return true; }
    if cp >= 0xFFE0u32 && cp <= 0xFFE6u32 { return true; }
    if cp >= 0x20000u32 && cp <= 0x2FFFDu32 { return true; }
    if cp >= 0x30000u32 && cp <= 0x3FFFDu32 { return true; }
    if cp >= 0x1F300u32 && cp <= 0x1FAFFu32 { return true; }
    return false;
}

pub fn is_zero_width_scalar(cp: u32) -> bool {
    if cp == 0x200Bu32 || cp == 0x200Cu32 || cp == 0x200Du32 || cp == 0x200Eu32 || cp == 0x200Fu32 { return true; }
    if cp == 0x2060u32 || cp == 0xFEFFu32 || cp == 0x061Cu32 { return true; }
    if cp >= 0x2066u32 && cp <= 0x2069u32 { return true; }
    if cp >= 0x0300u32 && cp <= 0x036Fu32 { return true; }
    if cp >= 0x1AB0u32 && cp <= 0x1AFFu32 { return true; }
    if cp >= 0x1DC0u32 && cp <= 0x1DFFu32 { return true; }
    if cp >= 0x20D0u32 && cp <= 0x20FFu32 { return true; }
    if cp >= 0xFE00u32 && cp <= 0xFE0Fu32 { return true; }
    if cp >= 0xFE20u32 && cp <= 0xFE2Fu32 { return true; }
    if cp >= 0xE0100u32 && cp <= 0xE01EFu32 { return true; }
    if cp >= 0x0591u32 && cp <= 0x05BDu32 { return true; }
    if cp >= 0x064Bu32 && cp <= 0x065Fu32 { return true; }
    if cp == 0x0670u32 || cp == 0x3099u32 || cp == 0x309Au32 { return true; }
    return false;
}

// --- UAX #29 Grapheme Cluster Segmentation ---

pub enum Gcb {
    Other,
    Cr,
    Lf,
    Control,
    Extend,
    Zwj,
    RegionalIndicator,
    Prepend,
    SpacingMark,
    L,
    V,
    T,
    Lv,
    Lvt,
    ExtPict,
}

fn is_extended_pictographic(cp: u32) -> bool {
    if cp == 0x00A9u32 || cp == 0x00AEu32 { return true; }
    if cp == 0x203Cu32 || cp == 0x2049u32 { return true; }
    if cp == 0x2122u32 || cp == 0x2139u32 { return true; }
    if cp >= 0x2194u32 && cp <= 0x21AAu32 { return true; }
    if cp >= 0x231Au32 && cp <= 0x23FAu32 { return true; }
    if cp == 0x24C2u32 { return true; }
    if cp >= 0x25AAu32 && cp <= 0x27BFu32 { return true; }
    if cp >= 0x2934u32 && cp <= 0x2935u32 { return true; }
    if cp >= 0x2B05u32 && cp <= 0x2B55u32 { return true; }
    if cp == 0x3030u32 || cp == 0x303Du32 || cp == 0x3297u32 || cp == 0x3299u32 { return true; }
    if cp >= 0x1F000u32 && cp <= 0x1FAFFu32 { return true; }
    return false;
}

pub fn grapheme_class(cp: u32) -> Gcb {
    if cp == 0x000Du32 { return Gcb.Cr; }
    if cp == 0x000Au32 { return Gcb.Lf; }
    if cp == 0x200Du32 { return Gcb.Zwj; }
    if cp == 0x200Cu32 { return Gcb.Extend; }

    if cp < 0x0020u32 || (cp >= 0x007Fu32 && cp <= 0x009Fu32) { return Gcb.Control; }
    if cp == 0x00ADu32 || cp == 0x061Cu32 || cp == 0x180Eu32 || cp == 0x200Bu32 { return Gcb.Control; }
    if cp == 0x200Eu32 || cp == 0x200Fu32 || cp == 0x2028u32 || cp == 0x2029u32 { return Gcb.Control; }
    if (cp >= 0x202Au32 && cp <= 0x202Eu32) || (cp >= 0x2060u32 && cp <= 0x206Fu32) || cp == 0xFEFFu32 {
        return Gcb.Control;
    }

    if cp >= 0x1F1E6u32 && cp <= 0x1F1FFu32 { return Gcb.RegionalIndicator; }
    if cp >= 0x1F3FBu32 && cp <= 0x1F3FFu32 { return Gcb.Extend; }
    if cp >= 0xE0020u32 && cp <= 0xE007Fu32 { return Gcb.Extend; }
    if cp >= 0xE0100u32 && cp <= 0xE01EFu32 { return Gcb.Extend; }

    if cp >= 0x0300u32 && cp <= 0x036Fu32 { return Gcb.Extend; }
    if cp >= 0x0483u32 && cp <= 0x0489u32 { return Gcb.Extend; }
    if cp >= 0x0591u32 && cp <= 0x05BDu32 { return Gcb.Extend; }
    if cp == 0x05BFu32 || cp == 0x05C1u32 || cp == 0x05C2u32 || cp == 0x05C4u32 || cp == 0x05C5u32 || cp == 0x05C7u32 {
        return Gcb.Extend;
    }
    if cp >= 0x0610u32 && cp <= 0x061Au32 { return Gcb.Extend; }
    if cp >= 0x064Bu32 && cp <= 0x065Fu32 { return Gcb.Extend; }
    if cp == 0x0670u32 || (cp >= 0x06D6u32 && cp <= 0x06DCu32) || (cp >= 0x06DFu32 && cp <= 0x06E4u32) {
        return Gcb.Extend;
    }
    if cp == 0x06E7u32 || cp == 0x06E8u32 || (cp >= 0x06EAu32 && cp <= 0x06EDu32) { return Gcb.Extend; }
    if cp >= 0x0900u32 && cp <= 0x0902u32 { return Gcb.Extend; }
    if cp == 0x093Cu32 || (cp >= 0x0941u32 && cp <= 0x0948u32) || cp == 0x094Du32 { return Gcb.Extend; }
    if cp >= 0x1AB0u32 && cp <= 0x1AFFu32 { return Gcb.Extend; }
    if cp >= 0x1DC0u32 && cp <= 0x1DFFu32 { return Gcb.Extend; }
    if cp >= 0x20D0u32 && cp <= 0x20FFu32 { return Gcb.Extend; }
    if cp == 0x302Au32 || cp == 0x302Bu32 || cp == 0x302Cu32 || cp == 0x302Du32 || cp == 0x3099u32 || cp == 0x309Au32 {
        return Gcb.Extend;
    }
    if cp >= 0xFE00u32 && cp <= 0xFE0Fu32 { return Gcb.Extend; }
    if cp >= 0xFE20u32 && cp <= 0xFE2Fu32 { return Gcb.Extend; }
    if cp == 0xFF9Eu32 || cp == 0xFF9Fu32 { return Gcb.Extend; }

    if (cp >= 0x0600u32 && cp <= 0x0605u32) || cp == 0x06DDu32 || cp == 0x070Fu32 { return Gcb.Prepend; }
    if cp == 0x0903u32 || (cp >= 0x093Eu32 && cp <= 0x0940u32) || (cp >= 0x0949u32 && cp <= 0x094Cu32) {
        return Gcb.SpacingMark;
    }

    if (cp >= 0x1100u32 && cp <= 0x115Fu32) || (cp >= 0xA960u32 && cp <= 0xA97Cu32) { return Gcb.L; }
    if (cp >= 0x1160u32 && cp <= 0x11A7u32) || (cp >= 0xD7B0u32 && cp <= 0xD7C6u32) { return Gcb.V; }
    if (cp >= 0x11A8u32 && cp <= 0x11FFu32) || (cp >= 0xD7CBu32 && cp <= 0xD7FBu32) { return Gcb.T; }
    if cp >= 0xAC00u32 && cp <= 0xD7A3u32 {
        if (cp - 0xAC00u32) % 28u32 == 0u32 {
            return Gcb.Lv;
        }
        return Gcb.Lvt;
    }

    if is_extended_pictographic(cp) { return Gcb.ExtPict; }
    return Gcb.Other;
}

fn gcb_tag(c: Gcb) -> i32 {
    c match {
        Gcb.Other => { return 0; }
        Gcb.Cr => { return 1; }
        Gcb.Lf => { return 2; }
        Gcb.Control => { return 3; }
        Gcb.Extend => { return 4; }
        Gcb.Zwj => { return 5; }
        Gcb.RegionalIndicator => { return 6; }
        Gcb.Prepend => { return 7; }
        Gcb.SpacingMark => { return 8; }
        Gcb.L => { return 9; }
        Gcb.V => { return 10; }
        Gcb.T => { return 11; }
        Gcb.Lv => { return 12; }
        Gcb.Lvt => { return 13; }
        Gcb.ExtPict => { return 14; }
    };
}

pub fn builtin_grapheme_boundaries(bytes: [u8]^) -> Vec<i64> {
    var bounds: Vec<i64> = Vec.new();
    let n = bytes.len();
    bounds.push(0);
    if n == 0 {
        return bounds;
    }

    let first = decode_utf8(bytes, 0);
    var pos = first.byte_len;
    if pos <= 0 {
        bounds.push(n);
        return bounds;
    }
    var prev = gcb_tag(grapheme_class(first.cp));
    var ep_state: i32 = if prev == 14 { 1 } else { 0 };
    var ri_count: i64 = if prev == 6 { 1 } else { 0 };

    while pos < n {
        let cur_dec = decode_utf8(bytes, pos);
        let step = if cur_dec.byte_len > 0 { cur_dec.byte_len } else { 1 };
        let cur = gcb_tag(grapheme_class(cur_dec.cp));

        var should_break = true;
        if prev == 1 && cur == 2 {
            // GB3: CR x LF
            should_break = false;
        } else if (prev == 1 || prev == 2 || prev == 3) || (cur == 1 || cur == 2 || cur == 3) {
            // GB4 / GB5
            should_break = true;
        } else if prev == 9 && (cur == 9 || cur == 10 || cur == 12 || cur == 13) {
            // GB6: L x (L | V | LV | LVT)
            should_break = false;
        } else if (prev == 12 || prev == 10) && (cur == 10 || cur == 11) {
            // GB7: (LV | V) x (V | T)
            should_break = false;
        } else if (prev == 13 || prev == 11) && cur == 11 {
            // GB8: (LVT | T) x T
            should_break = false;
        } else if cur == 4 || cur == 5 {
            // GB9: x (Extend | ZWJ)
            should_break = false;
        } else if cur == 8 {
            // GB9a: x SpacingMark
            should_break = false;
        } else if prev == 7 {
            // GB9b: Prepend x
            should_break = false;
        } else if ep_state == 2 && cur == 14 {
            // GB11: ExtPict Extend* ZWJ x ExtPict
            should_break = false;
        } else if prev == 6 && cur == 6 && (ri_count % 2 == 1) {
            // GB12/GB13: RI pairs
            should_break = false;
        }

        if should_break {
            bounds.push(pos);
        }

        if cur == 14 {
            ep_state = 1;
        } else if ep_state == 1 && cur == 4 {
            ep_state = 1;
        } else if ep_state == 1 && cur == 5 {
            ep_state = 2;
        } else {
            ep_state = 0;
        }

        if cur == 6 {
            if should_break {
                ri_count = 1;
            } else {
                ri_count += 1;
            }
        } else {
            ri_count = 0;
        }

        prev = cur;
        pos += step;
    }

    bounds.push(n);
    return bounds;
}

pub fn builtin_next_grapheme(bytes: [u8]^, byte_offset: i64) -> i64 {
    let n = bytes.len();
    if byte_offset >= n {
        return n;
    }
    let bounds = builtin_grapheme_boundaries(bytes);
    let s = bounds.as_slice();
    var i: i64 = 0;
    while i < s.len() {
        if s[i] > byte_offset {
            return s[i];
        }
        i += 1;
    }
    return n;
}

pub fn builtin_prev_grapheme(bytes: [u8]^, byte_offset: i64) -> i64 {
    if byte_offset <= 0 {
        return 0;
    }
    let bounds = builtin_grapheme_boundaries(bytes);
    let s = bounds.as_slice();
    var prev_b: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        if s[i] >= byte_offset {
            return prev_b;
        }
        prev_b = s[i];
        i += 1;
    }
    return prev_b;
}

// --- UAX #14 Line Break Opportunities ---

pub enum BreakKind {
    None,
    Allowed,
    Mandatory,
}

pub struct LineBreakOpp {
    pub byte_offset: i64,
    pub kind: BreakKind,
}

fn is_cjk_opening_punct(cp: u32) -> bool {
    if cp == 0x0028u32 || cp == 0x005Bu32 || cp == 0x007Bu32 { return true; }
    if cp == 0x2018u32 || cp == 0x201Cu32 { return true; }
    if cp == 0x3008u32 || cp == 0x300Au32 || cp == 0x300Cu32 || cp == 0x300Eu32 || cp == 0x3010u32 { return true; }
    if cp == 0x3014u32 || cp == 0x3016u32 || cp == 0x3018u32 || cp == 0x301Au32 { return true; }
    if cp == 0xFF08u32 || cp == 0xFF3Bu32 || cp == 0xFF5Bu32 || cp == 0xFF5Fu32 { return true; }
    return false;
}

fn is_cjk_closing_or_no_start_punct(cp: u32) -> bool {
    if cp == 0x0021u32 || cp == 0x0029u32 || cp == 0x002Cu32 || cp == 0x002Eu32 { return true; }
    if cp == 0x003Au32 || cp == 0x003Bu32 || cp == 0x003Fu32 || cp == 0x005Du32 || cp == 0x007Du32 { return true; }
    if cp == 0x2019u32 || cp == 0x201Du32 || cp == 0x2026u32 || cp == 0x2014u32 { return true; }
    if cp == 0x3001u32 || cp == 0x3002u32 { return true; }
    if cp == 0x3005u32 || cp == 0x30FCu32 { return true; }
    if cp == 0x3009u32 || cp == 0x300Bu32 || cp == 0x300Du32 || cp == 0x300Fu32 || cp == 0x3011u32 { return true; }
    if cp == 0x3015u32 || cp == 0x3017u32 || cp == 0x3019u32 || cp == 0x301Bu32 { return true; }
    if cp == 0xFF01u32 || cp == 0xFF09u32 || cp == 0xFF0Cu32 || cp == 0xFF0Eu32 { return true; }
    if cp == 0xFF1Au32 || cp == 0xFF1Bu32 || cp == 0xFF1Fu32 || cp == 0xFF3Du32 || cp == 0xFF5Du32 || cp == 0xFF60u32 { return true; }
    if cp == 0x3041u32 || cp == 0x3043u32 || cp == 0x3045u32 || cp == 0x3047u32 || cp == 0x3049u32 || cp == 0x3063u32 { return true; }
    if cp == 0x3083u32 || cp == 0x3085u32 || cp == 0x3087u32 || cp == 0x308Eu32 { return true; }
    if cp == 0x30A1u32 || cp == 0x30A3u32 || cp == 0x30A5u32 || cp == 0x30A7u32 || cp == 0x30A9u32 || cp == 0x30C3u32 { return true; }
    if cp == 0x30E3u32 || cp == 0x30E5u32 || cp == 0x30E7u32 || cp == 0x30EEu32 { return true; }
    return false;
}

fn is_cjk_ideographic_breakable(cp: u32) -> bool {
    if is_cjk_opening_punct(cp) || is_cjk_closing_or_no_start_punct(cp) {
        return false;
    }
    if cp >= 0x4E00u32 && cp <= 0x9FFFu32 { return true; }
    if cp >= 0x3400u32 && cp <= 0x4DBFu32 { return true; }
    if cp >= 0x3040u32 && cp <= 0x30FFu32 { return true; }
    if cp >= 0xAC00u32 && cp <= 0xD7A3u32 { return true; }
    if cp >= 0xF900u32 && cp <= 0xFAFFu32 { return true; }
    if cp >= 0x20000u32 && cp <= 0x2FFFDu32 { return true; }
    if is_extended_pictographic(cp) { return true; }
    return false;
}

fn is_space_break(cp: u32) -> bool {
    return cp == 0x0020u32 || cp == 0x0009u32 || cp == 0x3000u32 || (cp >= 0x2000u32 && cp <= 0x200Au32);
}

fn is_mandatory_break_cp(cp: u32) -> bool {
    return cp == 0x000Au32 || cp == 0x000Du32 || cp == 0x0085u32 || cp == 0x2028u32 || cp == 0x2029u32;
}

fn is_glue_cp(cp: u32) -> bool {
    return cp == 0x00A0u32 || cp == 0x202Fu32 || cp == 0x2060u32 || cp == 0xFEFFu32;
}

fn is_break_after_punct(cp: u32) -> bool {
    return cp == 0x002Du32 || cp == 0x2010u32 || cp == 0x002Fu32;
}

pub fn builtin_line_break_opportunities(bytes: [u8]^) -> Vec<LineBreakOpp> {
    var opps: Vec<LineBreakOpp> = Vec.new();
    let n = bytes.len();
    if n == 0 {
        return opps;
    }

    let gbounds = builtin_grapheme_boundaries(bytes);
    let gs = gbounds.as_slice();
    let num_clusters = gs.len() - 1;
    if num_clusters <= 0 {
        return opps;
    }

    var ci: i64 = 0;
    while ci < num_clusters {
        let cur_start = gs[ci];
        let cur_end = gs[ci + 1];
        let cur_cp = decode_utf8(bytes, cur_start).cp;

        if ci + 1 == num_clusters {
            let kind = if is_mandatory_break_cp(cur_cp) { BreakKind.Mandatory } else { BreakKind.Allowed };
            opps.push(LineBreakOpp { byte_offset: cur_end, kind: kind });
            ci += 1;
            continue;
        }

        let next_cp = decode_utf8(bytes, cur_end).cp;

        if is_mandatory_break_cp(cur_cp) {
            opps.push(LineBreakOpp { byte_offset: cur_end, kind: BreakKind.Mandatory });
            ci += 1;
            continue;
        }
        if is_mandatory_break_cp(next_cp) || is_glue_cp(cur_cp) || is_glue_cp(next_cp) {
            ci += 1;
            continue;
        }
        if is_space_break(next_cp) || is_cjk_opening_punct(cur_cp) || is_cjk_closing_or_no_start_punct(next_cp) {
            ci += 1;
            continue;
        }
        if is_space_break(cur_cp) {
            opps.push(LineBreakOpp { byte_offset: cur_end, kind: BreakKind.Allowed });
            ci += 1;
            continue;
        }
        if is_break_after_punct(cur_cp) {
            if !(next_cp >= 0x30u32 && next_cp <= 0x39u32) && !is_break_after_punct(next_cp) {
                opps.push(LineBreakOpp { byte_offset: cur_end, kind: BreakKind.Allowed });
            }
            ci += 1;
            continue;
        }
        if is_cjk_closing_or_no_start_punct(cur_cp) && (cur_cp >= 0x3000u32 || is_cjk_ideographic_breakable(next_cp)) {
            opps.push(LineBreakOpp { byte_offset: cur_end, kind: BreakKind.Allowed });
            ci += 1;
            continue;
        }
        if is_cjk_ideographic_breakable(cur_cp) || is_cjk_ideographic_breakable(next_cp) {
            opps.push(LineBreakOpp { byte_offset: cur_end, kind: BreakKind.Allowed });
            ci += 1;
            continue;
        }

        ci += 1;
    }

    return opps;
}

// --- UAX #24 Script Run Segmentation ---

pub enum Script {
    Common,
    Inherited,
    Latin,
    Han,
    Hiragana,
    Katakana,
    Hangul,
    Arabic,
    Hebrew,
    Cyrillic,
    Greek,
}

pub struct ScriptRun {
    pub byte_start: i64,
    pub byte_end: i64,
    pub script: Script,
}

pub fn script_tag(s: Script) -> i32 {
    s match {
        Script.Common => { return 0; }
        Script.Inherited => { return 1; }
        Script.Latin => { return 2; }
        Script.Han => { return 3; }
        Script.Hiragana => { return 4; }
        Script.Katakana => { return 5; }
        Script.Hangul => { return 6; }
        Script.Arabic => { return 7; }
        Script.Hebrew => { return 8; }
        Script.Cyrillic => { return 9; }
        Script.Greek => { return 10; }
    };
}

pub fn script_eq(a: Script, b: Script) -> bool {
    return script_tag(a) == script_tag(b);
}

pub fn script_of(cp: u32) -> Script {
    if cp == 0x200Cu32 || cp == 0x200Du32 { return Script.Inherited; }
    if (cp >= 0x0300u32 && cp <= 0x036Fu32) || (cp >= 0x1AB0u32 && cp <= 0x1AFFu32) { return Script.Inherited; }
    if (cp >= 0x1DC0u32 && cp <= 0x1DFFu32) || (cp >= 0x20D0u32 && cp <= 0x20FFu32) { return Script.Inherited; }
    if (cp >= 0xFE00u32 && cp <= 0xFE0Fu32) || (cp >= 0xFE20u32 && cp <= 0xFE2Fu32) { return Script.Inherited; }
    if (cp >= 0xE0100u32 && cp <= 0xE01EFu32) || cp == 0x3099u32 || cp == 0x309Au32 { return Script.Inherited; }
    if cp >= 0x064Bu32 && cp <= 0x065Fu32 { return Script.Inherited; }
    if cp >= 0x0591u32 && cp <= 0x05BDu32 { return Script.Inherited; }

    if (cp >= 0x0041u32 && cp <= 0x005Au32) || (cp >= 0x0061u32 && cp <= 0x007Au32) { return Script.Latin; }
    if (cp >= 0x00C0u32 && cp <= 0x024Fu32 && cp != 0x00D7u32 && cp != 0x00F7u32) { return Script.Latin; }
    if cp >= 0x1E00u32 && cp <= 0x1EFFu32 { return Script.Latin; }

    if (cp >= 0x0370u32 && cp <= 0x03FFu32) || (cp >= 0x1F00u32 && cp <= 0x1FFFu32) { return Script.Greek; }
    if (cp >= 0x0400u32 && cp <= 0x052Fu32) || (cp >= 0x2DE0u32 && cp <= 0x2DFFu32) || (cp >= 0xA640u32 && cp <= 0xA69Fu32) {
        return Script.Cyrillic;
    }
    if (cp >= 0x0590u32 && cp <= 0x05FFu32) || (cp >= 0xFB1Du32 && cp <= 0xFB4Fu32) { return Script.Hebrew; }
    if (cp >= 0x0600u32 && cp <= 0x06FFu32) || (cp >= 0x0750u32 && cp <= 0x077Fu32) { return Script.Arabic; }
    if (cp >= 0x08A0u32 && cp <= 0x08FFu32) || (cp >= 0xFB50u32 && cp <= 0xFDFFu32) || (cp >= 0xFE70u32 && cp <= 0xFEFFu32) {
        return Script.Arabic;
    }
    if cp >= 0x3040u32 && cp <= 0x309Fu32 { return Script.Hiragana; }
    if (cp >= 0x30A0u32 && cp <= 0x30FFu32) || (cp >= 0x31F0u32 && cp <= 0x31FFu32) || (cp >= 0xFF65u32 && cp <= 0xFF9Fu32) {
        return Script.Katakana;
    }
    if (cp >= 0xAC00u32 && cp <= 0xD7AFu32) || (cp >= 0x1100u32 && cp <= 0x11FFu32) || (cp >= 0x3130u32 && cp <= 0x318Fu32) {
        return Script.Hangul;
    }
    if (cp >= 0x4E00u32 && cp <= 0x9FFFu32) || (cp >= 0x3400u32 && cp <= 0x4DBFu32) { return Script.Han; }
    if (cp >= 0x2E80u32 && cp <= 0x2EFFu32) || (cp >= 0xF900u32 && cp <= 0xFAFFu32) { return Script.Han; }
    if (cp >= 0x20000u32 && cp <= 0x2FFFDu32) || cp == 0x3005u32 || cp == 0x3007u32 { return Script.Han; }

    return Script.Common;
}

fn is_common_or_inherited(s: Script) -> bool {
    let t = script_tag(s);
    return t == 0 || t == 1;
}

pub fn builtin_script_runs(bytes: [u8]^) -> Vec<ScriptRun> {
    var runs: Vec<ScriptRun> = Vec.new();
    let n = bytes.len();
    if n == 0 {
        return runs;
    }

    var starts: Vec<i64> = Vec.new();
    var ends: Vec<i64> = Vec.new();
    var scripts: Vec<Script> = Vec.new();

    var pos: i64 = 0;
    while pos < n {
        let dec = decode_utf8(bytes, pos);
        let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
        starts.push(pos);
        ends.push(pos + step);
        scripts.push(script_of(dec.cp));
        pos += step;
    }

    let count = scripts.len();
    var resolved: Vec<Script> = Vec.new();
    var cur_explicit = Script.Common;
    var i: i64 = 0;
    while i < count {
        let sc = scripts.as_slice()[i];
        if !is_common_or_inherited(sc) {
            cur_explicit = sc;
            resolved.push(sc);
        } else {
            resolved.push(cur_explicit);
        }
        i += 1;
    }

    var next_explicit = Script.Common;
    i = count - 1;
    while i >= 0 {
        let sc = resolved.as_slice()[i];
        if !is_common_or_inherited(sc) {
            next_explicit = sc;
        } else if !is_common_or_inherited(next_explicit) {
            resolved.as_mut_slice()[i] = next_explicit;
        }
        i -= 1;
    }

    var run_start = starts.as_slice()[0];
    var run_end = ends.as_slice()[0];
    var run_script = resolved.as_slice()[0];
    i = 1;
    while i < count {
        let sc = resolved.as_slice()[i];
        if script_eq(sc, run_script) {
            run_end = ends.as_slice()[i];
        } else {
            runs.push(ScriptRun { byte_start: run_start, byte_end: run_end, script: run_script });
            run_start = starts.as_slice()[i];
            run_end = ends.as_slice()[i];
            run_script = sc;
        }
        i += 1;
    }
    runs.push(ScriptRun { byte_start: run_start, byte_end: run_end, script: run_script });
    return runs;
}

// --- UAX #9 BiDi (Bidirectional Algorithm) ---

pub enum BidiClass {
    L,
    R,
    AL,
    EN,
    ES,
    ET,
    AN,
    CS,
    NSM,
    BN,
    B,
    S,
    WS,
    ON,
    LRI,
    RLI,
    FSI,
    PDI,
}

pub fn bidi_class_tag(c: BidiClass) -> i32 {
    c match {
        BidiClass.L => { return 0; }
        BidiClass.R => { return 1; }
        BidiClass.AL => { return 2; }
        BidiClass.EN => { return 3; }
        BidiClass.ES => { return 4; }
        BidiClass.ET => { return 5; }
        BidiClass.AN => { return 6; }
        BidiClass.CS => { return 7; }
        BidiClass.NSM => { return 8; }
        BidiClass.BN => { return 9; }
        BidiClass.B => { return 10; }
        BidiClass.S => { return 11; }
        BidiClass.WS => { return 12; }
        BidiClass.ON => { return 13; }
        BidiClass.LRI => { return 14; }
        BidiClass.RLI => { return 15; }
        BidiClass.FSI => { return 16; }
        BidiClass.PDI => { return 17; }
    };
}

pub fn bidi_class_of(cp: u32) -> BidiClass {
    if cp == 0x2066u32 { return BidiClass.LRI; }
    if cp == 0x2067u32 { return BidiClass.RLI; }
    if cp == 0x2068u32 { return BidiClass.FSI; }
    if cp == 0x2069u32 { return BidiClass.PDI; }

    if cp == 0x000Au32 || cp == 0x000Du32 || cp == 0x001Cu32 || cp == 0x001Du32 || cp == 0x001Eu32 || cp == 0x0085u32 || cp == 0x2029u32 {
        return BidiClass.B;
    }
    if cp == 0x0009u32 || cp == 0x000Bu32 || cp == 0x001Fu32 { return BidiClass.S; }
    if cp == 0x0020u32 || cp == 0x000Cu32 || cp == 0x1680u32 || cp == 0x2028u32 || cp == 0x205Fu32 || cp == 0x3000u32 {
        return BidiClass.WS;
    }
    if cp >= 0x2000u32 && cp <= 0x200Au32 { return BidiClass.WS; }

    if cp == 0x200Bu32 || cp == 0x200Cu32 || cp == 0x200Du32 || cp == 0x2060u32 || cp == 0xFEFFu32 {
        return BidiClass.BN;
    }
    if cp == 0x00ADu32 || (cp >= 0x0000u32 && cp <= 0x0008u32) || (cp >= 0x000Eu32 && cp <= 0x001Bu32) {
        return BidiClass.BN;
    }

    if cp == 0x200Eu32 { return BidiClass.L; }
    if cp == 0x200Fu32 { return BidiClass.R; }
    if cp == 0x061Cu32 { return BidiClass.AL; }

    if (cp >= 0x0300u32 && cp <= 0x036Fu32) || (cp >= 0x1AB0u32 && cp <= 0x1AFFu32) { return BidiClass.NSM; }
    if (cp >= 0x1DC0u32 && cp <= 0x1DFFu32) || (cp >= 0x20D0u32 && cp <= 0x20FFu32) { return BidiClass.NSM; }
    if (cp >= 0xFE00u32 && cp <= 0xFE0Fu32) || (cp >= 0xFE20u32 && cp <= 0xFE2Fu32) { return BidiClass.NSM; }
    if (cp >= 0x0591u32 && cp <= 0x05BDu32) || (cp >= 0x064Bu32 && cp <= 0x065Fu32) || cp == 0x0670u32 {
        return BidiClass.NSM;
    }

    if (cp >= 0x0030u32 && cp <= 0x0039u32) || (cp >= 0x06F0u32 && cp <= 0x06F9u32) { return BidiClass.EN; }
    if cp >= 0x0660u32 && cp <= 0x0669u32 { return BidiClass.AN; }
    if cp == 0x002Bu32 || cp == 0x002Du32 { return BidiClass.ES; }
    if cp == 0x0023u32 || cp == 0x0024u32 || cp == 0x0025u32 || cp == 0x00B0u32 || cp == 0x00B1u32 { return BidiClass.ET; }
    if (cp >= 0x00A2u32 && cp <= 0x00A5u32) || cp == 0x20ACu32 { return BidiClass.ET; }
    if cp == 0x002Cu32 || cp == 0x002Eu32 || cp == 0x002Fu32 || cp == 0x003Au32 || cp == 0x00A0u32 { return BidiClass.CS; }

    if (cp >= 0x0590u32 && cp <= 0x05FFu32) || (cp >= 0xFB1Du32 && cp <= 0xFB4Fu32) { return BidiClass.R; }
    if (cp >= 0x0600u32 && cp <= 0x06FFu32) || (cp >= 0x0750u32 && cp <= 0x077Fu32) { return BidiClass.AL; }
    if (cp >= 0x08A0u32 && cp <= 0x08FFu32) || (cp >= 0xFB50u32 && cp <= 0xFDFFu32) || (cp >= 0xFE70u32 && cp <= 0xFEFFu32) {
        return BidiClass.AL;
    }

    if cp < 0x0041u32 { return BidiClass.ON; }
    if cp >= 0x005Bu32 && cp <= 0x0060u32 { return BidiClass.ON; }
    if cp >= 0x007Bu32 && cp <= 0x007Fu32 { return BidiClass.ON; }
    if cp >= 0x2000u32 && cp <= 0x2BFFu32 { return BidiClass.ON; }
    if cp >= 0x3001u32 && cp <= 0x303Fu32 { return BidiClass.ON; }
    if cp >= 0xFF01u32 && cp <= 0xFF0Fu32 { return BidiClass.ON; }
    if cp >= 0xFF1Au32 && cp <= 0xFF20u32 { return BidiClass.ON; }
    if cp >= 0xFF3Bu32 && cp <= 0xFF40u32 { return BidiClass.ON; }
    if cp >= 0xFF5Bu32 && cp <= 0xFF65u32 { return BidiClass.ON; }
    if cp >= 0x1F000u32 && cp <= 0x1FAFFu32 { return BidiClass.ON; }

    return BidiClass.L;
}

pub fn builtin_detect_paragraph_direction(bytes: [u8]^) -> zui_abi.TextDirection {
    let n = bytes.len();
    var pos: i64 = 0;
    var iso_depth: i64 = 0;
    while pos < n {
        let dec = decode_utf8(bytes, pos);
        let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
        let cls = bidi_class_tag(bidi_class_of(dec.cp));
        if cls == 14 || cls == 15 || cls == 16 {
            iso_depth += 1;
        } else if cls == 17 {
            if iso_depth > 0 { iso_depth -= 1; }
        } else if iso_depth == 0 {
            if cls == 0 { return zui_abi.TextDirection.Ltr; }
            if cls == 1 || cls == 2 { return zui_abi.TextDirection.Rtl; }
        }
        pos += step;
    }
    return zui_abi.TextDirection.Ltr;
}

pub struct BidiScalar {
    pub byte_start: i64,
    pub byte_end: i64,
    pub cp: u32,
    pub orig_class: BidiClass,
    pub level: u8,
}

pub struct BidiParagraph {
    pub base_level: u8,
    pub scalars: Vec<BidiScalar>,
}

pub struct BidiVisualRun {
    pub start_idx: i64,
    pub end_idx: i64,
    pub level: u8,
    pub is_rtl: bool,
}

fn is_neutral_tag(t: i32) -> bool {
    return t == 9 || (t >= 10 && t <= 17);
}

fn strong_for_neutral(t: i32) -> i32 {
    if t == 0 { return 0; }
    if t == 1 || t == 3 || t == 6 { return 1; }
    return -1;
}

pub fn builtin_bidi_analyze(bytes: [u8]^, base_dir: zui_abi.TextDirection) -> BidiParagraph {
    let base_level: u8 = base_dir match {
        zui_abi.TextDirection.Ltr => 0u8,
        zui_abi.TextDirection.Rtl => 1u8,
    };

    var scalars: Vec<BidiScalar> = Vec.new();
    var work_tags: Vec<i32> = Vec.new();
    var embed_levels: Vec<u8> = Vec.new();

    let n = bytes.len();
    var pos: i64 = 0;
    while pos < n {
        let dec = decode_utf8(bytes, pos);
        let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
        let cls = bidi_class_of(dec.cp);
        scalars.push(BidiScalar {
            byte_start: pos,
            byte_end: pos + step,
            cp: dec.cp,
            orig_class: cls,
            level: base_level,
        });
        work_tags.push(bidi_class_tag(cls));
        embed_levels.push(base_level);
        pos += step;
    }

    let count = scalars.len();
    if count == 0 {
        return BidiParagraph { base_level: base_level, scalars: scalars };
    }

    var level_stack: Vec<u8> = Vec.new();
    level_stack.push(base_level);
    var cur_level: u8 = base_level;
    var i: i64 = 0;
    while i < count {
        let t = work_tags.as_slice()[i];
        if t == 14 || t == 15 || t == 16 {
            embed_levels.as_mut_slice()[i] = cur_level;
            var want_rtl = false;
            if t == 15 {
                want_rtl = true;
            } else if t == 16 {
                var j = i + 1;
                var depth: i64 = 0;
                while j < count {
                    let tj = work_tags.as_slice()[j];
                    if tj == 14 || tj == 15 || tj == 16 { depth += 1; }
                    else if tj == 17 {
                        if depth == 0 { break; }
                        depth -= 1;
                    } else if depth == 0 {
                        if tj == 0 { want_rtl = false; break; }
                        if tj == 1 || tj == 2 { want_rtl = true; break; }
                    }
                    j += 1;
                }
            }
            var next_lvl: u8 = cur_level;
            if want_rtl {
                next_lvl = if (cur_level % 2u8) == 0u8 { cur_level + 1u8 } else { cur_level + 2u8 };
            } else {
                next_lvl = if (cur_level % 2u8) == 0u8 { cur_level + 2u8 } else { cur_level + 1u8 };
            }
            if next_lvl <= 125u8 {
                cur_level = next_lvl;
                level_stack.push(cur_level);
            }
        } else if t == 17 {
            if level_stack.len() > 1 {
                let _ = level_stack.pop();
                cur_level = level_stack.as_slice()[level_stack.len() - 1];
            }
            embed_levels.as_mut_slice()[i] = cur_level;
        } else {
            embed_levels.as_mut_slice()[i] = cur_level;
        }
        i += 1;
    }

    var run_start: i64 = 0;
    while run_start < count {
        let elvl = embed_levels.as_slice()[run_start];
        var run_end = run_start + 1;
        while run_end < count && embed_levels.as_slice()[run_end] == elvl {
            run_end += 1;
        }
        let sos: i32 = if (elvl % 2u8) == 0u8 { 0 } else { 1 };
        let eos: i32 = sos;

        var prev_t = sos;
        i = run_start;
        while i < run_end {
            let t = work_tags.as_slice()[i];
            if t == 8 {
                if prev_t >= 14 && prev_t <= 17 {
                    work_tags.as_mut_slice()[i] = 13;
                    prev_t = 13;
                } else {
                    work_tags.as_mut_slice()[i] = prev_t;
                }
            } else {
                prev_t = t;
            }
            i += 1;
        }

        var last_strong = sos;
        i = run_start;
        while i < run_end {
            let t = work_tags.as_slice()[i];
            if t == 0 || t == 1 || t == 2 {
                last_strong = t;
            } else if t == 3 && last_strong == 2 {
                work_tags.as_mut_slice()[i] = 6;
            }
            i += 1;
        }

        i = run_start;
        while i < run_end {
            if work_tags.as_slice()[i] == 2 {
                work_tags.as_mut_slice()[i] = 1;
            }
            i += 1;
        }

        i = run_start + 1;
        while i + 1 < run_end {
            let t = work_tags.as_slice()[i];
            let tp = work_tags.as_slice()[i - 1];
            let tn = work_tags.as_slice()[i + 1];
            if t == 4 && tp == 3 && tn == 3 {
                work_tags.as_mut_slice()[i] = 3;
            } else if t == 7 && tp == 3 && tn == 3 {
                work_tags.as_mut_slice()[i] = 3;
            } else if t == 7 && tp == 6 && tn == 6 {
                work_tags.as_mut_slice()[i] = 6;
            }
            i += 1;
        }

        i = run_start;
        while i < run_end {
            if work_tags.as_slice()[i] == 5 {
                var j = i;
                while j < run_end && work_tags.as_slice()[j] == 5 {
                    j += 1;
                }
                let prev_en = i > run_start && work_tags.as_slice()[i - 1] == 3;
                let next_en = j < run_end && work_tags.as_slice()[j] == 3;
                if prev_en || next_en {
                    var k = i;
                    while k < j {
                        work_tags.as_mut_slice()[k] = 3;
                        k += 1;
                    }
                }
                i = j;
            } else {
                i += 1;
            }
        }

        i = run_start;
        while i < run_end {
            let t = work_tags.as_slice()[i];
            if t == 4 || t == 5 || t == 7 {
                work_tags.as_mut_slice()[i] = 13;
            }
            i += 1;
        }

        last_strong = sos;
        i = run_start;
        while i < run_end {
            let t = work_tags.as_slice()[i];
            if t == 0 || t == 1 {
                last_strong = t;
            } else if t == 3 && last_strong == 0 {
                work_tags.as_mut_slice()[i] = 0;
            }
            i += 1;
        }

        i = run_start;
        while i < run_end {
            if is_neutral_tag(work_tags.as_slice()[i]) {
                var j = i;
                while j < run_end && is_neutral_tag(work_tags.as_slice()[j]) {
                    j += 1;
                }
                let before_s = if i > run_start { strong_for_neutral(work_tags.as_slice()[i - 1]) } else { sos };
                let after_s = if j < run_end { strong_for_neutral(work_tags.as_slice()[j]) } else { eos };
                let resolved_t = if before_s == after_s && before_s >= 0 { before_s } else { sos };
                var k = i;
                while k < j {
                    work_tags.as_mut_slice()[k] = resolved_t;
                    k += 1;
                }
                i = j;
            } else {
                i += 1;
            }
        }

        i = run_start;
        while i < run_end {
            let t = work_tags.as_slice()[i];
            var lvl = elvl;
            if (elvl % 2u8) == 0u8 {
                if t == 1 {
                    lvl = elvl + 1u8;
                } else if t == 3 || t == 6 {
                    lvl = elvl + 2u8;
                }
            } else {
                if t == 0 || t == 3 || t == 6 {
                    lvl = elvl + 1u8;
                }
            }
            scalars.as_mut_slice()[i].level = lvl;
            i += 1;
        }

        run_start = run_end;
    }

    return BidiParagraph { base_level: base_level, scalars: scalars };
}

pub fn bidi_apply_l1(scalars: [BidiScalar]^, levels_out: [u8]~, line_start: i64, line_end: i64, base_level: u8) {
    var i = line_end - 1;
    while i >= line_start {
        let orig = bidi_class_tag(scalars[i].orig_class);
        if orig == 10 || orig == 11 || orig == 12 || orig == 9 || (orig >= 14 && orig <= 17) {
            levels_out[i - line_start] = base_level;
        } else {
            break;
        }
        i -= 1;
    }
}

pub fn builtin_bidi_reorder_visual_runs(levels: [u8]^, start_idx: i64, end_idx: i64) -> Vec<BidiVisualRun> {
    var runs: Vec<BidiVisualRun> = Vec.new();
    if end_idx <= start_idx || start_idx < 0 || end_idx > levels.len() {
        return runs;
    }

    var rs = start_idx;
    while rs < end_idx {
        let lvl = levels[rs];
        var re = rs + 1;
        while re < end_idx && levels[re] == lvl {
            re += 1;
        }
        runs.push(BidiVisualRun {
            start_idx: rs,
            end_idx: re,
            level: lvl,
            is_rtl: (lvl % 2u8) == 1u8,
        });
        rs = re;
    }

    var max_lvl: u8 = 0u8;
    var min_odd: u8 = 255u8;
    var i: i64 = 0;
    let rcount = runs.len();
    while i < rcount {
        let lvl = runs.as_slice()[i].level;
        if lvl > max_lvl { max_lvl = lvl; }
        if (lvl % 2u8) == 1u8 && lvl < min_odd { min_odd = lvl; }
        i += 1;
    }

    if min_odd > max_lvl {
        return runs;
    }

    var cur: i32 = i32(max_lvl);
    let stop: i32 = i32(min_odd);
    while cur >= stop {
        var j: i64 = 0;
        while j < rcount {
            if i32(runs.as_slice()[j].level) >= cur {
                var k = j;
                while k < rcount && i32(runs.as_slice()[k].level) >= cur {
                    k += 1;
                }
                var lo = j;
                var hi = k - 1;
                while lo < hi {
                    let tmp = runs.as_slice()[lo];
                    let rhs = runs.as_slice()[hi];
                    runs.as_mut_slice()[lo] = rhs;
                    runs.as_mut_slice()[hi] = tmp;
                    lo += 1;
                    hi -= 1;
                }
                j = k;
            } else {
                j += 1;
            }
        }
        cur -= 1;
    }

    return runs;
}

// ============================================================================
// SECTION 2: Same-Snapshot Text Coordinate Conversion (v0.6.2 §5.6)
// ============================================================================

pub enum OffsetError {
    OutOfBounds,
    NotUtf8Boundary,
    InvalidUtf8,
    InvalidIndex,
}

pub struct TextCoord {
    pub utf8_byte: i64,
    pub utf16_unit: i64,
    pub scalar_index: i64,
    pub grapheme_index: i64,
}

pub struct OffsetMap {
    pub doc_rev: u64,
    pub byte_len: i64,
    pub utf16_len: i64,
    pub scalar_len: i64,
    pub grapheme_len: i64,
    scalar_byte_offsets: Vec<i64>,
    scalar_utf16_offsets: Vec<i64>,
    grapheme_byte_offsets: Vec<i64>,
}

impl OffsetMap {
    pub fn build(bytes: [u8]^, doc_rev: u64, provider: UnicodeProvider^) -> OffsetMap!OffsetError {
        let n = bytes.len();
        var sb: Vec<i64> = Vec.new();
        var su16: Vec<i64> = Vec.new();
        var pos: i64 = 0;
        var u16_acc: i64 = 0;

        while pos < n {
            let dec = decode_utf8(bytes, pos);
            if !dec.valid || dec.byte_len <= 0 {
                return .err(OffsetError.InvalidUtf8);
            }
            sb.push(pos);
            su16.push(u16_acc);
            u16_acc += if dec.cp > 0xFFFFu32 { 2 } else { 1 };
            pos += dec.byte_len;
        }
        let sc_len = sb.len();
        sb.push(n);
        su16.push(u16_acc);

        let gb = provider.grapheme_boundaries(bytes);
        let g_len = if gb.len() > 0 { gb.len() - 1 } else { 0 };

        return OffsetMap {
            doc_rev: doc_rev,
            byte_len: n,
            utf16_len: u16_acc,
            scalar_len: sc_len,
            grapheme_len: g_len,
            scalar_byte_offsets: sb,
            scalar_utf16_offsets: su16,
            grapheme_byte_offsets: gb,
        };
    }

    pub fn is_utf8_boundary(self^, byte_offset: i64) -> bool {
        if byte_offset < 0 || byte_offset > self.byte_len {
            return false;
        }
        let s = self.scalar_byte_offsets.as_slice();
        var lo: i64 = 0;
        var hi: i64 = s.len() - 1;
        while lo <= hi {
            let mid = lo + (hi - lo) / 2;
            let v = s[mid];
            if v == byte_offset { return true; }
            if v < byte_offset { lo = mid + 1; } else { hi = mid - 1; }
        }
        return false;
    }

    fn grapheme_index_for_byte(self^, byte_offset: i64) -> i64 {
        let g = self.grapheme_byte_offsets.as_slice();
        var lo: i64 = 0;
        var hi: i64 = g.len() - 1;
        var best: i64 = 0;
        while lo <= hi {
            let mid = lo + (hi - lo) / 2;
            if g[mid] <= byte_offset {
                best = mid;
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        return best;
    }

    pub fn from_utf8_byte(self^, byte_offset: i64) -> TextCoord!OffsetError {
        if byte_offset < 0 || byte_offset > self.byte_len {
            return .err(OffsetError.OutOfBounds);
        }
        let s = self.scalar_byte_offsets.as_slice();
        var lo: i64 = 0;
        var hi: i64 = s.len() - 1;
        while lo <= hi {
            let mid = lo + (hi - lo) / 2;
            let v = s[mid];
            if v == byte_offset {
                return TextCoord {
                    utf8_byte: byte_offset,
                    utf16_unit: self.scalar_utf16_offsets.as_slice()[mid],
                    scalar_index: mid,
                    grapheme_index: self.grapheme_index_for_byte(byte_offset),
                };
            }
            if v < byte_offset { lo = mid + 1; } else { hi = mid - 1; }
        }
        return .err(OffsetError.NotUtf8Boundary);
    }

    pub fn from_utf16(self^, utf16_offset: i64) -> TextCoord!OffsetError {
        if utf16_offset < 0 || utf16_offset > self.utf16_len {
            return .err(OffsetError.OutOfBounds);
        }
        let u = self.scalar_utf16_offsets.as_slice();
        var lo: i64 = 0;
        var hi: i64 = u.len() - 1;
        while lo <= hi {
            let mid = lo + (hi - lo) / 2;
            let v = u[mid];
            if v == utf16_offset {
                let b = self.scalar_byte_offsets.as_slice()[mid];
                return TextCoord {
                    utf8_byte: b,
                    utf16_unit: utf16_offset,
                    scalar_index: mid,
                    grapheme_index: self.grapheme_index_for_byte(b),
                };
            }
            if v < utf16_offset { lo = mid + 1; } else { hi = mid - 1; }
        }
        // Reject mid-surrogate-pair UTF-16 offset
        return .err(OffsetError.InvalidIndex);
    }

    pub fn from_scalar(self^, scalar_idx: i64) -> TextCoord!OffsetError {
        if scalar_idx < 0 || scalar_idx > self.scalar_len {
            return .err(OffsetError.OutOfBounds);
        }
        let b = self.scalar_byte_offsets.as_slice()[scalar_idx];
        return TextCoord {
            utf8_byte: b,
            utf16_unit: self.scalar_utf16_offsets.as_slice()[scalar_idx],
            scalar_index: scalar_idx,
            grapheme_index: self.grapheme_index_for_byte(b),
        };
    }

    pub fn from_grapheme(self^, grapheme_idx: i64) -> TextCoord!OffsetError {
        if grapheme_idx < 0 || grapheme_idx > self.grapheme_len {
            return .err(OffsetError.OutOfBounds);
        }
        let b = self.grapheme_byte_offsets.as_slice()[grapheme_idx];
        return self.from_utf8_byte(b);
    }

    pub fn utf8_to_utf16(self^, byte_offset: i64) -> i64!OffsetError {
        let c = self.from_utf8_byte(byte_offset)!;
        return c.utf16_unit;
    }

    pub fn utf16_to_utf8(self^, utf16_offset: i64) -> i64!OffsetError {
        let c = self.from_utf16(utf16_offset)!;
        return c.utf8_byte;
    }

    pub fn utf8_to_scalar(self^, byte_offset: i64) -> i64!OffsetError {
        let c = self.from_utf8_byte(byte_offset)!;
        return c.scalar_index;
    }

    pub fn scalar_to_utf8(self^, scalar_idx: i64) -> i64!OffsetError {
        let c = self.from_scalar(scalar_idx)!;
        return c.utf8_byte;
    }

    pub fn utf8_to_grapheme(self^, byte_offset: i64) -> i64!OffsetError {
        let c = self.from_utf8_byte(byte_offset)!;
        return c.grapheme_index;
    }

    pub fn grapheme_to_utf8(self^, grapheme_idx: i64) -> i64!OffsetError {
        let c = self.from_grapheme(grapheme_idx)!;
        return c.utf8_byte;
    }
}

// ============================================================================
// SECTION 3: FontRegistry & Dynamic FreeType / HarfBuzz C ABI Bridge
// All `trust` FFI is strictly isolated inside this section.
// Verified Linux x86_64 FreeType 2.13.2 + HarfBuzz 8.3.0 struct layouts:
//   FT_FaceRec (248B): units_per_EM@136(u16), ascender@138(i16), descender@140(i16),
//                      height@142(i16), glyph@152(ptr), size@160(ptr)
//   FT_SizeRec (88B):  metrics.ascender@48(i64 26.6), metrics.descender@56(i64 26.6),
//                      metrics.height@64(i64 26.6)
//   FT_GlyphSlotRec (304B): advance.x@128(i64 26.6), advance.y@136(i64 26.6),
//                      bitmap.rows@152(u32), bitmap.width@156(u32), bitmap.pitch@160(i32),
//                      bitmap.buffer@168(ptr), bitmap.pixel_mode@178(u8),
//                      bitmap_left@192(i32), bitmap_top@196(i32)
//   hb_glyph_info_t (20B):     codepoint@0(u32), mask@4(u32), cluster@8(u32)
//   hb_glyph_position_t (20B): x_advance@0(i32), y_advance@4(i32), x_offset@8(i32), y_offset@12(i32)
// ============================================================================

extern "C" fn memcpy(dst: u8~&, src: c_handle, n: usize) -> c_handle;

// OS-agnostic dynamic library symbol table injected by host platform adapters
// (`zui_platform_linux` via dlopen, `zui_platform_win32` via Win32 loader/DirectWrite, etc.).
// Shared `zui_text` contains ZERO OS-specific dynamic library calls (`dlopen`/`dlsym`/`dlclose`)
// and ZERO hardcoded OS font paths so Win64/Wasm/Apple/Android cross-compilation stays clean.
pub struct NativeFontLibTable {
    pub ft_dl: c_handle,
    pub hb_dl: c_handle,
    pub sym_close_lib: c_handle,
    pub sym_ft_init: c_handle,
    pub sym_ft_done: c_handle,
    pub sym_ft_new_face: c_handle,
    pub sym_ft_done_face: c_handle,
    pub sym_ft_set_pixel_sizes: c_handle,
    pub sym_ft_get_char_index: c_handle,
    pub sym_ft_load_glyph: c_handle,
    pub sym_ft_get_kerning: c_handle,
    pub sym_hb_ft_font_create: c_handle,
    pub sym_hb_font_destroy: c_handle,
    pub sym_hb_buf_create: c_handle,
    pub sym_hb_buf_destroy: c_handle,
    pub sym_hb_buf_add_utf8: c_handle,
    pub sym_hb_buf_guess: c_handle,
    pub sym_hb_buf_set_dir: c_handle,
    pub sym_hb_shape: c_handle,
    pub sym_hb_get_infos: c_handle,
    pub sym_hb_get_pos: c_handle,
}

impl NativeFontLibTable {
    pub fn empty() -> NativeFontLibTable {
        return NativeFontLibTable {
            ft_dl: c_null(),
            hb_dl: c_null(),
            sym_close_lib: c_null(),
            sym_ft_init: c_null(),
            sym_ft_done: c_null(),
            sym_ft_new_face: c_null(),
            sym_ft_done_face: c_null(),
            sym_ft_set_pixel_sizes: c_null(),
            sym_ft_get_char_index: c_null(),
            sym_ft_load_glyph: c_null(),
            sym_ft_get_kerning: c_null(),
            sym_hb_ft_font_create: c_null(),
            sym_hb_font_destroy: c_null(),
            sym_hb_buf_create: c_null(),
            sym_hb_buf_destroy: c_null(),
            sym_hb_buf_add_utf8: c_null(),
            sym_hb_buf_guess: c_null(),
            sym_hb_buf_set_dir: c_null(),
            sym_hb_shape: c_null(),
            sym_hb_get_infos: c_null(),
            sym_hb_get_pos: c_null(),
        };
    }
}

pub struct FontCandidateSpec {
    pub family: Vec<u8>,
    pub path: Vec<u8>,
    pub weight: u16,
    pub italic: bool,
    pub font_family: zui_abi.FontFamily,
}

impl FontCandidateSpec {
    pub fn new(family: [u8]^, path: [u8]^, weight: u16, italic: bool) -> FontCandidateSpec {
        return FontCandidateSpec {
            family: clone_bytes(family),
            path: clone_bytes(path),
            weight: weight,
            italic: italic,
            font_family: zui_abi.FontFamily.Ui,
        };
    }

    pub fn new_for_family(
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        path: [u8]^,
        weight: u16,
        italic: bool,
    ) -> FontCandidateSpec {
        return FontCandidateSpec {
            family: clone_bytes(family),
            path: clone_bytes(path),
            weight: weight,
            italic: italic,
            font_family: font_family,
        };
    }
}

fn call_close_lib(sym: c_handle, handle: c_handle) {
    if sym == c_null() || handle == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        let _ = f(handle);
    }
}

fn make_cstr(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
}

fn clone_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn read_u16_le(buf: [u8]^, off: i64) -> u16 {
    return u16(u32(buf[off]) | (u32(buf[off + 1]) << 8u32));
}

fn read_i16_le(buf: [u8]^, off: i64) -> i16 {
    let u = i64(read_u16_le(buf, off));
    if u >= 32768 { return i16(u - 65536); }
    return i16(u);
}

fn read_u32_le(buf: [u8]^, off: i64) -> u32 {
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

fn read_i32_le(buf: [u8]^, off: i64) -> i32 {
    let u = u64(read_u32_le(buf, off));
    if u >= 2147483648u64 {
        return i32(i64(u) - 4294967296);
    }
    return i32(u);
}

fn read_i64_le(buf: [u8]^, off: i64) -> i64 {
    let lo = i64(read_u32_le(buf, off));
    let hi = i64(read_i32_le(buf, off + 4));
    return hi * 4294967296 + lo;
}

fn read_handle_at(buf: [u8]^, off: i64) -> c_handle {
    var h: c_handle = c_null();
    trust {
        let dst = (h.~&).cast.<u8>();
        let src = buf[off].^&;
        var i: usize = 0usize;
        while i < 8usize {
            dst.add(i).* = src.add(i).*;
            i += 1usize;
        }
    }
    return h;
}

fn copy_from_handle(dst: [u8]~, src: c_handle, n: usize) {
    if n == 0usize || src == c_null() { return; }
    trust {
        let _ = memcpy(dst[0].~&, src, n);
    }
}

fn handle_add_bytes(base: c_handle, byte_off: usize) -> c_handle {
    var h: c_handle = base;
    trust {
        let p = (h.^&.cast.<u8^&>()).*;
        let p2 = p.add(byte_off);
        var out: c_handle = c_null();
        let src = (p2.^&).cast.<u8>();
        let dst = (out.~&).cast.<u8>();
        var i: usize = 0usize;
        while i < 8usize {
            dst.add(i).* = src.add(i).*;
            i += 1usize;
        }
        return out;
    }
}

// Typed dynamic C ABI invocation helpers (strictly isolated in Section 3)
fn call_ft_init(sym: c_handle, out_lib: c_handle~) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle~&) -> i32>()).*;
        return f(out_lib.*.~&);
    }
}

fn call_ft_done(sym: c_handle, lib: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(lib);
    }
}

fn call_ft_new_face(sym: c_handle, lib: c_handle, path: [u8]^, face_index: i64, out_face: c_handle~) -> i32 {
    let cs = make_cstr(path);
    let sl = cs.as_slice();
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8^&, i64, c_handle~&) -> i32>()).*;
        return f(lib, sl[0].^&, face_index, out_face.*.~&);
    }
}

fn call_ft_done_face(sym: c_handle, face: c_handle) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> i32>()).*;
        return f(face);
    }
}

fn call_ft_set_pixel_sizes(sym: c_handle, face: c_handle, w: u32, h_px: u32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32) -> i32>()).*;
        return f(face, w, h_px);
    }
}

fn call_ft_get_char_index(sym: c_handle, face: c_handle, cp: u32) -> u32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64) -> u32>()).*;
        return f(face, u64(cp));
    }
}

fn call_ft_load_glyph(sym: c_handle, face: c_handle, glyph_index: u32, load_flags: i32) -> i32 {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, i32) -> i32>()).*;
        return f(face, glyph_index, load_flags);
    }
}

fn call_ft_get_kerning(sym: c_handle, face: c_handle, left_gid: u32, right_gid: u32) -> i64 {
    if sym == c_null() { return 0; }
    var vec_buf: [i64; 2] = [0, 0];
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u32, i64~&) -> i32>()).*;
        let err = f(face, left_gid, right_gid, 0u32, vec_buf[0].~&);
        if err != 0 { return 0; }
    }
    return vec_buf[0];
}

fn call_hb_ft_font_create(sym: c_handle, ft_face: c_handle) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> c_handle>()).*;
        return f(ft_face);
    }
}

fn call_hb_font_destroy(sym: c_handle, hb_font: c_handle) {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> ()>()).*;
        f(hb_font);
    }
}

fn call_hb_buffer_create(sym: c_handle) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn() -> c_handle>()).*;
        return f();
    }
}

fn call_hb_buffer_destroy(sym: c_handle, buf: c_handle) {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> ()>()).*;
        f(buf);
    }
}

fn call_hb_buffer_add_utf8(sym: c_handle, buf: c_handle, text: [u8]^, item_offset: u32, item_len: i32) {
    if text.len() == 0 { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8^&, i32, u32, i32) -> ()>()).*;
        f(buf, text[0].^&, i32(text.len()), item_offset, item_len);
    }
}

fn call_hb_buffer_guess(sym: c_handle, buf: c_handle) {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle) -> ()>()).*;
        f(buf);
    }
}

fn call_hb_buffer_set_direction(sym: c_handle, buf: c_handle, dir: i32) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, i32) -> ()>()).*;
        f(buf, dir);
    }
}

fn call_hb_shape(sym: c_handle, hb_font: c_handle, buf: c_handle) {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, c_handle, c_handle, u32) -> ()>()).*;
        f(hb_font, buf, c_null(), 0u32);
    }
}

fn call_hb_get_infos(sym: c_handle, buf: c_handle, out_len: u32~) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32~&) -> c_handle>()).*;
        return f(buf, out_len.*.~&);
    }
}

fn call_hb_get_positions(sym: c_handle, buf: c_handle, out_len: u32~) -> c_handle {
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32~&) -> c_handle>()).*;
        return f(buf, out_len.*.~&);
    }
}

// --- Platform-Neutral External System Glyph Rasterizer Hook ---
// Allows OS platform adapters (e.g., Windows GDI32 in `zui_win32_font`, DirectWrite, CoreText)
// to provide real native system glyphs, metrics, and multi-font fallback coverage with ZERO
// `dlopen`, ZERO Win32 symbols, and ZERO third-party DLL dependencies inside shared `zui_text`.

pub fn system_glyph_ok() -> i32 { return 0; }
pub fn system_glyph_buffer_too_small() -> i32 { return 1; }
pub fn system_glyph_not_found() -> i32 { return -1; }

// Natural C11-layout glyph metrics filled by `SystemGlyphBackend.measure_and_rasterize_fn`.
// Layout (48 bytes, align 8):
//   valid@0(u32), width@4(u32), height@8(u32), bearing_x@12(i32), bearing_y@16(i32),
//   advance_px_q6@20(i32), ascent_px_q6@24(i32), descent_px_q6@28(i32),
//   line_height_px_q6@32(i32), [4B pad], needed_bytes@40(i64).
pub struct SystemGlyphMetrics {
    pub valid: u32,
    pub width: u32,
    pub height: u32,
    pub bearing_x: i32,
    pub bearing_y: i32,
    pub advance_px_q6: i32,
    pub ascent_px_q6: i32,
    pub descent_px_q6: i32,
    pub line_height_px_q6: i32,
    pub needed_bytes: i64,
}

impl SystemGlyphMetrics {
    pub fn zero() -> SystemGlyphMetrics {
        return SystemGlyphMetrics {
            valid: 0u32,
            width: 0u32,
            height: 0u32,
            bearing_x: 0,
            bearing_y: 0,
            advance_px_q6: 0,
            ascent_px_q6: 0,
            descent_px_q6: 0,
            line_height_px_q6: 0,
            needed_bytes: 0,
        };
    }
}

pub struct SystemGlyphBackend {
    pub ctx: c_handle,
    pub measure_and_rasterize_fn: Option<extern "C" fn(c_handle, u32, u32, u32, c_handle, c_handle, i64) -> i32>,
    pub has_glyph_fn: Option<extern "C" fn(c_handle, u32, u32) -> i32>,
    pub destroy_fn: Option<extern "C" fn(c_handle) -> ()>,
}

impl SystemGlyphBackend {
    pub fn empty() -> SystemGlyphBackend {
        return SystemGlyphBackend {
            ctx: c_null(),
            measure_and_rasterize_fn: Option.<extern "C" fn(c_handle, u32, u32, u32, c_handle, c_handle, i64) -> i32>.None(),
            has_glyph_fn: Option.<extern "C" fn(c_handle, u32, u32) -> i32>.None(),
            destroy_fn: Option.<extern "C" fn(c_handle) -> ()>.None(),
        };
    }

    pub fn new(
        ctx: c_handle,
        measure_and_rasterize_fn: extern "C" fn(c_handle, u32, u32, u32, c_handle, c_handle, i64) -> i32,
        has_glyph_fn: extern "C" fn(c_handle, u32, u32) -> i32,
        destroy_fn: Option<extern "C" fn(c_handle) -> ()>,
    ) -> SystemGlyphBackend {
        return SystemGlyphBackend {
            ctx: ctx,
            measure_and_rasterize_fn: Option.<extern "C" fn(c_handle, u32, u32, u32, c_handle, c_handle, i64) -> i32>.Some(measure_and_rasterize_fn),
            has_glyph_fn: Option.<extern "C" fn(c_handle, u32, u32) -> i32>.Some(has_glyph_fn),
            destroy_fn: destroy_fn,
        };
    }

    pub fn is_active(self^) -> bool {
        let has_mr = self.measure_and_rasterize_fn match {
            Option.Some(_) => true,
            Option.None() => false,
        };
        let has_hg = self.has_glyph_fn match {
            Option.Some(_) => true,
            Option.None() => false,
        };
        return has_mr && has_hg;
    }
}

fn system_metrics_ptr_to_handle(p: SystemGlyphMetrics~&) -> c_handle {
    var x = p;
    trust {
        return (x.^&.cast.<c_handle>()).*;
    }
}

fn u8_mut_ptr_to_handle(p: u8~&) -> c_handle {
    var x = p;
    trust {
        return (x.^&.cast.<c_handle>()).*;
    }
}

fn call_system_has_glyph(backend: SystemGlyphBackend^, face_slot: u32, cp: u32) -> i32 {
    backend.has_glyph_fn match {
        Option.Some(f) => {
            trust {
                return f(backend.ctx, face_slot, cp);
            }
        }
        Option.None() => {
            return 0;
        }
    };
}

fn call_system_measure_and_rasterize(
    backend: SystemGlyphBackend^,
    face_slot: u32,
    cp: u32,
    px_size: u32,
    out_metrics: SystemGlyphMetrics~,
    out_alpha_handle: c_handle,
    out_alpha_cap: i64,
) -> i32 {
    backend.measure_and_rasterize_fn match {
        Option.Some(f) => {
            trust {
                let mh = system_metrics_ptr_to_handle(out_metrics.*.~&);
                return f(backend.ctx, face_slot, cp, px_size, mh, out_alpha_handle, out_alpha_cap);
            }
        }
        Option.None() => {
            return system_glyph_not_found();
        }
    };
}

fn destroy_system_backend(backend: SystemGlyphBackend~) {
    if backend.ctx != c_null() {
        backend.destroy_fn match {
            Option.Some(df) => {
                trust {
                    df(backend.ctx);
                }
            }
            Option.None() => {}
        };
    }
    backend.ctx = c_null();
    backend.measure_and_rasterize_fn = Option.<extern "C" fn(c_handle, u32, u32, u32, c_handle, c_handle, i64) -> i32>.None();
    backend.has_glyph_fn = Option.<extern "C" fn(c_handle, u32, u32) -> i32>.None();
    backend.destroy_fn = Option.<extern "C" fn(c_handle) -> ()>.None();
}

// --- Public Font Types & FontRegistry ---

pub enum FontSourceKind {
    SystemFile,
    ExternalSystem,
    ProceduralFallback,
}

fn font_source_is_external_system(k: FontSourceKind) -> bool {
    k match {
        FontSourceKind.ExternalSystem => { return true; }
        FontSourceKind.SystemFile => { return false; }
        FontSourceKind.ProceduralFallback => { return false; }
    };
}

pub enum FontLoadError {
    LibraryUnavailable,
    FileNotFound,
    InvalidFace,
    SystemFallbackDisabled,
    MissingFont,
}

pub struct FontMetrics {
    pub ascent: f64,
    pub descent: f64,
    pub line_height: f64,
    pub units_per_em: f64,
}

pub struct ShapedGlyph {
    pub font: zui_abi.FontFaceId,
    pub glyph_id: u32,
    pub codepoint: u32,
    pub cluster: i64,
    pub x_advance: f64,
    pub y_advance: f64,
    pub x_offset: f64,
    pub y_offset: f64,
}

struct FontFaceEntry {
    id: zui_abi.FontFaceId,
    family: Vec<u8>,
    path: Vec<u8>,
    weight: u16,
    italic: bool,
    font_family: zui_abi.FontFamily,
    source_kind: FontSourceKind,
    backend_face_slot: u32,
    ft_face: c_handle,
    hb_font: c_handle,
    last_px: u32,
}

pub struct FontRegistry {
    pub rev: u64,
    pub allow_system_fallback: bool,
    next_id: u64,
    ft_dl: c_handle,
    hb_dl: c_handle,
    sym_close_lib: c_handle,
    ft_lib: c_handle,
    ft_available: bool,
    hb_available: bool,
    sym_ft_done: c_handle,
    sym_ft_new_face: c_handle,
    sym_ft_done_face: c_handle,
    sym_ft_set_pixel_sizes: c_handle,
    sym_ft_get_char_index: c_handle,
    sym_ft_load_glyph: c_handle,
    sym_ft_get_kerning: c_handle,
    sym_hb_ft_font_create: c_handle,
    sym_hb_font_destroy: c_handle,
    sym_hb_buf_create: c_handle,
    sym_hb_buf_destroy: c_handle,
    sym_hb_buf_add_utf8: c_handle,
    sym_hb_buf_guess: c_handle,
    sym_hb_buf_set_dir: c_handle,
    sym_hb_shape: c_handle,
    sym_hb_get_infos: c_handle,
    sym_hb_get_pos: c_handle,
    system_backend: SystemGlyphBackend,
    faces: Vec<FontFaceEntry>,
    fallback_chain: Vec<zui_abi.FontFaceId>,
    mono_fallback_chain: Vec<zui_abi.FontFaceId>,
    missing_codepoints: Vec<u32>,
}

impl Drop for FontRegistry {
    fn drop(self: Self~) {
        destroy_system_backend(self.system_backend~);
        var i: i64 = 0;
        let n = self.faces.len();
        while i < n {
            let hb_f = self.faces.as_slice()[i].hb_font;
            if hb_f != c_null() && self.sym_hb_font_destroy != c_null() {
                call_hb_font_destroy(self.sym_hb_font_destroy, hb_f);
            }
            let ft_f = self.faces.as_slice()[i].ft_face;
            if ft_f != c_null() && self.sym_ft_done_face != c_null() {
                let _ = call_ft_done_face(self.sym_ft_done_face, ft_f);
            }
            i += 1;
        }
        if self.ft_lib != c_null() && self.sym_ft_done != c_null() {
            let _ = call_ft_done(self.sym_ft_done, self.ft_lib);
        }
        if self.hb_dl != c_null() {
            call_close_lib(self.sym_close_lib, self.hb_dl);
        }
        if self.ft_dl != c_null() {
            call_close_lib(self.sym_close_lib, self.ft_dl);
        }
    }
}

impl FontRegistry {
    // Construct a FontRegistry backed by an OS-adapter-supplied NativeFontLibTable
    // (zero dlopen/dlsym/dlclose in shared zui_text).
    pub fn with_native_libs(allow_system_fallback: bool, libs: NativeFontLibTable) -> FontRegistry {
        var ft_lib: c_handle = c_null();
        var ft_ok = false;

        if libs.sym_ft_init != c_null() && libs.sym_ft_done != c_null() && libs.sym_ft_new_face != c_null()
            && libs.sym_ft_done_face != c_null() && libs.sym_ft_set_pixel_sizes != c_null()
            && libs.sym_ft_get_char_index != c_null() && libs.sym_ft_load_glyph != c_null()
        {
            if call_ft_init(libs.sym_ft_init, ft_lib~) == 0 && ft_lib != c_null() {
                ft_ok = true;
            }
        }

        let hb_ok = ft_ok
            && libs.sym_hb_ft_font_create != c_null()
            && libs.sym_hb_font_destroy != c_null()
            && libs.sym_hb_buf_create != c_null()
            && libs.sym_hb_buf_destroy != c_null()
            && libs.sym_hb_buf_add_utf8 != c_null()
            && libs.sym_hb_buf_guess != c_null()
            && libs.sym_hb_shape != c_null()
            && libs.sym_hb_get_infos != c_null()
            && libs.sym_hb_get_pos != c_null();

        return FontRegistry {
            rev: 1u64,
            allow_system_fallback: allow_system_fallback,
            next_id: 1u64,
            ft_dl: libs.ft_dl,
            hb_dl: libs.hb_dl,
            sym_close_lib: libs.sym_close_lib,
            ft_lib: ft_lib,
            ft_available: ft_ok,
            hb_available: hb_ok,
            sym_ft_done: libs.sym_ft_done,
            sym_ft_new_face: libs.sym_ft_new_face,
            sym_ft_done_face: libs.sym_ft_done_face,
            sym_ft_set_pixel_sizes: libs.sym_ft_set_pixel_sizes,
            sym_ft_get_char_index: libs.sym_ft_get_char_index,
            sym_ft_load_glyph: libs.sym_ft_load_glyph,
            sym_ft_get_kerning: libs.sym_ft_get_kerning,
            sym_hb_ft_font_create: libs.sym_hb_ft_font_create,
            sym_hb_font_destroy: libs.sym_hb_font_destroy,
            sym_hb_buf_create: libs.sym_hb_buf_create,
            sym_hb_buf_destroy: libs.sym_hb_buf_destroy,
            sym_hb_buf_add_utf8: libs.sym_hb_buf_add_utf8,
            sym_hb_buf_guess: libs.sym_hb_buf_guess,
            sym_hb_buf_set_dir: libs.sym_hb_buf_set_dir,
            sym_hb_shape: libs.sym_hb_shape,
            sym_hb_get_infos: libs.sym_hb_get_infos,
            sym_hb_get_pos: libs.sym_hb_get_pos,
            system_backend: SystemGlyphBackend.empty(),
            faces: Vec.new(),
            fallback_chain: Vec.new(),
            mono_fallback_chain: Vec.new(),
            missing_codepoints: Vec.new(),
        };
    }

    // Pure OS-agnostic FontRegistry (no dlopen, no hardcoded OS font paths).
    pub fn new(allow_system_fallback: bool) -> FontRegistry {
        return FontRegistry.with_native_libs(allow_system_fallback, NativeFontLibTable.empty());
    }

    // Fixed replay mode: strictly disables system fallback; caller registers explicit font bundle.
    pub fn fixed_replay() -> FontRegistry {
        return FontRegistry.new(false);
    }

    pub fn fixed_replay_with_libs(libs: NativeFontLibTable) -> FontRegistry {
        return FontRegistry.with_native_libs(false, libs);
    }

    // Install or replace the external OS system glyph rasterizer backend (e.g., Win32 GDI32).
    // Any previously installed backend is cleanly destroyed first.
    pub fn set_system_glyph_backend(self~, backend: SystemGlyphBackend) {
        destroy_system_backend(self.system_backend~);
        self.system_backend = backend;
        self.rev += 1u64;
    }

    // Register host-discovered or bundled FontCandidateSpec list in priority order.
    pub fn register_candidate_specs(self~, specs: [FontCandidateSpec]^) -> i64 {
        var loaded: i64 = 0;
        var i: i64 = 0;
        while i < specs.len() {
            let sp = specs[i]^;
            self.register_font_file_for_family(sp.font_family, sp.family.as_slice(), sp.path.as_slice(), sp.weight, sp.italic) match {
                .ok(id) => {
                    self.add_fallback_for_family(sp.font_family, id);
                    loaded += 1;
                }
                .err(_) => {}
            };
            i += 1;
        }
        return loaded;
    }

    // Platform-neutral fallback FontRegistry (procedural glyphs only; host adapters supply OS fonts).
    // Registers distinct `Ui` and `Mono` procedural faces so mixed Ui/Mono runs never collide in cache.
    pub fn with_procedural_fallback() -> FontRegistry {
        var reg = FontRegistry.new(true);
        let pf_ui = reg.register_procedural_font_for_family(zui_abi.FontFamily.Ui, "ZUI Procedural", 400u16, false);
        reg.add_fallback_for_family(zui_abi.FontFamily.Ui, pf_ui);
        let pf_mono = reg.register_procedural_font_for_family(zui_abi.FontFamily.Mono, "ZUI Procedural Mono", 400u16, false);
        reg.add_fallback_for_family(zui_abi.FontFamily.Mono, pf_mono);
        return reg;
    }

    // Backwards-compatible platform-neutral alias for tests; real Linux/Win32 fonts live in host adapters.
    pub fn with_default_linux_fonts() -> FontRegistry {
        return FontRegistry.with_procedural_fallback();
    }

    pub fn has_freetype(self^) -> bool { return self.ft_available; }
    pub fn has_harfbuzz(self^) -> bool { return self.hb_available; }
    pub fn has_system_glyph_backend(self^) -> bool { return self.system_backend.is_active(); }

    // True when real OS system glyphs are available (either via FreeType or an active
    // external system glyph backend with at least one registered ExternalSystem face).
    pub fn has_system_glyphs(self^) -> bool {
        if self.ft_available {
            return true;
        }
        if !self.system_backend.is_active() {
            return false;
        }
        var i: i64 = 0;
        let n = self.faces.len();
        while i < n {
            if font_source_is_external_system(self.faces.as_slice()[i].source_kind) {
                return true;
            }
            i += 1;
        }
        return false;
    }

    pub fn revision(self^) -> u64 { return self.rev; }
    pub fn face_count(self^) -> i64 { return self.faces.len(); }
    pub fn missing_font_count(self^) -> i64 { return self.missing_codepoints.len(); }

    pub fn face_family_name(self^, id: zui_abi.FontFaceId) -> Vec<u8> {
        let idx = self.find_face_index(id);
        if idx < 0 {
            return Vec.new();
        }
        return clone_bytes(self.faces.as_slice()[idx].family.as_slice());
    }

    pub fn face_font_family(self^, id: zui_abi.FontFaceId) -> zui_abi.FontFamily {
        let idx = self.find_face_index(id);
        if idx < 0 {
            return zui_abi.FontFamily.Ui;
        }
        return self.faces.as_slice()[idx].font_family;
    }

    pub fn register_font_file_for_family(
        self~,
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        path: [u8]^,
        weight: u16,
        italic: bool,
    ) -> zui_abi.FontFaceId!FontLoadError {
        if !self.ft_available {
            return .err(FontLoadError.LibraryUnavailable);
        }
        var face: c_handle = c_null();
        let err = call_ft_new_face(self.sym_ft_new_face, self.ft_lib, path, 0, face~);
        if err != 0 || face == c_null() {
            return .err(FontLoadError.FileNotFound);
        }
        let id_num = self.next_id;
        self.next_id += 1u64;
        self.rev += 1u64;
        let fid = zui_abi.FontFaceId.new(id_num, self.rev);
        self.faces.push(FontFaceEntry {
            id: fid,
            family: clone_bytes(family),
            path: clone_bytes(path),
            weight: weight,
            italic: italic,
            font_family: font_family,
            source_kind: FontSourceKind.SystemFile,
            backend_face_slot: 0u32,
            ft_face: face,
            hb_font: c_null(),
            last_px: 0u32,
        });
        return fid;
    }

    pub fn register_font_for_family(
        self~,
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        path: [u8]^,
        weight: u16,
        italic: bool,
    ) -> zui_abi.FontFaceId!FontLoadError {
        return self.register_font_file_for_family(font_family, family, path, weight, italic);
    }

    pub fn register_font_file(self~, family: [u8]^, path: [u8]^, weight: u16, italic: bool) -> zui_abi.FontFaceId!FontLoadError {
        return self.register_font_file_for_family(zui_abi.FontFamily.Ui, family, path, weight, italic);
    }

    // Register a system font face backed by the installed `SystemGlyphBackend` at `backend_face_slot`,
    // tagged with an explicit `FontFamily` (`Ui` or `Mono`).
    pub fn register_external_system_font_for_family(
        self~,
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        weight: u16,
        italic: bool,
        backend_face_slot: u32,
    ) -> zui_abi.FontFaceId {
        let id_num = self.next_id;
        self.next_id += 1u64;
        self.rev += 1u64;
        let fid = zui_abi.FontFaceId.new(id_num, self.rev);
        self.faces.push(FontFaceEntry {
            id: fid,
            family: clone_bytes(family),
            path: Vec.new(),
            weight: weight,
            italic: italic,
            font_family: font_family,
            source_kind: FontSourceKind.ExternalSystem,
            backend_face_slot: backend_face_slot,
            ft_face: c_null(),
            hb_font: c_null(),
            last_px: 0u32,
        });
        return fid;
    }

    // Register a system font face backed by the installed `SystemGlyphBackend` at `backend_face_slot` (defaults to `Ui`).
    pub fn register_external_system_font(
        self~,
        family: [u8]^,
        weight: u16,
        italic: bool,
        backend_face_slot: u32,
    ) -> zui_abi.FontFaceId {
        return self.register_external_system_font_for_family(
            zui_abi.FontFamily.Ui,
            family,
            weight,
            italic,
            backend_face_slot,
        );
    }

    pub fn register_procedural_font_for_family(
        self~,
        font_family: zui_abi.FontFamily,
        family: [u8]^,
        weight: u16,
        italic: bool,
    ) -> zui_abi.FontFaceId {
        let id_num = self.next_id;
        self.next_id += 1u64;
        self.rev += 1u64;
        let fid = zui_abi.FontFaceId.new(id_num, self.rev);
        self.faces.push(FontFaceEntry {
            id: fid,
            family: clone_bytes(family),
            path: Vec.new(),
            weight: weight,
            italic: italic,
            font_family: font_family,
            source_kind: FontSourceKind.ProceduralFallback,
            backend_face_slot: 0u32,
            ft_face: c_null(),
            hb_font: c_null(),
            last_px: 0u32,
        });
        return fid;
    }

    pub fn register_procedural_font(self~, family: [u8]^, weight: u16, italic: bool) -> zui_abi.FontFaceId {
        return self.register_procedural_font_for_family(zui_abi.FontFamily.Ui, family, weight, italic);
    }

    pub fn add_fallback_for_family(self~, font_family: zui_abi.FontFamily, id: zui_abi.FontFaceId) {
        if zui_abi.font_family_eq(font_family, zui_abi.FontFamily.Mono) {
            self.mono_fallback_chain.push(id);
        } else {
            self.fallback_chain.push(id);
        }
        self.rev += 1u64;
    }

    pub fn add_fallback(self~, id: zui_abi.FontFaceId) {
        let fam = self.face_font_family(id);
        self.add_fallback_for_family(fam, id);
    }

    fn find_face_index(self^, id: zui_abi.FontFaceId) -> i64 {
        var i: i64 = 0;
        let n = self.faces.len();
        while i < n {
            if self.faces.as_slice()[i].id.eq(id) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    fn ensure_face_px(self~, idx: i64, font_size: f64) -> u32 {
        let clamped = zui_abi.f64_clamp(zui_abi.f64_round(font_size), 6.0, 256.0);
        let px = u32(i64(clamped));
        let ft_face = self.faces.as_slice()[idx].ft_face;
        if ft_face == c_null() { return px; }
        if self.faces.as_slice()[idx].last_px != px {
            let _ = call_ft_set_pixel_sizes(self.sym_ft_set_pixel_sizes, ft_face, 0u32, px);
            // Recreate hb_font so HarfBuzz picks up the new FT_Size metrics cleanly
            let old_hb = self.faces.as_slice()[idx].hb_font;
            if old_hb != c_null() && self.sym_hb_font_destroy != c_null() {
                call_hb_font_destroy(self.sym_hb_font_destroy, old_hb);
                self.faces.as_mut_slice()[idx].hb_font = c_null();
            }
            if self.hb_available {
                self.faces.as_mut_slice()[idx].hb_font = call_hb_ft_font_create(self.sym_hb_ft_font_create, ft_face);
            }
            self.faces.as_mut_slice()[idx].last_px = px;
        }
        return px;
    }

    pub fn glyph_index_for_codepoint(self^, face_id: zui_abi.FontFaceId, cp: u32) -> u32 {
        let idx = self.find_face_index(face_id);
        if idx < 0 { return 0u32; }
        let sk = self.faces.as_slice()[idx].source_kind;
        if font_source_is_external_system(sk) {
            if !self.system_backend.is_active() || cp == 0u32 {
                return 0u32;
            }
            let slot = self.faces.as_slice()[idx].backend_face_slot;
            if call_system_has_glyph(self.system_backend^, slot, cp) != 0 {
                return cp;
            }
            return 0u32;
        }
        let ft_face = self.faces.as_slice()[idx].ft_face;
        if ft_face != c_null() && self.ft_available {
            return call_ft_get_char_index(self.sym_ft_get_char_index, ft_face, cp);
        }
        // Procedural fallback covers all Unicode scalars deterministically with glyph_id = cp
        return if cp == 0u32 { 0u32 } else { cp };
    }

    fn find_covering_in_chain(self^, chain: [zui_abi.FontFaceId]^, cp: u32) -> Option<zui_abi.FontFaceId> {
        var i: i64 = 0;
        let n = chain.len();
        while i < n {
            let fid = chain[i];
            if self.glyph_index_for_codepoint(fid, cp) != 0u32 {
                return Option.Some(fid);
            }
            i += 1;
        }
        return Option.None();
    }

    fn find_covering_in_faces_for_family(self^, family: zui_abi.FontFamily, cp: u32) -> Option<zui_abi.FontFaceId> {
        var i: i64 = 0;
        let n = self.faces.len();
        while i < n {
            if zui_abi.font_family_eq(self.faces.as_slice()[i].font_family, family) {
                let fid = self.faces.as_slice()[i].id;
                if self.glyph_index_for_codepoint(fid, cp) != 0u32 {
                    return Option.Some(fid);
                }
            }
            i += 1;
        }
        return Option.None();
    }

    // Strict v0.6.2 §4.6 family-aware resolution:
    //   - `FontFamily.Mono`: searches registered `Mono` fallback chain & `Mono` faces first;
    //     if `cp` (e.g. CJK ideograph `'中'`, `'渲染'`) is not covered by Mono, cleanly falls back
    //     to the `Ui` fallback chain & `Ui` faces within the SAME `FontRegistry`.
    //   - `FontFamily.Ui`: searches registered `Ui` fallback chain & `Ui` faces first so ASCII
    //     never accidentally resolves to a `Mono` font; falls back to `Mono` only if no `Ui` face covers `cp`.
    // When `allow_system_fallback == false` (fixed-replay mode), NEVER silently substitutes;
    // returns `None` and records the missing codepoint explicitly!
    pub fn resolve_font_for_codepoint_for_family(
        self~,
        family: zui_abi.FontFamily,
        cp: u32,
        preferred_weight: u16,
        italic: bool,
    ) -> Option<zui_abi.FontFaceId> {
        let _ = preferred_weight;
        let _ = italic;
        let want_mono = zui_abi.font_family_eq(family, zui_abi.FontFamily.Mono);

        if want_mono {
            // 1. Mono explicit fallback chain
            self.find_covering_in_chain(self.mono_fallback_chain.as_slice(), cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            // 2. Any other registered Mono faces
            self.find_covering_in_faces_for_family(zui_abi.FontFamily.Mono, cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            // 3. Clean fallback to Ui chain & Ui faces (e.g. CJK in mixed JSON/code)
            self.find_covering_in_chain(self.fallback_chain.as_slice(), cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            self.find_covering_in_faces_for_family(zui_abi.FontFamily.Ui, cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
        } else {
            // 1. Ui explicit fallback chain
            self.find_covering_in_chain(self.fallback_chain.as_slice(), cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            // 2. Any other registered Ui faces
            self.find_covering_in_faces_for_family(zui_abi.FontFamily.Ui, cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            // 3. Last-resort coverage check across Mono faces if no Ui face covers `cp`
            self.find_covering_in_chain(self.mono_fallback_chain.as_slice(), cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
            self.find_covering_in_faces_for_family(zui_abi.FontFamily.Mono, cp) match {
                Option.Some(fid) => { return Option.Some(fid); }
                Option.None() => {}
            };
        }

        // No registered face covers `cp`.
        if !self.allow_system_fallback {
            self.missing_codepoints.push(cp);
            return Option.None();
        }
        // If system fallback is allowed and we have at least one face, use preferred primary face (.notdef / fallback)
        if want_mono && self.mono_fallback_chain.len() > 0 {
            return Option.Some(self.mono_fallback_chain.as_slice()[0]);
        }
        if self.fallback_chain.len() > 0 {
            return Option.Some(self.fallback_chain.as_slice()[0]);
        }
        if self.mono_fallback_chain.len() > 0 {
            return Option.Some(self.mono_fallback_chain.as_slice()[0]);
        }
        if self.faces.len() > 0 {
            return Option.Some(self.faces.as_slice()[0].id);
        }
        self.missing_codepoints.push(cp);
        return Option.None();
    }

    // Backwards-compatible default resolution (`FontFamily.Ui`).
    pub fn resolve_font_for_codepoint(self~, cp: u32, preferred_weight: u16, italic: bool) -> Option<zui_abi.FontFaceId> {
        return self.resolve_font_for_codepoint_for_family(zui_abi.FontFamily.Ui, cp, preferred_weight, italic);
    }

    // Measure a single glyph's metrics at physical pixel size `font_size` without copying bitmap bytes.
    pub fn measure_glyph(self~, face_id: zui_abi.FontFaceId, codepoint: u32, font_size: f64) -> SystemGlyphMetrics {
        let sz = if font_size > 1.0 { font_size } else { 14.0 };
        let px = u32(i64(zui_abi.f64_clamp(zui_abi.f64_round(sz), 6.0, 256.0)));
        let idx = self.find_face_index(face_id);
        if idx >= 0 && font_source_is_external_system(self.faces.as_slice()[idx].source_kind) && self.system_backend.is_active() {
            let slot = self.faces.as_slice()[idx].backend_face_slot;
            var metrics = SystemGlyphMetrics.zero();
            let rc = call_system_measure_and_rasterize(self.system_backend^, slot, codepoint, px, metrics~, c_null(), 0);
            if rc == system_glyph_ok() || (rc == system_glyph_buffer_too_small() && metrics.valid != 0u32) {
                return metrics;
            }
            return SystemGlyphMetrics.zero();
        }
        let fm = self.font_metrics(face_id, sz);
        let adv = FontRegistry.procedural_advance(codepoint, sz);
        return SystemGlyphMetrics {
            valid: 1u32,
            width: 0u32,
            height: 0u32,
            bearing_x: 0,
            bearing_y: 0,
            advance_px_q6: i32(zui_abi.f64_round(adv * 64.0)),
            ascent_px_q6: i32(zui_abi.f64_round(fm.ascent * 64.0)),
            descent_px_q6: i32(zui_abi.f64_round(fm.descent * 64.0)),
            line_height_px_q6: i32(zui_abi.f64_round(fm.line_height * 64.0)),
            needed_bytes: 0,
        };
    }

    pub fn font_metrics(self~, face_id: zui_abi.FontFaceId, font_size: f64) -> FontMetrics {
        let sz = if font_size > 1.0 { font_size } else { 14.0 };
        let idx = self.find_face_index(face_id);
        if idx >= 0 && self.ft_available {
            let ft_face = self.faces.as_slice()[idx].ft_face;
            if ft_face != c_null() {
                let _ = self.ensure_face_px(idx, sz);
                var face_buf: [u8; 248] = [0u8; 248];
                copy_from_handle(face_buf[0..248]~, ft_face, 248usize);
                let upem = f64(read_u16_le(face_buf[0..248]^, 136));
                let size_ptr = read_handle_at(face_buf[0..248]^, 160);
                if size_ptr != c_null() {
                    var size_buf: [u8; 88] = [0u8; 88];
                    copy_from_handle(size_buf[0..88]~, size_ptr, 88usize);
                    let asc = f64(read_i64_le(size_buf[0..88]^, 48)) / 64.0;
                    let desc_raw = f64(read_i64_le(size_buf[0..88]^, 56)) / 64.0;
                    let desc = if desc_raw < 0.0 { -desc_raw } else { desc_raw };
                    let lh = f64(read_i64_le(size_buf[0..88]^, 64)) / 64.0;
                    if asc > 0.0 && lh > 0.0 {
                        return FontMetrics {
                            ascent: asc,
                            descent: desc,
                            line_height: zui_abi.f64_max(lh, asc + desc),
                            units_per_em: if upem > 0.0 { upem } else { 2048.0 },
                        };
                    }
                }
            }
        }
        if idx >= 0 && font_source_is_external_system(self.faces.as_slice()[idx].source_kind) && self.system_backend.is_active() {
            let px = u32(i64(zui_abi.f64_clamp(zui_abi.f64_round(sz), 6.0, 256.0)));
            let slot = self.faces.as_slice()[idx].backend_face_slot;
            var metrics = SystemGlyphMetrics.zero();
            var rc = call_system_measure_and_rasterize(self.system_backend^, slot, 0x0041u32, px, metrics~, c_null(), 0);
            if metrics.valid == 0u32 || metrics.ascent_px_q6 <= 0 {
                rc = call_system_measure_and_rasterize(self.system_backend^, slot, 0x4E00u32, px, metrics~, c_null(), 0);
            }
            if metrics.valid == 0u32 || metrics.ascent_px_q6 <= 0 {
                rc = call_system_measure_and_rasterize(self.system_backend^, slot, 0x0020u32, px, metrics~, c_null(), 0);
            }
            let _ = rc;
            if metrics.valid != 0u32 && metrics.ascent_px_q6 > 0 {
                let asc = f64(metrics.ascent_px_q6) / 64.0;
                let desc_raw = f64(metrics.descent_px_q6) / 64.0;
                let desc = if desc_raw < 0.0 { -desc_raw } else { desc_raw };
                let lh = f64(metrics.line_height_px_q6) / 64.0;
                return FontMetrics {
                    ascent: asc,
                    descent: desc,
                    line_height: zui_abi.f64_max(lh, asc + desc),
                    units_per_em: 2048.0,
                };
            }
        }
        return FontMetrics {
            ascent: sz * 0.80,
            descent: sz * 0.22,
            line_height: sz * 1.35,
            units_per_em: 1000.0,
        };
    }

    pub fn procedural_advance(cp: u32, font_size: f64) -> f64 {
        if is_zero_width_scalar(cp) || cp == 0x000Au32 || cp == 0x000Du32 {
            return 0.0;
        }
        if cp == 0x0009u32 { return font_size * 2.0; }
        if cp == 0x0020u32 { return font_size * 0.32; }
        if is_cjk_wide(cp) { return font_size * 1.0; }
        if cp == 0x0069u32 || cp == 0x006Cu32 || cp == 0x0049u32 || cp == 0x002Eu32 || cp == 0x002Cu32 || cp == 0x003Au32 || cp == 0x003Bu32 || cp == 0x0021u32 {
            return font_size * 0.30;
        }
        if cp == 0x006Du32 || cp == 0x0077u32 || cp == 0x004Du32 || cp == 0x0057u32 {
            return font_size * 0.82;
        }
        return font_size * 0.56;
    }

    pub fn procedural_advance_for_family(family: zui_abi.FontFamily, cp: u32, font_size: f64) -> f64 {
        if zui_abi.font_family_eq(family, zui_abi.FontFamily.Mono) {
            if is_zero_width_scalar(cp) || cp == 0x000Au32 || cp == 0x000Du32 {
                return 0.0;
            }
            if cp == 0x0009u32 { return font_size * 2.4; }
            if is_cjk_wide(cp) { return font_size * 1.0; }
            return font_size * 0.60;
        }
        return FontRegistry.procedural_advance(cp, font_size);
    }

    // Shape a full UTF-8 string across the registered font fallback chain for an explicit `FontFamily`.
    pub fn shape_text_for_family(
        self~,
        family: zui_abi.FontFamily,
        bytes: [u8]^,
        font_size: f64,
        is_rtl: bool,
    ) -> Vec<ShapedGlyph> {
        var out: Vec<ShapedGlyph> = Vec.new();
        let n = bytes.len();
        if n == 0 {
            return out;
        }
        var run_start: i64 = 0;
        var run_face = zui_abi.FontFaceId.invalid();
        var have_run = false;
        var pos: i64 = 0;
        while pos < n {
            let dec = decode_utf8(bytes, pos);
            let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
            let fid = self.resolve_font_for_codepoint_for_family(family, dec.cp, 400u16, false) match {
                Option.Some(f) => f,
                Option.None() => zui_abi.FontFaceId.invalid(),
            };
            if !have_run {
                run_start = pos;
                run_face = fid;
                have_run = true;
            } else if !fid.eq(run_face) {
                let shaped = self.shape_run(run_face, bytes, run_start, pos, font_size, is_rtl);
                var gi: i64 = 0;
                while gi < shaped.len() {
                    out.push(shaped.as_slice()[gi]);
                    gi += 1;
                }
                run_start = pos;
                run_face = fid;
            }
            pos += step;
        }
        if have_run && run_start < n {
            let shaped = self.shape_run(run_face, bytes, run_start, n, font_size, is_rtl);
            var gi: i64 = 0;
            while gi < shaped.len() {
                out.push(shaped.as_slice()[gi]);
                gi += 1;
            }
        }
        return out;
    }

    // Shape a full UTF-8 string across the registered `FontFamily.Ui` fallback chain.
    pub fn shape_text(self~, bytes: [u8]^, font_size: f64, is_rtl: bool) -> Vec<ShapedGlyph> {
        return self.shape_text_for_family(zui_abi.FontFamily.Ui, bytes, font_size, is_rtl);
    }

    // Shape a run `[byte_start, byte_end)` using HarfBuzz -> FreeType -> ExternalSystem -> Procedural fallback.
    // Returned `ShapedGlyph.cluster` is the exact paragraph byte offset in `[byte_start, byte_end)`.
    pub fn shape_run(
        self~,
        face_id: zui_abi.FontFaceId,
        bytes: [u8]^,
        byte_start: i64,
        byte_end: i64,
        font_size: f64,
        is_rtl: bool,
    ) -> Vec<ShapedGlyph> {
        var out: Vec<ShapedGlyph> = Vec.new();
        if byte_end <= byte_start || byte_start < 0 || byte_end > bytes.len() {
            return out;
        }

        let sz = if font_size > 1.0 { font_size } else { 14.0 };
        let idx = self.find_face_index(face_id);

        // 1. Real HarfBuzz + FreeType path
        if idx >= 0 && self.ft_available && self.hb_available && self.faces.as_slice()[idx].ft_face != c_null() {
            let _ = self.ensure_face_px(idx, sz);
            let hb_font = self.faces.as_slice()[idx].hb_font;
            if hb_font != c_null() {
                let buf = call_hb_buffer_create(self.sym_hb_buf_create);
                if buf != c_null() {
                    let run_len = i32(byte_end - byte_start);
                    call_hb_buffer_add_utf8(self.sym_hb_buf_add_utf8, buf, bytes, u32(byte_start), run_len);
                    // Explicit direction from UAX #9 BiDi level (HB_DIRECTION_LTR=4, HB_DIRECTION_RTL=5)
                    call_hb_buffer_set_direction(self.sym_hb_buf_set_dir, buf, if is_rtl { 5 } else { 4 });
                    call_hb_buffer_guess(self.sym_hb_buf_guess, buf);
                    call_hb_shape(self.sym_hb_shape, hb_font, buf);

                    var glyph_count: u32 = 0u32;
                    let infos_ptr = call_hb_get_infos(self.sym_hb_get_infos, buf, glyph_count~);
                    var pos_count: u32 = 0u32;
                    let pos_ptr = call_hb_get_positions(self.sym_hb_get_pos, buf, pos_count~);

                    if glyph_count > 0u32 && infos_ptr != c_null() && pos_ptr != c_null() {
                        let gc = i64(glyph_count);
                        var info_buf: [u8; 20] = [0u8; 20];
                        var pos_buf: [u8; 20] = [0u8; 20];
                        var i: i64 = 0;
                        while i < gc {
                            let off_bytes = usize(i * 20);
                            copy_from_handle(info_buf[0..20]~, handle_add_bytes(infos_ptr, off_bytes), 20usize);
                            copy_from_handle(pos_buf[0..20]~, handle_add_bytes(pos_ptr, off_bytes), 20usize);

                            let gid = read_u32_le(info_buf[0..20]^, 0);
                            let cluster = i64(read_u32_le(info_buf[0..20]^, 8));
                            let xa = f64(read_i32_le(pos_buf[0..20]^, 0)) / 64.0;
                            let ya = f64(read_i32_le(pos_buf[0..20]^, 4)) / 64.0;
                            let xo = f64(read_i32_le(pos_buf[0..20]^, 8)) / 64.0;
                            let yo = f64(read_i32_le(pos_buf[0..20]^, 12)) / 64.0;

                            let cp = if cluster >= 0 && cluster < bytes.len() {
                                decode_utf8(bytes, cluster).cp
                            } else {
                                0u32
                            };
                            out.push(ShapedGlyph {
                                font: face_id,
                                glyph_id: gid,
                                codepoint: cp,
                                cluster: cluster,
                                x_advance: xa,
                                y_advance: ya,
                                x_offset: xo,
                                y_offset: yo,
                            });
                            i += 1;
                        }
                        call_hb_buffer_destroy(self.sym_hb_buf_destroy, buf);
                        return out;
                    }
                    call_hb_buffer_destroy(self.sym_hb_buf_destroy, buf);
                }
            }
        }

        // 2. FreeType-only fallback (with kerning)
        if idx >= 0 && self.ft_available && self.faces.as_slice()[idx].ft_face != c_null() {
            let _ = self.ensure_face_px(idx, sz);
            let ft_face = self.faces.as_slice()[idx].ft_face;
            var face_buf: [u8; 248] = [0u8; 248];
            var slot_buf: [u8; 304] = [0u8; 304];
            var prev_gid: u32 = 0u32;
            var pos = byte_start;
            while pos < byte_end {
                let dec = decode_utf8(bytes, pos);
                let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
                let gid = call_ft_get_char_index(self.sym_ft_get_char_index, ft_face, dec.cp);
                var adv = FontRegistry.procedural_advance(dec.cp, sz);
                if call_ft_load_glyph(self.sym_ft_load_glyph, ft_face, gid, 0) == 0 {
                    copy_from_handle(face_buf[0..248]~, ft_face, 248usize);
                    let slot_ptr = read_handle_at(face_buf[0..248]^, 152);
                    if slot_ptr != c_null() {
                        copy_from_handle(slot_buf[0..304]~, slot_ptr, 304usize);
                        adv = f64(read_i64_le(slot_buf[0..304]^, 128)) / 64.0;
                    }
                }
                if prev_gid != 0u32 && gid != 0u32 {
                    let kern = f64(call_ft_get_kerning(self.sym_ft_get_kerning, ft_face, prev_gid, gid)) / 64.0;
                    if out.len() > 0 {
                        let last_i = out.len() - 1;
                        out.as_mut_slice()[last_i].x_advance += kern;
                    }
                }
                out.push(ShapedGlyph {
                    font: face_id,
                    glyph_id: gid,
                    codepoint: dec.cp,
                    cluster: pos,
                    x_advance: adv,
                    y_advance: 0.0,
                    x_offset: 0.0,
                    y_offset: 0.0,
                });
                prev_gid = gid;
                pos += step;
            }
            if is_rtl && out.len() > 1 {
                reverse_shaped_glyphs(out~);
            }
            return out;
        }

        // 2b. External OS System Font Backend (e.g., Windows GDI32 / CoreText)
        if idx >= 0 && font_source_is_external_system(self.faces.as_slice()[idx].source_kind) && self.system_backend.is_active() {
            let px = u32(i64(zui_abi.f64_clamp(zui_abi.f64_round(sz), 6.0, 256.0)));
            let slot = self.faces.as_slice()[idx].backend_face_slot;
            var pos = byte_start;
            while pos < byte_end {
                let dec = decode_utf8(bytes, pos);
                let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
                var adv = FontRegistry.procedural_advance(dec.cp, sz);
                if is_zero_width_scalar(dec.cp) || dec.cp == 0x000Au32 || dec.cp == 0x000Du32 {
                    adv = 0.0;
                } else {
                    var metrics = SystemGlyphMetrics.zero();
                    let rc = call_system_measure_and_rasterize(self.system_backend^, slot, dec.cp, px, metrics~, c_null(), 0);
                    if (rc == system_glyph_ok() || rc == system_glyph_buffer_too_small()) && metrics.valid != 0u32 && metrics.advance_px_q6 >= 0 {
                        adv = f64(metrics.advance_px_q6) / 64.0;
                    }
                }
                out.push(ShapedGlyph {
                    font: face_id,
                    glyph_id: dec.cp,
                    codepoint: dec.cp,
                    cluster: pos,
                    x_advance: adv,
                    y_advance: 0.0,
                    x_offset: 0.0,
                    y_offset: 0.0,
                });
                pos += step;
            }
            if is_rtl && out.len() > 1 {
                reverse_shaped_glyphs(out~);
            }
            return out;
        }

        // 3. Deterministic pure-ZIL procedural fallback
        let face_fam = self.face_font_family(face_id);
        var pos = byte_start;
        while pos < byte_end {
            let dec = decode_utf8(bytes, pos);
            let step = if dec.byte_len > 0 { dec.byte_len } else { 1 };
            out.push(ShapedGlyph {
                font: face_id,
                glyph_id: dec.cp,
                codepoint: dec.cp,
                cluster: pos,
                x_advance: FontRegistry.procedural_advance_for_family(face_fam, dec.cp, sz),
                y_advance: 0.0,
                x_offset: 0.0,
                y_offset: 0.0,
            });
            pos += step;
        }
        if is_rtl && out.len() > 1 {
            reverse_shaped_glyphs(out~);
        }
        return out;
    }

    // Rasterize a single glyph to an anti-aliased grayscale `GlyphMask` (alpha 0..255).
    // Uses real FreeType `FT_LOAD_RENDER` or external OS `SystemGlyphBackend` when available;
    // falls back to deterministic procedural mask otherwise.
    pub fn rasterize_glyph(
        self~,
        face_id: zui_abi.FontFaceId,
        glyph_id: u32,
        codepoint: u32,
        font_size: f64,
    ) -> zui_abi.GlyphMask {
        let sz = if font_size > 1.0 { font_size } else { 14.0 };
        let idx = self.find_face_index(face_id);

        if idx >= 0 && self.ft_available && self.faces.as_slice()[idx].ft_face != c_null() {
            let _ = self.ensure_face_px(idx, sz);
            let ft_face = self.faces.as_slice()[idx].ft_face;
            // FT_LOAD_RENDER (4) | FT_LOAD_NO_BITMAP (8) = 12 for crisp anti-aliased grayscale outlines;
            // fallback to FT_LOAD_RENDER (4) for bitmap-only glyphs.
            var load_err = call_ft_load_glyph(self.sym_ft_load_glyph, ft_face, glyph_id, 12);
            if load_err != 0 {
                load_err = call_ft_load_glyph(self.sym_ft_load_glyph, ft_face, glyph_id, 4);
            }
            if load_err == 0 {
                var face_buf: [u8; 248] = [0u8; 248];
                copy_from_handle(face_buf[0..248]~, ft_face, 248usize);
                let slot_ptr = read_handle_at(face_buf[0..248]^, 152);
                if slot_ptr != c_null() {
                    var slot_buf: [u8; 304] = [0u8; 304];
                    copy_from_handle(slot_buf[0..304]~, slot_ptr, 304usize);

                    let rows = i64(read_u32_le(slot_buf[0..304]^, 152));
                    let width = i64(read_u32_le(slot_buf[0..304]^, 156));
                    let pitch = i64(read_i32_le(slot_buf[0..304]^, 160));
                    let buf_ptr = read_handle_at(slot_buf[0..304]^, 168);
                    let pixel_mode = slot_buf[178];
                    let bleft = i64(read_i32_le(slot_buf[0..304]^, 192));
                    let btop = i64(read_i32_le(slot_buf[0..304]^, 196));

                    if rows <= 0 || width <= 0 || buf_ptr == c_null() {
                        return zui_abi.GlyphMask.empty_sized(face_id, glyph_id, zui_abi.quantize_glyph_pixel_size_q4(sz));
                    }

                    let abs_pitch = if pitch < 0 { -pitch } else { pitch };
                    var pixels: Vec<u8> = Vec.new();
                    let _ = pixels.reserve(rows * width);

                    var row_scratch: Vec<u8> = Vec.new();
                    var k: i64 = 0;
                    while k < abs_pitch {
                        row_scratch.push(0u8);
                        k += 1;
                    }

                    var r: i64 = 0;
                    while r < rows {
                        let src_row = if pitch >= 0 { r } else { rows - 1 - r };
                        let row_ptr = handle_add_bytes(buf_ptr, usize(src_row * abs_pitch));
                        copy_from_handle(row_scratch.as_mut_slice(), row_ptr, usize(abs_pitch));
                        let rs = row_scratch.as_slice();
                        var c: i64 = 0;
                        if pixel_mode == 1u8 {
                            // FT_PIXEL_MODE_MONO: 1 bit per pixel, MSB first
                            while c < width {
                                let byte_val = rs[c / 8];
                                let bit_shift = u32(7 - (c % 8));
                                let bit = (u32(byte_val) >> bit_shift) & 1u32;
                                pixels.push(if bit != 0u32 { 255u8 } else { 0u8 });
                                c += 1;
                            }
                        } else {
                            // FT_PIXEL_MODE_GRAY (mode 2) or 8-bit alpha
                            while c < width {
                                pixels.push(rs[c]);
                                c += 1;
                            }
                        }
                        r += 1;
                    }

                    return zui_abi.GlyphMask {
                        font: face_id,
                        glyph_id: glyph_id,
                        pixel_size_q4: zui_abi.quantize_glyph_pixel_size_q4(sz),
                        width: width,
                        height: rows,
                        bearing_x: bleft,
                        bearing_y: btop,
                        pixels: pixels,
                    };
                }
            }
        }

        // External OS System Glyph Backend (e.g., Windows GDI32 GGO_GRAY8_BITMAP -> 8-bit alpha)
        if idx >= 0 && font_source_is_external_system(self.faces.as_slice()[idx].source_kind) && self.system_backend.is_active() {
            let cp = if codepoint != 0u32 { codepoint } else { glyph_id };
            let q4 = zui_abi.quantize_glyph_pixel_size_q4(sz);
            if cp == 0x0020u32 || cp == 0x0009u32 || cp == 0x000Au32 || cp == 0x000Du32 || is_zero_width_scalar(cp) {
                return zui_abi.GlyphMask.empty_sized(face_id, glyph_id, q4);
            }
            let px = u32(i64(zui_abi.f64_clamp(zui_abi.f64_round(sz), 6.0, 256.0)));
            let slot = self.faces.as_slice()[idx].backend_face_slot;

            let init_cap = zui_abi.i64_max(256, i64(px) * i64(px) * 2);
            var alpha_buf: Vec<u8> = Vec.new();
            let _ = alpha_buf.reserve(init_cap);
            var bi: i64 = 0;
            while bi < init_cap {
                alpha_buf.push(0u8);
                bi += 1;
            }

            var metrics = SystemGlyphMetrics.zero();
            let buf_handle = u8_mut_ptr_to_handle(alpha_buf.as_mut_slice()[0].~&);
            var rc = call_system_measure_and_rasterize(self.system_backend^, slot, cp, px, metrics~, buf_handle, init_cap);

            // Clean single retry if glyph bitmap requires more bytes than initial guess
            if (rc == system_glyph_buffer_too_small() || (rc == system_glyph_ok() && metrics.needed_bytes > init_cap))
                && metrics.needed_bytes > init_cap && metrics.needed_bytes <= 1048576
            {
                let req = metrics.needed_bytes;
                let _ = alpha_buf.reserve(req - init_cap);
                while alpha_buf.len() < req {
                    alpha_buf.push(0u8);
                }
                metrics = SystemGlyphMetrics.zero();
                let buf_handle2 = u8_mut_ptr_to_handle(alpha_buf.as_mut_slice()[0].~&);
                rc = call_system_measure_and_rasterize(self.system_backend^, slot, cp, px, metrics~, buf_handle2, req);
            }

            if rc == system_glyph_ok() && metrics.valid != 0u32 {
                let w = i64(metrics.width);
                let h = i64(metrics.height);
                if w <= 0 || h <= 0 {
                    return zui_abi.GlyphMask.empty_sized(face_id, glyph_id, q4);
                }
                let total = w * h;
                if total <= alpha_buf.len() {
                    var pixels: Vec<u8> = Vec.new();
                    let _ = pixels.reserve(total);
                    let src = alpha_buf.as_slice();
                    var pi: i64 = 0;
                    while pi < total {
                        pixels.push(src[pi]);
                        pi += 1;
                    }
                    return zui_abi.GlyphMask {
                        font: face_id,
                        glyph_id: glyph_id,
                        pixel_size_q4: q4,
                        width: w,
                        height: h,
                        bearing_x: i64(metrics.bearing_x),
                        bearing_y: i64(metrics.bearing_y),
                        pixels: pixels,
                    };
                }
            }
        }

        return procedural_rasterize_glyph(face_id, glyph_id, codepoint, sz);
    }
}

fn reverse_shaped_glyphs(glyphs: Vec<ShapedGlyph>~) {
    var lo: i64 = 0;
    var hi = glyphs.len() - 1;
    while lo < hi {
        let tmp = glyphs.as_slice()[lo];
        let rhs = glyphs.as_slice()[hi];
        glyphs.as_mut_slice()[lo] = rhs;
        glyphs.as_mut_slice()[hi] = tmp;
        lo += 1;
        hi -= 1;
    }
}

fn procedural_rasterize_glyph(face_id: zui_abi.FontFaceId, glyph_id: u32, cp: u32, font_size: f64) -> zui_abi.GlyphMask {
    if cp == 0x0020u32 || cp == 0x0009u32 || cp == 0x000Au32 || cp == 0x000Du32 || is_zero_width_scalar(cp) {
        return zui_abi.GlyphMask.empty_sized(face_id, glyph_id, zui_abi.quantize_glyph_pixel_size_q4(font_size));
    }
    let h = zui_abi.i64_clamp(i64(zui_abi.f64_round(font_size * 0.75)), 5, 64);
    let w = if is_cjk_wide(cp) {
        zui_abi.i64_clamp(i64(zui_abi.f64_round(font_size * 0.85)), 5, 64)
    } else {
        zui_abi.i64_clamp(i64(zui_abi.f64_round(font_size * 0.50)), 4, 48)
    };
    var pixels: Vec<u8> = Vec.new();
    let _ = pixels.reserve(w * h);
    let seed = u32(((u64(cp % 65521u32) * 2654435u64) |^ (u64(glyph_id % 65521u32) * 40503u64)) % 65521u64);
    var r: i64 = 0;
    while r < h {
        var c: i64 = 0;
        while c < w {
            let border = r == 0 || r == h - 1 || c == 0 || c == w - 1;
            let inner = (((u32(r * 7 + c * 13) % 65521u32) + seed) % 5u32) == 0u32;
            if border {
                pixels.push(220u8);
            } else if inner {
                pixels.push(180u8);
            } else {
                pixels.push(0u8);
            }
            c += 1;
        }
        r += 1;
    }
    return zui_abi.GlyphMask {
        font: face_id,
        glyph_id: glyph_id,
        pixel_size_q4: zui_abi.quantize_glyph_pixel_size_q4(font_size),
        width: w,
        height: h,
        bearing_x: 1,
        bearing_y: h,
        pixels: pixels,
    };
}

// ============================================================================
// SECTION 4: Shared Paragraph Layout Engine (v0.6.2 §4.6)
// Pipeline: UAX #9 BiDi + UAX #24 Script + UAX #29 Clusters + UAX #14 Breaks
//   -> Font resolution (cluster-intact) -> Shaping -> Greedy Line Wrap (CJK kinsoku)
//   -> Per-line L1/L2 Visual BiDi Reordering -> Alignment -> Immutable ParagraphLayout
// ============================================================================

pub struct LineLayout {
    pub line_index: i64,
    pub byte_start: i64,
    pub byte_end: i64,
    pub byte_end_with_newline: i64,
    pub glyph_start: i64,
    pub glyph_end: i64,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub baseline: f64,
    pub ascent: f64,
    pub descent: f64,
    pub is_rtl: bool,
}

pub struct CaretPos {
    pub byte_offset: i64,
    pub affinity_upstream: bool,
    pub line_index: i64,
}

pub struct ParagraphLayout {
    pub doc_rev: u64,
    pub font_rev: u64,
    pub text_byte_len: i64,
    pub base_dir: zui_abi.TextDirection,
    pub style: zui_abi.TextStyle,
    pub max_width: f64,
    pub lines: Vec<LineLayout>,
    pub glyphs: Vec<zui_abi.PlacedGlyph>,
    pub glyph_is_rtl: Vec<bool>,
    pub metrics: zui_abi.TextMetrics,
    pub missing_glyph_count: i64,
}

struct LayoutCluster {
    byte_start: i64,
    byte_end: i64,
    cp: u32,
    bidi_level: u8,
    bidi_orig_class: BidiClass,
    script: Script,
    font: zui_abi.FontFaceId,
    is_newline: bool,
    is_space: bool,
    break_after: BreakKind,
    advance: f64,
}

struct PendingLine {
    cluster_start: i64,
    cluster_end: i64,
    byte_start: i64,
    byte_end: i64,
    byte_end_with_newline: i64,
}

struct XInterval {
    x0: f64,
    x1: f64,
}

fn find_script_at(runs: [ScriptRun]^, byte_pos: i64) -> Script {
    var i: i64 = 0;
    while i < runs.len() {
        let r = runs[i];
        if byte_pos >= r.byte_start && byte_pos < r.byte_end {
            return r.script;
        }
        i += 1;
    }
    return Script.Common;
}

fn find_bidi_scalar_at(scalars: [BidiScalar]^, byte_pos: i64) -> i64 {
    var lo: i64 = 0;
    var hi: i64 = scalars.len() - 1;
    while lo <= hi {
        let mid = lo + (hi - lo) / 2;
        let s = scalars[mid];
        if byte_pos >= s.byte_start && byte_pos < s.byte_end {
            return mid;
        }
        if byte_pos < s.byte_start {
            hi = mid - 1;
        } else {
            lo = mid + 1;
        }
    }
    return -1;
}

fn find_break_at(opps: [LineBreakOpp]^, byte_end: i64) -> BreakKind {
    var lo: i64 = 0;
    var hi: i64 = opps.len() - 1;
    while lo <= hi {
        let mid = lo + (hi - lo) / 2;
        let o = opps[mid];
        if o.byte_offset == byte_end {
            return o.kind;
        }
        if o.byte_offset < byte_end {
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    return BreakKind.None;
}

fn break_kind_tag(k: BreakKind) -> i32 {
    k match {
        BreakKind.None => { return 0; }
        BreakKind.Allowed => { return 1; }
        BreakKind.Mandatory => { return 2; }
    };
}

fn text_dir_is_rtl(d: zui_abi.TextDirection) -> bool {
    d match {
        zui_abi.TextDirection.Ltr => { return false; }
        zui_abi.TextDirection.Rtl => { return true; }
    };
}

fn text_wrap_tag(w: zui_abi.TextWrap) -> i32 {
    w match {
        zui_abi.TextWrap.NoWrap => { return 0; }
        zui_abi.TextWrap.WordWrap => { return 1; }
        zui_abi.TextWrap.CharWrap => { return 2; }
    };
}

fn text_align_tag(a: zui_abi.TextAlign) -> i32 {
    a match {
        zui_abi.TextAlign.Start => { return 0; }
        zui_abi.TextAlign.Center => { return 1; }
        zui_abi.TextAlign.End => { return 2; }
    };
}

// Compute exact byte_end for a shaped glyph within a run `[run_byte_start, run_byte_end)`
// using the logical cluster boundaries in `clusters[c_start..c_end)`.
fn cluster_byte_end_for(clusters: [LayoutCluster]^, c_start: i64, c_end: i64, glyph_cluster: i64, fallback_end: i64) -> i64 {
    var i = c_start;
    while i < c_end {
        let c = clusters[i];
        if glyph_cluster >= c.byte_start && glyph_cluster < c.byte_end {
            return c.byte_end;
        }
        i += 1;
    }
    return fallback_end;
}

pub fn layout_paragraph(
    text: [u8]^,
    doc_rev: u64,
    style: zui_abi.TextStyle,
    max_width: f64,
    base_dir: zui_abi.TextDirection,
    fonts: FontRegistry~,
    provider: UnicodeProvider^,
) -> ParagraphLayout {
    let font_size = if style.font_size > 1.0 { style.font_size } else { 14.0 };
    let default_face = fonts.resolve_font_for_codepoint_for_family(style.font_family, 0x0041u32, style.weight, style.italic) match {
        Option.Some(fid) => fid,
        Option.None() => zui_abi.FontFaceId.invalid(),
    };
    let base_fm = fonts.font_metrics(default_face, font_size);
    let min_line_h = zui_abi.f64_max(style.line_height, base_fm.ascent + base_fm.descent);
    let base_is_rtl = text_dir_is_rtl(base_dir);
    let base_level: u8 = if base_is_rtl { 1u8 } else { 0u8 };

    // Handle empty paragraph cleanly
    if text.len() == 0 {
        var lines: Vec<LineLayout> = Vec.new();
        let start_x = if max_width > 0.0 && max_width < 1.0e15 {
            let atag = text_align_tag(style.align);
            if atag == 1 {
                max_width * 0.5
            } else if (atag == 2 && !base_is_rtl) || (atag == 0 && base_is_rtl) {
                max_width
            } else {
                0.0
            }
        } else {
            0.0
        };
        let extra = zui_abi.f64_max(0.0, min_line_h - (base_fm.ascent + base_fm.descent));
        let baseline = extra * 0.5 + base_fm.ascent;
        lines.push(LineLayout {
            line_index: 0,
            byte_start: 0,
            byte_end: 0,
            byte_end_with_newline: 0,
            glyph_start: 0,
            glyph_end: 0,
            x: start_x,
            y: 0.0,
            width: 0.0,
            height: min_line_h,
            baseline: baseline,
            ascent: base_fm.ascent,
            descent: base_fm.descent,
            is_rtl: base_is_rtl,
        });
        return ParagraphLayout {
            doc_rev: doc_rev,
            font_rev: fonts.revision(),
            text_byte_len: 0,
            base_dir: base_dir,
            style: style,
            max_width: max_width,
            lines: lines,
            glyphs: Vec.new(),
            glyph_is_rtl: Vec.new(),
            metrics: zui_abi.TextMetrics {
                width: 0.0,
                height: min_line_h,
                first_baseline: baseline,
                line_count: 1,
            },
            missing_glyph_count: 0,
        };
    }

    // Step 1: Unicode analysis via GM Rule #3 `UnicodeProvider`
    let gbounds = provider.grapheme_boundaries(text);
    let bidi = provider.bidi_analyze(text, base_dir);
    let sruns = provider.script_runs(text);
    let opps = provider.line_break_opportunities(text);

    // Step 2: Build atomic grapheme clusters with BiDi level, Script, FontFaceId (keeping clusters intact!)
    let gs = gbounds.as_slice();
    let num_clusters = gs.len() - 1;
    var clusters: Vec<LayoutCluster> = Vec.new();
    var missing_count: i64 = 0;

    var ci: i64 = 0;
    while ci < num_clusters {
        let cs = gs[ci];
        let ce = gs[ci + 1];
        let dec = decode_utf8(text, cs);
        let cp = dec.cp;
        let is_nl = is_mandatory_break_cp(cp);
        let is_sp = is_space_break(cp);
        let sc = find_script_at(sruns.as_slice(), cs);
        let bidx = find_bidi_scalar_at(bidi.scalars.as_slice(), cs);
        let blvl = if bidx >= 0 { bidi.scalars.as_slice()[bidx].level } else { base_level };
        let borig = if bidx >= 0 { bidi.scalars.as_slice()[bidx].orig_class } else { BidiClass.L };
        let brk = find_break_at(opps.as_slice(), ce);

        var fid = zui_abi.FontFaceId.invalid();
        if !is_nl && !is_zero_width_scalar(cp) {
            fonts.resolve_font_for_codepoint_for_family(style.font_family, cp, style.weight, style.italic) match {
                Option.Some(f) => { fid = f; }
                Option.None() => { missing_count += 1; }
            };
        }

        clusters.push(LayoutCluster {
            byte_start: cs,
            byte_end: ce,
            cp: cp,
            bidi_level: blvl,
            bidi_orig_class: borig,
            script: sc,
            font: fid,
            is_newline: is_nl,
            is_space: is_sp,
            break_after: brk,
            advance: 0.0,
        });
        ci += 1;
    }

    // Step 3: Shape logical runs to compute exact advance for every cluster
    ci = 0;
    while ci < num_clusters {
        if clusters.as_slice()[ci].is_newline {
            clusters.as_mut_slice()[ci].advance = 0.0;
            ci += 1;
            continue;
        }
        let r_lvl = clusters.as_slice()[ci].bidi_level;
        let r_sc = clusters.as_slice()[ci].script;
        let r_font = clusters.as_slice()[ci].font;
        var cj = ci + 1;
        while cj < num_clusters {
            let nxt = clusters.as_slice()[cj];
            if nxt.is_newline || nxt.bidi_level != r_lvl || !script_eq(nxt.script, r_sc) || !nxt.font.eq(r_font) {
                break;
            }
            cj += 1;
        }

        if r_font.is_valid() {
            let run_bs = clusters.as_slice()[ci].byte_start;
            let run_be = clusters.as_slice()[cj - 1].byte_end;
            let is_rtl = (r_lvl % 2u8) == 1u8;
            let shaped = fonts.shape_run(r_font, text, run_bs, run_be, font_size, is_rtl);
            var gi: i64 = 0;
            let gn = shaped.len();
            while gi < gn {
                let sg = shaped.as_slice()[gi];
                // Attribute shaped glyph advance to its owning logical cluster
                var ck = ci;
                while ck < cj {
                    let c = clusters.as_slice()[ck];
                    if sg.cluster >= c.byte_start && sg.cluster < c.byte_end {
                        clusters.as_mut_slice()[ck].advance += sg.x_advance;
                        break;
                    }
                    ck += 1;
                }
                gi += 1;
            }
        } else {
            // Missing glyph deterministic width
            var ck = ci;
            while ck < cj {
                let cp = clusters.as_slice()[ck].cp;
                clusters.as_mut_slice()[ck].advance = FontRegistry.procedural_advance(cp, font_size);
                ck += 1;
            }
        }

        ci = cj;
    }

    // Step 4: Greedy line wrapping in logical order respecting UAX #14 + CJK kinsoku
    let wrap_mode = text_wrap_tag(style.wrap);
    let has_limit = wrap_mode != 0 && max_width > 0.0 && max_width < 1.0e15;
    var pending_lines: Vec<PendingLine> = Vec.new();

    var line_c_start: i64 = 0;
    var line_w: f64 = 0.0;
    var last_break_c: i64 = -1; // cluster index AFTER which we can break (exclusive end of line)
    var ends_with_mandatory = false;

    ci = 0;
    while ci < num_clusters {
        let c = clusters.as_slice()[ci];

        if c.is_newline {
            let line_bs = if line_c_start < ci { clusters.as_slice()[line_c_start].byte_start } else { c.byte_start };
            let line_be = if line_c_start < ci { clusters.as_slice()[ci - 1].byte_end } else { c.byte_start };
            pending_lines.push(PendingLine {
                cluster_start: line_c_start,
                cluster_end: ci,
                byte_start: line_bs,
                byte_end: line_be,
                byte_end_with_newline: c.byte_end,
            });
            line_c_start = ci + 1;
            line_w = 0.0;
            last_break_c = -1;
            ends_with_mandatory = true;
            ci += 1;
            continue;
        }

        ends_with_mandatory = false;
        let next_w = line_w + c.advance;

        // Trailing spaces hang at end of line without forcing a wrap
        if has_limit && ci > line_c_start && !c.is_space && next_w > max_width + 0.001 {
            var break_at: i64 = ci;
            if wrap_mode == 1 && last_break_c > line_c_start {
                break_at = last_break_c;
            }
            let line_bs = clusters.as_slice()[line_c_start].byte_start;
            let line_be = clusters.as_slice()[break_at - 1].byte_end;
            pending_lines.push(PendingLine {
                cluster_start: line_c_start,
                cluster_end: break_at,
                byte_start: line_bs,
                byte_end: line_be,
                byte_end_with_newline: line_be,
            });
            line_c_start = break_at;
            line_w = 0.0;
            last_break_c = -1;
            ci = break_at;
            continue;
        }

        line_w = next_w;
        if break_kind_tag(c.break_after) == 1 {
            last_break_c = ci + 1;
        }
        ci += 1;
    }

    if line_c_start < num_clusters {
        let line_bs = clusters.as_slice()[line_c_start].byte_start;
        let line_be = clusters.as_slice()[num_clusters - 1].byte_end;
        pending_lines.push(PendingLine {
            cluster_start: line_c_start,
            cluster_end: num_clusters,
            byte_start: line_bs,
            byte_end: line_be,
            byte_end_with_newline: line_be,
        });
    } else if ends_with_mandatory || pending_lines.len() == 0 {
        pending_lines.push(PendingLine {
            cluster_start: num_clusters,
            cluster_end: num_clusters,
            byte_start: text.len(),
            byte_end: text.len(),
            byte_end_with_newline: text.len(),
        });
    }

    // Step 5: Per-line UAX #9 L1 + L2 visual BiDi reordering, shaping, alignment & glyph placement
    var final_lines: Vec<LineLayout> = Vec.new();
    var all_glyphs: Vec<zui_abi.PlacedGlyph> = Vec.new();
    var all_glyph_rtl: Vec<bool> = Vec.new();

    var cur_y: f64 = 0.0;
    var max_line_w: f64 = 0.0;
    var first_baseline: f64 = 0.0;

    var li: i64 = 0;
    let line_count = pending_lines.len();
    while li < line_count {
        let pl = pending_lines.as_slice()[li];
        let c_start = pl.cluster_start;
        let c_end = pl.cluster_end;
        let c_len = c_end - c_start;

        let glyph_start_idx = all_glyphs.len();
        var line_ascent = base_fm.ascent;
        var line_descent = base_fm.descent;
        var line_vis_w: f64 = 0.0;

        if c_len > 0 {
            // Prepare per-cluster BiDi levels and apply L1 for trailing whitespace on this line
            var line_levels: Vec<u8> = Vec.new();
            var k: i64 = 0;
            while k < c_len {
                line_levels.push(clusters.as_slice()[c_start + k].bidi_level);
                k += 1;
            }
            // L1: reset trailing whitespace/separators on the line to base_level
            k = c_len - 1;
            while k >= 0 {
                let orig = bidi_class_tag(clusters.as_slice()[c_start + k].bidi_orig_class);
                if orig == 10 || orig == 11 || orig == 12 || orig == 9 || (orig >= 14 && orig <= 17) {
                    line_levels.as_mut_slice()[k] = base_level;
                } else {
                    break;
                }
                k -= 1;
            }

            // L2: visual runs in left-to-right order
            let vruns = provider.bidi_reorder_visual_runs(line_levels.as_slice(), 0, c_len);

            var vi: i64 = 0;
            let vn = vruns.len();
            while vi < vn {
                let vr = vruns.as_slice()[vi];
                let abs_start = c_start + vr.start_idx;
                let abs_end = c_start + vr.end_idx;

                // Split visual run into contiguous (script, font) subruns.
                var sub_starts: Vec<i64> = Vec.new();
                var sub_ends: Vec<i64> = Vec.new();
                var s_cur = abs_start;
                while s_cur < abs_end {
                    let sf = clusters.as_slice()[s_cur].font;
                    let ss = clusters.as_slice()[s_cur].script;
                    var s_nxt = s_cur + 1;
                    while s_nxt < abs_end {
                        let nc = clusters.as_slice()[s_nxt];
                        if !nc.font.eq(sf) || !script_eq(nc.script, ss) {
                            break;
                        }
                        s_nxt += 1;
                    }
                    sub_starts.push(s_cur);
                    sub_ends.push(s_nxt);
                    s_cur = s_nxt;
                }

                // If RTL visual run, emit subruns from last to first (visual left-to-right)
                let sub_count = sub_starts.len();
                var si_iter: i64 = 0;
                while si_iter < sub_count {
                    let si = if vr.is_rtl { sub_count - 1 - si_iter } else { si_iter };
                    let sc_start = sub_starts.as_slice()[si];
                    let sc_end = sub_ends.as_slice()[si];
                    let face_id = clusters.as_slice()[sc_start].font;
                    let run_bs = clusters.as_slice()[sc_start].byte_start;
                    let run_be = clusters.as_slice()[sc_end - 1].byte_end;

                    if face_id.is_valid() {
                        let fm = fonts.font_metrics(face_id, font_size);
                        if fm.ascent > line_ascent { line_ascent = fm.ascent; }
                        if fm.descent > line_descent { line_descent = fm.descent; }

                        let shaped = fonts.shape_run(face_id, text, run_bs, run_be, font_size, vr.is_rtl);
                        var gi: i64 = 0;
                        let gn = shaped.len();
                        while gi < gn {
                            let sg = shaped.as_slice()[gi];
                            let g_be = cluster_byte_end_for(clusters.as_slice(), sc_start, sc_end, sg.cluster, run_be);
                            all_glyphs.push(zui_abi.PlacedGlyph {
                                font: face_id,
                                glyph_id: sg.glyph_id,
                                codepoint: sg.codepoint,
                                x: line_vis_w + sg.x_offset,
                                y: sg.y_offset,
                                advance: sg.x_advance,
                                byte_start: sg.cluster,
                                byte_end: g_be,
                                font_size_px: f32(font_size),
                            });
                            all_glyph_rtl.push(vr.is_rtl);
                            line_vis_w += sg.x_advance;
                            gi += 1;
                        }
                    } else {
                        // Missing glyph placeholders in visual order
                        var mk: i64 = 0;
                        let mlen = sc_end - sc_start;
                        while mk < mlen {
                            let ci_m = if vr.is_rtl { sc_end - 1 - mk } else { sc_start + mk };
                            let cm = clusters.as_slice()[ci_m];
                            all_glyphs.push(zui_abi.PlacedGlyph {
                                font: zui_abi.FontFaceId.invalid(),
                                glyph_id: 0u32,
                                codepoint: cm.cp,
                                x: line_vis_w,
                                y: 0.0,
                                advance: cm.advance,
                                byte_start: cm.byte_start,
                                byte_end: cm.byte_end,
                                font_size_px: f32(font_size),
                            });
                            all_glyph_rtl.push(vr.is_rtl);
                            line_vis_w += cm.advance;
                            mk += 1;
                        }
                    }

                    si_iter += 1;
                }

                vi += 1;
            }
        }

        let glyph_end_idx = all_glyphs.len();
        let line_h = zui_abi.f64_max(min_line_h, line_ascent + line_descent);
        let extra = zui_abi.f64_max(0.0, line_h - (line_ascent + line_descent));
        let baseline_y = cur_y + extra * 0.5 + line_ascent;

        // Horizontal alignment within `max_width` (if finite)
        var line_x: f64 = 0.0;
        if max_width > 0.0 && max_width < 1.0e15 {
            let rem = zui_abi.f64_max(0.0, max_width - line_vis_w);
            let atag = text_align_tag(style.align);
            if atag == 1 {
                line_x = rem * 0.5;
            } else if (atag == 2 && !base_is_rtl) || (atag == 0 && base_is_rtl) {
                line_x = rem;
            }
        }

        // Apply final line_x and baseline_y to placed glyphs on this line
        var gi = glyph_start_idx;
        while gi < glyph_end_idx {
            let old_y = all_glyphs.as_slice()[gi].y;
            all_glyphs.as_mut_slice()[gi].x += line_x;
            all_glyphs.as_mut_slice()[gi].y = baseline_y - old_y;
            gi += 1;
        }

        if li == 0 {
            first_baseline = baseline_y;
        }
        if line_vis_w > max_line_w {
            max_line_w = line_vis_w;
        }

        final_lines.push(LineLayout {
            line_index: li,
            byte_start: pl.byte_start,
            byte_end: pl.byte_end,
            byte_end_with_newline: pl.byte_end_with_newline,
            glyph_start: glyph_start_idx,
            glyph_end: glyph_end_idx,
            x: line_x,
            y: cur_y,
            width: line_vis_w,
            height: line_h,
            baseline: baseline_y,
            ascent: line_ascent,
            descent: line_descent,
            is_rtl: base_is_rtl,
        });

        cur_y += line_h;
        li += 1;
    }

    let final_line_count = final_lines.len();
    return ParagraphLayout {
        doc_rev: doc_rev,
        font_rev: fonts.revision(),
        text_byte_len: text.len(),
        base_dir: base_dir,
        style: style,
        max_width: max_width,
        lines: final_lines,
        glyphs: all_glyphs,
        glyph_is_rtl: all_glyph_rtl,
        metrics: zui_abi.TextMetrics {
            width: max_line_w,
            height: cur_y,
            first_baseline: first_baseline,
            line_count: final_line_count,
        },
        missing_glyph_count: missing_count,
    };
}

// --- Caret, Hit-Test & Selection Geometry ---

pub fn hit_test(layout: ParagraphLayout^, x: f64, y: f64) -> CaretPos {
    let lines = layout.lines.as_slice();
    if lines.len() == 0 {
        return CaretPos { byte_offset: 0, affinity_upstream: false, line_index: 0 };
    }

    // Find target line by vertical coordinate y
    var target_line: i64 = 0;
    if y <= lines[0].y {
        target_line = 0;
    } else if y >= lines[lines.len() - 1].y + lines[lines.len() - 1].height {
        target_line = lines.len() - 1;
    } else {
        var i: i64 = 0;
        while i < lines.len() {
            let l = lines[i];
            if y >= l.y && y < l.y + l.height {
                target_line = i;
                break;
            }
            target_line = i;
            i += 1;
        }
    }

    let line = lines[target_line];
    if line.glyph_start >= line.glyph_end {
        return CaretPos { byte_offset: line.byte_start, affinity_upstream: false, line_index: target_line };
    }

    let glyphs = layout.glyphs.as_slice();
    let rtls = layout.glyph_is_rtl.as_slice();

    // Left of first visual glyph
    let first_g = glyphs[line.glyph_start];
    let first_rtl = rtls[line.glyph_start];
    if x <= first_g.x {
        if first_rtl {
            return CaretPos {
                byte_offset: first_g.byte_end,
                affinity_upstream: first_g.byte_end == line.byte_end && line.byte_end == line.byte_end_with_newline,
                line_index: target_line,
            };
        }
        return CaretPos { byte_offset: first_g.byte_start, affinity_upstream: false, line_index: target_line };
    }

    // Right of last visual glyph
    let last_idx = line.glyph_end - 1;
    let last_g = glyphs[last_idx];
    let last_rtl = rtls[last_idx];
    if x >= last_g.x + last_g.advance {
        if last_rtl {
            return CaretPos { byte_offset: last_g.byte_start, affinity_upstream: false, line_index: target_line };
        }
        let is_soft_wrap = line.byte_end == line.byte_end_with_newline && target_line + 1 < lines.len();
        return CaretPos { byte_offset: last_g.byte_end, affinity_upstream: is_soft_wrap, line_index: target_line };
    }

    // Inside visual glyph run on this line
    var gi = line.glyph_start;
    while gi < line.glyph_end {
        let g = glyphs[gi];
        let g_rtl = rtls[gi];
        let right = g.x + g.advance;
        if x <= right || gi + 1 == line.glyph_end {
            let mid = g.x + g.advance * 0.5;
            if g_rtl {
                if x >= mid {
                    return CaretPos { byte_offset: g.byte_start, affinity_upstream: false, line_index: target_line };
                }
                let is_soft = g.byte_end == line.byte_end && line.byte_end == line.byte_end_with_newline && target_line + 1 < lines.len();
                return CaretPos { byte_offset: g.byte_end, affinity_upstream: is_soft, line_index: target_line };
            } else {
                if x < mid {
                    return CaretPos { byte_offset: g.byte_start, affinity_upstream: false, line_index: target_line };
                }
                let is_soft = g.byte_end == line.byte_end && line.byte_end == line.byte_end_with_newline && target_line + 1 < lines.len();
                return CaretPos { byte_offset: g.byte_end, affinity_upstream: is_soft, line_index: target_line };
            }
        }
        gi += 1;
    }

    return CaretPos { byte_offset: line.byte_end, affinity_upstream: true, line_index: target_line };
}

pub fn caret_rect(layout: ParagraphLayout^, byte_offset: i64, affinity_upstream: bool) -> zui_abi.RectF {
    let lines = layout.lines.as_slice();
    if lines.len() == 0 {
        return zui_abi.RectF.new(0.0, 0.0, 1.5, 16.0);
    }

    let off = zui_abi.i64_clamp(byte_offset, 0, layout.text_byte_len);

    // Pick line matching (off, affinity_upstream)
    var target_line: i64 = lines.len() - 1;
    var i: i64 = 0;
    while i < lines.len() {
        let l = lines[i];
        if off < l.byte_start {
            target_line = if i > 0 { i - 1 } else { 0 };
            break;
        }
        if off >= l.byte_start && off < l.byte_end {
            target_line = i;
            break;
        }
        if off == l.byte_end {
            // At exact line end: if upstream OR last line OR hard newline before next line, stay on this line
            let is_hard_break = l.byte_end_with_newline > l.byte_end;
            if affinity_upstream || i + 1 == lines.len() || is_hard_break {
                target_line = i;
                break;
            }
        }
        i += 1;
    }

    let line = lines[target_line];
    if line.glyph_start >= line.glyph_end {
        return zui_abi.RectF.new(line.x, line.y, 1.5, line.height);
    }

    let glyphs = layout.glyphs.as_slice();
    let rtls = layout.glyph_is_rtl.as_slice();

    // 1. Exact leading-edge match (`g.byte_start <= off && off < g.byte_end`)
    var gi = line.glyph_start;
    while gi < line.glyph_end {
        let g = glyphs[gi];
        let g_rtl = rtls[gi];
        if off >= g.byte_start && off < g.byte_end {
            let cx = if g_rtl { g.x + g.advance } else { g.x };
            return zui_abi.RectF.new(cx, line.y, 1.5, line.height);
        }
        gi += 1;
    }

    // 2. Trailing-edge match (`g.byte_end == off`)
    gi = line.glyph_start;
    while gi < line.glyph_end {
        let g = glyphs[gi];
        let g_rtl = rtls[gi];
        if off == g.byte_end {
            let cx = if g_rtl { g.x } else { g.x + g.advance };
            return zui_abi.RectF.new(cx, line.y, 1.5, line.height);
        }
        gi += 1;
    }

    // 3. Fallback to line start/end edge
    let fallback_x = if off <= line.byte_start {
        if line.is_rtl { line.x + line.width } else { line.x }
    } else {
        if line.is_rtl { line.x } else { line.x + line.width }
    };
    return zui_abi.RectF.new(fallback_x, line.y, 1.5, line.height);
}

pub fn selection_rects(layout: ParagraphLayout^, byte_start: i64, byte_end: i64) -> Vec<zui_abi.RectF> {
    var rects: Vec<zui_abi.RectF> = Vec.new();
    let lo = zui_abi.i64_clamp(zui_abi.i64_min(byte_start, byte_end), 0, layout.text_byte_len);
    let hi = zui_abi.i64_clamp(zui_abi.i64_max(byte_start, byte_end), 0, layout.text_byte_len);
    if lo >= hi {
        return rects;
    }

    let lines = layout.lines.as_slice();
    let glyphs = layout.glyphs.as_slice();
    let font_size = if layout.style.font_size > 1.0 { layout.style.font_size } else { 14.0 };

    var li: i64 = 0;
    while li < lines.len() {
        let l = lines[li];
        if hi <= l.byte_start || lo >= l.byte_end_with_newline {
            li += 1;
            continue;
        }

        // Empty line inside selection (e.g. blank newline)
        if l.glyph_start >= l.glyph_end {
            rects.push(zui_abi.RectF.new(l.x, l.y, font_size * 0.35, l.height));
            li += 1;
            continue;
        }

        var intervals: Vec<XInterval> = Vec.new();
        var gi = l.glyph_start;
        while gi < l.glyph_end {
            let g = glyphs[gi];
            if g.byte_end > lo && g.byte_start < hi {
                intervals.push(XInterval { x0: g.x, x1: g.x + g.advance });
            }
            gi += 1;
        }

        if intervals.len() == 0 {
            if lo < l.byte_end_with_newline && hi >= l.byte_end_with_newline {
                rects.push(zui_abi.RectF.new(l.x + l.width, l.y, font_size * 0.35, l.height));
            }
            li += 1;
            continue;
        }

        // Insertion sort intervals by x0 (lines have few disjoint intervals, typically 1..4)
        var a: i64 = 1;
        while a < intervals.len() {
            let key = intervals.as_slice()[a];
            var b = a - 1;
            while b >= 0 && intervals.as_slice()[b].x0 > key.x0 {
                let prev = intervals.as_slice()[b];
                intervals.as_mut_slice()[b + 1] = prev;
                b -= 1;
            }
            intervals.as_mut_slice()[b + 1] = key;
            a += 1;
        }

        // Merge contiguous/overlapping horizontal intervals; discontinuous BiDi spans remain separate rects!
        var cur_x0 = intervals.as_slice()[0].x0;
        var cur_x1 = intervals.as_slice()[0].x1;
        var k: i64 = 1;
        while k < intervals.len() {
            let iv = intervals.as_slice()[k];
            if iv.x0 <= cur_x1 + 0.5 {
                if iv.x1 > cur_x1 { cur_x1 = iv.x1; }
            } else {
                rects.push(zui_abi.RectF.new(cur_x0, l.y, cur_x1 - cur_x0, l.height));
                cur_x0 = iv.x0;
                cur_x1 = iv.x1;
            }
            k += 1;
        }
        rects.push(zui_abi.RectF.new(cur_x0, l.y, cur_x1 - cur_x0, l.height));

        li += 1;
    }

    return rects;
}

pub fn move_caret_grapheme(text: [u8]^, byte_offset: i64, delta: i64, provider: UnicodeProvider^) -> i64 {
    var pos = zui_abi.i64_clamp(byte_offset, 0, text.len());
    if delta == 0 {
        return pos;
    }
    if delta > 0 {
        var steps: i64 = 0;
        while steps < delta && pos < text.len() {
            pos = provider.next_grapheme(text, pos);
            steps += 1;
        }
    } else {
        var steps: i64 = 0;
        let count = -delta;
        while steps < count && pos > 0 {
            pos = provider.prev_grapheme(text, pos);
            steps += 1;
        }
    }
    return pos;
}

// ============================================================================
// SECTION 5: Bounded LRU Glyph Raster Cache
// ============================================================================

pub struct GlyphCacheKey {
    pub font: zui_abi.FontFaceId,
    pub glyph_id: u32,
    pub pixel_size_q4: u32,
}

impl GlyphCacheKey {
    pub fn from_font_size(font: zui_abi.FontFaceId, glyph_id: u32, font_size: f64) -> GlyphCacheKey {
        return GlyphCacheKey {
            font: font,
            glyph_id: glyph_id,
            pixel_size_q4: zui_abi.quantize_glyph_pixel_size_q4(font_size),
        };
    }

    pub fn eq(self^, other: GlyphCacheKey) -> bool {
        return zui_abi.glyph_raster_key_eq(
            self.font, self.glyph_id, self.pixel_size_q4,
            other.font, other.glyph_id, other.pixel_size_q4
        );
    }
}

struct GlyphCacheEntry {
    key: GlyphCacheKey,
    mask: zui_abi.GlyphMask,
    byte_cost: i64,
    last_used: u64,
    occupied: bool,
}

fn clone_glyph_mask(m: zui_abi.GlyphMask^) -> zui_abi.GlyphMask {
    var px: Vec<u8> = Vec.new();
    let s = m.pixels.as_slice();
    let _ = px.reserve(s.len());
    var i: i64 = 0;
    while i < s.len() {
        px.push(s[i]);
        i += 1;
    }
    return zui_abi.GlyphMask {
        font: m.font,
        glyph_id: m.glyph_id,
        pixel_size_q4: m.pixel_size_q4,
        width: m.width,
        height: m.height,
        bearing_x: m.bearing_x,
        bearing_y: m.bearing_y,
        pixels: px,
    };
}

pub struct GlyphRasterCache {
    pub max_bytes: i64,
    pub used_bytes: i64,
    pub live_count: i64,
    pub hits: u64,
    pub misses: u64,
    pub evictions: u64,
    tick: u64,
    entries: Vec<GlyphCacheEntry>,
}

impl GlyphRasterCache {
    pub fn new(max_bytes: i64) -> GlyphRasterCache {
        let cap = if max_bytes > 0 { max_bytes } else { 1048576 };
        return GlyphRasterCache {
            max_bytes: cap,
            used_bytes: 0,
            live_count: 0,
            hits: 0u64,
            misses: 0u64,
            evictions: 0u64,
            tick: 1u64,
            entries: Vec.new(),
        };
    }

    pub fn len(self^) -> i64 { return self.live_count; }
    pub fn used(self^) -> i64 { return self.used_bytes; }
    pub fn budget(self^) -> i64 { return self.max_bytes; }
    pub fn hit_count(self^) -> u64 { return self.hits; }
    pub fn miss_count(self^) -> u64 { return self.misses; }
    pub fn eviction_count(self^) -> u64 { return self.evictions; }

    pub fn clear(self~) {
        self.entries.clear();
        self.used_bytes = 0;
        self.live_count = 0;
    }

    pub fn invalidate_font(self~, face_id: zui_abi.FontFaceId) {
        var i: i64 = 0;
        let n = self.entries.len();
        while i < n {
            if self.entries.as_slice()[i].occupied && self.entries.as_slice()[i].key.font.eq(face_id) {
                let cost = self.entries.as_slice()[i].byte_cost;
                self.entries.as_mut_slice()[i].occupied = false;
                self.entries.as_mut_slice()[i].mask.pixels.clear();
                self.entries.as_mut_slice()[i].byte_cost = 0;
                self.used_bytes -= cost;
                self.live_count -= 1;
                self.evictions += 1u64;
            }
            i += 1;
        }
    }

    fn evict_one_lru(self~) -> bool {
        var victim: i64 = -1;
        var oldest_tick: u64 = 18446744073709551615u64;
        var i: i64 = 0;
        let n = self.entries.len();
        while i < n {
            if self.entries.as_slice()[i].occupied {
                let lu = self.entries.as_slice()[i].last_used;
                if lu < oldest_tick {
                    oldest_tick = lu;
                    victim = i;
                }
            }
            i += 1;
        }
        if victim < 0 {
            return false;
        }
        let cost = self.entries.as_slice()[victim].byte_cost;
        self.entries.as_mut_slice()[victim].occupied = false;
        self.entries.as_mut_slice()[victim].mask.pixels.clear();
        self.entries.as_mut_slice()[victim].byte_cost = 0;
        self.used_bytes -= cost;
        self.live_count -= 1;
        self.evictions += 1u64;
        return true;
    }

    pub fn get_or_rasterize(
        self~,
        fonts: FontRegistry~,
        face_id: zui_abi.FontFaceId,
        glyph_id: u32,
        codepoint: u32,
        font_size: f64,
    ) -> zui_abi.GlyphMask {
        let sz = if font_size > 1.0 { font_size } else { 14.0 };
        let key = GlyphCacheKey.from_font_size(face_id, glyph_id, sz);
        self.tick += 1u64;
        let now = self.tick;

        // 1. Lookup hit
        var i: i64 = 0;
        let n = self.entries.len();
        var free_slot: i64 = -1;
        while i < n {
            if self.entries.as_slice()[i].occupied {
                if self.entries.as_slice()[i].key.eq(key) {
                    self.entries.as_mut_slice()[i].last_used = now;
                    self.hits += 1u64;
                    return clone_glyph_mask(self.entries.as_slice()[i].mask^);
                }
            } else if free_slot < 0 {
                free_slot = i;
            }
            i += 1;
        }

        // 2. Miss: rasterize via FontRegistry
        self.misses += 1u64;
        var mask = fonts.rasterize_glyph(face_id, glyph_id, codepoint, sz);
        mask.pixel_size_q4 = key.pixel_size_q4;
        let cost = zui_abi.i64_max(64, mask.pixels.len() + 64);

        if cost > self.max_bytes {
            // Single glyph exceeds entire cache budget; return without caching.
            return mask;
        }

        // 3. Evict LRU entries until within budget
        while self.used_bytes + cost > self.max_bytes {
            if !self.evict_one_lru() {
                break;
            }
        }

        // Re-check for a free slot if eviction freed one
        if free_slot < 0 {
            i = 0;
            while i < self.entries.len() {
                if !self.entries.as_slice()[i].occupied {
                    free_slot = i;
                    break;
                }
                i += 1;
            }
        }

        let stored_mask = clone_glyph_mask(mask^);
        if free_slot >= 0 {
            self.entries.as_mut_slice()[free_slot] = GlyphCacheEntry {
                key: key,
                mask: stored_mask,
                byte_cost: cost,
                last_used: now,
                occupied: true,
            };
        } else {
            self.entries.push(GlyphCacheEntry {
                key: key,
                mask: stored_mask,
                byte_cost: cost,
                last_used: now,
                occupied: true,
            });
        }
        self.used_bytes += cost;
        self.live_count += 1;
        return mask;
    }
}

pub fn rasterize_glyph_demands(
    demands: [zui_abi.GlyphRasterDemand]^,
    fonts: FontRegistry~,
    cache: GlyphRasterCache~,
) -> Vec<zui_abi.GlyphMask> {
    var out: Vec<zui_abi.GlyphMask> = Vec.new();
    let _ = out.reserve(demands.len());
    var i: i64 = 0;
    while i < demands.len() {
        let d = demands[i];
        let mask = cache.get_or_rasterize(fonts, d.font, d.glyph_id, d.codepoint, d.pixel_size_px);
        out.push(mask);
        i += 1;
    }
    return out;
}
