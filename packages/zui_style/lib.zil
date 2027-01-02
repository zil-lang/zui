// ZUI Style & Floating-Point Constraint Layout Engine (v0.6.2 §4.1–§4.5 + GM Rule #1).
// Canonical single-module export (`packages/zui_style/lib.zil`) per ZIL-MOD-DEDUP invariant.
//
// Subsystems:
//   1. Semantic Theme & Perceptual OKLCH Color Ramps (§4.2)
//   2. ZSS Lexer, Parser, Rule Table, Recipes (`gp`), Bounded Parse Cache,
//      and Intent-First + `dis:` Override Resolution (§4.1–§4.2, §4.4)
//   3. Floating-Point Constraint Layout, Flex Row/Col, Split, High-Precision Scroll,
//      LayoutEnv Single-Deduction Occlusion, ViewportDemand 2-Pass Bounded Completion,
//      and GM Rule #1 In-Surface PopupAnchor Placement (§4.3–§4.5)

import zui_abi;

pub fn style_engine_version() -> u32 {
    return 602u32;
}

// ============================================================================
// Internal Byte & Hashing Helpers
// ============================================================================

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

fn bytes_starts_with(s: [u8]^, prefix: [u8]^) -> bool {
    if s.len() < prefix.len() {
        return false;
    }
    var i: i64 = 0;
    while i < prefix.len() {
        if s[i] != prefix[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

fn copy_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

fn hash_bytes_fnv1a(s: [u8]^) -> u64 {
    var h: u64 = 14695981039346656037u64;
    var i: i64 = 0;
    while i < s.len() {
        h = (h |^ u64(s[i])) *% 1099511628211u64;
        i += 1;
    }
    return h;
}

fn fnv1a_fold_u8(h: u64, b: u8) -> u64 {
    return (h |^ u64(b)) *% 1099511628211u64;
}

fn fnv1a_fold_u64(h: u64, v: u64) -> u64 {
    var cur = h;
    cur = fnv1a_fold_u8(cur, u8(v & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 8u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 16u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 24u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 32u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 40u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 48u64) & 255u64));
    cur = fnv1a_fold_u8(cur, u8((v >> 56u64) & 255u64));
    return cur;
}

fn fnv1a_fold_bytes(h: u64, s: [u8]^) -> u64 {
    var cur = fnv1a_fold_u64(h, u64(s.len()));
    var i: i64 = 0;
    while i < s.len() {
        cur = fnv1a_fold_u8(cur, s[i]);
        i += 1;
    }
    return cur;
}

// Second independent 64-bit digest lane (distinct seed + xxHash64 primes + shift-xor avalanche)
// paired with FNV-1a to form a deterministic 128-bit StyleRegistry content digest on cold paths.
fn digest2_fold_u8(h: u64, b: u8) -> u64 {
    let mixed = (h +% (u64(b) *% 1609587929392839161u64)) |^ (h >> 27u64);
    return mixed *% 14029467366897019727u64;
}

fn digest2_fold_u64(h: u64, v: u64) -> u64 {
    var cur = h;
    cur = digest2_fold_u8(cur, u8(v & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 8u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 16u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 24u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 32u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 40u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 48u64) & 255u64));
    cur = digest2_fold_u8(cur, u8((v >> 56u64) & 255u64));
    return cur;
}

fn digest2_fold_bytes(h: u64, s: [u8]^) -> u64 {
    var cur = digest2_fold_u64(h, u64(s.len()));
    var i: i64 = 0;
    while i < s.len() {
        cur = digest2_fold_u8(cur, s[i]);
        i += 1;
    }
    return cur;
}

fn is_ws(b: u8) -> bool {
    return b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8;
}

fn parse_u64_digits(s: [u8]^) -> Option<u64> {
    if s.len() == 0 {
        return Option.None();
    }
    var acc: u64 = 0u64;
    var i: i64 = 0;
    while i < s.len() {
        let b = s[i];
        if b < 48u8 || b > 57u8 {
            return Option.None();
        }
        if acc > 100000000000u64 {
            return Option.None();
        }
        acc = acc * 10u64 + u64(b - 48u8);
        i += 1;
    }
    return Option.Some(acc);
}

// ============================================================================
// PART 1: Semantic Theme & Perceptual OKLCH Color Ramps (v0.6.2 §4.2)
// ============================================================================

pub enum ColorSlot {
    Ink,
    Mut,
    Line,
    Back,
    Fore,
    Main,
    Ok,
    Warn,
    Err,
    Tone,
    Transparent,
    Dis,
}

pub fn color_slot_id(slot: ColorSlot) -> u16 {
    slot match {
        ColorSlot.Ink => { return 0u16; }
        ColorSlot.Mut => { return 1u16; }
        ColorSlot.Line => { return 2u16; }
        ColorSlot.Back => { return 3u16; }
        ColorSlot.Fore => { return 4u16; }
        ColorSlot.Main => { return 5u16; }
        ColorSlot.Ok => { return 6u16; }
        ColorSlot.Warn => { return 7u16; }
        ColorSlot.Err => { return 8u16; }
        ColorSlot.Tone => { return 9u16; }
        ColorSlot.Transparent => { return 10u16; }
        ColorSlot.Dis => { return 11u16; }
    };
    return 0u16;
}

pub fn color_slot_eq(a: ColorSlot, b: ColorSlot) -> bool {
    return color_slot_id(a) == color_slot_id(b);
}

pub enum ThemeMode {
    Light,
    Dark,
}

pub fn theme_mode_is_dark(mode: ThemeMode) -> bool {
    mode match {
        ThemeMode.Dark => { return true; }
        ThemeMode.Light => { return false; }
    };
    return false;
}

pub fn high_contrast_is_forced(hc: zui_abi.HighContrast) -> bool {
    hc match {
        zui_abi.HighContrast.Forced => { return true; }
        zui_abi.HighContrast.Standard => { return false; }
    };
    return false;
}

// 9-step perceptual OKLCH shade ramp: indices 0..8 correspond to shades 100..900.
// Default shade = 500 (index 4), hover = 600 (index 5), active = 700 (index 6).
pub struct ColorRamp {
    pub shades: [zui_abi.LinearRgba; 9],
}

fn shade_to_index(shade_num: u16) -> i64 {
    if shade_num <= 150u16 { return 0; }
    if shade_num <= 250u16 { return 1; }
    if shade_num <= 350u16 { return 2; }
    if shade_num <= 450u16 { return 3; }
    if shade_num <= 550u16 { return 4; }
    if shade_num <= 650u16 { return 5; }
    if shade_num <= 750u16 { return 6; }
    if shade_num <= 850u16 { return 7; }
    return 8;
}

impl ColorRamp {
    pub fn solid(c: zui_abi.LinearRgba) -> ColorRamp {
        return ColorRamp { shades: [c, c, c, c, c, c, c, c, c] };
    }

    pub fn shade(self^, shade_num: u16) -> zui_abi.LinearRgba {
        return self.shades[shade_to_index(shade_num)];
    }

    pub fn default_shade(self^) -> zui_abi.LinearRgba {
        return self.shades[4];
    }

    pub fn hover_shade(self^) -> zui_abi.LinearRgba {
        return self.shades[5];
    }

    pub fn active_shade(self^) -> zui_abi.LinearRgba {
        return self.shades[6];
    }
}

// Default perceptual OKLCH shade generator:
// Shade 500 = exact seed; 100..400 step lighter; 600 (hover) and 700 (active) step distinctly
// along perceptual lightness while preserving hue and tapering chroma near gamut boundaries.
// In dark mode, interactive steps 600/700 shift slightly lighter if seed is dark (< 0.45)
// or deeper if seed is mid-bright (>= 0.45), ensuring every ramp has distinct 500/600/700 steps.
pub fn default_oklch_step(seed: zui_abi.Oklch, step_index: i32, is_dark: bool) -> zui_abi.Oklch {
    let deltas = [0.28, 0.21, 0.14, 0.07, 0.0, -0.06, -0.12, -0.19, -0.26];
    var dl = deltas[i64(step_index)];
    if is_dark && seed.l < 0.35 {
        // For dark surfaces (Back/Fore/Line), stepping 600/700 slightly upward keeps hover/active visible.
        dl = -dl * 0.65;
    }
    let next_l = zui_abi.f64_clamp(seed.l + dl, 0.04, 0.985);
    // Gentle chroma rolloff near extreme lightness so tints/shades stay natural inside sRGB.
    let dist = zui_abi.f64_abs(next_l - seed.l);
    let chroma_scale = zui_abi.f64_clamp(1.0 - dist * 0.75, 0.35, 1.0);
    let next_c = seed.c * chroma_scale;
    return zui_abi.Oklch.new(next_l, next_c, seed.h_deg, seed.a);
}

pub fn generate_oklch_ramp(seed: zui_abi.Oklch, is_dark: bool) -> ColorRamp {
    let c0 = default_oklch_step(seed, 0, is_dark).to_linear_rgba();
    let c1 = default_oklch_step(seed, 1, is_dark).to_linear_rgba();
    let c2 = default_oklch_step(seed, 2, is_dark).to_linear_rgba();
    let c3 = default_oklch_step(seed, 3, is_dark).to_linear_rgba();
    let c4 = default_oklch_step(seed, 4, is_dark).to_linear_rgba();
    let c5 = default_oklch_step(seed, 5, is_dark).to_linear_rgba();
    let c6 = default_oklch_step(seed, 6, is_dark).to_linear_rgba();
    let c7 = default_oklch_step(seed, 7, is_dark).to_linear_rgba();
    let c8 = default_oklch_step(seed, 8, is_dark).to_linear_rgba();
    return ColorRamp { shades: [c0, c1, c2, c3, c4, c5, c6, c7, c8] };
}

// Pluggable custom shade generator (§4.2: "默认 OKLCH 色阶，也允许替换色阶生成器").
pub fn generate_oklch_ramp_custom<F: Fn^(zui_abi.Oklch, i32, bool) -> zui_abi.Oklch>(
    seed: zui_abi.Oklch,
    is_dark: bool,
    step_fn: F,
) -> ColorRamp {
    let c0 = step_fn(seed, 0, is_dark).to_linear_rgba();
    let c1 = step_fn(seed, 1, is_dark).to_linear_rgba();
    let c2 = step_fn(seed, 2, is_dark).to_linear_rgba();
    let c3 = step_fn(seed, 3, is_dark).to_linear_rgba();
    let c4 = step_fn(seed, 4, is_dark).to_linear_rgba();
    let c5 = step_fn(seed, 5, is_dark).to_linear_rgba();
    let c6 = step_fn(seed, 6, is_dark).to_linear_rgba();
    let c7 = step_fn(seed, 7, is_dark).to_linear_rgba();
    let c8 = step_fn(seed, 8, is_dark).to_linear_rgba();
    return ColorRamp { shades: [c0, c1, c2, c3, c4, c5, c6, c7, c8] };
}

pub fn linear_rgba_approx_eq(a: zui_abi.LinearRgba, b: zui_abi.LinearRgba, eps: f64) -> bool {
    return zui_abi.f64_abs(f64(a.r) - f64(b.r)) <= eps
        && zui_abi.f64_abs(f64(a.g) - f64(b.g)) <= eps
        && zui_abi.f64_abs(f64(a.b) - f64(b.b)) <= eps
        && zui_abi.f64_abs(f64(a.a) - f64(b.a)) <= eps;
}

pub struct Theme {
    pub id: u64,
    pub rev: u64,
    pub mode: ThemeMode,
    pub high_contrast: zui_abi.HighContrast,
    pub root_font_px: f64,
    pub default_radius: f64,
    pub ink: ColorRamp,
    pub muted: ColorRamp,
    pub line: ColorRamp,
    pub back: ColorRamp,
    pub fore: ColorRamp,
    pub main: ColorRamp,
    pub ok: ColorRamp,
    pub warn: ColorRamp,
    pub err: ColorRamp,
}

impl Theme {
    pub fn dark() -> Theme {
        return Theme {
            id: 1u64,
            rev: 1u64,
            mode: ThemeMode.Dark,
            high_contrast: zui_abi.HighContrast.Standard,
            root_font_px: 16.0,
            default_radius: 6.0,
            ink: generate_oklch_ramp(zui_abi.Oklch.new(0.95, 0.012, 250.0, 1.0), true),
            muted: generate_oklch_ramp(zui_abi.Oklch.new(0.76, 0.015, 255.0, 1.0), true),
            line: generate_oklch_ramp(zui_abi.Oklch.new(0.32, 0.020, 255.0, 1.0), true),
            back: generate_oklch_ramp(zui_abi.Oklch.new(0.16, 0.018, 260.0, 1.0), true),
            fore: generate_oklch_ramp(zui_abi.Oklch.new(0.22, 0.020, 260.0, 1.0), true),
            main: generate_oklch_ramp(zui_abi.Oklch.new(0.53, 0.19, 255.0, 1.0), true),
            ok: generate_oklch_ramp(zui_abi.Oklch.new(0.64, 0.17, 150.0, 1.0), true),
            warn: generate_oklch_ramp(zui_abi.Oklch.new(0.75, 0.16, 80.0, 1.0), true),
            err: generate_oklch_ramp(zui_abi.Oklch.new(0.60, 0.21, 25.0, 1.0), true),
        };
    }

    pub fn light() -> Theme {
        return Theme {
            id: 2u64,
            rev: 1u64,
            mode: ThemeMode.Light,
            high_contrast: zui_abi.HighContrast.Standard,
            root_font_px: 16.0,
            default_radius: 6.0,
            ink: generate_oklch_ramp(zui_abi.Oklch.new(0.20, 0.018, 255.0, 1.0), false),
            muted: generate_oklch_ramp(zui_abi.Oklch.new(0.46, 0.018, 255.0, 1.0), false),
            line: generate_oklch_ramp(zui_abi.Oklch.new(0.84, 0.012, 255.0, 1.0), false),
            back: generate_oklch_ramp(zui_abi.Oklch.new(0.98, 0.005, 255.0, 1.0), false),
            fore: generate_oklch_ramp(zui_abi.Oklch.new(0.93, 0.008, 255.0, 1.0), false),
            main: generate_oklch_ramp(zui_abi.Oklch.new(0.54, 0.20, 255.0, 1.0), false),
            ok: generate_oklch_ramp(zui_abi.Oklch.new(0.55, 0.17, 150.0, 1.0), false),
            warn: generate_oklch_ramp(zui_abi.Oklch.new(0.66, 0.17, 75.0, 1.0), false),
            err: generate_oklch_ramp(zui_abi.Oklch.new(0.55, 0.22, 25.0, 1.0), false),
        };
    }

    pub fn high_contrast_dark() -> Theme {
        return Theme {
            id: 3u64,
            rev: 1u64,
            mode: ThemeMode.Dark,
            high_contrast: zui_abi.HighContrast.Forced,
            root_font_px: 16.0,
            default_radius: 4.0,
            ink: generate_oklch_ramp(zui_abi.Oklch.new(0.99, 0.0, 0.0, 1.0), true),
            muted: generate_oklch_ramp(zui_abi.Oklch.new(0.82, 0.0, 0.0, 1.0), true),
            line: generate_oklch_ramp(zui_abi.Oklch.new(0.88, 0.0, 0.0, 1.0), true),
            back: generate_oklch_ramp(zui_abi.Oklch.new(0.05, 0.0, 0.0, 1.0), true),
            fore: generate_oklch_ramp(zui_abi.Oklch.new(0.12, 0.0, 0.0, 1.0), true),
            main: generate_oklch_ramp(zui_abi.Oklch.new(0.76, 0.22, 245.0, 1.0), true),
            ok: generate_oklch_ramp(zui_abi.Oklch.new(0.78, 0.20, 145.0, 1.0), true),
            warn: generate_oklch_ramp(zui_abi.Oklch.new(0.86, 0.18, 90.0, 1.0), true),
            err: generate_oklch_ramp(zui_abi.Oklch.new(0.72, 0.24, 25.0, 1.0), true),
        };
    }

    pub fn high_contrast_light() -> Theme {
        return Theme {
            id: 4u64,
            rev: 1u64,
            mode: ThemeMode.Light,
            high_contrast: zui_abi.HighContrast.Forced,
            root_font_px: 16.0,
            default_radius: 4.0,
            ink: generate_oklch_ramp(zui_abi.Oklch.new(0.05, 0.0, 0.0, 1.0), false),
            muted: generate_oklch_ramp(zui_abi.Oklch.new(0.42, 0.0, 0.0, 1.0), false),
            line: generate_oklch_ramp(zui_abi.Oklch.new(0.18, 0.0, 0.0, 1.0), false),
            back: generate_oklch_ramp(zui_abi.Oklch.new(0.99, 0.0, 0.0, 1.0), false),
            fore: generate_oklch_ramp(zui_abi.Oklch.new(0.94, 0.0, 0.0, 1.0), false),
            main: generate_oklch_ramp(zui_abi.Oklch.new(0.38, 0.22, 255.0, 1.0), false),
            ok: generate_oklch_ramp(zui_abi.Oklch.new(0.40, 0.18, 150.0, 1.0), false),
            warn: generate_oklch_ramp(zui_abi.Oklch.new(0.45, 0.18, 65.0, 1.0), false),
            err: generate_oklch_ramp(zui_abi.Oklch.new(0.42, 0.23, 25.0, 1.0), false),
        };
    }

    pub fn is_dark(self^) -> bool {
        return theme_mode_is_dark(self.mode);
    }

    // Applies platform HighContrast.Forced policy override while keeping mode/rev/root_font_px.
    pub fn with_high_contrast(self^, hc: zui_abi.HighContrast) -> Theme {
        if !high_contrast_is_forced(hc) {
            return Theme {
                id: self.id,
                rev: self.rev,
                mode: self.mode,
                high_contrast: self.high_contrast,
                root_font_px: self.root_font_px,
                default_radius: self.default_radius,
                ink: self.ink,
                muted: self.muted,
                line: self.line,
                back: self.back,
                fore: self.fore,
                main: self.main,
                ok: self.ok,
                warn: self.warn,
                err: self.err,
            };
        }
        var base = if self.is_dark() { Theme.high_contrast_dark() } else { Theme.high_contrast_light() };
        base.id = self.id;
        base.rev = self.rev;
        base.root_font_px = self.root_font_px;
        return base;
    }

    pub fn ramp_for(self^, slot: ColorSlot, local_tone: ColorSlot) -> ColorRamp {
        let eff = slot match {
            ColorSlot.Tone => {
                local_tone match {
                    ColorSlot.Tone => { ColorSlot.Main }
                    ColorSlot.Transparent => { ColorSlot.Main }
                    _ => { local_tone }
                }
            }
            _ => { slot }
        };
        eff match {
            ColorSlot.Ink => { return self.ink; }
            ColorSlot.Mut => { return self.muted; }
            ColorSlot.Line => { return self.line; }
            ColorSlot.Back => { return self.back; }
            ColorSlot.Fore => { return self.fore; }
            ColorSlot.Main => { return self.main; }
            ColorSlot.Ok => { return self.ok; }
            ColorSlot.Warn => { return self.warn; }
            ColorSlot.Err => { return self.err; }
            ColorSlot.Tone => { return self.main; }
            ColorSlot.Transparent => { return ColorRamp.solid(zui_abi.LinearRgba.transparent()); }
            ColorSlot.Dis => { return ColorRamp.solid(self.disabled_bg_color()); }
        };
        return self.main;
    }

    pub fn resolve_color(self^, slot: ColorSlot, shade: u16, local_tone: ColorSlot) -> zui_abi.LinearRgba {
        slot match {
            ColorSlot.Transparent => { return zui_abi.LinearRgba.transparent(); }
            _ => {}
        };
        let ramp = self.ramp_for(slot, local_tone);
        return ramp.shade(shade);
    }

    pub fn ink_on_back_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.ink.default_shade(), self.back.default_shade());
    }

    pub fn ink_on_fore_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.ink.default_shade(), self.fore.default_shade());
    }

    pub fn muted_on_back_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.muted.default_shade(), self.back.default_shade());
    }

    pub fn muted_on_fore_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.muted.default_shade(), self.fore.default_shade());
    }

    // Pick a perceptually crisp OKLCH-derived foreground (near-white or near-black;
    // pure white/black under Forced HighContrast) maximizing WCAG contrast on `bg`.
    pub fn contrast_fg_for(self^, bg: zui_abi.LinearRgba) -> zui_abi.LinearRgba {
        let forced = high_contrast_is_forced(self.high_contrast);
        let light_fg = if forced {
            zui_abi.Oklch.new(1.0, 0.0, 0.0, 1.0).to_linear_rgba()
        } else {
            zui_abi.Oklch.new(0.992, 0.004, 250.0, 1.0).to_linear_rgba()
        };
        let dark_fg = if forced {
            zui_abi.Oklch.new(0.0, 0.0, 0.0, 1.0).to_linear_rgba()
        } else {
            zui_abi.Oklch.new(0.08, 0.012, 255.0, 1.0).to_linear_rgba()
        };
        let c_light = zui_abi.contrast_ratio(light_fg, bg);
        let c_dark = zui_abi.contrast_ratio(dark_fg, bg);
        return if c_light >= c_dark { light_fg } else { dark_fg };
    }

    // Dedicated high-readability disabled surface, foreground, and border tokens:
    // Guarantees visibly muted disabled appearance WITH >= 4.5:1 fg-vs-bg WCAG contrast
    // in BOTH dark and light (and high-contrast) themes so disabled labels never vanish!
    pub fn disabled_bg_color(self^) -> zui_abi.LinearRgba {
        let forced = high_contrast_is_forced(self.high_contrast);
        if self.is_dark() {
            return if forced {
                zui_abi.Oklch.new(0.14, 0.0, 0.0, 1.0).to_linear_rgba()
            } else {
                zui_abi.Oklch.new(0.24, 0.012, 260.0, 1.0).to_linear_rgba()
            };
        }
        return if forced {
            zui_abi.Oklch.new(0.90, 0.0, 0.0, 1.0).to_linear_rgba()
        } else {
            zui_abi.Oklch.new(0.89, 0.008, 255.0, 1.0).to_linear_rgba()
        };
    }

    pub fn disabled_fg_color(self^) -> zui_abi.LinearRgba {
        let forced = high_contrast_is_forced(self.high_contrast);
        if self.is_dark() {
            return if forced {
                zui_abi.Oklch.new(0.78, 0.0, 0.0, 1.0).to_linear_rgba()
            } else {
                zui_abi.Oklch.new(0.72, 0.012, 255.0, 1.0).to_linear_rgba()
            };
        }
        return if forced {
            zui_abi.Oklch.new(0.30, 0.0, 0.0, 1.0).to_linear_rgba()
        } else {
            zui_abi.Oklch.new(0.42, 0.012, 255.0, 1.0).to_linear_rgba()
        };
    }

    pub fn disabled_border_color(self^) -> zui_abi.LinearRgba {
        let forced = high_contrast_is_forced(self.high_contrast);
        if self.is_dark() {
            return if forced {
                zui_abi.Oklch.new(0.55, 0.0, 0.0, 1.0).to_linear_rgba()
            } else {
                zui_abi.Oklch.new(0.36, 0.014, 255.0, 1.0).to_linear_rgba()
            };
        }
        return if forced {
            zui_abi.Oklch.new(0.45, 0.0, 0.0, 1.0).to_linear_rgba()
        } else {
            zui_abi.Oklch.new(0.75, 0.010, 255.0, 1.0).to_linear_rgba()
        };
    }

    pub fn disabled_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.disabled_fg_color(), self.disabled_bg_color());
    }

    // Pick a muted-yet-readable disabled foreground with >= 3.5:1 contrast on any given `bg`
    // (prevents `dis:bg-mut` + `dis:tx-mut` from ever collapsing to identical/unreadable RGB!).
    pub fn disabled_fg_for(self^, bg: zui_abi.LinearRgba) -> zui_abi.LinearRgba {
        let light_dis = zui_abi.Oklch.new(0.90, 0.006, 255.0, 1.0).to_linear_rgba();
        let dark_dis = zui_abi.Oklch.new(0.22, 0.010, 255.0, 1.0).to_linear_rgba();
        let c_light = zui_abi.contrast_ratio(light_dis, bg);
        let c_dark = zui_abi.contrast_ratio(dark_dis, bg);
        let best_muted = if c_light >= c_dark { light_dis } else { dark_dis };
        let best_ratio = if c_light >= c_dark { c_light } else { c_dark };
        if best_ratio >= 3.5 {
            return best_muted;
        }
        return self.contrast_fg_for(bg);
    }

    // Semantic selection surface & contrasting foreground tokens (selected list rows, selected controls).
    pub fn selected_bg_color(self^) -> zui_abi.LinearRgba {
        return self.main.hover_shade();
    }

    pub fn selected_fg_color(self^) -> zui_abi.LinearRgba {
        return self.contrast_fg_for(self.selected_bg_color());
    }

    pub fn selected_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.selected_fg_color(), self.selected_bg_color());
    }

    // Semantic contrasting foreground token on primary accent (`main.default_shade()`).
    pub fn accent_fg_color(self^) -> zui_abi.LinearRgba {
        return self.contrast_fg_for(self.main.default_shade());
    }

    pub fn accent_contrast(self^) -> f64 {
        return zui_abi.contrast_ratio(self.accent_fg_color(), self.main.default_shade());
    }

    // WCAG 2.x AA contrast check (>= 4.5 for primary ink, muted ink on Back/Fore, selected, accent,
    // and >= 3.0 for disabled fg-vs-bg readability).
    pub fn verify_wcag_aa(self^) -> bool {
        return self.ink_on_back_contrast() >= 4.5
            && self.ink_on_fore_contrast() >= 4.5
            && self.muted_on_back_contrast() >= 4.5
            && self.muted_on_fore_contrast() >= 4.5
            && self.selected_contrast() >= 4.5
            && self.accent_contrast() >= 4.5
            && self.disabled_contrast() >= 3.0;
    }
}

pub struct ThemeEntry {
    pub id: u64,
    pub name: Vec<u8>,
    pub theme: Theme,
}

pub struct ThemeRegistry {
    entries: Vec<ThemeEntry>,
    active_index: i64,
    rev: u64,
    next_id: u64,
    hc_override: zui_abi.HighContrast,
}

impl ThemeRegistry {
    pub fn new() -> ThemeRegistry {
        var entries: Vec<ThemeEntry> = Vec.new();
        var dark = Theme.dark();
        dark.id = 1u64;
        dark.rev = 1u64;
        var light = Theme.light();
        light.id = 2u64;
        light.rev = 1u64;
        entries.push(ThemeEntry { id: 1u64, name: copy_bytes("dark"), theme: dark });
        entries.push(ThemeEntry { id: 2u64, name: copy_bytes("light"), theme: light });
        return ThemeRegistry {
            entries: entries,
            active_index: 0,
            rev: 1u64,
            next_id: 3u64,
            hc_override: zui_abi.HighContrast.Standard,
        };
    }

    pub fn active_rev(self^) -> u64 {
        return self.rev;
    }

    pub fn active_theme(self^) -> Theme {
        let base = self.entries.as_slice()[self.active_index].theme;
        var t = base.with_high_contrast(self.hc_override);
        t.rev = self.rev;
        return t;
    }

    pub fn effective_theme(self^, env_hc: zui_abi.HighContrast) -> Theme {
        let hc = if high_contrast_is_forced(self.hc_override) || high_contrast_is_forced(env_hc) {
            zui_abi.HighContrast.Forced
        } else {
            zui_abi.HighContrast.Standard
        };
        var t = self.entries.as_slice()[self.active_index].theme.with_high_contrast(hc);
        t.rev = self.rev;
        return t;
    }

    pub fn register_theme(self~, name: [u8]^, theme: Theme) -> u64 {
        // Replace existing theme with matching name or append new one.
        let n = self.entries.len();
        var i: i64 = 0;
        while i < n {
            if bytes_eq(self.entries.as_slice()[i].name.as_slice(), name) {
                let existing_id = self.entries.as_slice()[i].id;
                var updated = theme;
                updated.id = existing_id;
                self.rev += 1u64;
                updated.rev = self.rev;
                self.entries.as_mut_slice()[i].theme = updated;
                return existing_id;
            }
            i += 1;
        }
        let id = self.next_id;
        self.next_id += 1u64;
        var t = theme;
        t.id = id;
        t.rev = self.rev;
        self.entries.push(ThemeEntry { id: id, name: copy_bytes(name), theme: t });
        return id;
    }

    pub fn set_active_by_id(self~, id: u64) -> bool {
        let n = self.entries.len();
        var i: i64 = 0;
        while i < n {
            if self.entries.as_slice()[i].id == id {
                if self.active_index != i {
                    self.active_index = i;
                    self.rev += 1u64;
                    self.entries.as_mut_slice()[i].theme.rev = self.rev;
                }
                return true;
            }
            i += 1;
        }
        return false;
    }

    pub fn set_active_by_name(self~, name: [u8]^) -> bool {
        let n = self.entries.len();
        var i: i64 = 0;
        while i < n {
            if bytes_eq(self.entries.as_slice()[i].name.as_slice(), name) {
                if self.active_index != i {
                    self.active_index = i;
                    self.rev += 1u64;
                    self.entries.as_mut_slice()[i].theme.rev = self.rev;
                }
                return true;
            }
            i += 1;
        }
        return false;
    }

    pub fn set_high_contrast(self~, hc: zui_abi.HighContrast) {
        if high_contrast_is_forced(self.hc_override) != high_contrast_is_forced(hc) {
            self.hc_override = hc;
            self.rev += 1u64;
        }
    }
}

// ============================================================================
// PART 2: ZSS Lexer, Parser, Rule Table, Recipes (`gp`), Override Precedence
// (v0.6.2 §4.1–§4.2, §4.4)
// ============================================================================

pub fn cond_none() -> u8 { return 0u8; }
pub fn cond_hov() -> u8 { return 1u8; }
pub fn cond_act() -> u8 { return 2u8; }
pub fn cond_foc() -> u8 { return 4u8; }
pub fn cond_dis() -> u8 { return 8u8; }
pub fn cond_dk() -> u8 { return 16u8; }
pub fn cond_hc() -> u8 { return 32u8; }

pub enum InvalidationScope {
    None,
    PaintOnly,
    Layout,
    Full,
}

pub fn invalidation_rank(s: InvalidationScope) -> u8 {
    s match {
        InvalidationScope.None => { return 0u8; }
        InvalidationScope.PaintOnly => { return 1u8; }
        InvalidationScope.Layout => { return 2u8; }
        InvalidationScope.Full => { return 3u8; }
    };
    return 0u8;
}

pub fn combine_invalidation(a: InvalidationScope, b: InvalidationScope) -> InvalidationScope {
    let ra = invalidation_rank(a);
    let rb = invalidation_rank(b);
    if ra == 3u8 || rb == 3u8 { return InvalidationScope.Full; }
    if (ra == 1u8 && rb == 2u8) || (ra == 2u8 && rb == 1u8) { return InvalidationScope.Full; }
    if ra >= rb { return a; }
    return b;
}

pub fn invalidation_requires_layout(s: InvalidationScope) -> bool {
    return invalidation_rank(s) >= 2u8;
}

pub enum SizeMode {
    Auto,
    Fixed,
    Full,
}

pub fn size_mode_id(m: SizeMode) -> u16 {
    m match {
        SizeMode.Auto => { return 0u16; }
        SizeMode.Fixed => { return 1u16; }
        SizeMode.Full => { return 2u16; }
    };
    return 0u16;
}

pub fn size_mode_from_u16(v: u16) -> SizeMode {
    if v == 1u16 { return SizeMode.Fixed; }
    if v == 2u16 { return SizeMode.Full; }
    return SizeMode.Auto;
}

pub enum FlexDirection {
    Row,
    Col,
}

pub fn flex_direction_id(d: FlexDirection) -> u16 {
    d match {
        FlexDirection.Row => { return 0u16; }
        FlexDirection.Col => { return 1u16; }
    };
    return 0u16;
}

pub fn flex_direction_from_u16(v: u16) -> FlexDirection {
    if v == 1u16 { return FlexDirection.Col; }
    return FlexDirection.Row;
}

pub enum AlignItems {
    Start,
    Center,
    End,
    Stretch,
}

pub fn align_items_id(a: AlignItems) -> u16 {
    a match {
        AlignItems.Start => { return 0u16; }
        AlignItems.Center => { return 1u16; }
        AlignItems.End => { return 2u16; }
        AlignItems.Stretch => { return 3u16; }
    };
    return 0u16;
}

pub fn align_items_from_u16(v: u16) -> AlignItems {
    if v == 1u16 { return AlignItems.Center; }
    if v == 2u16 { return AlignItems.End; }
    if v == 3u16 { return AlignItems.Stretch; }
    return AlignItems.Start;
}

pub enum JustifyContent {
    Start,
    Center,
    End,
    Between,
}

pub fn justify_content_id(j: JustifyContent) -> u16 {
    j match {
        JustifyContent.Start => { return 0u16; }
        JustifyContent.Center => { return 1u16; }
        JustifyContent.End => { return 2u16; }
        JustifyContent.Between => { return 3u16; }
    };
    return 0u16;
}

pub fn justify_content_from_u16(v: u16) -> JustifyContent {
    if v == 1u16 { return JustifyContent.Center; }
    if v == 2u16 { return JustifyContent.End; }
    if v == 3u16 { return JustifyContent.Between; }
    return JustifyContent.Start;
}

pub enum OverflowMode {
    Visible,
    Clip,
    Scroll,
}

pub fn overflow_mode_id(o: OverflowMode) -> u16 {
    o match {
        OverflowMode.Visible => { return 0u16; }
        OverflowMode.Clip => { return 1u16; }
        OverflowMode.Scroll => { return 2u16; }
    };
    return 0u16;
}

pub fn overflow_mode_from_u16(v: u16) -> OverflowMode {
    if v == 1u16 { return OverflowMode.Clip; }
    if v == 2u16 { return OverflowMode.Scroll; }
    return OverflowMode.Visible;
}

pub enum StyleProp {
    PadTop,
    PadRight,
    PadBottom,
    PadLeft,
    Gap,
    Width,
    Height,
    MinWidth,
    MaxWidth,
    MinHeight,
    MaxHeight,
    FlexGrow,
    FlexShrink,
    Direction,
    AlignItems,
    JustifyContent,
    OverflowX,
    OverflowY,
    Truncate,
    BgColor,
    TextColor,
    BorderColor,
    BorderWidth,
    Radius,
    Opacity,
    FontSize,
    LineHeight,
    FontWeight,
    Tone,
}

pub fn style_prop_id(p: StyleProp) -> u16 {
    p match {
        StyleProp.PadTop => { return 0u16; }
        StyleProp.PadRight => { return 1u16; }
        StyleProp.PadBottom => { return 2u16; }
        StyleProp.PadLeft => { return 3u16; }
        StyleProp.Gap => { return 4u16; }
        StyleProp.Width => { return 5u16; }
        StyleProp.Height => { return 6u16; }
        StyleProp.MinWidth => { return 7u16; }
        StyleProp.MaxWidth => { return 8u16; }
        StyleProp.MinHeight => { return 9u16; }
        StyleProp.MaxHeight => { return 10u16; }
        StyleProp.FlexGrow => { return 11u16; }
        StyleProp.FlexShrink => { return 12u16; }
        StyleProp.Direction => { return 13u16; }
        StyleProp.AlignItems => { return 14u16; }
        StyleProp.JustifyContent => { return 15u16; }
        StyleProp.OverflowX => { return 16u16; }
        StyleProp.OverflowY => { return 17u16; }
        StyleProp.Truncate => { return 18u16; }
        StyleProp.BgColor => { return 19u16; }
        StyleProp.TextColor => { return 20u16; }
        StyleProp.BorderColor => { return 21u16; }
        StyleProp.BorderWidth => { return 22u16; }
        StyleProp.Radius => { return 23u16; }
        StyleProp.Opacity => { return 24u16; }
        StyleProp.FontSize => { return 25u16; }
        StyleProp.LineHeight => { return 26u16; }
        StyleProp.FontWeight => { return 27u16; }
        StyleProp.Tone => { return 28u16; }
    };
    return 0u16;
}

pub fn prop_invalidation(p: StyleProp) -> InvalidationScope {
    p match {
        StyleProp.BgColor => { return InvalidationScope.PaintOnly; }
        StyleProp.TextColor => { return InvalidationScope.PaintOnly; }
        StyleProp.BorderColor => { return InvalidationScope.PaintOnly; }
        StyleProp.Radius => { return InvalidationScope.PaintOnly; }
        StyleProp.Opacity => { return InvalidationScope.PaintOnly; }
        StyleProp.Tone => { return InvalidationScope.PaintOnly; }
        _ => { return InvalidationScope.Layout; }
    };
    return InvalidationScope.Layout;
}

pub enum DeclOrigin {
    Recipe,
    Caller,
}

pub struct StyleDecl {
    pub prop: StyleProp,
    pub cond_mask: u8,
    pub origin: DeclOrigin,
    pub order: u32,
    pub num_val: f64,
    pub enum_val: u16,
    pub color_slot: ColorSlot,
    pub color_shade: u16,
    pub has_direct_color: bool,
    pub direct_color: zui_abi.LinearRgba,
    pub source_start: i64,
    pub source_end: i64,
}

impl StyleDecl {
    pub fn numeric(prop: StyleProp, cond_mask: u8, origin: DeclOrigin, order: u32, val: f64, start: i64, end: i64) -> StyleDecl {
        return StyleDecl {
            prop: prop,
            cond_mask: cond_mask,
            origin: origin,
            order: order,
            num_val: val,
            enum_val: 0u16,
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
            source_start: start,
            source_end: end,
        };
    }

    pub fn size_decl(prop: StyleProp, cond_mask: u8, origin: DeclOrigin, order: u32, mode: SizeMode, val: f64, start: i64, end: i64) -> StyleDecl {
        return StyleDecl {
            prop: prop,
            cond_mask: cond_mask,
            origin: origin,
            order: order,
            num_val: val,
            enum_val: size_mode_id(mode),
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
            source_start: start,
            source_end: end,
        };
    }

    pub fn enum_decl(prop: StyleProp, cond_mask: u8, origin: DeclOrigin, order: u32, eval: u16, start: i64, end: i64) -> StyleDecl {
        return StyleDecl {
            prop: prop,
            cond_mask: cond_mask,
            origin: origin,
            order: order,
            num_val: 0.0,
            enum_val: eval,
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
            source_start: start,
            source_end: end,
        };
    }

    pub fn color_decl(prop: StyleProp, cond_mask: u8, origin: DeclOrigin, order: u32, slot: ColorSlot, shade: u16, start: i64, end: i64) -> StyleDecl {
        return StyleDecl {
            prop: prop,
            cond_mask: cond_mask,
            origin: origin,
            order: order,
            num_val: 0.0,
            enum_val: 0u16,
            color_slot: slot,
            color_shade: shade,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
            source_start: start,
            source_end: end,
        };
    }
}

pub struct StylePack {
    pub rules_version: u64,
    pub decls: Vec<StyleDecl>,
    pub depends_on_hover: bool,
    pub depends_on_active: bool,
    pub depends_on_focus: bool,
    pub depends_on_disabled: bool,
    pub depends_on_dark: bool,
    pub depends_on_hc: bool,
    pub depends_on_root_font: bool,
    pub depends_on_theme: bool,
    pub unknown_token_count: i64,
}

impl StylePack {
    pub fn empty(rules_version: u64) -> StylePack {
        return StylePack {
            rules_version: rules_version,
            decls: Vec.new(),
            depends_on_hover: false,
            depends_on_active: false,
            depends_on_focus: false,
            depends_on_disabled: false,
            depends_on_dark: false,
            depends_on_hc: false,
            depends_on_root_font: false,
            depends_on_theme: false,
            unknown_token_count: 0,
        };
    }
}

pub struct StyleState {
    pub hovered: bool,
    pub active: bool,
    pub focused: bool,
    pub disabled: bool,
    pub dark: bool,
    pub high_contrast: bool,
}

impl StyleState {
    pub fn normal(dark: bool, high_contrast: bool) -> StyleState {
        return StyleState {
            hovered: false,
            active: false,
            focused: false,
            disabled: false,
            dark: dark,
            high_contrast: high_contrast,
        };
    }

    pub fn from_env(theme: Theme^, env: zui_abi.LayoutEnv^) -> StyleState {
        let hc = high_contrast_is_forced(theme.high_contrast) || high_contrast_is_forced(env.high_contrast);
        return StyleState {
            hovered: false,
            active: false,
            focused: false,
            disabled: false,
            dark: theme.is_dark(),
            high_contrast: hc,
        };
    }
}

pub enum DynamicVariant {
    Normal,
    Disabled,
}

pub struct DynamicOverride {
    pub prop: StyleProp,
    pub variant: DynamicVariant,
    pub active: bool,
    pub num_val: f64,
    pub enum_val: u16,
    pub color_slot: ColorSlot,
    pub color_shade: u16,
    pub has_direct_color: bool,
    pub direct_color: zui_abi.LinearRgba,
}

pub struct DynamicOverrides {
    pub items: Vec<DynamicOverride>,
}

fn variant_eq(a: DynamicVariant, b: DynamicVariant) -> bool {
    a match {
        DynamicVariant.Normal => {
            b match {
                DynamicVariant.Normal => { return true; }
                DynamicVariant.Disabled => { return false; }
            };
        }
        DynamicVariant.Disabled => {
            b match {
                DynamicVariant.Disabled => { return true; }
                DynamicVariant.Normal => { return false; }
            };
        }
    };
    return false;
}

impl DynamicOverrides {
    pub fn new() -> DynamicOverrides {
        return DynamicOverrides { items: Vec.new() };
    }

    fn upsert(self~, item: DynamicOverride) {
        let target_prop = style_prop_id(item.prop);
        let n = self.items.len();
        var i: i64 = 0;
        while i < n {
            let cur = self.items.as_slice()[i];
            if style_prop_id(cur.prop) == target_prop && variant_eq(cur.variant, item.variant) {
                self.items.as_mut_slice()[i] = item;
                return;
            }
            i += 1;
        }
        self.items.push(item);
    }

    pub fn set_color(self~, prop: StyleProp, c: zui_abi.LinearRgba, variant: DynamicVariant) {
        self.upsert(DynamicOverride {
            prop: prop,
            variant: variant,
            active: true,
            num_val: 0.0,
            enum_val: 0u16,
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: true,
            direct_color: c,
        });
    }

    pub fn set_slot_color(self~, prop: StyleProp, slot: ColorSlot, shade: u16, variant: DynamicVariant) {
        self.upsert(DynamicOverride {
            prop: prop,
            variant: variant,
            active: true,
            num_val: 0.0,
            enum_val: 0u16,
            color_slot: slot,
            color_shade: shade,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
        });
    }

    pub fn set_number(self~, prop: StyleProp, val: f64, variant: DynamicVariant) {
        self.upsert(DynamicOverride {
            prop: prop,
            variant: variant,
            active: true,
            num_val: val,
            enum_val: 0u16,
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
        });
    }

    pub fn set_size(self~, prop: StyleProp, mode: SizeMode, val: f64, variant: DynamicVariant) {
        self.upsert(DynamicOverride {
            prop: prop,
            variant: variant,
            active: true,
            num_val: val,
            enum_val: size_mode_id(mode),
            color_slot: ColorSlot.Transparent,
            color_shade: 500u16,
            has_direct_color: false,
            direct_color: zui_abi.LinearRgba.transparent(),
        });
    }

    // §4.2 Rule 3: `clear` removes the binding and causes re-evaluation from recipe & state.
    pub fn clear(self~, prop: StyleProp) {
        self.clear_variant(prop, DynamicVariant.Normal);
    }

    pub fn clear_variant(self~, prop: StyleProp, variant: DynamicVariant) {
        let target_prop = style_prop_id(prop);
        let n = self.items.len();
        var i: i64 = 0;
        while i < n {
            let cur = self.items.as_slice()[i];
            if style_prop_id(cur.prop) == target_prop && variant_eq(cur.variant, variant) {
                self.items.as_mut_slice()[i].active = false;
            }
            i += 1;
        }
    }

    pub fn clear_all(self~) {
        self.items.truncate(0);
    }
}

// Typed continuous style parameters (W1): drives continuous drag/resize/color/opacity updates
// through plain typed numeric fields with ZERO ZSS string concatenation and ZERO ZSS re-parsing.
// All fields apply at `DynamicVariant.Normal` precedence so explicit ZSS `dis:` declarations
// ALWAYS win when `state.disabled == true`.
pub struct DynamicStyleParams {
    pub has_width: bool,
    pub width: f64,
    pub has_height: bool,
    pub height: f64,
    pub has_bg_override: bool,
    pub bg_override: zui_abi.LinearRgba,
    pub has_fg_override: bool,
    pub fg_override: zui_abi.LinearRgba,
    pub has_border_override: bool,
    pub border_override: zui_abi.LinearRgba,
    pub has_opacity: bool,
    pub opacity: f32,
}

impl DynamicStyleParams {
    pub fn none() -> DynamicStyleParams {
        return DynamicStyleParams {
            has_width: false,
            width: 0.0,
            has_height: false,
            height: 0.0,
            has_bg_override: false,
            bg_override: zui_abi.LinearRgba.transparent(),
            has_fg_override: false,
            fg_override: zui_abi.LinearRgba.transparent(),
            has_border_override: false,
            border_override: zui_abi.LinearRgba.transparent(),
            has_opacity: false,
            opacity: 1.0f32,
        };
    }

    pub fn with_size(width: f64, height: f64) -> DynamicStyleParams {
        var p = DynamicStyleParams.none();
        p.has_width = true;
        p.width = width;
        p.has_height = true;
        p.height = height;
        return p;
    }

    pub fn is_empty(self^) -> bool {
        return !self.has_width
            && !self.has_height
            && !self.has_bg_override
            && !self.has_fg_override
            && !self.has_border_override
            && !self.has_opacity;
    }

    pub fn eq(self^, other: DynamicStyleParams) -> bool {
        if self.has_width != other.has_width { return false; }
        if self.has_width && zui_abi.f64_abs(self.width - other.width) > 1.0e-6 { return false; }
        if self.has_height != other.has_height { return false; }
        if self.has_height && zui_abi.f64_abs(self.height - other.height) > 1.0e-6 { return false; }
        if self.has_bg_override != other.has_bg_override { return false; }
        if self.has_bg_override && !linear_rgba_approx_eq(self.bg_override, other.bg_override, 0.00001) { return false; }
        if self.has_fg_override != other.has_fg_override { return false; }
        if self.has_fg_override && !linear_rgba_approx_eq(self.fg_override, other.fg_override, 0.00001) { return false; }
        if self.has_border_override != other.has_border_override { return false; }
        if self.has_border_override && !linear_rgba_approx_eq(self.border_override, other.border_override, 0.00001) { return false; }
        if self.has_opacity != other.has_opacity { return false; }
        if self.has_opacity && zui_abi.f64_abs(f64(self.opacity) - f64(other.opacity)) > 1.0e-5 { return false; }
        return true;
    }

    pub fn to_overrides_for_root_font(self^, root_font_px: f64) -> DynamicOverrides {
        var ov = DynamicOverrides.new();
        let rem = if root_font_px > 0.0 { root_font_px / 16.0 } else { 1.0 };
        if self.has_width {
            ov.set_size(StyleProp.Width, SizeMode.Fixed, self.width / rem, DynamicVariant.Normal);
        }
        if self.has_height {
            ov.set_size(StyleProp.Height, SizeMode.Fixed, self.height / rem, DynamicVariant.Normal);
        }
        if self.has_bg_override {
            ov.set_color(StyleProp.BgColor, self.bg_override, DynamicVariant.Normal);
        }
        if self.has_fg_override {
            ov.set_color(StyleProp.TextColor, self.fg_override, DynamicVariant.Normal);
        }
        if self.has_border_override {
            ov.set_color(StyleProp.BorderColor, self.border_override, DynamicVariant.Normal);
        }
        if self.has_opacity {
            ov.set_number(StyleProp.Opacity, zui_abi.f64_clamp(f64(self.opacity), 0.0, 1.0), DynamicVariant.Normal);
        }
        return ov;
    }

    pub fn to_overrides(self^) -> DynamicOverrides {
        return self.to_overrides_for_root_font(16.0);
    }
}

pub struct ResolvedStyle {
    pub padding: zui_abi.EdgeInsetsF,
    pub gap: f64,
    pub width_mode: SizeMode,
    pub width: f64,
    pub height_mode: SizeMode,
    pub height: f64,
    pub has_min_w: bool,
    pub min_w: f64,
    pub has_max_w: bool,
    pub max_w: f64,
    pub has_min_h: bool,
    pub min_h: f64,
    pub has_max_h: bool,
    pub max_h: f64,
    pub flex_grow: f64,
    pub flex_shrink: f64,
    pub direction: FlexDirection,
    pub align_items: AlignItems,
    pub justify_content: JustifyContent,
    pub overflow_x: OverflowMode,
    pub overflow_y: OverflowMode,
    pub truncate: bool,
    pub bg_color: zui_abi.LinearRgba,
    pub text_color: zui_abi.LinearRgba,
    pub has_bg_color: bool,
    pub has_text_color: bool,
    pub border_color: zui_abi.LinearRgba,
    pub border_width: f64,
    pub radius: zui_abi.CornerRadiiF,
    pub opacity: f64,
    pub font_size: f64,
    pub line_height: f64,
    pub font_weight: u16,
    pub resolved_tone: ColorSlot,
}

impl ResolvedStyle {
    pub fn defaults(theme: Theme^, root_font_px: f64) -> ResolvedStyle {
        let rem = if root_font_px > 0.0 { root_font_px / 16.0 } else { 1.0 };
        return ResolvedStyle {
            padding: zui_abi.EdgeInsetsF.zero(),
            gap: 0.0,
            width_mode: SizeMode.Auto,
            width: 0.0,
            height_mode: SizeMode.Auto,
            height: 0.0,
            has_min_w: false,
            min_w: 0.0,
            has_max_w: false,
            max_w: 0.0,
            has_min_h: false,
            min_h: 0.0,
            has_max_h: false,
            max_h: 0.0,
            flex_grow: 0.0,
            flex_shrink: 1.0,
            direction: FlexDirection.Col,
            align_items: AlignItems.Stretch,
            justify_content: JustifyContent.Start,
            overflow_x: OverflowMode.Visible,
            overflow_y: OverflowMode.Visible,
            truncate: false,
            bg_color: zui_abi.LinearRgba.transparent(),
            text_color: theme.ink.default_shade(),
            has_bg_color: false,
            has_text_color: false,
            border_color: zui_abi.LinearRgba.transparent(),
            border_width: 0.0,
            radius: zui_abi.CornerRadiiF.zero(),
            opacity: 1.0,
            font_size: 14.0 * rem,
            line_height: 20.0 * rem,
            font_weight: 400u16,
            resolved_tone: ColorSlot.Main,
        };
    }

    pub fn to_text_style(self^) -> zui_abi.TextStyle {
        let wrap = if self.truncate { zui_abi.TextWrap.NoWrap } else { zui_abi.TextWrap.WordWrap };
        return zui_abi.TextStyle {
            font_size: self.font_size,
            line_height: self.line_height,
            weight: self.font_weight,
            italic: false,
            align: zui_abi.TextAlign.Start,
            wrap: wrap,
            color: self.text_color,
            font_family: zui_abi.FontFamily.Ui,
        };
    }
}

// Classify minimal invalidation between two ResolvedStyle snapshots (§4.4).
pub fn diff_resolved_style(prev: ResolvedStyle^, next: ResolvedStyle^) -> InvalidationScope {
    var layout_changed = false;
    if prev.padding.top != next.padding.top
        || prev.padding.right != next.padding.right
        || prev.padding.bottom != next.padding.bottom
        || prev.padding.left != next.padding.left
        || prev.gap != next.gap
        || size_mode_id(prev.width_mode) != size_mode_id(next.width_mode)
        || prev.width != next.width
        || size_mode_id(prev.height_mode) != size_mode_id(next.height_mode)
        || prev.height != next.height
        || prev.has_min_w != next.has_min_w || (prev.has_min_w && prev.min_w != next.min_w)
        || prev.has_max_w != next.has_max_w || (prev.has_max_w && prev.max_w != next.max_w)
        || prev.has_min_h != next.has_min_h || (prev.has_min_h && prev.min_h != next.min_h)
        || prev.has_max_h != next.has_max_h || (prev.has_max_h && prev.max_h != next.max_h)
        || prev.flex_grow != next.flex_grow
        || prev.flex_shrink != next.flex_shrink
        || flex_direction_id(prev.direction) != flex_direction_id(next.direction)
        || align_items_id(prev.align_items) != align_items_id(next.align_items)
        || justify_content_id(prev.justify_content) != justify_content_id(next.justify_content)
        || overflow_mode_id(prev.overflow_x) != overflow_mode_id(next.overflow_x)
        || overflow_mode_id(prev.overflow_y) != overflow_mode_id(next.overflow_y)
        || prev.truncate != next.truncate
        || prev.border_width != next.border_width
        || prev.font_size != next.font_size
        || prev.line_height != next.line_height
        || prev.font_weight != next.font_weight
    {
        layout_changed = true;
    }

    var paint_changed = false;
    if prev.has_bg_color != next.has_bg_color
        || prev.has_text_color != next.has_text_color
        || !linear_rgba_approx_eq(prev.bg_color, next.bg_color, 0.00001)
        || !linear_rgba_approx_eq(prev.text_color, next.text_color, 0.00001)
        || !linear_rgba_approx_eq(prev.border_color, next.border_color, 0.00001)
        || prev.radius.tl != next.radius.tl
        || prev.radius.tr != next.radius.tr
        || prev.radius.br != next.radius.br
        || prev.radius.bl != next.radius.bl
        || prev.opacity != next.opacity
    {
        paint_changed = true;
    }

    if layout_changed && paint_changed { return InvalidationScope.Full; }
    if layout_changed { return InvalidationScope.Layout; }
    if paint_changed { return InvalidationScope.PaintOnly; }
    return InvalidationScope.None;
}

// --- ZSS Atomic Token Parser ---

fn parse_color_slot_name(s: [u8]^) -> Option<ColorSlot> {
    if bytes_eq(s, "ink") { return Option.Some(ColorSlot.Ink); }
    if bytes_eq(s, "mut") { return Option.Some(ColorSlot.Mut); }
    if bytes_eq(s, "line") { return Option.Some(ColorSlot.Line); }
    if bytes_eq(s, "back") { return Option.Some(ColorSlot.Back); }
    if bytes_eq(s, "fore") { return Option.Some(ColorSlot.Fore); }
    if bytes_eq(s, "main") { return Option.Some(ColorSlot.Main); }
    if bytes_eq(s, "ok") { return Option.Some(ColorSlot.Ok); }
    if bytes_eq(s, "warn") { return Option.Some(ColorSlot.Warn); }
    if bytes_eq(s, "err") { return Option.Some(ColorSlot.Err); }
    if bytes_eq(s, "tone") { return Option.Some(ColorSlot.Tone); }
    if bytes_eq(s, "none") { return Option.Some(ColorSlot.Transparent); }
    if bytes_eq(s, "dis") { return Option.Some(ColorSlot.Dis); }
    return Option.None();
}

struct ParsedColorSpec {
    slot: ColorSlot,
    shade: u16,
}

fn parse_color_slot_and_shade(s: [u8]^) -> Option<ParsedColorSpec> {
    // Format: `<slot>` or `<slot>-<shade>` where shade is 100..900.
    var dash_pos: i64 = -1;
    var i: i64 = 0;
    while i < s.len() {
        if s[i] == 45u8 {
            dash_pos = i;
            break;
        }
        i += 1;
    }
    if dash_pos < 0 {
        parse_color_slot_name(s) match {
            Option.Some(slot) => { return Option.Some(ParsedColorSpec { slot: slot, shade: 500u16 }); }
            Option.None() => { return Option.None(); }
        };
    }
    let slot_part = s[0..dash_pos]^;
    let shade_part = s[(dash_pos + 1)..s.len()]^;
    var parsed_slot = ColorSlot.Main;
    parse_color_slot_name(slot_part) match {
        Option.Some(sl) => { parsed_slot = sl; }
        Option.None() => { return Option.None(); }
    };
    var shade_val: u64 = 500u64;
    parse_u64_digits(shade_part) match {
        Option.Some(v) => { shade_val = v; }
        Option.None() => { return Option.None(); }
    };
    if shade_val < 100u64 || shade_val > 900u64 {
        return Option.None();
    }
    return Option.Some(ParsedColorSpec { slot: parsed_slot, shade: u16(shade_val) });
}

// Parse a single unprefixed built-in ZSS utility token and append expanded atomic StyleDecls.
// Returns true if recognized, false if unknown.
fn parse_builtin_atom(
    atom: [u8]^,
    cond_mask: u8,
    origin: DeclOrigin,
    next_order: u32~,
    start: i64,
    end: i64,
    out: Vec<StyleDecl>~,
) -> bool {
    // Layout direction & alignment & overflow keywords
    if bytes_eq(atom, "row") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.Direction, cond_mask, origin, ord, flex_direction_id(FlexDirection.Row), start, end));
        return true;
    }
    if bytes_eq(atom, "col") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.Direction, cond_mask, origin, ord, flex_direction_id(FlexDirection.Col), start, end));
        return true;
    }
    if bytes_eq(atom, "items-start") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.AlignItems, cond_mask, origin, ord, align_items_id(AlignItems.Start), start, end));
        return true;
    }
    if bytes_eq(atom, "items-center") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.AlignItems, cond_mask, origin, ord, align_items_id(AlignItems.Center), start, end));
        return true;
    }
    if bytes_eq(atom, "items-end") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.AlignItems, cond_mask, origin, ord, align_items_id(AlignItems.End), start, end));
        return true;
    }
    if bytes_eq(atom, "items-stretch") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.AlignItems, cond_mask, origin, ord, align_items_id(AlignItems.Stretch), start, end));
        return true;
    }
    if bytes_eq(atom, "justify-start") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.JustifyContent, cond_mask, origin, ord, justify_content_id(JustifyContent.Start), start, end));
        return true;
    }
    if bytes_eq(atom, "justify-center") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.JustifyContent, cond_mask, origin, ord, justify_content_id(JustifyContent.Center), start, end));
        return true;
    }
    if bytes_eq(atom, "justify-end") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.JustifyContent, cond_mask, origin, ord, justify_content_id(JustifyContent.End), start, end));
        return true;
    }
    if bytes_eq(atom, "justify-between") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.JustifyContent, cond_mask, origin, ord, justify_content_id(JustifyContent.Between), start, end));
        return true;
    }
    if bytes_eq(atom, "clip") {
        let o1 = next_order.*; next_order.* += 1u32;
        let o2 = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.OverflowX, cond_mask, origin, o1, overflow_mode_id(OverflowMode.Clip), start, end));
        out.push(StyleDecl.enum_decl(StyleProp.OverflowY, cond_mask, origin, o2, overflow_mode_id(OverflowMode.Clip), start, end));
        return true;
    }
    if bytes_eq(atom, "scroll-x") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.OverflowX, cond_mask, origin, ord, overflow_mode_id(OverflowMode.Scroll), start, end));
        return true;
    }
    if bytes_eq(atom, "scroll-y") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.OverflowY, cond_mask, origin, ord, overflow_mode_id(OverflowMode.Scroll), start, end));
        return true;
    }
    if bytes_eq(atom, "trunc") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.Truncate, cond_mask, origin, ord, 1u16, start, end));
        return true;
    }
    if bytes_eq(atom, "w-full") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.size_decl(StyleProp.Width, cond_mask, origin, ord, SizeMode.Full, 0.0, start, end));
        return true;
    }
    if bytes_eq(atom, "h-full") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.size_decl(StyleProp.Height, cond_mask, origin, ord, SizeMode.Full, 0.0, start, end));
        return true;
    }
    if bytes_eq(atom, "w-auto") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.size_decl(StyleProp.Width, cond_mask, origin, ord, SizeMode.Auto, 0.0, start, end));
        return true;
    }
    if bytes_eq(atom, "h-auto") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.size_decl(StyleProp.Height, cond_mask, origin, ord, SizeMode.Auto, 0.0, start, end));
        return true;
    }
    if bytes_eq(atom, "bold") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.FontWeight, cond_mask, origin, ord, 700u16, start, end));
        return true;
    }
    if bytes_eq(atom, "semibold") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.FontWeight, cond_mask, origin, ord, 600u16, start, end));
        return true;
    }
    if bytes_eq(atom, "normal") {
        let ord = next_order.*; next_order.* += 1u32;
        out.push(StyleDecl.enum_decl(StyleProp.FontWeight, cond_mask, origin, ord, 400u16, start, end));
        return true;
    }

    // Parameterized spacing (shorthands expand to atomic PadTop/Right/Bottom/Left per §4.2)
    if bytes_starts_with(atom, "p-") {
        parse_u64_digits(atom[2..atom.len()]^) match {
            Option.Some(v) => {
                let fv = f64(v);
                let o1 = next_order.*; next_order.* += 1u32;
                let o2 = next_order.*; next_order.* += 1u32;
                let o3 = next_order.*; next_order.* += 1u32;
                let o4 = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadTop, cond_mask, origin, o1, fv, start, end));
                out.push(StyleDecl.numeric(StyleProp.PadRight, cond_mask, origin, o2, fv, start, end));
                out.push(StyleDecl.numeric(StyleProp.PadBottom, cond_mask, origin, o3, fv, start, end));
                out.push(StyleDecl.numeric(StyleProp.PadLeft, cond_mask, origin, o4, fv, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "px-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let fv = f64(v);
                let o1 = next_order.*; next_order.* += 1u32;
                let o2 = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadLeft, cond_mask, origin, o1, fv, start, end));
                out.push(StyleDecl.numeric(StyleProp.PadRight, cond_mask, origin, o2, fv, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "py-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let fv = f64(v);
                let o1 = next_order.*; next_order.* += 1u32;
                let o2 = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadTop, cond_mask, origin, o1, fv, start, end));
                out.push(StyleDecl.numeric(StyleProp.PadBottom, cond_mask, origin, o2, fv, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "pt-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadTop, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "pr-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadRight, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "pb-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadBottom, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "pl-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.PadLeft, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "gap-") {
        parse_u64_digits(atom[4..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.Gap, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }

    // Parameterized sizing
    if bytes_starts_with(atom, "w-") {
        parse_u64_digits(atom[2..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.size_decl(StyleProp.Width, cond_mask, origin, ord, SizeMode.Fixed, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "h-") {
        parse_u64_digits(atom[2..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.size_decl(StyleProp.Height, cond_mask, origin, ord, SizeMode.Fixed, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "min-w-") {
        parse_u64_digits(atom[6..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.MinWidth, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "max-w-") {
        parse_u64_digits(atom[6..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.MaxWidth, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "min-h-") {
        parse_u64_digits(atom[6..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.MinHeight, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "max-h-") {
        parse_u64_digits(atom[6..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.MaxHeight, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "flex-") {
        parse_u64_digits(atom[5..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.FlexGrow, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "shrink-") {
        parse_u64_digits(atom[7..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.FlexShrink, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }

    // Visual tokens: bg-, tx-, bd-, bw-, r-, op-, fs-, lh-, tone-
    if bytes_starts_with(atom, "bg-") {
        parse_color_slot_and_shade(atom[3..atom.len()]^) match {
            Option.Some(cs) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.color_decl(StyleProp.BgColor, cond_mask, origin, ord, cs.slot, cs.shade, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "tx-") {
        parse_color_slot_and_shade(atom[3..atom.len()]^) match {
            Option.Some(cs) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.color_decl(StyleProp.TextColor, cond_mask, origin, ord, cs.slot, cs.shade, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "bd-") {
        parse_color_slot_and_shade(atom[3..atom.len()]^) match {
            Option.Some(cs) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.color_decl(StyleProp.BorderColor, cond_mask, origin, ord, cs.slot, cs.shade, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "bw-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.BorderWidth, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "r-") {
        parse_u64_digits(atom[2..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.Radius, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "op-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                if v > 100u64 { return false; }
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.Opacity, cond_mask, origin, ord, f64(v) / 100.0, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "fs-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.FontSize, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "lh-") {
        parse_u64_digits(atom[3..atom.len()]^) match {
            Option.Some(v) => {
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.numeric(StyleProp.LineHeight, cond_mask, origin, ord, f64(v), start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }
    if bytes_starts_with(atom, "tone-") {
        parse_color_slot_name(atom[5..atom.len()]^) match {
            Option.Some(sl) => {
                // Local tone cannot recursively point to Tone itself.
                if color_slot_eq(sl, ColorSlot.Tone) || color_slot_eq(sl, ColorSlot.Transparent) {
                    return false;
                }
                let ord = next_order.*; next_order.* += 1u32;
                out.push(StyleDecl.color_decl(StyleProp.Tone, cond_mask, origin, ord, sl, 500u16, start, end));
                return true;
            }
            Option.None() => { return false; }
        };
    }

    return false;
}

struct PrefixSplit {
    cond_mask: u8,
    body_start: i64,
    valid: bool,
}

fn strip_state_prefixes(token: [u8]^) -> PrefixSplit {
    var mask: u8 = 0u8;
    var pos: i64 = 0;
    while pos < token.len() {
        var colon: i64 = -1;
        var k: i64 = pos;
        while k < token.len() {
            if token[k] == 58u8 {
                colon = k;
                break;
            }
            k += 1;
        }
        if colon < 0 {
            return PrefixSplit { cond_mask: mask, body_start: pos, valid: true };
        }
        let pref = token[pos..colon]^;
        if bytes_eq(pref, "hov") {
            mask = mask | cond_hov();
        } else if bytes_eq(pref, "act") {
            mask = mask | cond_act();
        } else if bytes_eq(pref, "foc") {
            mask = mask | cond_foc();
        } else if bytes_eq(pref, "dis") {
            mask = mask | cond_dis();
        } else if bytes_eq(pref, "dk") {
            mask = mask | cond_dk();
        } else if bytes_eq(pref, "hc") {
            mask = mask | cond_hc();
        } else {
            return PrefixSplit { cond_mask: 0u8, body_start: 0, valid: false };
        }
        pos = colon + 1;
    }
    return PrefixSplit { cond_mask: 0u8, body_start: 0, valid: false };
}

fn update_pack_deps(pack: StylePack~, d: StyleDecl) {
    if (d.cond_mask & cond_hov()) != 0u8 { pack.depends_on_hover = true; }
    if (d.cond_mask & cond_act()) != 0u8 { pack.depends_on_active = true; }
    if (d.cond_mask & cond_foc()) != 0u8 { pack.depends_on_focus = true; }
    if (d.cond_mask & cond_dis()) != 0u8 { pack.depends_on_disabled = true; }
    if (d.cond_mask & cond_dk()) != 0u8 { pack.depends_on_dark = true; }
    if (d.cond_mask & cond_hc()) != 0u8 { pack.depends_on_hc = true; }
    d.prop match {
        StyleProp.PadTop => { pack.depends_on_root_font = true; }
        StyleProp.PadRight => { pack.depends_on_root_font = true; }
        StyleProp.PadBottom => { pack.depends_on_root_font = true; }
        StyleProp.PadLeft => { pack.depends_on_root_font = true; }
        StyleProp.Gap => { pack.depends_on_root_font = true; }
        StyleProp.Width => { pack.depends_on_root_font = true; }
        StyleProp.Height => { pack.depends_on_root_font = true; }
        StyleProp.MinWidth => { pack.depends_on_root_font = true; }
        StyleProp.MaxWidth => { pack.depends_on_root_font = true; }
        StyleProp.MinHeight => { pack.depends_on_root_font = true; }
        StyleProp.MaxHeight => { pack.depends_on_root_font = true; }
        StyleProp.Radius => { pack.depends_on_root_font = true; }
        StyleProp.FontSize => { pack.depends_on_root_font = true; }
        StyleProp.LineHeight => { pack.depends_on_root_font = true; }
        StyleProp.BgColor => { pack.depends_on_theme = true; }
        StyleProp.TextColor => { pack.depends_on_theme = true; }
        StyleProp.BorderColor => { pack.depends_on_theme = true; }
        StyleProp.Tone => { pack.depends_on_theme = true; }
        _ => {}
    };
}

pub struct CustomRule {
    pub name: Vec<u8>,
    pub decls: Vec<StyleDecl>,
}

pub struct RecipeDef {
    pub name: Vec<u8>,
    pub decls: Vec<StyleDecl>,
}

pub struct StyleCacheEntry {
    pub hash: u64,
    pub rules_version: u64,
    pub input: Vec<u8>,
    pub pack: StylePack,
}

pub struct StyleRegistryStamp {
    pub registry_id: u64,
    pub rules_rev: u64,
    pub digest_lo: u64,
    pub digest_hi: u64,
}

impl StyleRegistryStamp {
    pub fn zero() -> StyleRegistryStamp {
        return StyleRegistryStamp {
            registry_id: 0u64,
            rules_rev: 0u64,
            digest_lo: 0u64,
            digest_hi: 0u64,
        };
    }

    pub fn eq(self^, other: StyleRegistryStamp) -> bool {
        return self.registry_id == other.registry_id
            && self.rules_rev == other.rules_rev
            && self.digest_lo == other.digest_lo
            && self.digest_hi == other.digest_hi;
    }
}

pub struct StyleRegistry {
    registry_id: u64,
    rules_version: u64,
    digest_lo: u64,
    digest_hi: u64,
    custom_rules: Vec<CustomRule>,
    recipes: Vec<RecipeDef>,
    cache: Vec<StyleCacheEntry>,
    max_cache_entries: i64,
    cache_hits: u64,
    cache_misses: u64,
}

impl StyleRegistry {
    pub fn new() -> StyleRegistry {
        return StyleRegistry.new_with_id(0u64);
    }

    pub fn new_with_id(registry_id: u64) -> StyleRegistry {
        var reg = StyleRegistry {
            registry_id: registry_id,
            rules_version: 1u64,
            digest_lo: 14695981039346656037u64,
            digest_hi: 11400714819323198485u64,
            custom_rules: Vec.new(),
            recipes: Vec.new(),
            cache: Vec.new(),
            max_cache_entries: 256,
            cache_hits: 0u64,
            cache_misses: 0u64,
        };
        // Built-in v0.6.2 §4.1–§4.2 standard recipes (non-recursive).
        let _ = reg.define_recipe("Act", "tone-main px-12 py-8 r-6 bg-tone tx-back dk:tx-ink dk:hc:tx-back hov:bg-tone-600 act:bg-tone-700 dis:bg-mut dis:op-50");
        let _ = reg.define_recipe("Sec", "bg-fore bd-line bw-1 tx-ink hov:bg-line act:bg-line-700 dis:bg-mut dis:op-50 r-6 px-12 py-6");
        let _ = reg.define_recipe("TabAct", "bg-fore tx-ink bd-main bw-2 hov:bg-fore-600 dis:op-50 r-6 px-12 py-6");
        let _ = reg.define_recipe("TabIdle", "bg-back tx-mut bd-line bw-1 hov:bg-fore hov:tx-ink dis:op-50 r-6 px-12 py-6");
        let _ = reg.define_recipe("Panel", "p-16 r-8 bg-fore bd-line bw-1");
        let _ = reg.define_recipe("Ctl", "px-8 py-6 r-6 bg-back tx-ink bd-line bw-1 foc:bd-main dis:bg-mut dis:op-50");
        let _ = reg.define_recipe("Event", "px-8 py-4 row items-center gap-8 hov:bg-fore dis:op-50");
        return reg;
    }

    pub fn with_cache_capacity(max_entries: i64) -> StyleRegistry {
        var reg = StyleRegistry.new();
        reg.max_cache_entries = if max_entries > 0 { max_entries } else { 1 };
        return reg;
    }

    pub fn version(self^) -> u64 { return self.rules_version; }
    pub fn rules_rev(self^) -> u64 { return self.rules_version; }
    pub fn registry_id(self^) -> u64 { return self.registry_id; }
    pub fn rules_fingerprint(self^) -> u64 { return self.digest_lo; }
    pub fn rules_digest_hi(self^) -> u64 { return self.digest_hi; }
    pub fn identity_stamp(self^) -> StyleRegistryStamp {
        return StyleRegistryStamp {
            registry_id: self.registry_id,
            rules_rev: self.rules_version,
            digest_lo: self.digest_lo,
            digest_hi: self.digest_hi,
        };
    }
    pub fn cache_len(self^) -> i64 { return self.cache.len(); }
    pub fn cache_hits(self^) -> u64 { return self.cache_hits; }
    pub fn cache_misses(self^) -> u64 { return self.cache_misses; }
    pub fn zss_parse_count(self^) -> u64 { return self.cache_misses; }

    fn find_custom_rule(self^, name: [u8]^) -> i64 {
        let n = self.custom_rules.len();
        var i: i64 = 0;
        while i < n {
            if bytes_eq(self.custom_rules.as_slice()[i].name.as_slice(), name) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    fn find_recipe(self^, name: [u8]^) -> i64 {
        let n = self.recipes.len();
        var i: i64 = 0;
        while i < n {
            if bytes_eq(self.recipes.as_slice()[i].name.as_slice(), name) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Parse a sequence of atomic built-in tokens (plus existing custom rules if allowed).
    // Strictly rejects recipes so `define_recipe` is guaranteed non-recursive (§4.1).
    fn parse_non_recursive_tokens(
        self^,
        tokens: [u8]^,
        origin: DeclOrigin,
        allow_custom_rules: bool,
        out: Vec<StyleDecl>~,
    ) -> bool {
        var next_order: u32 = 0u32;
        var pos: i64 = 0;
        var token_count: i64 = 0;
        while pos < tokens.len() {
            while pos < tokens.len() && is_ws(tokens[pos]) {
                pos += 1;
            }
            if pos >= tokens.len() {
                break;
            }
            let start = pos;
            while pos < tokens.len() && !is_ws(tokens[pos]) {
                pos += 1;
            }
            let end = pos;
            let tok = tokens[start..end]^;
            token_count += 1;

            let split = strip_state_prefixes(tok);
            if !split.valid || split.body_start >= tok.len() {
                return false;
            }
            let body = tok[split.body_start..tok.len()]^;

            // Reject recursive recipe reference inside recipe/rule definitions.
            if self.find_recipe(body) >= 0 {
                return false;
            }

            if parse_builtin_atom(body, split.cond_mask, origin, next_order~, start, end, out) {
                continue;
            }
            if allow_custom_rules {
                let cr_idx = self.find_custom_rule(body);
                if cr_idx >= 0 {
                    let cr_decls = self.custom_rules.as_slice()[cr_idx].decls.as_slice();
                    var j: i64 = 0;
                    while j < cr_decls.len() {
                        var d = cr_decls[j];
                        d.cond_mask = d.cond_mask | split.cond_mask;
                        d.origin = origin;
                        d.order = next_order;
                        next_order += 1u32;
                        d.source_start = start;
                        d.source_end = end;
                        out.push(d);
                        j += 1;
                    }
                    continue;
                }
            }
            return false;
        }
        return token_count > 0;
    }

    // Register or replace a custom utility rule mapped to existing typed ZSS properties (§4.1).
    // Validates before mutating; old definition remains intact on failure.
    pub fn add_rule(self~, name: [u8]^, expansion_tokens: [u8]^) -> bool {
        if name.len() == 0 {
            return false;
        }
        // Reject colliding with a recipe name or whitespace in name.
        if self.find_recipe(name) >= 0 {
            return false;
        }
        var parsed: Vec<StyleDecl> = Vec.new();
        if !self.parse_non_recursive_tokens(expansion_tokens, DeclOrigin.Caller, false, parsed~) {
            return false;
        }
        let existing = self.find_custom_rule(name);
        if existing >= 0 {
            self.custom_rules.as_mut_slice()[existing].decls = parsed;
        } else {
            self.custom_rules.push(CustomRule { name: copy_bytes(name), decls: parsed });
        }
        self.rules_version += 1u64;
        var lo = fnv1a_fold_u8(self.digest_lo, 1u8);
        lo = fnv1a_fold_bytes(lo, name);
        lo = fnv1a_fold_bytes(lo, expansion_tokens);
        self.digest_lo = lo;
        var hi = digest2_fold_u8(self.digest_hi, 1u8);
        hi = digest2_fold_bytes(hi, name);
        hi = digest2_fold_bytes(hi, expansion_tokens);
        self.digest_hi = hi;
        self.cache.truncate(0);
        return true;
    }

    // Register or replace a `gp` recipe (non-recursive per §4.1).
    // Validates before replacing; rejects self-reference or nested recipe reference.
    pub fn define_recipe(self~, name: [u8]^, tokens: [u8]^) -> bool {
        if name.len() == 0 {
            return false;
        }
        // Check that tokens do not reference `name` itself or any existing recipe.
        var pos: i64 = 0;
        while pos < tokens.len() {
            while pos < tokens.len() && is_ws(tokens[pos]) { pos += 1; }
            if pos >= tokens.len() { break; }
            let start = pos;
            while pos < tokens.len() && !is_ws(tokens[pos]) { pos += 1; }
            let tok = tokens[start..pos]^;
            let split = strip_state_prefixes(tok);
            if !split.valid || split.body_start >= tok.len() {
                return false;
            }
            let body = tok[split.body_start..tok.len()]^;
            if bytes_eq(body, name) || self.find_recipe(body) >= 0 {
                return false;
            }
        }

        var parsed: Vec<StyleDecl> = Vec.new();
        if !self.parse_non_recursive_tokens(tokens, DeclOrigin.Recipe, true, parsed~) {
            return false;
        }
        let existing = self.find_recipe(name);
        if existing >= 0 {
            self.recipes.as_mut_slice()[existing].decls = parsed;
        } else {
            self.recipes.push(RecipeDef { name: copy_bytes(name), decls: parsed });
        }
        self.rules_version += 1u64;
        var lo = fnv1a_fold_u8(self.digest_lo, 2u8);
        lo = fnv1a_fold_bytes(lo, name);
        lo = fnv1a_fold_bytes(lo, tokens);
        self.digest_lo = lo;
        var hi = digest2_fold_u8(self.digest_hi, 2u8);
        hi = digest2_fold_bytes(hi, name);
        hi = digest2_fold_bytes(hi, tokens);
        self.digest_hi = hi;
        self.cache.truncate(0);
        return true;
    }

    // Parse a ZSS token string into a typed `StylePack` without mutating cache.
    pub fn parse_uncached(self^, input: [u8]^) -> StylePack {
        var pack = StylePack.empty(self.rules_version);
        var next_order: u32 = 0u32;
        var pos: i64 = 0;
        while pos < input.len() {
            while pos < input.len() && is_ws(input[pos]) {
                pos += 1;
            }
            if pos >= input.len() {
                break;
            }
            let start = pos;
            while pos < input.len() && !is_ws(input[pos]) {
                pos += 1;
            }
            let end = pos;
            let tok = input[start..end]^;
            let split = strip_state_prefixes(tok);
            if !split.valid || split.body_start >= tok.len() {
                pack.unknown_token_count += 1;
                continue;
            }
            let body = tok[split.body_start..tok.len()]^;

            // 1. Check recipe expansion first (e.g. `Act`, `Panel`, `Ctl`, `Event`)
            let rec_idx = self.find_recipe(body);
            if rec_idx >= 0 {
                let r_decls = self.recipes.as_slice()[rec_idx].decls.as_slice();
                var j: i64 = 0;
                while j < r_decls.len() {
                    var d = r_decls[j];
                    d.cond_mask = d.cond_mask | split.cond_mask;
                    d.origin = DeclOrigin.Recipe;
                    d.order = next_order;
                    next_order += 1u32;
                    pack.decls.push(d);
                    update_pack_deps(pack~, d);
                    j += 1;
                }
                continue;
            }

            // 2. Check custom rule expansion
            let cr_idx = self.find_custom_rule(body);
            if cr_idx >= 0 {
                let cr_decls = self.custom_rules.as_slice()[cr_idx].decls.as_slice();
                var j: i64 = 0;
                while j < cr_decls.len() {
                    var d = cr_decls[j];
                    d.cond_mask = d.cond_mask | split.cond_mask;
                    d.origin = DeclOrigin.Caller;
                    d.order = next_order;
                    next_order += 1u32;
                    d.source_start = start;
                    d.source_end = end;
                    pack.decls.push(d);
                    update_pack_deps(pack~, d);
                    j += 1;
                }
                continue;
            }

            // 3. Built-in atomic utility token
            let before_len = pack.decls.len();
            if parse_builtin_atom(body, split.cond_mask, DeclOrigin.Caller, next_order~, start, end, pack.decls~) {
                var k = before_len;
                while k < pack.decls.len() {
                    let added = pack.decls.as_slice()[k];
                    update_pack_deps(pack~, added);
                    k += 1;
                }
                continue;
            }

            pack.unknown_token_count += 1;
        }
        return pack;
    }

    // Parse once at runtime & cache keyed by (input, rules_version) with bounded eviction (ZIL #318).
    // Returns index into registry cache (stable until evicted or invalidated by rule update).
    pub fn parse_cached_index(self~, input: [u8]^) -> i64 {
        let h = hash_bytes_fnv1a(input);
        let n = self.cache.len();
        var i: i64 = 0;
        while i < n {
            let entry = self.cache.as_slice()[i]^;
            if entry.hash == h && entry.rules_version == self.rules_version && bytes_eq(entry.input.as_slice(), input) {
                self.cache_hits += 1u64;
                return i;
            }
            i += 1;
        }
        self.cache_misses += 1u64;
        let pack = self.parse_uncached(input);
        if self.cache.len() >= self.max_cache_entries {
            // Bounded FIFO eviction: shift entries down by 1 and overwrite tail.
            if self.max_cache_entries <= 1 {
                self.cache.truncate(0);
            } else {
                var rebuilt: Vec<StyleCacheEntry> = Vec.new();
                var k: i64 = 1;
                while k < self.cache.len() {
                    // Move via manual copy of small entry metadata + decls
                    let old_hash = self.cache.as_slice()[k].hash;
                    let old_ver = self.cache.as_slice()[k].rules_version;
                    let old_in = copy_bytes(self.cache.as_slice()[k].input.as_slice());
                    let old_pack_ref = self.cache.as_slice()[k].pack^;
                    var cp = StylePack.empty(old_pack_ref.rules_version);
                    cp.depends_on_hover = old_pack_ref.depends_on_hover;
                    cp.depends_on_active = old_pack_ref.depends_on_active;
                    cp.depends_on_focus = old_pack_ref.depends_on_focus;
                    cp.depends_on_disabled = old_pack_ref.depends_on_disabled;
                    cp.depends_on_dark = old_pack_ref.depends_on_dark;
                    cp.depends_on_hc = old_pack_ref.depends_on_hc;
                    cp.depends_on_root_font = old_pack_ref.depends_on_root_font;
                    cp.depends_on_theme = old_pack_ref.depends_on_theme;
                    cp.unknown_token_count = old_pack_ref.unknown_token_count;
                    var d_i: i64 = 0;
                    let ds = old_pack_ref.decls.as_slice();
                    while d_i < ds.len() {
                        cp.decls.push(ds[d_i]);
                        d_i += 1;
                    }
                    rebuilt.push(StyleCacheEntry {
                        hash: old_hash,
                        rules_version: old_ver,
                        input: old_in,
                        pack: cp,
                    });
                    k += 1;
                }
                self.cache = rebuilt;
            }
        }
        let idx = self.cache.len();
        self.cache.push(StyleCacheEntry {
            hash: h,
            rules_version: self.rules_version,
            input: copy_bytes(input),
            pack: pack,
        });
        return idx;
    }

    pub fn cached_pack(self^, idx: i64) -> StylePack^ {
        return self.cache.as_slice()[idx].pack^;
    }

    // Convenience: parse (via bounded cache) and resolve directly into `ResolvedStyle`.
    pub fn resolve_tokens(
        self~,
        input: [u8]^,
        theme: Theme^,
        root_font_px: f64,
        state: StyleState,
        overrides: DynamicOverrides^,
    ) -> ResolvedStyle {
        let idx = self.parse_cached_index(input);
        let pack = self.cached_pack(idx);
        return resolve_style(pack, theme, root_font_px, state, overrides);
    }

    // Single ZSS rule + typed continuous `DynamicStyleParams` (ZERO string re-parse on drag/resize/color change!).
    pub fn resolve_tokens_with_params(
        self~,
        input: [u8]^,
        theme: Theme^,
        root_font_px: f64,
        state: StyleState,
        params: DynamicStyleParams^,
    ) -> ResolvedStyle {
        let idx = self.parse_cached_index(input);
        let pack = self.cached_pack(idx);
        return resolve_style_with_params(pack, theme, root_font_px, state, params);
    }

    pub fn resolve_cached_with_params(
        self^,
        idx: i64,
        theme: Theme^,
        root_font_px: f64,
        state: StyleState,
        params: DynamicStyleParams^,
    ) -> ResolvedStyle {
        let pack = self.cached_pack(idx);
        return resolve_style_with_params(pack, theme, root_font_px, state, params);
    }
}

// --- Exact §4.2 Precedence & `dis:` Protection Resolver ---

fn cond_matches_normal(cond_mask: u8, state: StyleState) -> bool {
    // `dis:` declarations are handled in the dedicated disabled-protection path.
    if (cond_mask & cond_dis()) != 0u8 {
        return false;
    }
    if (cond_mask & cond_dk()) != 0u8 && !state.dark { return false; }
    if (cond_mask & cond_hc()) != 0u8 && !state.high_contrast { return false; }
    if (cond_mask & cond_foc()) != 0u8 && !state.focused { return false; }
    // §4.2 Rule 2: when disabled, hover & active feedback are suppressed.
    if state.disabled {
        if (cond_mask & cond_hov()) != 0u8 { return false; }
        if (cond_mask & cond_act()) != 0u8 { return false; }
    } else {
        if (cond_mask & cond_hov()) != 0u8 && !state.hovered { return false; }
        if (cond_mask & cond_act()) != 0u8 && !state.active { return false; }
    }
    return true;
}

fn cond_matches_disabled(cond_mask: u8, state: StyleState) -> bool {
    if !state.disabled { return false; }
    if (cond_mask & cond_dis()) == 0u8 { return false; }
    // Hover and active are suppressed while disabled.
    if (cond_mask & cond_hov()) != 0u8 { return false; }
    if (cond_mask & cond_act()) != 0u8 { return false; }
    if (cond_mask & cond_dk()) != 0u8 && !state.dark { return false; }
    if (cond_mask & cond_hc()) != 0u8 && !state.high_contrast { return false; }
    if (cond_mask & cond_foc()) != 0u8 && !state.focused { return false; }
    return true;
}

fn normal_decl_tier(origin: DeclOrigin, cond_mask: u8) -> u32 {
    let is_interactive = ((cond_mask & (cond_hov() | cond_act() | cond_foc())) != 0u8);
    let qualifier_bonus: u32 =
        (if (cond_mask & cond_dk()) != 0u8 { 1u32 } else { 0u32 })
        + (if (cond_mask & cond_hc()) != 0u8 { 2u32 } else { 0u32 });
    origin match {
        DeclOrigin.Recipe => {
            if is_interactive {
                return 20u32 + qualifier_bonus;
            }
            return 10u32 + qualifier_bonus;
        }
        DeclOrigin.Caller => {
            if is_interactive {
                return 40u32 + qualifier_bonus;
            }
            return 30u32 + qualifier_bonus;
        }
    };
    return 10u32;
}

fn disabled_decl_tier(origin: DeclOrigin, cond_mask: u8) -> u32 {
    let qualifier_bonus: u32 =
        (if (cond_mask & cond_dk()) != 0u8 { 1u32 } else { 0u32 })
        + (if (cond_mask & cond_hc()) != 0u8 { 2u32 } else { 0u32 });
    origin match {
        DeclOrigin.Recipe => { return 10u32 + qualifier_bonus; }
        DeclOrigin.Caller => { return 30u32 + qualifier_bonus; }
    };
    return 10u32;
}

struct WinnerValue {
    found: bool,
    num_val: f64,
    enum_val: u16,
    color_slot: ColorSlot,
    color_shade: u16,
    has_direct_color: bool,
    direct_color: zui_abi.LinearRgba,
}

fn winner_none() -> WinnerValue {
    return WinnerValue {
        found: false,
        num_val: 0.0,
        enum_val: 0u16,
        color_slot: ColorSlot.Transparent,
        color_shade: 500u16,
        has_direct_color: false,
        direct_color: zui_abi.LinearRgba.transparent(),
    };
}

fn find_active_dynamic(overrides: DynamicOverrides^, prop: StyleProp, variant: DynamicVariant) -> Option<DynamicOverride> {
    let target = style_prop_id(prop);
    let s = overrides.items.as_slice();
    var i: i64 = 0;
    while i < s.len() {
        let item = s[i];
        if item.active && style_prop_id(item.prop) == target && variant_eq(item.variant, variant) {
            return Option.Some(item);
        }
        i += 1;
    }
    return Option.None();
}

// Resolve winning value for a single atomic property according to v0.6.2 §4.2:
//   1. When `state.disabled`:
//      - Explicit `DynamicVariant.Disabled` override wins if active.
//      - Otherwise any matching `dis:` declaration (Caller `dis:` > Recipe `dis:`) wins
//        and PROTECTS the field even against active `DynamicVariant.Normal` overrides!
//      - Only if NO `dis:` declaration or disabled dynamic override exists does the field
//        fall through to normal resolution (still with `hov:` and `act:` suppressed).
//   2. Normal precedence ladder:
//      Recipe base (10) < Recipe interactive (20) < Caller base (30) < Caller interactive (40)
//      < Dynamic normal override (50).
//      Within the same origin & tier, later declaration order wins.
fn resolve_prop(
    pack: StylePack^,
    prop: StyleProp,
    state: StyleState,
    overrides: DynamicOverrides^,
) -> WinnerValue {
    let target = style_prop_id(prop);
    let decls = pack.decls.as_slice();

    if state.disabled {
        // Explicit dynamic override targeting disabled variant (§4.2 Rule 2)
        find_active_dynamic(overrides, prop, DynamicVariant.Disabled) match {
            Option.Some(dyn_dis) => {
                return WinnerValue {
                    found: true,
                    num_val: dyn_dis.num_val,
                    enum_val: dyn_dis.enum_val,
                    color_slot: dyn_dis.color_slot,
                    color_shade: dyn_dis.color_shade,
                    has_direct_color: dyn_dis.has_direct_color,
                    direct_color: dyn_dis.direct_color,
                };
            }
            Option.None() => {}
        };

        // Check `dis:` declarations: Caller `dis:` beats Recipe `dis:`, both protect against Normal dynamics.
        var has_dis = false;
        var best_dis_tier: u32 = 0u32;
        var best_dis_order: u32 = 0u32;
        var best_dis = winner_none();
        var i: i64 = 0;
        while i < decls.len() {
            let d = decls[i];
            if style_prop_id(d.prop) == target && cond_matches_disabled(d.cond_mask, state) {
                let tier = disabled_decl_tier(d.origin, d.cond_mask);
                if !has_dis || tier > best_dis_tier || (tier == best_dis_tier && d.order >= best_dis_order) {
                    has_dis = true;
                    best_dis_tier = tier;
                    best_dis_order = d.order;
                    best_dis = WinnerValue {
                        found: true,
                        num_val: d.num_val,
                        enum_val: d.enum_val,
                        color_slot: d.color_slot,
                        color_shade: d.color_shade,
                        has_direct_color: d.has_direct_color,
                        direct_color: d.direct_color,
                    };
                }
            }
            i += 1;
        }
        if has_dis {
            return best_dis;
        }
    }

    // Normal dynamic override beats all non-disabled static declarations.
    find_active_dynamic(overrides, prop, DynamicVariant.Normal) match {
        Option.Some(dyn_norm) => {
            return WinnerValue {
                found: true,
                num_val: dyn_norm.num_val,
                enum_val: dyn_norm.enum_val,
                color_slot: dyn_norm.color_slot,
                color_shade: dyn_norm.color_shade,
                has_direct_color: dyn_norm.has_direct_color,
                direct_color: dyn_norm.direct_color,
            };
        }
        Option.None() => {}
    };

    var has_norm = false;
    var best_tier: u32 = 0u32;
    var best_order: u32 = 0u32;
    var best = winner_none();
    var j: i64 = 0;
    while j < decls.len() {
        let d = decls[j];
        if style_prop_id(d.prop) == target && cond_matches_normal(d.cond_mask, state) {
            let tier = normal_decl_tier(d.origin, d.cond_mask);
            if !has_norm || tier > best_tier || (tier == best_tier && d.order >= best_order) {
                has_norm = true;
                best_tier = tier;
                best_order = d.order;
                best = WinnerValue {
                    found: true,
                    num_val: d.num_val,
                    enum_val: d.enum_val,
                    color_slot: d.color_slot,
                    color_shade: d.color_shade,
                    has_direct_color: d.has_direct_color,
                    direct_color: d.direct_color,
                };
            }
        }
        j += 1;
    }
    return best;
}

fn winner_to_color_for_prop(prop: StyleProp, w: WinnerValue, theme: Theme^, local_tone: ColorSlot) -> zui_abi.LinearRgba {
    if w.has_direct_color {
        return w.direct_color;
    }
    if color_slot_eq(w.color_slot, ColorSlot.Dis) {
        let pid = style_prop_id(prop);
        if pid == style_prop_id(StyleProp.BgColor) {
            return theme.disabled_bg_color();
        }
        if pid == style_prop_id(StyleProp.BorderColor) {
            return theme.disabled_border_color();
        }
        return theme.disabled_fg_color();
    }
    return theme.resolve_color(w.color_slot, w.color_shade, local_tone);
}

// Resolve a parsed `StylePack` into typed final `ResolvedStyle` (v0.6.2 §4.1–§4.2).
// `p-16` / `w-16` / `fs-16` scale by `root_font_px / 16.0` (so 16 at 16px root, 20 at 20px root).
pub fn resolve_style(
    pack: StylePack^,
    theme: Theme^,
    root_font_px: f64,
    state: StyleState,
    overrides: DynamicOverrides^,
) -> ResolvedStyle {
    let eff_root = if root_font_px > 0.0 { root_font_px } else { theme.root_font_px };
    let rem = if eff_root > 0.0 { eff_root / 16.0 } else { 1.0 };
    var out = ResolvedStyle.defaults(theme, eff_root);

    // Step 1 (Intent-First): resolve local `Tone` slot without mutating global theme.
    let w_tone = resolve_prop(pack, StyleProp.Tone, state, overrides);
    let local_tone = if w_tone.found { w_tone.color_slot } else { ColorSlot.Main };
    out.resolved_tone = local_tone;

    // Step 2: Resolve spacing (rem-scaled: p-16 == 1.0 * root_font_px)
    let w_pt = resolve_prop(pack, StyleProp.PadTop, state, overrides);
    if w_pt.found { out.padding.top = w_pt.num_val * rem; }
    let w_pr = resolve_prop(pack, StyleProp.PadRight, state, overrides);
    if w_pr.found { out.padding.right = w_pr.num_val * rem; }
    let w_pb = resolve_prop(pack, StyleProp.PadBottom, state, overrides);
    if w_pb.found { out.padding.bottom = w_pb.num_val * rem; }
    let w_pl = resolve_prop(pack, StyleProp.PadLeft, state, overrides);
    if w_pl.found { out.padding.left = w_pl.num_val * rem; }
    let w_gap = resolve_prop(pack, StyleProp.Gap, state, overrides);
    if w_gap.found { out.gap = w_gap.num_val * rem; }

    // Step 3: Sizing
    let w_w = resolve_prop(pack, StyleProp.Width, state, overrides);
    if w_w.found {
        out.width_mode = size_mode_from_u16(w_w.enum_val);
        out.width = w_w.num_val * rem;
    }
    let w_h = resolve_prop(pack, StyleProp.Height, state, overrides);
    if w_h.found {
        out.height_mode = size_mode_from_u16(w_h.enum_val);
        out.height = w_h.num_val * rem;
    }
    let w_minw = resolve_prop(pack, StyleProp.MinWidth, state, overrides);
    if w_minw.found { out.has_min_w = true; out.min_w = w_minw.num_val * rem; }
    let w_maxw = resolve_prop(pack, StyleProp.MaxWidth, state, overrides);
    if w_maxw.found { out.has_max_w = true; out.max_w = w_maxw.num_val * rem; }
    let w_minh = resolve_prop(pack, StyleProp.MinHeight, state, overrides);
    if w_minh.found { out.has_min_h = true; out.min_h = w_minh.num_val * rem; }
    let w_maxh = resolve_prop(pack, StyleProp.MaxHeight, state, overrides);
    if w_maxh.found { out.has_max_h = true; out.max_h = w_maxh.num_val * rem; }

    let w_fg = resolve_prop(pack, StyleProp.FlexGrow, state, overrides);
    if w_fg.found { out.flex_grow = zui_abi.f64_max(0.0, w_fg.num_val); }
    let w_fs = resolve_prop(pack, StyleProp.FlexShrink, state, overrides);
    if w_fs.found { out.flex_shrink = zui_abi.f64_max(0.0, w_fs.num_val); }

    // Step 4: Layout keywords
    let w_dir = resolve_prop(pack, StyleProp.Direction, state, overrides);
    if w_dir.found { out.direction = flex_direction_from_u16(w_dir.enum_val); }
    let w_ai = resolve_prop(pack, StyleProp.AlignItems, state, overrides);
    if w_ai.found { out.align_items = align_items_from_u16(w_ai.enum_val); }
    let w_jc = resolve_prop(pack, StyleProp.JustifyContent, state, overrides);
    if w_jc.found { out.justify_content = justify_content_from_u16(w_jc.enum_val); }
    let w_ox = resolve_prop(pack, StyleProp.OverflowX, state, overrides);
    if w_ox.found { out.overflow_x = overflow_mode_from_u16(w_ox.enum_val); }
    let w_oy = resolve_prop(pack, StyleProp.OverflowY, state, overrides);
    if w_oy.found { out.overflow_y = overflow_mode_from_u16(w_oy.enum_val); }
    let w_tr = resolve_prop(pack, StyleProp.Truncate, state, overrides);
    if w_tr.found { out.truncate = w_tr.enum_val != 0u16; }

    // Step 5: Visual & Typography
    let w_bg = resolve_prop(pack, StyleProp.BgColor, state, overrides);
    if w_bg.found {
        out.bg_color = winner_to_color_for_prop(StyleProp.BgColor, w_bg, theme, local_tone);
        out.has_bg_color = true;
    }
    let w_tx = resolve_prop(pack, StyleProp.TextColor, state, overrides);
    if w_tx.found {
        out.text_color = winner_to_color_for_prop(StyleProp.TextColor, w_tx, theme, local_tone);
        out.has_text_color = true;
    }
    let w_bd = resolve_prop(pack, StyleProp.BorderColor, state, overrides);
    if w_bd.found { out.border_color = winner_to_color_for_prop(StyleProp.BorderColor, w_bd, theme, local_tone); }
    let w_bw = resolve_prop(pack, StyleProp.BorderWidth, state, overrides);
    if w_bw.found { out.border_width = zui_abi.f64_max(0.0, w_bw.num_val); }
    let w_r = resolve_prop(pack, StyleProp.Radius, state, overrides);
    if w_r.found { out.radius = zui_abi.CornerRadiiF.all(w_r.num_val * rem); }
    let w_op = resolve_prop(pack, StyleProp.Opacity, state, overrides);
    if w_op.found { out.opacity = zui_abi.f64_clamp(w_op.num_val, 0.0, 1.0); }
    let w_font = resolve_prop(pack, StyleProp.FontSize, state, overrides);
    if w_font.found { out.font_size = w_font.num_val * rem; }
    let w_lh = resolve_prop(pack, StyleProp.LineHeight, state, overrides);
    if w_lh.found { out.line_height = w_lh.num_val * rem; }
    let w_fw = resolve_prop(pack, StyleProp.FontWeight, state, overrides);
    if w_fw.found { out.font_weight = w_fw.enum_val; }

    // Disabled readability invariant:
    // Disabled text MUST NEVER collapse onto its disabled surface color (e.g. `dis:bg-mut dis:tx-mut`);
    // enforce WCAG contrast >= 3.0:1 against effective disabled background in BOTH dark and light themes!
    if state.disabled {
        let eff_bg = if out.has_bg_color && out.bg_color.a > 0.01f32 {
            out.bg_color
        } else {
            theme.fore.default_shade()
        };
        if zui_abi.contrast_ratio(out.text_color, eff_bg) < 3.0 {
            out.text_color = theme.disabled_fg_for(eff_bg);
            out.has_text_color = true;
        }
    }

    return out;
}

// Resolve a single cached `StylePack` with typed continuous `DynamicStyleParams`.
// Explicit ZSS `dis:` declarations strictly win over normal `DynamicStyleParams` overrides
// and hover/active states whenever `state.disabled == true`.
pub fn resolve_style_with_params(
    pack: StylePack^,
    theme: Theme^,
    root_font_px: f64,
    state: StyleState,
    params: DynamicStyleParams^,
) -> ResolvedStyle {
    let eff_root = if root_font_px > 0.0 { root_font_px } else { theme.root_font_px };
    let ov = params.to_overrides_for_root_font(eff_root);
    return resolve_style(pack, theme, root_font_px, state, ov^);
}

// ============================================================================
// PART 3: Floating-Point Constraint Layout, Split, Scroll, ViewportDemand &
// GM Rule #1 In-Surface PopupAnchor Placement (v0.6.2 §4.3–§4.5)
// ============================================================================

pub struct Constraints {
    pub min_w: f64,
    pub max_w: f64,
    pub has_max_w: bool,
    pub min_h: f64,
    pub max_h: f64,
    pub has_max_h: bool,
}

impl Constraints {
    pub fn new(min_w: f64, max_w: f64, has_max_w: bool, min_h: f64, max_h: f64, has_max_h: bool) -> Constraints {
        let lo_w = zui_abi.f64_max(0.0, min_w);
        let hi_w = if has_max_w { zui_abi.f64_max(lo_w, max_w) } else { 0.0 };
        let lo_h = zui_abi.f64_max(0.0, min_h);
        let hi_h = if has_max_h { zui_abi.f64_max(lo_h, max_h) } else { 0.0 };
        return Constraints {
            min_w: lo_w,
            max_w: hi_w,
            has_max_w: has_max_w,
            min_h: lo_h,
            max_h: hi_h,
            has_max_h: has_max_h,
        };
    }

    pub fn tight(w: f64, h: f64) -> Constraints {
        let cw = zui_abi.f64_max(0.0, w);
        let ch = zui_abi.f64_max(0.0, h);
        return Constraints {
            min_w: cw, max_w: cw, has_max_w: true,
            min_h: ch, max_h: ch, has_max_h: true,
        };
    }

    pub fn loose(max_w: f64, max_h: f64) -> Constraints {
        return Constraints {
            min_w: 0.0, max_w: zui_abi.f64_max(0.0, max_w), has_max_w: true,
            min_h: 0.0, max_h: zui_abi.f64_max(0.0, max_h), has_max_h: true,
        };
    }

    pub fn unbounded() -> Constraints {
        return Constraints {
            min_w: 0.0, max_w: 0.0, has_max_w: false,
            min_h: 0.0, max_h: 0.0, has_max_h: false,
        };
    }

    pub fn unbounded_width(min_h: f64, max_h: f64) -> Constraints {
        return Constraints.new(0.0, 0.0, false, min_h, max_h, true);
    }

    pub fn unbounded_height(min_w: f64, max_w: f64) -> Constraints {
        return Constraints.new(min_w, max_w, true, 0.0, 0.0, false);
    }

    pub fn is_w_bounded(self^) -> bool { return self.has_max_w; }
    pub fn is_h_bounded(self^) -> bool { return self.has_max_h; }

    pub fn clamp_width(self^, w: f64) -> f64 {
        var r = zui_abi.f64_max(self.min_w, w);
        if self.has_max_w {
            r = zui_abi.f64_min(self.max_w, r);
        }
        return zui_abi.f64_max(0.0, r);
    }

    pub fn clamp_height(self^, h: f64) -> f64 {
        var r = zui_abi.f64_max(self.min_h, h);
        if self.has_max_h {
            r = zui_abi.f64_min(self.max_h, r);
        }
        return zui_abi.f64_max(0.0, r);
    }

    pub fn clamp_size(self^, sz: zui_abi.SizeF) -> zui_abi.SizeF {
        return zui_abi.SizeF.new(self.clamp_width(sz.w), self.clamp_height(sz.h));
    }

    pub fn deflate(self^, ins: zui_abi.EdgeInsetsF) -> Constraints {
        let dh = ins.horizontal();
        let dv = ins.vertical();
        let nw_min = zui_abi.f64_max(0.0, self.min_w - dh);
        let nw_max = if self.has_max_w { zui_abi.f64_max(0.0, self.max_w - dh) } else { 0.0 };
        let nh_min = zui_abi.f64_max(0.0, self.min_h - dv);
        let nh_max = if self.has_max_h { zui_abi.f64_max(0.0, self.max_h - dv) } else { 0.0 };
        return Constraints.new(nw_min, nw_max, self.has_max_w, nh_min, nh_max, self.has_max_h);
    }
}

pub enum LayoutKind {
    Row,
    Col,
    Stack,
    Leaf,
    Text,
    Split,
    ScrollViewport,
    VirtualList,
    Popup,
}

pub enum SplitAxis {
    Horizontal,
    Vertical,
}

pub struct SplitConfig {
    pub axis: SplitAxis,
    pub ratio: f64,
    pub drag_delta: f64,
    pub divider_thickness: f64,
    pub first_min: f64,
    pub first_max: f64,
    pub has_first_max: bool,
    pub second_min: f64,
    pub second_max: f64,
    pub has_second_max: bool,
}

impl SplitConfig {
    pub fn horizontal(ratio: f64) -> SplitConfig {
        return SplitConfig {
            axis: SplitAxis.Horizontal,
            ratio: zui_abi.f64_clamp(ratio, 0.0, 1.0),
            drag_delta: 0.0,
            divider_thickness: 0.0,
            first_min: 0.0,
            first_max: 0.0,
            has_first_max: false,
            second_min: 0.0,
            second_max: 0.0,
            has_second_max: false,
        };
    }

    pub fn vertical(ratio: f64) -> SplitConfig {
        var c = SplitConfig.horizontal(ratio);
        c.axis = SplitAxis.Vertical;
        return c;
    }
}

pub struct SplitPanes {
    pub first_extent: f64,
    pub divider_extent: f64,
    pub second_extent: f64,
    pub effective_ratio: f64,
}

// Exact v0.6.2 §4.3 Split pane algorithm:
// Net width 600, ratio 0.5, drag +60 -> 360 & 240, then clamped to first/second min/max bounds.
pub fn compute_split_panes(total_extent: f64, cfg: SplitConfig) -> SplitPanes {
    let div = zui_abi.f64_clamp(cfg.divider_thickness, 0.0, zui_abi.f64_max(0.0, total_extent));
    let net = zui_abi.f64_max(0.0, total_extent - div);
    let base_ratio = zui_abi.f64_clamp(cfg.ratio, 0.0, 1.0);
    var first = net * base_ratio + cfg.drag_delta;

    // Effective lower & upper bounds on `first` combining first_min/max and second_min/max.
    var lo = zui_abi.f64_max(0.0, cfg.first_min);
    var hi = net;
    if cfg.has_first_max {
        hi = zui_abi.f64_min(hi, zui_abi.f64_max(0.0, cfg.first_max));
    }
    if cfg.has_second_max {
        let min_first_from_second = zui_abi.f64_max(0.0, net - zui_abi.f64_max(0.0, cfg.second_max));
        lo = zui_abi.f64_max(lo, min_first_from_second);
    }
    let max_first_from_second = zui_abi.f64_max(0.0, net - zui_abi.f64_max(0.0, cfg.second_min));
    hi = zui_abi.f64_min(hi, max_first_from_second);

    if lo <= hi {
        first = zui_abi.f64_clamp(first, lo, hi);
    } else {
        // Impossible to satisfy both mins simultaneously: prioritize clamping within [0, net]
        // proportionally by first_min / (first_min + second_min).
        let sum_min = cfg.first_min + cfg.second_min;
        if sum_min > 0.0 {
            first = net * (cfg.first_min / sum_min);
        } else {
            first = zui_abi.f64_clamp(first, 0.0, net);
        }
    }
    let second = zui_abi.f64_max(0.0, net - first);
    let eff_ratio = if net > 0.0 { first / net } else { base_ratio };
    return SplitPanes {
        first_extent: first,
        divider_extent: div,
        second_extent: second,
        effective_ratio: eff_ratio,
    };
}

// High-precision scroll state (§4.3: subtract f64 cumulative scroll offset BEFORE GPU f32 conversion).
pub struct GpuPointF32 {
    pub x: f32,
    pub y: f32,
}

pub struct ScrollState {
    pub scroll_x: f64,
    pub scroll_y: f64,
    pub viewport_w: f64,
    pub viewport_h: f64,
    pub content_w: f64,
    pub content_h: f64,
}

impl ScrollState {
    pub fn zero() -> ScrollState {
        return ScrollState {
            scroll_x: 0.0,
            scroll_y: 0.0,
            viewport_w: 0.0,
            viewport_h: 0.0,
            content_w: 0.0,
            content_h: 0.0,
        };
    }

    pub fn max_scroll_x(self^) -> f64 {
        return zui_abi.f64_max(0.0, self.content_w - self.viewport_w);
    }

    pub fn max_scroll_y(self^) -> f64 {
        return zui_abi.f64_max(0.0, self.content_h - self.viewport_h);
    }

    pub fn clamped_x(self^) -> f64 {
        return zui_abi.f64_clamp(self.scroll_x, 0.0, self.max_scroll_x());
    }

    pub fn clamped_y(self^) -> f64 {
        return zui_abi.f64_clamp(self.scroll_y, 0.0, self.max_scroll_y());
    }

    // Subtract high-precision f64 scroll offset before placing into viewport-local space.
    pub fn content_to_viewport_rect(self^, content_rect: zui_abi.RectF) -> zui_abi.RectF {
        return zui_abi.RectF.new(
            content_rect.x - self.scroll_x,
            content_rect.y - self.scroll_y,
            content_rect.w,
            content_rect.h,
        );
    }

    // Subtract f64 scroll origin FIRST, then cast to f32 for GPU submission, preventing
    // catastrophic float32 cancellation on million-pixel virtual lists.
    pub fn content_to_gpu_xy(self^, content_x: f64, content_y: f64) -> GpuPointF32 {
        return GpuPointF32 {
            x: f32(content_x - self.scroll_x),
            y: f32(content_y - self.scroll_y),
        };
    }
}

pub struct VirtualListConfig {
    pub list_id: u64,
    pub source_rev: u64,
    pub constraint_rev: u64,
    pub font_rev: u64,
    pub total_items: i64,
    pub estimated_item_height: f64,
    pub scroll_offset_y: f64,
    pub prefetch_before: f64,
    pub prefetch_after: f64,
    pub materialized_start: i64,
    pub materialized_end: i64,
    pub sticky_header_height: f64,
    pub anchor_item_index: i64,
}

impl VirtualListConfig {
    pub fn new(list_id: u64, total_items: i64, item_height: f64) -> VirtualListConfig {
        return VirtualListConfig {
            list_id: list_id,
            source_rev: 1u64,
            constraint_rev: 1u64,
            font_rev: 1u64,
            total_items: if total_items > 0 { total_items } else { 0 },
            estimated_item_height: if item_height > 0.0 { item_height } else { 24.0 },
            scroll_offset_y: 0.0,
            prefetch_before: 0.0,
            prefetch_after: 0.0,
            materialized_start: 0,
            materialized_end: 0,
            sticky_header_height: 0.0,
            anchor_item_index: 0,
        };
    }

    pub fn total_content_height(self^) -> f64 {
        return self.sticky_header_height + f64(self.total_items) * self.estimated_item_height;
    }
}

// ViewportDemand reported by layout when a VirtualList lacks materialized rows (§4.3).
pub struct ViewportDemand {
    pub list_node_id: i64,
    pub list_id: u64,
    pub source_rev: u64,
    pub constraint_rev: u64,
    pub font_rev: u64,
    pub env_rev: u64,
    pub available_rect: zui_abi.RectF,
    pub occluded_bottom: f64,
    pub anchor_item_index: i64,
    pub required_start: i64,
    pub required_end: i64,
    pub prefetch_start: i64,
    pub prefetch_end: i64,
    pub missing_start: i64,
    pub missing_end: i64,
}

impl ViewportDemand {
    pub fn has_gap(self^) -> bool {
        return self.missing_end > self.missing_start;
    }

    pub fn same_request(self^, other: ViewportDemand) -> bool {
        return self.list_node_id == other.list_node_id
            && self.list_id == other.list_id
            && self.source_rev == other.source_rev
            && self.constraint_rev == other.constraint_rev
            && self.font_rev == other.font_rev
            && self.env_rev == other.env_rev
            && self.missing_start == other.missing_start
            && self.missing_end == other.missing_end;
    }
}

pub struct LayoutResult {
    pub rect: zui_abi.RectF,
    pub baseline: f64,
    pub content_size: zui_abi.SizeF,
    pub overflow_x: bool,
    pub overflow_y: bool,
    pub used_child_metrics: bool,
    pub env_rev: u64,
}

impl LayoutResult {
    pub fn zero() -> LayoutResult {
        return LayoutResult {
            rect: zui_abi.RectF.zero(),
            baseline: 0.0,
            content_size: zui_abi.SizeF.zero(),
            overflow_x: false,
            overflow_y: false,
            used_child_metrics: false,
            env_rev: 0u64,
        };
    }
}

pub struct LayoutNode {
    pub id: i64,
    pub kind: LayoutKind,
    pub style: ResolvedStyle,
    pub intrinsic_size: zui_abi.SizeF,
    pub baseline: f64,
    pub children: Vec<i64>,
    pub split: SplitConfig,
    pub scroll: ScrollState,
    pub vlist: VirtualListConfig,
    pub popup_anchor: zui_abi.PopupAnchor,
    pub has_text_width_dep: bool,
    pub last_constraints: Constraints,
    pub result: LayoutResult,
}

pub struct LayoutTree {
    pub nodes: Vec<LayoutNode>,
}

impl LayoutTree {
    pub fn new() -> LayoutTree {
        return LayoutTree { nodes: Vec.new() };
    }

    pub fn node_count(self^) -> i64 {
        return self.nodes.len();
    }

    pub fn add_node(self~, kind: LayoutKind, style: ResolvedStyle) -> i64 {
        let id = self.nodes.len();
        self.nodes.push(LayoutNode {
            id: id,
            kind: kind,
            style: style,
            intrinsic_size: zui_abi.SizeF.zero(),
            baseline: 0.0,
            children: Vec.new(),
            split: SplitConfig.horizontal(0.5),
            scroll: ScrollState.zero(),
            vlist: VirtualListConfig.new(0u64, 0, 24.0),
            popup_anchor: zui_abi.PopupAnchor.below(zui_abi.RectF.zero()),
            has_text_width_dep: false,
            last_constraints: Constraints.unbounded(),
            result: LayoutResult.zero(),
        });
        return id;
    }

    pub fn add_leaf(self~, style: ResolvedStyle, intrinsic: zui_abi.SizeF, baseline: f64) -> i64 {
        let id = self.add_node(LayoutKind.Leaf, style);
        self.nodes.as_mut_slice()[id].intrinsic_size = intrinsic;
        self.nodes.as_mut_slice()[id].baseline = baseline;
        return id;
    }

    pub fn add_text(self~, style: ResolvedStyle, single_line_width: f64, line_height: f64, baseline: f64) -> i64 {
        let id = self.add_node(LayoutKind.Text, style);
        self.nodes.as_mut_slice()[id].intrinsic_size = zui_abi.SizeF.new(single_line_width, line_height);
        self.nodes.as_mut_slice()[id].baseline = baseline;
        self.nodes.as_mut_slice()[id].has_text_width_dep = true;
        return id;
    }

    pub fn add_split(self~, style: ResolvedStyle, split: SplitConfig) -> i64 {
        let id = self.add_node(LayoutKind.Split, style);
        self.nodes.as_mut_slice()[id].split = split;
        return id;
    }

    pub fn add_scroll(self~, style: ResolvedStyle, scroll: ScrollState) -> i64 {
        let id = self.add_node(LayoutKind.ScrollViewport, style);
        self.nodes.as_mut_slice()[id].scroll = scroll;
        return id;
    }

    pub fn add_virtual_list(self~, style: ResolvedStyle, cfg: VirtualListConfig) -> i64 {
        let id = self.add_node(LayoutKind.VirtualList, style);
        self.nodes.as_mut_slice()[id].vlist = cfg;
        return id;
    }

    pub fn add_popup(self~, style: ResolvedStyle, anchor: zui_abi.PopupAnchor, popup_size: zui_abi.SizeF) -> i64 {
        let id = self.add_node(LayoutKind.Popup, style);
        self.nodes.as_mut_slice()[id].popup_anchor = anchor;
        self.nodes.as_mut_slice()[id].intrinsic_size = popup_size;
        return id;
    }

    pub fn append_child(self~, parent_id: i64, child_id: i64) {
        if parent_id >= 0 && parent_id < self.nodes.len() && child_id >= 0 && child_id < self.nodes.len() {
            self.nodes.as_mut_slice()[parent_id].children.push(child_id);
        }
    }

    pub fn result_of(self^, node_id: i64) -> LayoutResult {
        return self.nodes.as_slice()[node_id].result;
    }

    pub fn copy_children(self^, node_id: i64) -> Vec<i64> {
        var out: Vec<i64> = Vec.new();
        let cs = self.nodes.as_slice()[node_id].children.as_slice();
        var i: i64 = 0;
        while i < cs.len() {
            out.push(cs[i]);
            i += 1;
        }
        return out;
    }

    pub fn set_vlist_materialized(self~, node_id: i64, start: i64, end: i64) {
        if node_id >= 0 && node_id < self.nodes.len() {
            self.nodes.as_mut_slice()[node_id].vlist.materialized_start = start;
            self.nodes.as_mut_slice()[node_id].vlist.materialized_end = end;
        }
    }

    pub fn set_vlist_scroll(self~, node_id: i64, scroll_y: f64) {
        if node_id >= 0 && node_id < self.nodes.len() {
            self.nodes.as_mut_slice()[node_id].vlist.scroll_offset_y = zui_abi.f64_max(0.0, scroll_y);
        }
    }
}

// --- GM Rule #1: Parent-Surface-Relative In-Surface PopupAnchor Placement ---
// Strictly operates within `env.available_content_rect()` (ZERO screen global coordinates!).

fn compute_popup_pos_for_edge(
    anchor: zui_abi.PopupAnchor,
    edge: zui_abi.PopupEdge,
    align: zui_abi.PopupAlign,
    popup_size: zui_abi.SizeF,
) -> zui_abi.RectF {
    let a = anchor.anchor_rect_in_parent;
    var x: f64 = 0.0;
    var y: f64 = 0.0;

    edge match {
        zui_abi.PopupEdge.Bottom => {
            y = a.bottom() + anchor.offset_y;
            align match {
                zui_abi.PopupAlign.Start => { x = a.x + anchor.offset_x; }
                zui_abi.PopupAlign.Center => { x = a.x + (a.w - popup_size.w) * 0.5 + anchor.offset_x; }
                zui_abi.PopupAlign.End => { x = a.right() - popup_size.w + anchor.offset_x; }
            };
        }
        zui_abi.PopupEdge.Top => {
            y = a.y - popup_size.h - anchor.offset_y;
            align match {
                zui_abi.PopupAlign.Start => { x = a.x + anchor.offset_x; }
                zui_abi.PopupAlign.Center => { x = a.x + (a.w - popup_size.w) * 0.5 + anchor.offset_x; }
                zui_abi.PopupAlign.End => { x = a.right() - popup_size.w + anchor.offset_x; }
            };
        }
        zui_abi.PopupEdge.Right => {
            x = a.right() + anchor.offset_x;
            align match {
                zui_abi.PopupAlign.Start => { y = a.y + anchor.offset_y; }
                zui_abi.PopupAlign.Center => { y = a.y + (a.h - popup_size.h) * 0.5 + anchor.offset_y; }
                zui_abi.PopupAlign.End => { y = a.bottom() - popup_size.h + anchor.offset_y; }
            };
        }
        zui_abi.PopupEdge.Left => {
            x = a.x - popup_size.w - anchor.offset_x;
            align match {
                zui_abi.PopupAlign.Start => { y = a.y + anchor.offset_y; }
                zui_abi.PopupAlign.Center => { y = a.y + (a.h - popup_size.h) * 0.5 + anchor.offset_y; }
                zui_abi.PopupAlign.End => { y = a.bottom() - popup_size.h + anchor.offset_y; }
            };
        }
    };
    return zui_abi.RectF.new(x, y, popup_size.w, popup_size.h);
}

fn opposite_edge(e: zui_abi.PopupEdge) -> zui_abi.PopupEdge {
    e match {
        zui_abi.PopupEdge.Bottom => { return zui_abi.PopupEdge.Top; }
        zui_abi.PopupEdge.Top => { return zui_abi.PopupEdge.Bottom; }
        zui_abi.PopupEdge.Left => { return zui_abi.PopupEdge.Right; }
        zui_abi.PopupEdge.Right => { return zui_abi.PopupEdge.Left; }
    };
    return zui_abi.PopupEdge.Top;
}

fn opposite_align(a: zui_abi.PopupAlign) -> zui_abi.PopupAlign {
    a match {
        zui_abi.PopupAlign.Start => { return zui_abi.PopupAlign.End; }
        zui_abi.PopupAlign.End => { return zui_abi.PopupAlign.Start; }
        zui_abi.PopupAlign.Center => { return zui_abi.PopupAlign.Center; }
    };
    return zui_abi.PopupAlign.Center;
}

fn edge_is_vertical(e: zui_abi.PopupEdge) -> bool {
    e match {
        zui_abi.PopupEdge.Top => { return true; }
        zui_abi.PopupEdge.Bottom => { return true; }
        _ => { return false; }
    };
    return true;
}

fn rect_overflow_amount(r: zui_abi.RectF, bounds: zui_abi.RectF) -> f64 {
    let ov_l = zui_abi.f64_max(0.0, bounds.x - r.x);
    let ov_r = zui_abi.f64_max(0.0, r.right() - bounds.right());
    let ov_t = zui_abi.f64_max(0.0, bounds.y - r.y);
    let ov_b = zui_abi.f64_max(0.0, r.bottom() - bounds.bottom());
    return ov_l + ov_r + ov_t + ov_b;
}

fn slide_rect_into_bounds(r: zui_abi.RectF, bounds: zui_abi.RectF) -> zui_abi.RectF {
    let w = zui_abi.f64_min(r.w, bounds.w);
    let h = zui_abi.f64_min(r.h, bounds.h);
    let max_x = zui_abi.f64_max(bounds.x, bounds.right() - w);
    let max_y = zui_abi.f64_max(bounds.y, bounds.bottom() - h);
    let x = zui_abi.f64_clamp(r.x, bounds.x, max_x);
    let y = zui_abi.f64_clamp(r.y, bounds.y, max_y);
    return zui_abi.RectF.new(x, y, w, h);
}

fn flip_popup_rect(anchor: zui_abi.PopupAnchor, popup_size: zui_abi.SizeF, bounds: zui_abi.RectF) -> zui_abi.RectF {
    var edge = anchor.preferred_edge;
    var align = anchor.align;
    var cand = compute_popup_pos_for_edge(anchor, edge, align, popup_size);

    // Check primary axis overflow and flip edge if opposite edge overflows strictly less.
    let vert = edge_is_vertical(edge);
    let primary_ov = if vert {
        zui_abi.f64_max(0.0, bounds.y - cand.y) + zui_abi.f64_max(0.0, cand.bottom() - bounds.bottom())
    } else {
        zui_abi.f64_max(0.0, bounds.x - cand.x) + zui_abi.f64_max(0.0, cand.right() - bounds.right())
    };
    if primary_ov > 0.0 {
        let flipped_edge = opposite_edge(edge);
        let alt = compute_popup_pos_for_edge(anchor, flipped_edge, align, popup_size);
        let alt_ov = if vert {
            zui_abi.f64_max(0.0, bounds.y - alt.y) + zui_abi.f64_max(0.0, alt.bottom() - bounds.bottom())
        } else {
            zui_abi.f64_max(0.0, bounds.x - alt.x) + zui_abi.f64_max(0.0, alt.right() - bounds.right())
        };
        if alt_ov < primary_ov {
            edge = flipped_edge;
            cand = alt;
        }
    }

    // Check cross axis overflow and flip align if opposite alignment fits strictly better.
    let cross_ov = if vert {
        zui_abi.f64_max(0.0, bounds.x - cand.x) + zui_abi.f64_max(0.0, cand.right() - bounds.right())
    } else {
        zui_abi.f64_max(0.0, bounds.y - cand.y) + zui_abi.f64_max(0.0, cand.bottom() - bounds.bottom())
    };
    if cross_ov > 0.0 {
        let flipped_align = opposite_align(align);
        let alt2 = compute_popup_pos_for_edge(anchor, edge, flipped_align, popup_size);
        let alt2_ov = if vert {
            zui_abi.f64_max(0.0, bounds.x - alt2.x) + zui_abi.f64_max(0.0, alt2.right() - bounds.right())
        } else {
            zui_abi.f64_max(0.0, bounds.y - alt2.y) + zui_abi.f64_max(0.0, alt2.bottom() - bounds.bottom())
        };
        if alt2_ov < cross_ov {
            cand = alt2;
        }
    }

    return cand;
}

fn resize_popup_into_bounds(r: zui_abi.RectF, bounds: zui_abi.RectF) -> zui_abi.RectF {
    // Intersect preferred placement with bounds, preserving preferred edge origin inside bounds.
    let l = zui_abi.f64_clamp(r.x, bounds.x, bounds.right());
    let t = zui_abi.f64_clamp(r.y, bounds.y, bounds.bottom());
    let rr = zui_abi.f64_clamp(r.right(), bounds.x, bounds.right());
    let bb = zui_abi.f64_clamp(r.bottom(), bounds.y, bounds.bottom());
    return zui_abi.RectF.from_ltrb(l, t, rr, bb);
}

pub fn resolve_popup_in_surface(
    anchor: zui_abi.PopupAnchor,
    popup_size: zui_abi.SizeF,
    env: zui_abi.LayoutEnv^,
) -> zui_abi.RectF {
    let bounds = env.available_content_rect();
    if bounds.is_empty() {
        return zui_abi.RectF.zero();
    }
    let pref = compute_popup_pos_for_edge(anchor, anchor.preferred_edge, anchor.align, popup_size);
    if rect_overflow_amount(pref, bounds) <= 0.0 {
        return pref;
    }

    anchor.fallback match {
        zui_abi.PopupFallback.Flip => {
            let flipped = flip_popup_rect(anchor, popup_size, bounds);
            // If even after flipping it still extends beyond bounds, clamp strictly into surface bounds.
            if rect_overflow_amount(flipped, bounds) > 0.0 {
                return slide_rect_into_bounds(flipped, bounds);
            }
            return flipped;
        }
        zui_abi.PopupFallback.Slide => {
            return slide_rect_into_bounds(pref, bounds);
        }
        zui_abi.PopupFallback.Resize => {
            return resize_popup_into_bounds(pref, bounds);
        }
        zui_abi.PopupFallback.FlipThenSlide => {
            let flipped = flip_popup_rect(anchor, popup_size, bounds);
            return slide_rect_into_bounds(flipped, bounds);
        }
    };
    return slide_rect_into_bounds(pref, bounds);
}

// --- Core Recursive Constraint Layout Engine ---

fn node_total_insets(style: ResolvedStyle) -> zui_abi.EdgeInsetsF {
    let bw = style.border_width;
    return zui_abi.EdgeInsetsF.new(
        style.padding.top + bw,
        style.padding.right + bw,
        style.padding.bottom + bw,
        style.padding.left + bw,
    );
}

fn constrain_node_bounds(style: ResolvedStyle, incoming: Constraints) -> Constraints {
    var min_w = incoming.min_w;
    var max_w = incoming.max_w;
    var has_max_w = incoming.has_max_w;
    var min_h = incoming.min_h;
    var max_h = incoming.max_h;
    var has_max_h = incoming.has_max_h;

    if style.has_min_w { min_w = zui_abi.f64_max(min_w, style.min_w); }
    if style.has_max_w {
        max_w = if has_max_w { zui_abi.f64_min(max_w, style.max_w) } else { style.max_w };
        has_max_w = true;
    }
    if style.has_min_h { min_h = zui_abi.f64_max(min_h, style.min_h); }
    if style.has_max_h {
        max_h = if has_max_h { zui_abi.f64_min(max_h, style.max_h) } else { style.max_h };
        has_max_h = true;
    }

    style.width_mode match {
        SizeMode.Fixed => {
            let fw = incoming.clamp_width(style.width);
            let clamped = if style.has_max_w { zui_abi.f64_min(fw, style.max_w) } else { fw };
            let final_w = if style.has_min_w { zui_abi.f64_max(clamped, style.min_w) } else { clamped };
            min_w = final_w;
            max_w = final_w;
            has_max_w = true;
        }
        SizeMode.Full => {
            // Unbounded-axis guard (§4.3): NEVER expand `w-full` to infinity when parent width is unbounded!
            if has_max_w {
                let target = zui_abi.f64_max(min_w, max_w);
                min_w = target;
                max_w = target;
            }
        }
        SizeMode.Auto => {}
    };

    style.height_mode match {
        SizeMode.Fixed => {
            let fh = incoming.clamp_height(style.height);
            let clamped = if style.has_max_h { zui_abi.f64_min(fh, style.max_h) } else { fh };
            let final_h = if style.has_min_h { zui_abi.f64_max(clamped, style.min_h) } else { clamped };
            min_h = final_h;
            max_h = final_h;
            has_max_h = true;
        }
        SizeMode.Full => {
            // Unbounded-axis guard (§4.3): NEVER expand `h-full` to infinity when parent height is unbounded!
            if has_max_h {
                let target = zui_abi.f64_max(min_h, max_h);
                min_h = target;
                max_h = target;
            }
        }
        SizeMode.Auto => {}
    };

    return Constraints.new(min_w, max_w, has_max_w, min_h, max_h, has_max_h);
}

fn translate_subtree(tree: LayoutTree~, node_id: i64, dx: f64, dy: f64) {
    if dx == 0.0 && dy == 0.0 {
        return;
    }
    let old_rect = tree.nodes.as_slice()[node_id].result.rect;
    tree.nodes.as_mut_slice()[node_id].result.rect = old_rect.translate(dx, dy);
    let kids = tree.copy_children(node_id);
    var i: i64 = 0;
    while i < kids.len() {
        translate_subtree(tree, kids.as_slice()[i], dx, dy);
        i += 1;
    }
}

fn layout_flex_container(
    tree: LayoutTree~,
    node_id: i64,
    is_row: bool,
    box_c: Constraints,
    origin_x: f64,
    origin_y: f64,
    env: zui_abi.LayoutEnv^,
    demands: Vec<ViewportDemand>~,
) -> LayoutResult {
    let style = tree.nodes.as_slice()[node_id].style;
    let ins = node_total_insets(style);
    let inner_c = box_c.deflate(ins);
    let kids = tree.copy_children(node_id);
    let count = kids.len();
    let gap = style.gap;
    let total_gap = if count > 1 { gap * f64(count - 1) } else { 0.0 };

    let main_bounded = if is_row { inner_c.has_max_w } else { inner_c.has_max_h };
    let cross_bounded = if is_row { inner_c.has_max_h } else { inner_c.has_max_w };
    let main_max = if is_row { inner_c.max_w } else { inner_c.max_h };
    let cross_max = if is_row { inner_c.max_h } else { inner_c.max_w };
    let avail_main = if main_bounded { zui_abi.f64_max(0.0, main_max - total_gap) } else { 0.0 };

    // Per-child working arrays
    var base_main: Vec<f64> = Vec.new();
    var min_main: Vec<f64> = Vec.new();
    var max_main: Vec<f64> = Vec.new();
    var has_max_main: Vec<bool> = Vec.new();
    var flex_g: Vec<f64> = Vec.new();
    var flex_s: Vec<f64> = Vec.new();
    var alloc_main: Vec<f64> = Vec.new();
    var frozen: Vec<bool> = Vec.new();

    // Pass A: Measure fixed / intrinsic base sizes for all children
    var used_main: f64 = 0.0;
    var i: i64 = 0;
    while i < count {
        let cid = kids.as_slice()[i];
        let cstyle = tree.nodes.as_slice()[cid].style;

        let c_min_m = if is_row {
            if cstyle.has_min_w { cstyle.min_w } else { 0.0 }
        } else {
            if cstyle.has_min_h { cstyle.min_h } else { 0.0 }
        };
        let c_has_max_m = if is_row { cstyle.has_max_w } else { cstyle.has_max_h };
        let c_max_m = if is_row { cstyle.max_w } else { cstyle.max_h };

        // Unbounded-axis guard (§4.3): disable flex_grow on an unbounded main axis!
        let eff_fg = if main_bounded { cstyle.flex_grow } else { 0.0 };
        let eff_fs = cstyle.flex_shrink;

        // Build probe constraints to measure intrinsic main size.
        let probe_c = if is_row {
            Constraints.new(c_min_m, c_max_m, c_has_max_m, 0.0, cross_max, cross_bounded)
        } else {
            Constraints.new(0.0, cross_max, cross_bounded, c_min_m, c_max_m, c_has_max_m)
        };

        var b_m: f64 = 0.0;
        let main_mode = if is_row { cstyle.width_mode } else { cstyle.height_mode };
        let fixed_dim = if is_row { cstyle.width } else { cstyle.height };
        main_mode match {
            SizeMode.Fixed => {
                b_m = zui_abi.f64_max(c_min_m, fixed_dim);
                if c_has_max_m { b_m = zui_abi.f64_min(b_m, c_max_m); }
            }
            SizeMode.Full => {
                if main_bounded && eff_fg == 0.0 {
                    b_m = zui_abi.f64_max(c_min_m, avail_main);
                    if c_has_max_m { b_m = zui_abi.f64_min(b_m, c_max_m); }
                } else {
                    // Measure intrinsically when unbounded or flex-controlled
                    var dummy_demands: Vec<ViewportDemand> = Vec.new();
                    let probe_res = layout_node_internal(tree, cid, probe_c, 0.0, 0.0, env, dummy_demands~);
                    b_m = if is_row { probe_res.rect.w } else { probe_res.rect.h };
                }
            }
            SizeMode.Auto => {
                if eff_fg > 0.0 {
                    // Flex item starts at min_main (or 0) so flex slack distributes cleanly.
                    b_m = c_min_m;
                } else {
                    var dummy_demands: Vec<ViewportDemand> = Vec.new();
                    let probe_res = layout_node_internal(tree, cid, probe_c, 0.0, 0.0, env, dummy_demands~);
                    b_m = if is_row { probe_res.rect.w } else { probe_res.rect.h };
                }
            }
        };

        base_main.push(b_m);
        min_main.push(c_min_m);
        max_main.push(c_max_m);
        has_max_main.push(c_has_max_m);
        flex_g.push(eff_fg);
        flex_s.push(eff_fs);
        alloc_main.push(b_m);
        frozen.push(false);
        used_main += b_m;
        i += 1;
    }

    // Pass B: Flex slack distribution with iterative min/max clamping & redistribution (§4.3)
    if main_bounded && count > 0 {
        let initial_slack = avail_main - used_main;
        if initial_slack > 0.0 {
            // Lock non-flex items
            var k: i64 = 0;
            while k < count {
                if flex_g.as_slice()[k] <= 0.0 {
                    frozen.as_mut_slice()[k] = true;
                }
                k += 1;
            }
            var iter: i64 = 0;
            while iter < count + 1 {
                var sum_flex: f64 = 0.0;
                var fixed_sum: f64 = 0.0;
                var m: i64 = 0;
                while m < count {
                    if frozen.as_slice()[m] {
                        fixed_sum += alloc_main.as_slice()[m];
                    } else {
                        sum_flex += flex_g.as_slice()[m];
                    }
                    m += 1;
                }
                let rem_space = zui_abi.f64_max(0.0, avail_main - fixed_sum);
                if sum_flex <= 0.0 {
                    break;
                }
                var any_clamped = false;
                var p: i64 = 0;
                while p < count {
                    if !frozen.as_slice()[p] {
                        let share = rem_space * (flex_g.as_slice()[p] / sum_flex);
                        var target = share;
                        var clamped = false;
                        if target < min_main.as_slice()[p] {
                            target = min_main.as_slice()[p];
                            clamped = true;
                        }
                        if has_max_main.as_slice()[p] && target > max_main.as_slice()[p] {
                            target = max_main.as_slice()[p];
                            clamped = true;
                        }
                        alloc_main.as_mut_slice()[p] = target;
                        if clamped {
                            frozen.as_mut_slice()[p] = true;
                            any_clamped = true;
                        }
                    }
                    p += 1;
                }
                if !any_clamped {
                    break;
                }
                iter += 1;
            }
        } else if initial_slack < 0.0 {
            // Negative slack: if main axis is Scroll, preserve natural item sizes for scrolling;
            // otherwise shrink items with flex_shrink > 0 down to min_main iteratively.
            let main_overflow = if is_row { style.overflow_x } else { style.overflow_y };
            let allow_shrink = main_overflow match {
                OverflowMode.Scroll => { false }
                _ => { true }
            };
            if allow_shrink {
                var k: i64 = 0;
                while k < count {
                    if flex_s.as_slice()[k] <= 0.0 || base_main.as_slice()[k] <= min_main.as_slice()[k] {
                        frozen.as_mut_slice()[k] = true;
                    }
                    k += 1;
                }
                var iter: i64 = 0;
                while iter < count + 1 {
                    var total_now: f64 = 0.0;
                    var shrink_weight_sum: f64 = 0.0;
                    var m: i64 = 0;
                    while m < count {
                        total_now += alloc_main.as_slice()[m];
                        if !frozen.as_slice()[m] {
                            shrink_weight_sum += base_main.as_slice()[m] * flex_s.as_slice()[m];
                        }
                        m += 1;
                    }
                    let deficit = total_now - avail_main;
                    if deficit <= 0.0001 || shrink_weight_sum <= 0.0 {
                        break;
                    }
                    var any_clamped = false;
                    var p: i64 = 0;
                    while p < count {
                        if !frozen.as_slice()[p] {
                            let w_i = base_main.as_slice()[p] * flex_s.as_slice()[p];
                            let dec = deficit * (w_i / shrink_weight_sum);
                            let next_v = alloc_main.as_slice()[p] - dec;
                            if next_v <= min_main.as_slice()[p] {
                                alloc_main.as_mut_slice()[p] = min_main.as_slice()[p];
                                frozen.as_mut_slice()[p] = true;
                                any_clamped = true;
                            } else {
                                alloc_main.as_mut_slice()[p] = next_v;
                            }
                        }
                        p += 1;
                    }
                    if !any_clamped {
                        break;
                    }
                    iter += 1;
                }
            }
        }
    }

    // Pass C: Final child layout with resolved main sizes and cross alignment
    var child_w: Vec<f64> = Vec.new();
    var child_h: Vec<f64> = Vec.new();
    var content_main: f64 = total_gap;
    var max_cross: f64 = 0.0;
    var first_baseline: f64 = 0.0;
    var has_baseline = false;

    let stretch_cross = style.align_items match {
        AlignItems.Stretch => { cross_bounded }
        _ => { false }
    };

    var j: i64 = 0;
    while j < count {
        let cid = kids.as_slice()[j];
        let cstyle = tree.nodes.as_slice()[cid].style;
        let am = alloc_main.as_slice()[j];
        let cross_mode = if is_row { cstyle.height_mode } else { cstyle.width_mode };
        let should_stretch = stretch_cross && (size_mode_id(cross_mode) == size_mode_id(SizeMode.Auto));

        let child_c = if is_row {
            let ch_min = if should_stretch { cross_max } else { 0.0 };
            Constraints.new(am, am, true, ch_min, cross_max, cross_bounded)
        } else {
            let cw_min = if should_stretch { cross_max } else { 0.0 };
            Constraints.new(cw_min, cross_max, cross_bounded, am, am, true)
        };
        let cres = layout_node_internal(tree, cid, child_c, 0.0, 0.0, env, demands);
        child_w.push(cres.rect.w);
        child_h.push(cres.rect.h);
        content_main += if is_row { cres.rect.w } else { cres.rect.h };
        let cc = if is_row { cres.rect.h } else { cres.rect.w };
        if cc > max_cross {
            max_cross = cc;
        }
        if !has_baseline && cres.baseline > 0.0 {
            first_baseline = ins.top + cres.baseline;
            has_baseline = true;
        }
        j += 1;
    }

    // Compute final container outer size
    let inner_w = if is_row {
        inner_c.clamp_width(content_main)
    } else {
        inner_c.clamp_width(max_cross)
    };
    let inner_h = if is_row {
        inner_c.clamp_height(max_cross)
    } else {
        inner_c.clamp_height(content_main)
    };

    let outer_w = box_c.clamp_width(inner_w + ins.horizontal());
    let outer_h = box_c.clamp_height(inner_h + ins.vertical());
    let final_inner_w = zui_abi.f64_max(0.0, outer_w - ins.horizontal());
    let final_inner_h = zui_abi.f64_max(0.0, outer_h - ins.vertical());

    // Pass D: Position children according to justify_content & align_items
    let container_main = if is_row { final_inner_w } else { final_inner_h };
    let container_cross = if is_row { final_inner_h } else { final_inner_w };
    let extra_main = zui_abi.f64_max(0.0, container_main - content_main);

    var cursor: f64 = 0.0;
    var step_gap: f64 = gap;
    style.justify_content match {
        JustifyContent.Start => { cursor = 0.0; }
        JustifyContent.Center => { cursor = extra_main * 0.5; }
        JustifyContent.End => { cursor = extra_main; }
        JustifyContent.Between => {
            cursor = 0.0;
            if count > 1 {
                step_gap = gap + extra_main / f64(count - 1);
            }
        }
    };

    var p: i64 = 0;
    while p < count {
        let cid = kids.as_slice()[p];
        let cw = child_w.as_slice()[p];
        let ch = child_h.as_slice()[p];
        let c_main = if is_row { cw } else { ch };
        let c_cross = if is_row { ch } else { cw };

        var cross_off: f64 = 0.0;
        style.align_items match {
            AlignItems.Start => { cross_off = 0.0; }
            AlignItems.Center => { cross_off = (container_cross - c_cross) * 0.5; }
            AlignItems.End => { cross_off = container_cross - c_cross; }
            AlignItems.Stretch => { cross_off = 0.0; }
        };

        let cx = if is_row { origin_x + ins.left + cursor } else { origin_x + ins.left + cross_off };
        let cy = if is_row { origin_y + ins.top + cross_off } else { origin_y + ins.top + cursor };
        translate_subtree(tree, cid, cx, cy);
        cursor += c_main + step_gap;
        p += 1;
    }

    let content_w = if is_row { content_main } else { max_cross };
    let content_h = if is_row { max_cross } else { content_main };
    let ov_x = content_w > final_inner_w + 0.001;
    let ov_y = content_h > final_inner_h + 0.001;
    let used_children = (!box_c.has_max_w || box_c.min_w != box_c.max_w)
        || (!box_c.has_max_h || box_c.min_h != box_c.max_h);

    let res = LayoutResult {
        rect: zui_abi.RectF.new(origin_x, origin_y, outer_w, outer_h),
        baseline: if has_baseline { first_baseline } else { outer_h },
        content_size: zui_abi.SizeF.new(content_w, content_h),
        overflow_x: ov_x,
        overflow_y: ov_y,
        used_child_metrics: used_children,
        env_rev: env.rev,
    };
    tree.nodes.as_mut_slice()[node_id].result = res;
    return res;
}

fn layout_node_internal(
    tree: LayoutTree~,
    node_id: i64,
    incoming: Constraints,
    origin_x: f64,
    origin_y: f64,
    env: zui_abi.LayoutEnv^,
    demands: Vec<ViewportDemand>~,
) -> LayoutResult {
    let style = tree.nodes.as_slice()[node_id].style;
    let kind = tree.nodes.as_slice()[node_id].kind;
    let box_c = constrain_node_bounds(style, incoming);
    tree.nodes.as_mut_slice()[node_id].last_constraints = incoming;

    kind match {
        LayoutKind.Row => {
            return layout_flex_container(tree, node_id, true, box_c, origin_x, origin_y, env, demands);
        }
        LayoutKind.Col => {
            return layout_flex_container(tree, node_id, false, box_c, origin_x, origin_y, env, demands);
        }
        LayoutKind.Stack => {
            let ins = node_total_insets(style);
            let inner_c = box_c.deflate(ins);
            let kids = tree.copy_children(node_id);
            var max_w: f64 = 0.0;
            var max_h: f64 = 0.0;
            var base: f64 = 0.0;
            var i: i64 = 0;
            while i < kids.len() {
                let cid = kids.as_slice()[i];
                let cres = layout_node_internal(tree, cid, inner_c, origin_x + ins.left, origin_y + ins.top, env, demands);
                max_w = zui_abi.f64_max(max_w, cres.rect.w);
                max_h = zui_abi.f64_max(max_h, cres.rect.h);
                if i == 0 { base = ins.top + cres.baseline; }
                i += 1;
            }
            let outer_w = box_c.clamp_width(max_w + ins.horizontal());
            let outer_h = box_c.clamp_height(max_h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, outer_w, outer_h),
                baseline: if base > 0.0 { base } else { outer_h },
                content_size: zui_abi.SizeF.new(max_w, max_h),
                overflow_x: max_w > zui_abi.f64_max(0.0, outer_w - ins.horizontal()) + 0.001,
                overflow_y: max_h > zui_abi.f64_max(0.0, outer_h - ins.vertical()) + 0.001,
                used_child_metrics: true,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.Leaf => {
            let ins = node_total_insets(style);
            let intr = tree.nodes.as_slice()[node_id].intrinsic_size;
            let base = tree.nodes.as_slice()[node_id].baseline;
            let w = box_c.clamp_width(intr.w + ins.horizontal());
            let h = box_c.clamp_height(intr.h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, w, h),
                baseline: if base > 0.0 { ins.top + base } else { h },
                content_size: intr,
                overflow_x: false,
                overflow_y: false,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.Text => {
            // Cross-axis dependency (§4.3): width constraint wraps text and increases height.
            let ins = node_total_insets(style);
            let inner_c = box_c.deflate(ins);
            let intr = tree.nodes.as_slice()[node_id].intrinsic_size;
            let line_h = if style.line_height > 0.0 { style.line_height } else { zui_abi.f64_max(1.0, intr.h) };
            let base = tree.nodes.as_slice()[node_id].baseline;

            var eff_w = intr.w;
            var lines: f64 = 1.0;
            if inner_c.has_max_w && inner_c.max_w > 0.0 && intr.w > inner_c.max_w && !style.truncate {
                eff_w = inner_c.max_w;
                lines = zui_abi.f64_ceil(intr.w / inner_c.max_w);
            } else if inner_c.has_max_w && intr.w > inner_c.max_w && style.truncate {
                eff_w = inner_c.max_w;
                lines = 1.0;
            }
            let content_h = lines * line_h;
            let w = box_c.clamp_width(eff_w + ins.horizontal());
            let h = box_c.clamp_height(content_h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, w, h),
                baseline: if base > 0.0 { ins.top + base } else { ins.top + line_h * 0.8 },
                content_size: zui_abi.SizeF.new(eff_w, content_h),
                overflow_x: style.truncate && intr.w > eff_w + 0.001,
                overflow_y: content_h > zui_abi.f64_max(0.0, h - ins.vertical()) + 0.001,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.Split => {
            let ins = node_total_insets(style);
            let inner_c = box_c.deflate(ins);
            let cfg = tree.nodes.as_slice()[node_id].split;
            let kids = tree.copy_children(node_id);

            let inner_w = if inner_c.has_max_w { inner_c.max_w } else { inner_c.min_w };
            let inner_h = if inner_c.has_max_h { inner_c.max_h } else { inner_c.min_h };
            let is_horiz = cfg.axis match {
                SplitAxis.Horizontal => { true }
                SplitAxis.Vertical => { false }
            };
            let total_axis = if is_horiz { inner_w } else { inner_h };
            let panes = compute_split_panes(total_axis, cfg);

            if kids.len() >= 1 {
                let c0 = if is_horiz {
                    Constraints.tight(panes.first_extent, inner_h)
                } else {
                    Constraints.tight(inner_w, panes.first_extent)
                };
                let _ = layout_node_internal(tree, kids.as_slice()[0], c0, origin_x + ins.left, origin_y + ins.top, env, demands);
            }
            if kids.len() >= 2 {
                let offset = panes.first_extent + panes.divider_extent;
                let c1 = if is_horiz {
                    Constraints.tight(panes.second_extent, inner_h)
                } else {
                    Constraints.tight(inner_w, panes.second_extent)
                };
                let x1 = if is_horiz { origin_x + ins.left + offset } else { origin_x + ins.left };
                let y1 = if is_horiz { origin_y + ins.top } else { origin_y + ins.top + offset };
                let _ = layout_node_internal(tree, kids.as_slice()[1], c1, x1, y1, env, demands);
            }

            let outer_w = box_c.clamp_width(inner_w + ins.horizontal());
            let outer_h = box_c.clamp_height(inner_h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, outer_w, outer_h),
                baseline: outer_h,
                content_size: zui_abi.SizeF.new(inner_w, inner_h),
                overflow_x: false,
                overflow_y: false,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.ScrollViewport => {
            let ins = node_total_insets(style);
            let inner_c = box_c.deflate(ins);
            let kids = tree.copy_children(node_id);
            let vp_w = if inner_c.has_max_w { inner_c.max_w } else { inner_c.min_w };
            let vp_h = if inner_c.has_max_h { inner_c.max_h } else { inner_c.min_h };

            let scroll_x_on = overflow_mode_id(style.overflow_x) == overflow_mode_id(OverflowMode.Scroll);
            let scroll_y_on = overflow_mode_id(style.overflow_y) == overflow_mode_id(OverflowMode.Scroll);

            // Give child unbounded extent along scrolling axis so content measures naturally.
            let child_c = Constraints.new(
                0.0,
                vp_w,
                !scroll_x_on && inner_c.has_max_w,
                0.0,
                vp_h,
                !scroll_y_on && inner_c.has_max_h,
            );

            var content_w: f64 = 0.0;
            var content_h: f64 = 0.0;
            var sx = tree.nodes.as_slice()[node_id].scroll.scroll_x;
            var sy = tree.nodes.as_slice()[node_id].scroll.scroll_y;
            if kids.len() >= 1 {
                let cid = kids.as_slice()[0];
                let cres = layout_node_internal(tree, cid, child_c, 0.0, 0.0, env, demands);
                content_w = cres.rect.w;
                content_h = cres.rect.h;
                // High-precision f64 scroll offset subtraction before placing child in viewport coordinates.
                let max_sx = zui_abi.f64_max(0.0, content_w - vp_w);
                let max_sy = zui_abi.f64_max(0.0, content_h - vp_h);
                sx = zui_abi.f64_clamp(sx, 0.0, max_sx);
                sy = zui_abi.f64_clamp(sy, 0.0, max_sy);
                translate_subtree(tree, cid, origin_x + ins.left - sx, origin_y + ins.top - sy);
            }

            tree.nodes.as_mut_slice()[node_id].scroll = ScrollState {
                scroll_x: sx,
                scroll_y: sy,
                viewport_w: vp_w,
                viewport_h: vp_h,
                content_w: content_w,
                content_h: content_h,
            };

            let outer_w = box_c.clamp_width(vp_w + ins.horizontal());
            let outer_h = box_c.clamp_height(vp_h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, outer_w, outer_h),
                baseline: outer_h,
                content_size: zui_abi.SizeF.new(content_w, content_h),
                overflow_x: content_w > vp_w + 0.001,
                overflow_y: content_h > vp_h + 0.001,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.VirtualList => {
            // §4.3: Measure sticky header first, arrange visible body in remaining height,
            // and report `ViewportDemand` if visible window is not covered by materialized items.
            let ins = node_total_insets(style);
            let inner_c = box_c.deflate(ins);
            let cfg = tree.nodes.as_slice()[node_id].vlist;
            let total_h = cfg.total_content_height();

            let vp_w = if inner_c.has_max_w { inner_c.max_w } else { inner_c.min_w };
            let vp_h = if inner_c.has_max_h { inner_c.max_h } else { zui_abi.f64_max(inner_c.min_h, total_h) };

            let sticky_h = zui_abi.f64_clamp(cfg.sticky_header_height, 0.0, vp_h);
            let body_h = zui_abi.f64_max(0.0, vp_h - sticky_h);
            let item_h = zui_abi.f64_max(1.0, cfg.estimated_item_height);
            let scroll_y = zui_abi.f64_max(0.0, cfg.scroll_offset_y);

            let req_start = zui_abi.i64_clamp(i64(zui_abi.f64_floor(scroll_y / item_h)), 0, cfg.total_items);
            let req_end = zui_abi.i64_clamp(i64(zui_abi.f64_ceil((scroll_y + body_h) / item_h)), req_start, cfg.total_items);
            let pref_start = zui_abi.i64_clamp(
                i64(zui_abi.f64_floor(zui_abi.f64_max(0.0, scroll_y - cfg.prefetch_before) / item_h)),
                0,
                cfg.total_items,
            );
            let pref_end = zui_abi.i64_clamp(
                i64(zui_abi.f64_ceil((scroll_y + body_h + cfg.prefetch_after) / item_h)),
                pref_start,
                cfg.total_items,
            );

            // Layout any materialized children using high-precision f64 offset subtraction.
            let kids = tree.copy_children(node_id);
            var ki: i64 = 0;
            while ki < kids.len() {
                let cid = kids.as_slice()[ki];
                let item_idx = cfg.materialized_start + ki;
                let item_content_y = f64(item_idx) * item_h;
                let local_y = origin_y + ins.top + sticky_h + (item_content_y - scroll_y);
                let item_c = Constraints.new(vp_w, vp_w, true, item_h, item_h, true);
                let _ = layout_node_internal(tree, cid, item_c, origin_x + ins.left, local_y, env, demands);
                ki += 1;
            }

            // Determine visible coverage gap against [materialized_start, materialized_end)
            let covered = (req_end <= req_start)
                || (cfg.materialized_start <= req_start && cfg.materialized_end >= req_end);
            if !covered {
                var miss_start = req_start;
                var miss_end = req_end;
                if cfg.materialized_end > cfg.materialized_start {
                    if cfg.materialized_start <= req_start && cfg.materialized_end > req_start {
                        miss_start = cfg.materialized_end;
                    } else if cfg.materialized_end >= req_end && cfg.materialized_start < req_end {
                        miss_end = cfg.materialized_start;
                    }
                }
                let avail_env = env.available_content_rect();
                let occ_bottom = zui_abi.f64_max(0.0, env.viewport.bottom() - avail_env.bottom());
                demands.push(ViewportDemand {
                    list_node_id: node_id,
                    list_id: cfg.list_id,
                    source_rev: cfg.source_rev,
                    constraint_rev: cfg.constraint_rev,
                    font_rev: cfg.font_rev,
                    env_rev: env.rev,
                    available_rect: zui_abi.RectF.new(origin_x + ins.left, origin_y + ins.top + sticky_h, vp_w, body_h),
                    occluded_bottom: occ_bottom,
                    anchor_item_index: cfg.anchor_item_index,
                    required_start: req_start,
                    required_end: req_end,
                    prefetch_start: pref_start,
                    prefetch_end: pref_end,
                    missing_start: miss_start,
                    missing_end: miss_end,
                });
            }

            let outer_w = box_c.clamp_width(vp_w + ins.horizontal());
            let outer_h = box_c.clamp_height(vp_h + ins.vertical());
            let res = LayoutResult {
                rect: zui_abi.RectF.new(origin_x, origin_y, outer_w, outer_h),
                baseline: outer_h,
                content_size: zui_abi.SizeF.new(vp_w, total_h),
                overflow_x: false,
                overflow_y: total_h > vp_h + 0.001,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
        LayoutKind.Popup => {
            let anchor = tree.nodes.as_slice()[node_id].popup_anchor;
            let intr = tree.nodes.as_slice()[node_id].intrinsic_size;
            let placed = resolve_popup_in_surface(anchor, intr, env);
            let kids = tree.copy_children(node_id);
            let ins = node_total_insets(style);
            let inner = placed.inset(ins);
            let child_c = Constraints.loose(inner.w, inner.h);
            var i: i64 = 0;
            while i < kids.len() {
                let _ = layout_node_internal(tree, kids.as_slice()[i], child_c, inner.x, inner.y, env, demands);
                i += 1;
            }
            let res = LayoutResult {
                rect: placed,
                baseline: placed.h,
                content_size: zui_abi.SizeF.new(inner.w, inner.h),
                overflow_x: false,
                overflow_y: false,
                used_child_metrics: false,
                env_rev: env.rev,
            };
            tree.nodes.as_mut_slice()[node_id].result = res;
            return res;
        }
    };
    return LayoutResult.zero();
}

// Single-pass layout rooted at `root_id` respecting `env.available_content_rect()` (single-deduction occlusion).
pub fn layout_tree(
    tree: LayoutTree~,
    root_id: i64,
    env: zui_abi.LayoutEnv^,
) -> LayoutResult {
    let avail = env.available_content_rect();
    let root_c = Constraints.tight(avail.w, avail.h);
    var demands: Vec<ViewportDemand> = Vec.new();
    return layout_node_internal(tree, root_id, root_c, avail.x, avail.y, env, demands~);
}

// Layout with explicit custom constraints (e.g., unbounded-axis tests or intrinsic sizing probes).
pub fn layout_node_with_constraints(
    tree: LayoutTree~,
    root_id: i64,
    constraints: Constraints,
    env: zui_abi.LayoutEnv^,
) -> LayoutResult {
    var demands: Vec<ViewportDemand> = Vec.new();
    return layout_node_internal(tree, root_id, constraints, 0.0, 0.0, env, demands~);
}

pub struct LayoutPassReport {
    pub pass_count: i32,
    pub converged: bool,
    pub stopped_no_progress: bool,
    pub demands: Vec<ViewportDemand>,
}

fn demands_identical(a: [ViewportDemand]^, b: [ViewportDemand]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if !a[i].same_request(b[i]) {
            return false;
        }
        i += 1;
    }
    return true;
}

// Bounded 2-pass local layout completion for VirtualList `ViewportDemand` (v0.6.2 §4.3).
// - Pass 1 runs initial layout from `root_id` and collects any `ViewportDemand` coverage gaps.
// - If demands are empty, converges immediately in 1 pass.
// - Otherwise calls projection callback `fulfill` (direct positional parameter per ZIL #317)
//   to materialize missing rows, then re-layouts only affected subtrees locally on Pass 2.
// - Stops immediately on convergence, on no-progress (identical demands & revisions), or when
//   `max_passes` budget (default 2) is reached.
pub fn layout_tree_with_demands<F: Fn~(LayoutTree~, [ViewportDemand]^) -> bool>(
    tree: LayoutTree~,
    root_id: i64,
    env: zui_abi.LayoutEnv^,
    max_passes: i32,
    var fulfill: F,
) -> LayoutPassReport {
    let budget = if max_passes > 0 { max_passes } else { 2 };
    let avail = env.available_content_rect();
    let root_c = Constraints.tight(avail.w, avail.h);

    var prev_demands: Vec<ViewportDemand> = Vec.new();
    let _ = layout_node_internal(tree, root_id, root_c, avail.x, avail.y, env, prev_demands~);
    if prev_demands.len() == 0 {
        return LayoutPassReport {
            pass_count: 1,
            converged: true,
            stopped_no_progress: false,
            demands: prev_demands,
        };
    }

    var pass: i32 = 1;
    while pass < budget {
        let made_change = fulfill(tree, prev_demands.as_slice());
        // Local re-layout pass on affected VirtualList subtrees (and parent if used_child_metrics)
        var next_demands: Vec<ViewportDemand> = Vec.new();
        var i: i64 = 0;
        while i < prev_demands.len() {
            let nid = prev_demands.as_slice()[i].list_node_id;
            let cached_c = tree.nodes.as_slice()[nid].last_constraints;
            let prev_rect = tree.nodes.as_slice()[nid].result.rect;
            let _ = layout_node_internal(tree, nid, cached_c, prev_rect.x, prev_rect.y, env, next_demands~);
            i += 1;
        }
        pass += 1;

        if next_demands.len() == 0 {
            return LayoutPassReport {
                pass_count: pass,
                converged: true,
                stopped_no_progress: false,
                demands: next_demands,
            };
        }
        if !made_change || demands_identical(prev_demands.as_slice(), next_demands.as_slice()) {
            return LayoutPassReport {
                pass_count: pass,
                converged: false,
                stopped_no_progress: true,
                demands: next_demands,
            };
        }
        prev_demands = next_demands;
    }

    return LayoutPassReport {
        pass_count: pass,
        converged: false,
        stopped_no_progress: false,
        demands: prev_demands,
    };
}

// ============================================================================
// PART 4: Responsive Compact-Density Chrome & Toolbar Metrics
// ============================================================================

pub enum ChromeDensity {
    Regular,
    Compact,
}

pub fn density_for_width(viewport_w: f64) -> ChromeDensity {
    if viewport_w < 780.0 {
        return ChromeDensity.Compact;
    }
    return ChromeDensity.Regular;
}

impl ChromeDensity {
    pub fn is_compact(self^) -> bool {
        self.* match {
            ChromeDensity.Compact => { return true; }
            ChromeDensity.Regular => { return false; }
        };
        return false;
    }

    pub fn eq(self^, other: ChromeDensity) -> bool {
        return self.is_compact() == other.is_compact();
    }
}

pub struct ToolbarMetrics {
    pub density: ChromeDensity,
    pub margin_x: f64,
    pub toolbar_h: f64,
    pub filter_bar_h: f64,
    pub button_pad_x: f64,
    pub control_gap: f64,
    pub font_size: f64,
    pub search_w: f64,
    pub btn_filter_w: f64,
    pub btn_locate_w: f64,
    pub btn_swap_w: f64,
    pub btn_copy_w: f64,
    pub btn_theme_w: f64,
    pub btn_popup_w: f64,
    pub checkbox_diff_w: f64,
    pub checkbox_fail_w: f64,
}

pub fn compute_toolbar_metrics(viewport_w: f64) -> ToolbarMetrics {
    let density = density_for_width(viewport_w);
    if density.is_compact() {
        return ToolbarMetrics {
            density: ChromeDensity.Compact,
            margin_x: 10.0,
            toolbar_h: 32.0,
            filter_bar_h: 28.0,
            button_pad_x: 6.0,
            control_gap: 4.0,
            font_size: 12.0,
            search_w: 124.0,
            btn_filter_w: 42.0,
            btn_locate_w: 54.0,
            btn_swap_w: 46.0,
            btn_copy_w: 46.0,
            btn_theme_w: 46.0,
            btn_popup_w: 46.0,
            checkbox_diff_w: 80.0,
            checkbox_fail_w: 80.0,
        };
    }
    return ToolbarMetrics {
        density: ChromeDensity.Regular,
        margin_x: 10.0,
        toolbar_h: 36.0,
        filter_bar_h: 32.0,
        button_pad_x: 10.0,
        control_gap: 6.0,
        font_size: 13.0,
        search_w: 200.0,
        btn_filter_w: 64.0,
        btn_locate_w: 84.0,
        btn_swap_w: 74.0,
        btn_copy_w: 84.0,
        btn_theme_w: 84.0,
        btn_popup_w: 84.0,
        checkbox_diff_w: 112.0,
        checkbox_fail_w: 104.0,
    };
}

fn push_slice_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn push_nonneg_i64_digits(dst: Vec<u8>~, val: i64) {
    let clamped = if val < 0 { 0 } else { val };
    if clamped == 0 {
        dst.push(48u8);
        return;
    }
    var rev: Vec<u8> = Vec.new();
    var x = clamped;
    while x > 0 {
        rev.push(u8(48 + (x % 10)));
        x = x / 10;
    }
    var i = rev.len() - 1;
    while i >= 0 {
        dst.push(rev.as_slice()[i]);
        i -= 1;
    }
}

// Build canonical ZSS sized token string `"<prefix> w-<w> h-<h>"` (or `"w-<w> h-<h>"` if prefix is empty)
// so construction-time and update-time style tokens stay 100% aligned across density transitions.
pub fn format_sized_tokens(prefix: [u8]^, w: f64, h: f64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if prefix.len() > 0 {
        push_slice_bytes(out~, prefix);
        out.push(32u8);
    }
    push_slice_bytes(out~, "w-");
    push_nonneg_i64_digits(out~, i64(zui_abi.f64_floor(zui_abi.f64_max(0.0, w + 0.5))));
    push_slice_bytes(out~, " h-");
    push_nonneg_i64_digits(out~, i64(zui_abi.f64_floor(zui_abi.f64_max(0.0, h + 0.5))));
    return out;
}

impl ToolbarMetrics {
    pub fn is_compact(self^) -> bool {
        return self.density.is_compact();
    }

    // Horizontal span from left viewport edge through the rightmost toolbar button (popup):
    // margin_x + search + gap + filter + gap + locate + gap + swap + gap + copy + gap + theme + gap + popup.
    pub fn toolbar_controls_width(self^) -> f64 {
        return self.margin_x
            + self.search_w
            + self.control_gap + self.btn_filter_w
            + self.control_gap + self.btn_locate_w
            + self.control_gap + self.btn_swap_w
            + self.control_gap + self.btn_copy_w
            + self.control_gap + self.btn_theme_w
            + self.control_gap + self.btn_popup_w;
    }

    // Remaining horizontal room for the match-count badge inside `viewport_w` after
    // `toolbar_controls_width()`, the gap before the badge, and right `margin_x`.
    pub fn badge_avail_width(self^, viewport_w: f64) -> f64 {
        return zui_abi.f64_max(0.0, viewport_w - self.toolbar_controls_width() - self.control_gap - self.margin_x);
    }

    // Horizontal span from left viewport edge through both filter-bar checkboxes.
    pub fn filter_controls_width(self^) -> f64 {
        return self.margin_x + self.checkbox_diff_w + self.control_gap + self.checkbox_fail_w;
    }

    // Remaining horizontal room for the filter-bar scope hint inside `viewport_w`.
    pub fn filter_hint_avail_width(self^, viewport_w: f64) -> f64 {
        return zui_abi.f64_max(0.0, viewport_w - self.filter_controls_width() - self.control_gap - self.margin_x);
    }

    // Canonical ZSS token prefixes shared by construction and in-place resize updates
    // so compact/regular buttons and filter-bar checkboxes stay aligned without rebuilding.
    pub fn button_style_prefix(self^, primary: bool) -> [u8]^ {
        if self.is_compact() {
            return if primary { "Act px-6 py-4 fs-12 lh-16" } else { "Sec px-6 py-4 fs-12 lh-16" };
        }
        return if primary { "Act px-10 py-6 fs-13 lh-18" } else { "Sec px-10 py-6 fs-13 lh-18" };
    }

    pub fn checkbox_style_prefix(self^) -> [u8]^ {
        if self.is_compact() {
            return "px-4 py-2 fs-12 lh-16";
        }
        return "px-4 py-2 fs-13 lh-18";
    }

    pub fn toolbar_row_tokens(self^) -> [u8]^ {
        if self.is_compact() {
            return "p-4 gap-4 items-center";
        }
        return "p-4 gap-6 items-center";
    }

    pub fn filter_bar_row_tokens(self^) -> [u8]^ {
        if self.is_compact() {
            return "px-4 py-2 gap-4 items-center";
        }
        return "px-6 py-2 gap-6 items-center";
    }
}

