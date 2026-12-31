// ZUI Shared ABI: Color spaces (LinearRgba premultiplied, Srgb8, Oklch),
// sRGB transfer function (white at 0.5 coverage over black -> sRGB 188, v0.6.2 §5.4),
// OKLCH -> linear sRGB gamut mapping & WCAG contrast ratio (v0.6.2 §4.2).

import geom;

pub struct Srgb8 {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: u8,
}

impl Srgb8 {
    pub fn rgba(r: u8, g: u8, b: u8, a: u8) -> Srgb8 { return Srgb8 { r: r, g: g, b: b, a: a }; }
    pub fn rgb(r: u8, g: u8, b: u8) -> Srgb8 { return Srgb8 { r: r, g: g, b: b, a: 255u8 }; }
    pub fn transparent() -> Srgb8 { return Srgb8 { r: 0u8, g: 0u8, b: 0u8, a: 0u8 }; }
    pub fn eq(self^, other: Srgb8) -> bool {
        return self.r == other.r && self.g == other.g && self.b == other.b && self.a == other.a;
    }
}

// Premultiplied linear-light RGBA used by DrawList, RenderPlan, and software compositing.
pub struct LinearRgba {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

pub fn srgb_channel_to_linear(c: f64) -> f64 {
    let x = geom.f64_clamp(c, 0.0, 1.0);
    if x <= 0.04045 {
        return x / 12.92;
    }
    return geom.f64_pow((x + 0.055) / 1.055, 2.4);
}

pub fn linear_channel_to_srgb(c: f64) -> f64 {
    let x = geom.f64_clamp(c, 0.0, 1.0);
    if x <= 0.0031308 {
        return x * 12.92;
    }
    return 1.055 * geom.f64_pow(x, 1.0 / 2.4) - 0.055;
}

pub fn srgb_u8_to_linear(v: u8) -> f32 {
    return f32(srgb_channel_to_linear(f64(v) / 255.0));
}

pub fn linear_to_srgb_u8(v: f32) -> u8 {
    let s = linear_channel_to_srgb(f64(v));
    let q = i64(geom.f64_round(s * 255.0));
    return u8(geom.i64_clamp(q, 0, 255));
}

impl LinearRgba {
    pub fn transparent() -> LinearRgba { return LinearRgba { r: 0.0f32, g: 0.0f32, b: 0.0f32, a: 0.0f32 }; }
    pub fn from_straight(r: f32, g: f32, b: f32, a: f32) -> LinearRgba {
        let ca = geom.f32_clamp(a, 0.0f32, 1.0f32);
        return LinearRgba {
            r: geom.f32_clamp(r, 0.0f32, 1.0f32) * ca,
            g: geom.f32_clamp(g, 0.0f32, 1.0f32) * ca,
            b: geom.f32_clamp(b, 0.0f32, 1.0f32) * ca,
            a: ca,
        };
    }
    pub fn from_srgb8_straight(c: Srgb8) -> LinearRgba {
        let a = f32(f64(c.a) / 255.0);
        return LinearRgba.from_straight(
            srgb_u8_to_linear(c.r),
            srgb_u8_to_linear(c.g),
            srgb_u8_to_linear(c.b),
            a,
        );
    }
    pub fn scale_alpha(self^, factor: f32) -> LinearRgba {
        let f = geom.f32_clamp(factor, 0.0f32, 1.0f32);
        return LinearRgba { r: self.r * f, g: self.g * f, b: self.b * f, a: self.a * f };
    }
    // Premultiplied linear source-over: out = src + dst * (1 - src.a)
    pub fn over(self^, dst: LinearRgba) -> LinearRgba {
        let inv = 1.0f32 - self.a;
        return LinearRgba {
            r: self.r + dst.r * inv,
            g: self.g + dst.g * inv,
            b: self.b + dst.b * inv,
            a: self.a + dst.a * inv,
        };
    }
    // Convert premultiplied linear-light back to straight sRGB8 for display output.
    pub fn to_srgb8_straight(self^) -> Srgb8 {
        let a = geom.f32_clamp(self.a, 0.0f32, 1.0f32);
        let out_a = u8(geom.i64_clamp(i64(geom.f64_round(f64(a) * 255.0)), 0, 255));
        if a <= 0.00001f32 {
            return Srgb8.transparent();
        }
        let inv_a = 1.0f32 / a;
        return Srgb8 {
            r: linear_to_srgb_u8(self.r * inv_a),
            g: linear_to_srgb_u8(self.g * inv_a),
            b: linear_to_srgb_u8(self.b * inv_a),
            a: out_a,
        };
    }
    // Relative luminance (BT.709 / WCAG 2.x) on straight linear RGB.
    pub fn luminance(self^) -> f64 {
        if self.a <= 0.00001f32 { return 0.0; }
        let inv = 1.0 / f64(self.a);
        return 0.2126 * f64(self.r) * inv + 0.7152 * f64(self.g) * inv + 0.0722 * f64(self.b) * inv;
    }
}

pub fn contrast_ratio(fg: LinearRgba, bg: LinearRgba) -> f64 {
    let l1 = fg.luminance();
    let l2 = bg.luminance();
    let hi = geom.f64_max(l1, l2);
    let lo = geom.f64_min(l1, l2);
    return (hi + 0.05) / (lo + 0.05);
}

// OKLCH perceptual color space (Björn Ottosson) for ZSS semantic theme ramps (§4.2).
pub struct Oklch {
    pub l: f64,
    pub c: f64,
    pub h_deg: f64,
    pub a: f64,
}

struct LinearRgbUnclamped {
    r: f64,
    g: f64,
    b: f64,
}

fn oklch_to_linear_unclamped(l: f64, c: f64, h_rad: f64) -> LinearRgbUnclamped {
    let a = c * geom.f64_cos(h_rad);
    let b = c * geom.f64_sin(h_rad);

    let l_ = l + 0.3963377774 * a + 0.2158037573 * b;
    let m_ = l - 0.1055613458 * a - 0.0638541728 * b;
    let s_ = l - 0.0894841775 * a - 1.2914855480 * b;

    let ll = l_ * l_ * l_;
    let mm = m_ * m_ * m_;
    let ss = s_ * s_ * s_;

    return LinearRgbUnclamped {
        r: 4.0767416621 * ll - 3.3077115913 * mm + 0.2309699292 * ss,
        g: -1.2684380046 * ll + 2.6097574011 * mm - 0.3413193965 * ss,
        b: -0.0041960863 * ll - 0.7034186147 * mm + 1.7076147010 * ss,
    };
}

fn in_srgb_gamut(rgb: LinearRgbUnclamped) -> bool {
    return rgb.r >= 0.0 && rgb.r <= 1.0 && rgb.g >= 0.0 && rgb.g <= 1.0 && rgb.b >= 0.0 && rgb.b <= 1.0;
}

impl Oklch {
    pub fn new(l: f64, c: f64, h_deg: f64, a: f64) -> Oklch {
        return Oklch {
            l: geom.f64_clamp(l, 0.0, 1.0),
            c: geom.f64_max(0.0, c),
            h_deg: h_deg,
            a: geom.f64_clamp(a, 0.0, 1.0),
        };
    }

    // Gamut-mapped conversion from OKLCH to premultiplied linear sRGB (binary-searches chroma).
    pub fn to_linear_rgba(self^) -> LinearRgba {
        let l = geom.f64_clamp(self.l, 0.0, 1.0);
        if l <= 0.0001 {
            return LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, f32(self.a));
        }
        if l >= 0.9999 {
            return LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, f32(self.a));
        }
        let h_rad = self.h_deg * 0.017453292519943295;
        let direct = oklch_to_linear_unclamped(l, self.c, h_rad);
        if in_srgb_gamut(direct) {
            return LinearRgba.from_straight(f32(direct.r), f32(direct.g), f32(direct.b), f32(self.a));
        }
        var lo: f64 = 0.0;
        var hi: f64 = self.c;
        var iter: i32 = 0;
        while iter < 16 {
            let mid = (lo + hi) * 0.5;
            let probe = oklch_to_linear_unclamped(l, mid, h_rad);
            if in_srgb_gamut(probe) {
                lo = mid;
            } else {
                hi = mid;
            }
            iter += 1;
        }
        let mapped = oklch_to_linear_unclamped(l, lo, h_rad);
        return LinearRgba.from_straight(
            f32(geom.f64_clamp(mapped.r, 0.0, 1.0)),
            f32(geom.f64_clamp(mapped.g, 0.0, 1.0)),
            f32(geom.f64_clamp(mapped.b, 0.0, 1.0)),
            f32(self.a),
        );
    }
}
