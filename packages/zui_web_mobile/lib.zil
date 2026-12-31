// ZUI Cross-Platform Web/Wasm32, Apple (macOS/iOS/Metal), and Android Adapter & Lowering Package
// (`zui_web_mobile` — v0.6.2 §0.4, §4.5, §5.4, §5.6-§5.7, §6.4-§6.5, GM Rules #1-#4).
// Canonical single-module export (`import zui_web_mobile;`, ZIL-MOD-DEDUP compliant).
//
// Sections:
//   1. Binary Wire Helpers & Wasm32 `bytes-v1` 64 KiB 16-Byte-Aligned DrawList Handoff
//   2. WebGPU Backend Lowering (`WebGpuBackend`) & Web Accessible DOM (`WebA11yProjection`) & `WebHost`
//   3. Apple Metal Backend Lowering (`MetalBackend`) & macOS AppKit / iOS UIKit Adapter (`AppleHost`)
//   4. Android Adapter (`AndroidHost`: SurfaceHolder sync detach, InputConnection nested batch,
//      multi-touch by pointerId, 2.625x DPI snapping, virtual A11y, Process-Kill Recovery)

import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import std.string;
import std.utf8;

pub fn package_version() -> u32 {
    return 602u32;
}

// ============================================================================
// SECTION 1: Binary Wire Helpers & Wasm32 `bytes-v1` 64 KiB Handoff Window
// ============================================================================

pub fn wasm_bytes_v1_window_size() -> i64 { return 65536; }
pub fn wasm_bytes_v1_align() -> i64 { return 16; }
pub fn wasm_packet_magic() -> u32 { return 1515538737u32; } // 'Z','U','I','1' (0x5A554931)
pub fn recovery_snapshot_magic() -> u32 { return 1515344689u32; } // 'Z','R','C','1' (0x5A524331)

pub enum WasmPacketError {
    WindowOverflow,
    InvalidMagic,
    InvalidVersion,
    TruncatedPacket,
    UnalignedHeader,
    UnsupportedOpTag,
    ChecksumMismatch,
}

fn push_u8(out: Vec<u8>~, v: u8) {
    out.push(v);
}

fn push_u32_le(out: Vec<u8>~, v: u32) {
    out.push((v & 255u32):>u8);
    out.push(((v >> 8u32) & 255u32):>u8);
    out.push(((v >> 16u32) & 255u32):>u8);
    out.push(((v >> 24u32) & 255u32):>u8);
}

fn push_i32_le(out: Vec<u8>~, v: i32) {
    let u: u32 = if v >= 0 {
        v:>u32
    } else {
        // Two's complement bit encoding without wrapping UB.
        let mag: u64 = (0i64 - (v:>i64)):>u64;
        ((4294967296u64 - mag) & 4294967295u64):>u32
    };
    push_u32_le(out, u);
}

fn push_u64_le(out: Vec<u8>~, v: u64) {
    push_u32_le(out, (v & 4294967295u64):>u32);
    push_u32_le(out, ((v >> 32u64) & 4294967295u64):>u32);
}

fn push_i64_le(out: Vec<u8>~, v: i64) {
    if v >= 0 {
        push_u64_le(out, v:>u64);
    } else {
        let low_neg: u64 = (0i64 - (v + 1i64)):>u64;
        let bits: u64 = 18446744073709551615u64 - low_neg;
        push_u64_le(out, bits);
    }
}

fn f64_to_q16(v: f64) -> i64 {
    return i64(zui_abi.f64_round(v * 65536.0));
}

fn q16_to_f64(q: i64) -> f64 {
    return f64(q) / 65536.0;
}

fn f32_to_q16(v: f32) -> i32 {
    return i32(i64(zui_abi.f64_round(f64(v) * 65536.0)));
}

fn q16_to_f32(q: i32) -> f32 {
    return f32(f64(q) / 65536.0);
}

fn push_f64_q16(out: Vec<u8>~, v: f64) {
    push_i64_le(out, f64_to_q16(v));
}

fn push_f32_q16(out: Vec<u8>~, v: f32) {
    push_i32_le(out, f32_to_q16(v));
}

fn push_rect_f(out: Vec<u8>~, r: zui_abi.RectF) {
    push_f64_q16(out, r.x);
    push_f64_q16(out, r.y);
    push_f64_q16(out, r.w);
    push_f64_q16(out, r.h);
}

fn push_radii_f(out: Vec<u8>~, rad: zui_abi.CornerRadiiF) {
    push_f64_q16(out, rad.tl);
    push_f64_q16(out, rad.tr);
    push_f64_q16(out, rad.br);
    push_f64_q16(out, rad.bl);
}

fn push_color(out: Vec<u8>~, c: zui_abi.LinearRgba) {
    push_f32_q16(out, c.r);
    push_f32_q16(out, c.g);
    push_f32_q16(out, c.b);
    push_f32_q16(out, c.a);
}

struct WireReader {
    pos: i64,
}

impl WireReader {
    fn new(start: i64) -> WireReader { return WireReader { pos: start }; }

    fn read_u8(self~, buf: [u8]^) -> u8!WasmPacketError {
        if self.pos + 1 > buf.len() { return .err(WasmPacketError.TruncatedPacket); }
        let b = buf[self.pos];
        self.pos += 1;
        return b;
    }

    fn read_u32_le(self~, buf: [u8]^) -> u32!WasmPacketError {
        if self.pos + 4 > buf.len() { return .err(WasmPacketError.TruncatedPacket); }
        let b0 = buf[self.pos]:>u32;
        let b1 = buf[self.pos + 1]:>u32;
        let b2 = buf[self.pos + 2]:>u32;
        let b3 = buf[self.pos + 3]:>u32;
        self.pos += 4;
        return b0 | (b1 << 8u32) | (b2 << 16u32) | (b3 << 24u32);
    }

    fn read_i32_le(self~, buf: [u8]^) -> i32!WasmPacketError {
        let u = self.read_u32_le(buf)!;
        if u <= 2147483647u32 {
            return u:>i32;
        }
        let neg: i64 = (u:>i64) - 4294967296i64;
        return neg:>i32;
    }

    fn read_u64_le(self~, buf: [u8]^) -> u64!WasmPacketError {
        let lo = self.read_u32_le(buf)!:>u64;
        let hi = self.read_u32_le(buf)!:>u64;
        return lo | (hi << 32u64);
    }

    fn read_i64_le(self~, buf: [u8]^) -> i64!WasmPacketError {
        let u = self.read_u64_le(buf)!;
        if u <= 9223372036854775807u64 {
            return u:>i64;
        }
        let inv = 18446744073709551615u64 - u;
        return 0i64 - (inv:>i64) - 1i64;
    }

    fn read_f64_q16(self~, buf: [u8]^) -> f64!WasmPacketError {
        let q = self.read_i64_le(buf)!;
        return q16_to_f64(q);
    }

    fn read_f32_q16(self~, buf: [u8]^) -> f32!WasmPacketError {
        let q = self.read_i32_le(buf)!;
        return q16_to_f32(q);
    }

    fn read_rect_f(self~, buf: [u8]^) -> zui_abi.RectF!WasmPacketError {
        let x = self.read_f64_q16(buf)!;
        let y = self.read_f64_q16(buf)!;
        let w = self.read_f64_q16(buf)!;
        let h = self.read_f64_q16(buf)!;
        return zui_abi.RectF.new(x, y, w, h);
    }

    fn read_radii_f(self~, buf: [u8]^) -> zui_abi.CornerRadiiF!WasmPacketError {
        let tl = self.read_f64_q16(buf)!;
        let tr = self.read_f64_q16(buf)!;
        let br = self.read_f64_q16(buf)!;
        let bl = self.read_f64_q16(buf)!;
        return zui_abi.CornerRadiiF { tl: tl, tr: tr, br: br, bl: bl };
    }

    fn read_color(self~, buf: [u8]^) -> zui_abi.LinearRgba!WasmPacketError {
        let r = self.read_f32_q16(buf)!;
        let g = self.read_f32_q16(buf)!;
        let b = self.read_f32_q16(buf)!;
        let a = self.read_f32_q16(buf)!;
        return zui_abi.LinearRgba { r: r, g: g, b: b, a: a };
    }
}

fn fnv1a_32(bytes: [u8]^, start: i64, end: i64) -> u32 {
    var h: u32 = 2166136261u32;
    var i = start;
    while i < end && i < bytes.len() {
        h = (h |^ (bytes[i]:>u32)) *% 16777619u32;
        i += 1;
    }
    return h;
}

fn align_up_16(n: i64) -> i64 {
    let rem = n % 16;
    if rem == 0 { return n; }
    return n + (16 - rem);
}

// Models ZIL's `wasm32-unknown-unknown` `bytes-v1` 64 KiB 16-byte-aligned linear-memory handoff window.
// Packet layout (32-byte 16-byte-aligned header + payload + 16-byte aligned padding):
//   [0..4]   magic       = 0x5A554931 ("ZUI1")
//   [4..8]   version     = 602
//   [8..12]  op_count    = u32
//   [12..16] glyph_count = u32
//   [16..20] payload_len = u32 (unpadded payload byte count starting at offset 32)
//   [20..24] checksum    = FNV-1a 32-bit over [32 .. 32 + payload_len)
//   [24..32] reserved    = 0
pub struct WasmBytesV1Window {
    pub base_offset: i64,
    pub bytes: Vec<u8>,
    pub used_len: i64,
    pub op_count: u32,
    pub glyph_count: u32,
    pub checksum: u32,
}

impl WasmBytesV1Window {
    pub fn new(base_offset: i64) -> WasmBytesV1Window {
        let aligned_base = align_up_16(if base_offset < 0 { 0 } else { base_offset });
        return WasmBytesV1Window {
            base_offset: aligned_base,
            bytes: Vec.new(),
            used_len: 0,
            op_count: 0u32,
            glyph_count: 0u32,
            checksum: 0u32,
        };
    }

    pub fn is_16byte_aligned(self^) -> bool {
        return (self.base_offset % 16) == 0 && (self.bytes.len() % 16) == 0;
    }

    pub fn capacity_bytes(self^) -> i64 {
        return wasm_bytes_v1_window_size();
    }

    pub fn packet_bytes(self^) -> [u8]^ {
        return self.bytes.as_slice();
    }

    pub fn encode_draw_list(self~, list: zui_2d.DrawList^) -> i64!WasmPacketError {
        if (self.base_offset % 16) != 0 {
            return .err(WasmPacketError.UnalignedHeader);
        }
        var payload: Vec<u8> = Vec.new();

        // Encode ops
        let ops = list.ops.as_slice();
        var i: i64 = 0;
        while i < ops.len() {
            ops[i]^ match {
                zui_2d.DrawOp.FillRect(op)^ => {
                    push_u8(payload~, 1u8);
                    push_rect_f(payload~, op.rect);
                    push_radii_f(payload~, op.radii);
                    push_color(payload~, op.color);
                }
                zui_2d.DrawOp.StrokeRect(op)^ => {
                    push_u8(payload~, 2u8);
                    push_rect_f(payload~, op.rect);
                    push_radii_f(payload~, op.radii);
                    push_f64_q16(payload~, op.width);
                    push_color(payload~, op.color);
                }
                zui_2d.DrawOp.GlyphRun(op)^ => {
                    push_u8(payload~, 3u8);
                    push_f64_q16(payload~, op.origin.x);
                    push_f64_q16(payload~, op.origin.y);
                    push_i64_le(payload~, op.glyph_start);
                    push_i64_le(payload~, op.glyph_count);
                    push_color(payload~, op.color);
                }
                zui_2d.DrawOp.Line(op)^ => {
                    push_u8(payload~, 4u8);
                    push_f64_q16(payload~, op.p0.x);
                    push_f64_q16(payload~, op.p0.y);
                    push_f64_q16(payload~, op.p1.x);
                    push_f64_q16(payload~, op.p1.y);
                    push_f64_q16(payload~, op.width);
                    push_color(payload~, op.color);
                }
                zui_2d.DrawOp.ImageRect(op)^ => {
                    push_u8(payload~, 5u8);
                    push_rect_f(payload~, op.dst);
                    push_rect_f(payload~, op.src_uv);
                    push_u64_le(payload~, op.image_id);
                    push_color(payload~, op.tint);
                }
                zui_2d.DrawOp.ExternalSurface(op)^ => {
                    push_u8(payload~, 6u8);
                    push_rect_f(payload~, op.dst);
                    push_u64_le(payload~, op.surface.id);
                    push_u64_le(payload~, op.surface.gen);
                    push_u64_le(payload~, op.device.id);
                    push_u64_le(payload~, op.device.gen);
                    push_u64_le(payload~, op.rev);
                    push_u8(payload~, if op.premul { 1u8 } else { 0u8 });
                }
                zui_2d.DrawOp.PushClip(op)^ => {
                    push_u8(payload~, 7u8);
                    push_rect_f(payload~, op.rect);
                    push_radii_f(payload~, op.radii);
                }
                zui_2d.DrawOp.PopClip^ => {
                    push_u8(payload~, 8u8);
                }
                zui_2d.DrawOp.PushTransform(tx)^ => {
                    push_u8(payload~, 9u8);
                    push_f64_q16(payload~, tx.m00);
                    push_f64_q16(payload~, tx.m01);
                    push_f64_q16(payload~, tx.m10);
                    push_f64_q16(payload~, tx.m11);
                    push_f64_q16(payload~, tx.tx);
                    push_f64_q16(payload~, tx.ty);
                }
                zui_2d.DrawOp.PopTransform^ => {
                    push_u8(payload~, 10u8);
                }
                zui_2d.DrawOp.PushOpacityGroup(op)^ => {
                    push_u8(payload~, 11u8);
                    push_rect_f(payload~, op.bounds);
                    push_f32_q16(payload~, op.opacity);
                }
                zui_2d.DrawOp.PopOpacityGroup^ => {
                    push_u8(payload~, 12u8);
                }
            };
            if 32 + payload.len() > wasm_bytes_v1_window_size() {
                return .err(WasmPacketError.WindowOverflow);
            }
            i += 1;
        }

        // Encode placed glyphs
        let glyphs = list.glyphs.as_slice();
        var gi: i64 = 0;
        while gi < glyphs.len() {
            let g = glyphs[gi];
            push_u64_le(payload~, g.font.id);
            push_u64_le(payload~, g.font.rev);
            push_u32_le(payload~, g.glyph_id);
            push_u32_le(payload~, g.codepoint);
            push_f64_q16(payload~, g.x);
            push_f64_q16(payload~, g.y);
            push_f64_q16(payload~, g.advance);
            push_i64_le(payload~, g.byte_start);
            push_i64_le(payload~, g.byte_end);
            push_f32_q16(payload~, g.font_size_px);
            if 32 + payload.len() > wasm_bytes_v1_window_size() {
                return .err(WasmPacketError.WindowOverflow);
            }
            gi += 1;
        }

        let payload_len = payload.len();
        let total_padded = align_up_16(32 + payload_len);
        if total_padded > wasm_bytes_v1_window_size() {
            return .err(WasmPacketError.WindowOverflow);
        }

        let csum = fnv1a_32(payload.as_slice(), 0, payload_len);
        var pkt: Vec<u8> = Vec.new();
        let _ = pkt.reserve(total_padded);
        push_u32_le(pkt~, wasm_packet_magic());
        push_u32_le(pkt~, package_version());
        push_u32_le(pkt~, ops.len():>u32);
        push_u32_le(pkt~, glyphs.len():>u32);
        push_u32_le(pkt~, payload_len:>u32);
        push_u32_le(pkt~, csum);
        push_u64_le(pkt~, 0u64);

        var pi: i64 = 0;
        let ps = payload.as_slice();
        while pi < ps.len() {
            pkt.push(ps[pi]);
            pi += 1;
        }
        while pkt.len() < total_padded {
            pkt.push(0u8);
        }

        self.bytes = pkt;
        self.used_len = total_padded;
        self.op_count = ops.len():>u32;
        self.glyph_count = glyphs.len():>u32;
        self.checksum = csum;
        return total_padded;
    }

    pub fn decode_draw_list(self^) -> zui_2d.DrawList!WasmPacketError {
        return decode_wasm_bytes_v1_packet(self.bytes.as_slice());
    }
}

pub fn decode_wasm_bytes_v1_packet(buf: [u8]^) -> zui_2d.DrawList!WasmPacketError {
    if buf.len() < 32 {
        return .err(WasmPacketError.TruncatedPacket);
    }
    if (buf.len() % 16) != 0 {
        return .err(WasmPacketError.UnalignedHeader);
    }
    if buf.len() > wasm_bytes_v1_window_size() {
        return .err(WasmPacketError.WindowOverflow);
    }

    var rd = WireReader.new(0);
    let magic = rd.read_u32_le(buf)!;
    if magic != wasm_packet_magic() {
        return .err(WasmPacketError.InvalidMagic);
    }
    let ver = rd.read_u32_le(buf)!;
    if ver != package_version() {
        return .err(WasmPacketError.InvalidVersion);
    }
    let op_count = rd.read_u32_le(buf)!:>i64;
    let glyph_count = rd.read_u32_le(buf)!:>i64;
    let payload_len = rd.read_u32_le(buf)!:>i64;
    let expected_csum = rd.read_u32_le(buf)!;
    let _reserved = rd.read_u64_le(buf)!;

    let payload_end = 32 + payload_len;
    if payload_len < 0 || payload_end > buf.len() {
        return .err(WasmPacketError.TruncatedPacket);
    }
    let actual_csum = fnv1a_32(buf, 32, payload_end);
    if actual_csum != expected_csum {
        return .err(WasmPacketError.ChecksumMismatch);
    }

    var out = zui_2d.DrawList.new();
    var oi: i64 = 0;
    while oi < op_count {
        let tag = rd.read_u8(buf)!;
        if tag == 1u8 {
            let rect = rd.read_rect_f(buf)!;
            let radii = rd.read_radii_f(buf)!;
            let color = rd.read_color(buf)!;
            out.push_op(zui_2d.DrawOp.FillRect(zui_2d.FillRectOp { rect: rect, radii: radii, color: color }));
        } else if tag == 2u8 {
            let rect = rd.read_rect_f(buf)!;
            let radii = rd.read_radii_f(buf)!;
            let width = rd.read_f64_q16(buf)!;
            let color = rd.read_color(buf)!;
            out.push_op(zui_2d.DrawOp.StrokeRect(zui_2d.StrokeRectOp { rect: rect, radii: radii, width: width, color: color }));
        } else if tag == 3u8 {
            let ox = rd.read_f64_q16(buf)!;
            let oy = rd.read_f64_q16(buf)!;
            let gs = rd.read_i64_le(buf)!;
            let gc = rd.read_i64_le(buf)!;
            let color = rd.read_color(buf)!;
            out.push_op(zui_2d.DrawOp.GlyphRun(zui_2d.GlyphRunOp {
                origin: zui_abi.PointF.new(ox, oy),
                glyph_start: gs,
                glyph_count: gc,
                color: color,
            }));
        } else if tag == 4u8 {
            let x0 = rd.read_f64_q16(buf)!;
            let y0 = rd.read_f64_q16(buf)!;
            let x1 = rd.read_f64_q16(buf)!;
            let y1 = rd.read_f64_q16(buf)!;
            let width = rd.read_f64_q16(buf)!;
            let color = rd.read_color(buf)!;
            out.push_op(zui_2d.DrawOp.Line(zui_2d.LineOp {
                p0: zui_abi.PointF.new(x0, y0),
                p1: zui_abi.PointF.new(x1, y1),
                width: width,
                color: color,
            }));
        } else if tag == 5u8 {
            let dst = rd.read_rect_f(buf)!;
            let uv = rd.read_rect_f(buf)!;
            let img_id = rd.read_u64_le(buf)!;
            let tint = rd.read_color(buf)!;
            out.push_op(zui_2d.DrawOp.ImageRect(zui_2d.ImageRectOp {
                dst: dst,
                src_uv: uv,
                image_id: img_id,
                tint: tint,
            }));
        } else if tag == 6u8 {
            let dst = rd.read_rect_f(buf)!;
            let sid = rd.read_u64_le(buf)!;
            let sgen = rd.read_u64_le(buf)!;
            let did = rd.read_u64_le(buf)!;
            let dgen = rd.read_u64_le(buf)!;
            let rev = rd.read_u64_le(buf)!;
            let premul = rd.read_u8(buf)! != 0u8;
            out.push_op(zui_2d.DrawOp.ExternalSurface(zui_2d.ExternalSurfaceOp {
                dst: dst,
                surface: zui_abi.SurfaceId.new(sid, sgen),
                device: zui_abi.DeviceId.new(did, dgen),
                rev: rev,
                premul: premul,
            }));
        } else if tag == 7u8 {
            let rect = rd.read_rect_f(buf)!;
            let radii = rd.read_radii_f(buf)!;
            out.push_op(zui_2d.DrawOp.PushClip(zui_2d.ClipRectOp { rect: rect, radii: radii }));
        } else if tag == 8u8 {
            out.push_op(zui_2d.DrawOp.PopClip);
        } else if tag == 9u8 {
            let m00 = rd.read_f64_q16(buf)!;
            let m01 = rd.read_f64_q16(buf)!;
            let m10 = rd.read_f64_q16(buf)!;
            let m11 = rd.read_f64_q16(buf)!;
            let tx = rd.read_f64_q16(buf)!;
            let ty = rd.read_f64_q16(buf)!;
            out.push_op(zui_2d.DrawOp.PushTransform(zui_abi.Transform2D {
                m00: m00, m01: m01, m10: m10, m11: m11, tx: tx, ty: ty,
            }));
        } else if tag == 10u8 {
            out.push_op(zui_2d.DrawOp.PopTransform);
        } else if tag == 11u8 {
            let bounds = rd.read_rect_f(buf)!;
            let opacity = rd.read_f32_q16(buf)!;
            out.push_op(zui_2d.DrawOp.PushOpacityGroup(zui_2d.OpacityGroupOp { bounds: bounds, opacity: opacity }));
        } else if tag == 12u8 {
            out.push_op(zui_2d.DrawOp.PopOpacityGroup);
        } else {
            return .err(WasmPacketError.UnsupportedOpTag);
        }
        oi += 1;
    }

    var gi: i64 = 0;
    while gi < glyph_count {
        let fid = rd.read_u64_le(buf)!;
        let frev = rd.read_u64_le(buf)!;
        let gid = rd.read_u32_le(buf)!;
        let cp = rd.read_u32_le(buf)!;
        let gx = rd.read_f64_q16(buf)!;
        let gy = rd.read_f64_q16(buf)!;
        let adv = rd.read_f64_q16(buf)!;
        let bs = rd.read_i64_le(buf)!;
        let be = rd.read_i64_le(buf)!;
        let fpx = rd.read_f32_q16(buf)!;
        let _ = out.push_glyph(zui_abi.PlacedGlyph {
            font: zui_abi.FontFaceId.new(fid, frev),
            glyph_id: gid,
            codepoint: cp,
            x: gx,
            y: gy,
            advance: adv,
            byte_start: bs,
            byte_end: be,
            font_size_px: fpx,
        });
        gi += 1;
    }

    return out;
}

// ============================================================================
// SECTION 2: WebGPU Backend Lowering, Web A11y Single-Authority DOM & WebHost
// ============================================================================

pub enum WebGpuLoadOp {
    Load,
    Clear,
}

pub fn webgpu_load_op_eq(a: WebGpuLoadOp, b: WebGpuLoadOp) -> bool {
    let ta = a match { WebGpuLoadOp.Load => 1u32, WebGpuLoadOp.Clear => 2u32 };
    let tb = b match { WebGpuLoadOp.Load => 1u32, WebGpuLoadOp.Clear => 2u32 };
    return ta == tb;
}

pub enum WebGpuStoreOp {
    Store,
    Discard,
}

pub fn webgpu_store_op_eq(a: WebGpuStoreOp, b: WebGpuStoreOp) -> bool {
    let ta = a match { WebGpuStoreOp.Store => 1u32, WebGpuStoreOp.Discard => 2u32 };
    let tb = b match { WebGpuStoreOp.Store => 1u32, WebGpuStoreOp.Discard => 2u32 };
    return ta == tb;
}

pub enum WebGpuError {
    PlanInvalid,
    UnpermittedLoadOp,
    UnpermittedStoreOp,
    ManifestInvalid,
}

pub struct WebGpuAttachmentDesc {
    pub target_id: u64,
    pub format: zui_gfx.PixelFormat,
    pub sample_count: u8,
    pub load_op: WebGpuLoadOp,
    pub store_op: WebGpuStoreOp,
    pub resolve_target_id: Option<u64>,
    pub clear_color: zui_abi.LinearRgba,
}

pub struct WebGpuPassDesc {
    pub pass_id: u64,
    pub kind: zui_gfx.PassKind,
    pub viewport: zui_abi.RectF,
    pub scissor: zui_abi.RectI,
    pub color_attachments: Vec<WebGpuAttachmentDesc>,
    pub depth_stencil: Option<WebGpuAttachmentDesc>,
    pub batch_start: i64,
    pub batch_count: i64,
}

pub struct WebGpuBindingEntry {
    pub group: u32,
    pub binding: u32,
    pub location: u32,
    pub field_type: zui_gfx.WgslFieldType,
    pub offset: u32,
    pub size: u32,
    pub align: u32,
    pub semantic_name: Vec<u8>,
}

pub struct WebGpuPipelineBindingMap {
    pub entry: zui_gfx.ShaderEntry,
    pub stride: u32,
    pub struct_align: u32,
    pub entries: Vec<WebGpuBindingEntry>,
}

pub struct WebGpuLoweredPlan {
    pub passes: Vec<WebGpuPassDesc>,
    pub discard_previous_lowered_count: i64,
    pub bindings: Vec<WebGpuPipelineBindingMap>,
}

fn clone_bytes_vec(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

pub struct WebGpuBackend {
    pub preferred_format: zui_gfx.PixelFormat,
    pub max_texture_dim: u32,
    pub bind_group_index: u32,
}

impl WebGpuBackend {
    pub fn new() -> WebGpuBackend {
        return WebGpuBackend {
            preferred_format: zui_gfx.PixelFormat.Bgra8UnormSrgb,
            max_texture_dim: 8192u32,
            bind_group_index: 0u32,
        };
    }

    pub fn map_manifest(self^, manifest: zui_gfx.ShaderManifest^) -> WebGpuPipelineBindingMap!WebGpuError {
        zui_gfx.validate_manifest_layout(manifest) match {
            .ok(_) => {}
            .err(_) => { return .err(WebGpuError.ManifestInvalid); }
        };
        var entries: Vec<WebGpuBindingEntry> = Vec.new();
        let fs = manifest.fields.as_slice();
        var i: i64 = 0;
        while i < fs.len() {
            let f = fs[i]^;
            entries.push(WebGpuBindingEntry {
                group: self.bind_group_index,
                binding: f.binding_slot,
                location: f.location,
                field_type: f.field_type,
                offset: f.offset,
                size: f.size,
                align: f.align,
                semantic_name: clone_bytes_vec(f.semantic_name.as_slice()),
            });
            i += 1;
        }
        return WebGpuPipelineBindingMap {
            entry: manifest.entry,
            stride: manifest.stride,
            struct_align: manifest.struct_align,
            entries: entries,
        };
    }

    fn lower_webgpu_attachment(att: zui_gfx.AttachmentAccess) -> WebGpuAttachmentDesc!WebGpuError {
        // Strictly reject any unlowered DiscardPrevious (WebGPU spec only permits Load or Clear).
        let load_op = att.load_op match {
            zui_gfx.AttachmentLoadOp.Load => WebGpuLoadOp.Load,
            zui_gfx.AttachmentLoadOp.Clear => WebGpuLoadOp.Clear,
            zui_gfx.AttachmentLoadOp.DiscardPrevious => {
                return .err(WebGpuError.UnpermittedLoadOp);
            }
        };
        let store_op = att.store_op match {
            zui_gfx.AttachmentStoreOp.Store => WebGpuStoreOp.Store,
            zui_gfx.AttachmentStoreOp.Discard => {
                if att.has_subsequent_reader {
                    return .err(WebGpuError.UnpermittedStoreOp);
                }
                WebGpuStoreOp.Discard
            }
        };
        let resolve_id = att.resolve match {
            zui_gfx.ResolveAction.None => Option.<u64>.None(),
            zui_gfx.ResolveAction.ResolveToTarget(id) => Option.<u64>.Some(id),
        };
        return WebGpuAttachmentDesc {
            target_id: att.target_id,
            format: att.format,
            sample_count: att.sample_count,
            load_op: load_op,
            store_op: store_op,
            resolve_target_id: resolve_id,
            clear_color: att.clear_color,
        };
    }

    // Strictly lowers zui_gfx.RenderPlan via TargetBackend.WebGpu:
    //   1. Validates RenderPlan contract first.
    //   2. Lowers DiscardPrevious -> Clear (per WebGPU spec).
    //   3. Verifies zero unpermitted load/store ops remain.
    //   4. Maps core WGSL ShaderManifest bindings into WebGPU bind groups.
    pub fn lower_plan(self^, plan: zui_gfx.RenderPlan^) -> WebGpuLoweredPlan!WebGpuError {
        plan.validate() match {
            .ok(_) => {}
            .err(_) => { return .err(WebGpuError.PlanInvalid); }
        };

        // Count DiscardPrevious in original plan so callers can audit WebGPU lowering.
        var dp_count: i64 = 0;
        let orig_passes = plan.passes.as_slice();
        var oi: i64 = 0;
        while oi < orig_passes.len() {
            let op = orig_passes[oi]^;
            let ocols = op.desc.color_attachments.as_slice();
            var oc: i64 = 0;
            while oc < ocols.len() {
                if zui_gfx.load_op_eq(ocols[oc].load_op, zui_gfx.AttachmentLoadOp.DiscardPrevious) {
                    dp_count += 1;
                }
                oc += 1;
            }
            op.desc.depth_stencil match {
                Option.Some(ds) => {
                    if zui_gfx.load_op_eq(ds.load_op, zui_gfx.AttachmentLoadOp.DiscardPrevious) {
                        dp_count += 1;
                    }
                }
                Option.None() => {}
            };
            oi += 1;
        }

        let lowered_plan = plan.lower_for_backend(zui_gfx.TargetBackend.WebGpu);
        var out_passes: Vec<WebGpuPassDesc> = Vec.new();
        let lpasses = lowered_plan.passes.as_slice();
        var i: i64 = 0;
        while i < lpasses.len() {
            let lp = lpasses[i]^;
            var cols: Vec<WebGpuAttachmentDesc> = Vec.new();
            let lcols = lp.desc.color_attachments.as_slice();
            var c: i64 = 0;
            while c < lcols.len() {
                let wa = WebGpuBackend.lower_webgpu_attachment(lcols[c])!;
                cols.push(wa);
                c += 1;
            }
            let ds_opt = lp.desc.depth_stencil match {
                Option.None() => Option.<WebGpuAttachmentDesc>.None(),
                Option.Some(ds) => {
                    let wds = WebGpuBackend.lower_webgpu_attachment(ds)!;
                    Option.<WebGpuAttachmentDesc>.Some(wds)
                }
            };
            out_passes.push(WebGpuPassDesc {
                pass_id: lp.desc.pass_id,
                kind: lp.desc.kind,
                viewport: lp.desc.viewport,
                scissor: lp.desc.scissor,
                color_attachments: cols,
                depth_stencil: ds_opt,
                batch_start: lp.desc.batch_start,
                batch_count: lp.desc.batch_count,
            });
            i += 1;
        }

        var bindings: Vec<WebGpuPipelineBindingMap> = Vec.new();
        let m_rect = zui_gfx.manifest_rect_sdf();
        let m_glyph = zui_gfx.manifest_glyph_quad();
        let m_img = zui_gfx.manifest_image_quad();
        let m_comp = zui_gfx.manifest_composite_group();
        bindings.push(self.map_manifest(m_rect^)!);
        bindings.push(self.map_manifest(m_glyph^)!);
        bindings.push(self.map_manifest(m_img^)!);
        bindings.push(self.map_manifest(m_comp^)!);

        return WebGpuLoweredPlan {
            passes: out_passes,
            discard_previous_lowered_count: dp_count,
            bindings: bindings,
        };
    }
}

// Single-authority Web Accessible DOM Mirror (v0.6.2 §5.7):
// Canvas MUST carry `aria-hidden="true"` while mirror DOM is authoritative so screen readers
// NEVER double-announce both canvas fallback text and the mirror DOM tree.
pub struct WebDomNode {
    pub node_id: u64,
    pub role: zui_host.SemanticsRole,
    pub label: string.String,
    pub value: string.String,
    pub aria_disabled: bool,
    pub aria_focused: bool,
    pub aria_hidden: bool,
    pub tab_index: i32,
    pub bounds: zui_abi.RectF,
    pub has_bounds: bool,
}

pub struct WebA11yProjection {
    pub canvas_aria_hidden: bool,
    pub mirror_active: bool,
    pub synced_tree_gen: u64,
    pub synced_rev: u64,
    pub active_focus_node_id: u64,
    pub nodes: Vec<WebDomNode>,
}

impl WebA11yProjection {
    pub fn new() -> WebA11yProjection {
        return WebA11yProjection {
            canvas_aria_hidden: true,
            mirror_active: true,
            synced_tree_gen: 0u64,
            synced_rev: 0u64,
            active_focus_node_id: 0u64,
            nodes: Vec.new(),
        };
    }

    pub fn node_count(self^) -> i64 { return self.nodes.len(); }

    // Enforces single authority: canvas is aria-hidden, deduplicates node_id, single focused element.
    pub fn project_from_semantics(self~, tree: zui_host.SemanticsTree^) -> i64 {
        var projected: Vec<WebDomNode> = Vec.new();
        var focus_id: u64 = 0u64;
        let src = tree.nodes.as_slice();
        var i: i64 = 0;
        while i < src.len() {
            let sn = src[i]^;
            // Enforce single authority per node_id (deduplicate if repeated).
            var exists = false;
            var j: i64 = 0;
            while j < projected.len() {
                if projected.at(j).node_id == sn.node_id {
                    exists = true;
                    break;
                }
                j += 1;
            }
            if !exists {
                var is_focused = sn.flags.focused;
                if is_focused {
                    if focus_id == 0u64 {
                        focus_id = sn.node_id;
                    } else {
                        is_focused = false;
                    }
                }
                var lbl = string.empty();
                string.clone(sn.name^, 65536) match {
                    .ok(c) => { lbl = c; }
                    .err(_) => {}
                };
                var val_str = string.empty();
                if !sn.flags.password {
                    string.clone(sn.value^, 65536) match {
                        .ok(c) => { val_str = c; }
                        .err(_) => {}
                    };
                }
                let tab_idx: i32 = if sn.flags.focusable && sn.flags.enabled && !sn.flags.hidden {
                    if is_focused { 0 } else { -1 }
                } else {
                    -1
                };
                projected.push(WebDomNode {
                    node_id: sn.node_id,
                    role: sn.role,
                    label: lbl,
                    value: val_str,
                    aria_disabled: !sn.flags.enabled,
                    aria_focused: is_focused,
                    aria_hidden: sn.flags.hidden,
                    tab_index: tab_idx,
                    bounds: sn.bounds,
                    has_bounds: sn.has_bounds,
                });
            }
            i += 1;
        }
        self.nodes = projected;
        self.canvas_aria_hidden = true;
        self.mirror_active = true;
        self.synced_tree_gen = tree.tree_gen;
        self.synced_rev = tree.rev;
        self.active_focus_node_id = focus_id;
        return self.nodes.len();
    }

    // Verifies the single-authority Web A11y invariant:
    // canvas_aria_hidden == true, <= 1 focused DOM element, no duplicate node_ids.
    pub fn verify_single_authority(self^) -> bool {
        if self.mirror_active && !self.canvas_aria_hidden {
            return false;
        }
        var focus_count: i64 = 0;
        let ns = self.nodes.as_slice();
        var i: i64 = 0;
        while i < ns.len() {
            if ns[i].aria_focused { focus_count += 1; }
            var j = i + 1;
            while j < ns.len() {
                if ns[i].node_id == ns[j].node_id { return false; }
                j += 1;
            }
            i += 1;
        }
        return focus_count <= 1;
    }
}

pub fn web_capabilities() -> zui_abi.HostCapabilities {
    return zui_abi.HostCapabilities {
        has_window: false,
        has_clipboard_async: true,
        has_file_pick_async: true,
        has_dnd_async: true,
        has_ime: true,
        has_a11y: true,
        has_system_fonts: false,
        popup_mode: zui_abi.PopupMode.InSurfaceOverlay,
        pass_authority: zui_abi.PassAuthority.FullFrameGraph,
        can_hover_mouse: true,
        supports_touch: true,
        supports_gpu: true,
    };
}

pub struct WebHost {
    pub driver: zui_host.HostDriver,
    pub gpu: WebGpuBackend,
    pub a11y_dom: WebA11yProjection,
    pub wasm_window: WasmBytesV1Window,
}

impl WebHost {
    pub fn new(root_id: u64, width: f64, height: f64, dpr: f64) -> WebHost {
        let caps = web_capabilities();
        return WebHost {
            driver: zui_host.HostDriver.new_with_caps(root_id, width, height, dpr, caps),
            gpu: WebGpuBackend.new(),
            a11y_dom: WebA11yProjection.new(),
            wasm_window: WasmBytesV1Window.new(0),
        };
    }

    // Browser navigator.clipboard async gesture-gated read (GM #2).
    pub fn request_clipboard_read(
        self~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
    ) -> zui_host.ServiceReceipt {
        return self.driver.services.submit_request(
            zui_host.ServiceKind.ClipboardReadText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            "",
        );
    }

    pub fn request_clipboard_write(
        self~,
        gesture: zui_abi.GestureToken,
        owner_gen: u64,
        slot: u32,
        slot_gen: u64,
        text_utf8: [u8]^,
    ) -> zui_host.ServiceReceipt {
        return self.driver.services.submit_request(
            zui_host.ServiceKind.ClipboardWriteText,
            gesture,
            owner_gen,
            slot,
            slot_gen,
            text_utf8,
        );
    }

    pub fn deliver_clipboard_completion(
        self~,
        ticket: zui_abi.AsyncReqTicket,
        text_utf8: [u8]^,
        granted: bool,
    ) -> bool {
        return self.driver.services.fulfill(ticket, text_utf8, granted);
    }

    // Single-surface InSurfaceOverlay popup (GM #1, parent-surface relative).
    pub fn open_popup(
        self~,
        popup_id: u64,
        owner: zui_abi.BindingId,
        anchor: zui_abi.PopupAnchor,
        desired: zui_abi.SizeF,
    ) -> zui_abi.RectF {
        return self.driver.open_popup(popup_id, owner, anchor, desired);
    }

    pub fn encode_draw_list_to_window(self~, list: zui_2d.DrawList^) -> i64!WasmPacketError {
        return self.wasm_window.encode_draw_list(list);
    }

    pub fn sync_accessible_dom(self~) -> i64 {
        return self.a11y_dom.project_from_semantics(self.driver.a11y^);
    }
}

// ============================================================================
// SECTION 3: Apple (macOS AppKit / iOS UIKit / Metal) Adapter & Lowering
// ============================================================================

pub enum MtlLoadAction {
    DontCare,
    Load,
    Clear,
}

pub fn mtl_load_action_code(a: MtlLoadAction) -> u32 {
    a match {
        MtlLoadAction.DontCare => { return 0u32; }
        MtlLoadAction.Load => { return 1u32; }
        MtlLoadAction.Clear => { return 2u32; }
    };
}

pub enum MtlStoreAction {
    DontCare,
    Store,
    MultisampleResolve,
    StoreAndMultisampleResolve,
}

pub fn mtl_store_action_code(a: MtlStoreAction) -> u32 {
    a match {
        MtlStoreAction.DontCare => { return 0u32; }
        MtlStoreAction.Store => { return 1u32; }
        MtlStoreAction.MultisampleResolve => { return 2u32; }
        MtlStoreAction.StoreAndMultisampleResolve => { return 3u32; }
    };
}

pub enum MtlStorageMode {
    Shared,
    Private,
    Memoryless,
}

pub fn mtl_storage_mode_code(m: MtlStorageMode) -> u32 {
    m match {
        MtlStorageMode.Shared => { return 0u32; }
        MtlStorageMode.Private => { return 2u32; }
        MtlStorageMode.Memoryless => { return 3u32; }
    };
}

pub struct MetalAttachmentDesc {
    pub target_id: u64,
    pub format: zui_gfx.PixelFormat,
    pub sample_count: u8,
    pub load_action: MtlLoadAction,
    pub store_action: MtlStoreAction,
    pub storage_mode: MtlStorageMode,
    pub resolve_target_id: Option<u64>,
    pub clear_color: zui_abi.LinearRgba,
}

pub struct MetalPassDesc {
    pub pass_id: u64,
    pub kind: zui_gfx.PassKind,
    pub viewport: zui_abi.RectF,
    pub scissor: zui_abi.RectI,
    pub color_attachments: Vec<MetalAttachmentDesc>,
    pub depth_stencil: Option<MetalAttachmentDesc>,
    pub allows_memoryless_tile: bool,
}

pub struct MetalBackend {
    pub supports_apple_tbdr: bool,
}

impl MetalBackend {
    pub fn new() -> MetalBackend {
        return MetalBackend { supports_apple_tbdr: true };
    }

    // Lowers a zui_gfx.AttachmentAccess to exact Apple Metal descriptor fields:
    //   - MTLLoadAction: DontCare=0, Load=1, Clear=2
    //   - MTLStoreAction: DontCare=0, Store=1, MultisampleResolve=2, StoreAndMultisampleResolve=3
    //   - MTLStorageModeMemoryless (3) for transient MSAA / transient stencil/depth with no subsequent reader!
    pub fn lower_attachment(self^, att: zui_gfx.AttachmentAccess) -> MetalAttachmentDesc {
        let load_action = att.load_op match {
            zui_gfx.AttachmentLoadOp.DiscardPrevious => MtlLoadAction.DontCare,
            zui_gfx.AttachmentLoadOp.Load => MtlLoadAction.Load,
            zui_gfx.AttachmentLoadOp.Clear => MtlLoadAction.Clear,
        };

        let is_store = zui_gfx.store_op_eq(att.store_op, zui_gfx.AttachmentStoreOp.Store);
        let has_resolve = att.resolve match {
            zui_gfx.ResolveAction.ResolveToTarget(_) => true,
            zui_gfx.ResolveAction.None => false,
        };
        let resolve_id = att.resolve match {
            zui_gfx.ResolveAction.ResolveToTarget(id) => Option.<u64>.Some(id),
            zui_gfx.ResolveAction.None => Option.<u64>.None(),
        };

        let store_action = if has_resolve {
            if is_store {
                MtlStoreAction.StoreAndMultisampleResolve
            } else {
                MtlStoreAction.MultisampleResolve
            }
        } else {
            if is_store {
                MtlStoreAction.Store
            } else {
                MtlStoreAction.DontCare
            }
        };

        let is_depth_or_stencil = att.aspect match {
            zui_gfx.AttachmentAspect.Color => false,
            _ => true,
        };
        let is_transient_msaa = att.sample_count > 1u8 && !is_store && !att.has_subsequent_reader;
        let is_transient_ds = is_depth_or_stencil && !is_store && !att.has_subsequent_reader;
        let storage_mode = if self.supports_apple_tbdr && (is_transient_msaa || is_transient_ds) {
            MtlStorageMode.Memoryless
        } else {
            MtlStorageMode.Private
        };

        return MetalAttachmentDesc {
            target_id: att.target_id,
            format: att.format,
            sample_count: att.sample_count,
            load_action: load_action,
            store_action: store_action,
            storage_mode: storage_mode,
            resolve_target_id: resolve_id,
            clear_color: att.clear_color,
        };
    }

    pub fn lower_plan(self^, plan: zui_gfx.RenderPlan^) -> Vec<MetalPassDesc>!zui_gfx.PlanValidationError {
        plan.validate()!;
        let lowered = plan.lower_for_backend(zui_gfx.TargetBackend.Metal);
        var out: Vec<MetalPassDesc> = Vec.new();
        let ps = lowered.passes.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            let p = ps[i]^;
            var cols: Vec<MetalAttachmentDesc> = Vec.new();
            let cs = p.desc.color_attachments.as_slice();
            var c: i64 = 0;
            while c < cs.len() {
                cols.push(self.lower_attachment(cs[c]));
                c += 1;
            }
            let ds = p.desc.depth_stencil match {
                Option.None() => Option.<MetalAttachmentDesc>.None(),
                Option.Some(d) => Option.<MetalAttachmentDesc>.Some(self.lower_attachment(d)),
            };
            out.push(MetalPassDesc {
                pass_id: p.desc.pass_id,
                kind: p.desc.kind,
                viewport: p.desc.viewport,
                scissor: p.desc.scissor,
                color_attachments: cols,
                depth_stencil: ds,
                allows_memoryless_tile: p.allows_transient_memory,
            });
            i += 1;
        }
        return out;
    }
}

pub enum ApplePlatformKind {
    MacOsAppKit,
    IosUiKit,
}

pub struct ApplePopupPlacement {
    pub popup_id: u64,
    pub mode: zui_abi.PopupMode,
    pub anchor: zui_abi.PopupAnchor,
    pub resolved_rect_in_parent: zui_abi.RectF,
}

pub struct AppleCaretRevealPlan {
    pub caret_occluded: bool,
    pub viewport_shrunk: bool,
    pub scroll_delta_y: f64,
    pub available_content_rect: zui_abi.RectF,
}

pub fn macos_appkit_capabilities() -> zui_abi.HostCapabilities {
    return zui_abi.HostCapabilities {
        has_window: true,
        has_clipboard_async: true,
        has_file_pick_async: true,
        has_dnd_async: true,
        has_ime: true,
        has_a11y: true,
        has_system_fonts: true,
        popup_mode: zui_abi.PopupMode.HostPositionedSubsurface,
        pass_authority: zui_abi.PassAuthority.FullFrameGraph,
        can_hover_mouse: true,
        supports_touch: false,
        supports_gpu: true,
    };
}

pub fn ios_uikit_capabilities() -> zui_abi.HostCapabilities {
    return zui_abi.HostCapabilities {
        has_window: true,
        has_clipboard_async: true,
        has_file_pick_async: true,
        has_dnd_async: true,
        has_ime: true,
        has_a11y: true,
        has_system_fonts: true,
        popup_mode: zui_abi.PopupMode.InSurfaceOverlay,
        pass_authority: zui_abi.PassAuthority.FullFrameGraph,
        can_hover_mouse: false,
        supports_touch: true,
        supports_gpu: true,
    };
}

pub struct AppleHost {
    pub platform: ApplePlatformKind,
    pub driver: zui_host.HostDriver,
    pub metal: MetalBackend,
    pub next_text_req_seq: u64,
}

impl AppleHost {
    pub fn new_macos(root_id: u64, width: f64, height: f64, backing_scale: f64) -> AppleHost {
        return AppleHost {
            platform: ApplePlatformKind.MacOsAppKit,
            driver: zui_host.HostDriver.new_with_caps(root_id, width, height, backing_scale, macos_appkit_capabilities()),
            metal: MetalBackend.new(),
            next_text_req_seq: 1u64,
        };
    }

    pub fn new_ios(root_id: u64, width: f64, height: f64, scale: f64, safe_top: f64, safe_bottom: f64) -> AppleHost {
        var drv = zui_host.HostDriver.new_with_caps(root_id, width, height, scale, ios_uikit_capabilities());
        drv.env.safe_insets = zui_abi.EdgeInsetsF.new(safe_top, 0.0, safe_bottom, 0.0);
        return AppleHost {
            platform: ApplePlatformKind.IosUiKit,
            driver: drv,
            metal: MetalBackend.new(),
            next_text_req_seq: 1u64,
        };
    }

    // Dynamic Type text_scale updating LayoutEnv (§4.5).
    pub fn set_dynamic_type_scale(self~, text_scale: f64) {
        let clamped = zui_abi.f64_clamp(text_scale, 0.5, 4.0);
        self.driver.env.text_scale = clamped;
        self.driver.env.rev += 1u64;
        self.driver.dirty_layout = true;
        self.driver.dirty_paint = true;
        self.driver.pending_wake = true;
    }

    // iOS UIKeyboardLayoutGuide integration: records docked, floating, or split keyboard OcclusionRect.
    // Floating/split keyboards NEVER shrink the whole layout tree's available_content_rect (§4.5).
    pub fn set_keyboard_occlusion(self~, kbd_rect: zui_abi.RectF, kind: zui_abi.OcclusionKind) {
        var kept: Vec<zui_abi.OcclusionRect> = Vec.new();
        let old = self.driver.env.occlusions.as_slice();
        var i: i64 = 0;
        while i < old.len() {
            let is_kbd = old[i].kind match {
                zui_abi.OcclusionKind.DockedKeyboard => true,
                zui_abi.OcclusionKind.FloatingKeyboard => true,
                zui_abi.OcclusionKind.SplitKeyboard => true,
                _ => false,
            };
            if !is_kbd {
                kept.push(old[i]);
            }
            i += 1;
        }
        if !kbd_rect.is_empty() {
            kept.push(zui_abi.OcclusionRect { rect: kbd_rect, kind: kind });
        }
        self.driver.env.occlusions = kept;
        self.driver.env.rev += 1u64;
        self.driver.dirty_layout = true;
        self.driver.pending_wake = true;
    }

    pub fn dismiss_keyboard(self~) {
        self.set_keyboard_occlusion(zui_abi.RectF.zero(), zui_abi.OcclusionKind.FloatingKeyboard);
    }

    // Exposes active caret when covered by floating/split/docked keyboard without shrinking whole tree!
    pub fn compute_caret_reveal(self^, caret_rect: zui_abi.RectF, margin: f64) -> AppleCaretRevealPlan {
        let avail = self.driver.env.available_content_rect();
        let rem = self.driver.env.remaining_safe_insets();
        let baseline_h = self.driver.env.viewport.h - rem.top - rem.bottom;
        let shrunk = avail.h < baseline_h - 0.5;

        let occluded = self.driver.env.is_rect_occluded(caret_rect);
        var delta_y = 0.0;
        if occluded {
            let occs = self.driver.env.occlusions.as_slice();
            var i: i64 = 0;
            while i < occs.len() {
                if !caret_rect.intersect(occs[i].rect).is_empty() {
                    let needed = (caret_rect.bottom() + margin) - occs[i].rect.y;
                    if needed > delta_y {
                        delta_y = needed;
                    }
                }
                i += 1;
            }
        }
        return AppleCaretRevealPlan {
            caret_occluded: occluded,
            viewport_shrunk: shrunk,
            scroll_delta_y: delta_y,
            available_content_rect: avail,
        };
    }

    // Apple UITextInput / NSTextInputClient marked-text (UTF-16) adapter -> zui_host.TextSession.
    pub fn set_marked_text_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        marked_utf8: [u8]^,
        selected_loc_utf16: i64,
    ) -> zui_host.EditStatus {
        let cursor_byte = zui_host.utf16_to_utf8_byte(marked_utf8, selected_loc_utf16);
        if cursor_byte < 0 {
            return zui_host.EditStatus.InvalidRange;
        }
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.set_preedit(caller, session.doc_rev, seq, marked_utf8, cursor_byte);
    }

    pub fn insert_text_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        text_utf8: [u8]^,
    ) -> zui_host.EditStatus {
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.commit_preedit(caller, session.doc_rev, seq, text_utf8);
    }

    pub fn unmark_text(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
    ) -> zui_host.EditStatus {
        if !session.preedit_active {
            return zui_host.EditStatus.Accepted;
        }
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        var pre_copy = string.empty();
        string.append(pre_copy~, session.preedit_bytes(), 1048576) match { .ok(_) => {}, .err(_) => {} };
        return session.commit_preedit(caller, session.doc_rev, seq, string.as_bytes(pre_copy^));
    }

    pub fn set_selected_range_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        anchor_utf16: i64,
        active_utf16: i64,
    ) -> zui_host.EditStatus {
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.set_selection(
            caller,
            session.doc_rev,
            seq,
            zui_host.TextIndexUnit.Utf16CodeUnit,
            anchor_utf16,
            active_utf16,
        );
    }

    // macOS AppKit HostPositionedSubsurface vs iOS UIKit InSurfaceOverlay PopupAnchor lowering (GM #1).
    pub fn lower_popup(
        self~,
        popup_id: u64,
        owner: zui_abi.BindingId,
        anchor: zui_abi.PopupAnchor,
        desired: zui_abi.SizeF,
    ) -> ApplePopupPlacement {
        let rect = self.driver.open_popup(popup_id, owner, anchor, desired);
        let mode = self.platform match {
            ApplePlatformKind.MacOsAppKit => zui_abi.PopupMode.HostPositionedSubsurface,
            ApplePlatformKind.IosUiKit => zui_abi.PopupMode.InSurfaceOverlay,
        };
        return ApplePopupPlacement {
            popup_id: popup_id,
            mode: mode,
            anchor: anchor,
            resolved_rect_in_parent: rect,
        };
    }
}

// ============================================================================
// SECTION 4: Android Adapter (SurfaceHolder, InputConnection, Multi-Touch,
//            Virtual A11y, 2.625x DPI Snapping & Process-Kill Recovery §6.5)
// ============================================================================

pub fn android_capabilities() -> zui_abi.HostCapabilities {
    return zui_abi.HostCapabilities {
        has_window: true,
        has_clipboard_async: true,
        has_file_pick_async: true,
        has_dnd_async: true,
        has_ime: true,
        has_a11y: true,
        has_system_fonts: true,
        popup_mode: zui_abi.PopupMode.InSurfaceOverlay,
        pass_authority: zui_abi.PassAuthority.FullFrameGraph,
        can_hover_mouse: false,
        supports_touch: true,
        supports_gpu: true,
    };
}

pub struct SurfaceDestroyReceipt {
    pub surface_stopped_before_return: bool,
    pub surface_attached_after: bool,
    pub in_flight_renders_aborted: i64,
    pub active_pointers_cancelled: i64,
    pub root_preserved: bool,
    pub old_surface: zui_abi.SurfaceId,
}

pub struct ActiveTouchPointer {
    pub pointer_id: u64,
    pub surface: zui_abi.SurfaceId,
    pub down_pos: zui_abi.PointF,
    pub pos: zui_abi.PointF,
    pub last_action_index: i32,
    pub active: bool,
}

pub struct AndroidVirtualNode {
    pub virtual_view_id: i32,
    pub node_id: u64,
    pub binding: zui_abi.BindingId,
    pub label: string.String,
    pub bounds: zui_abi.RectF,
    pub has_bounds: bool,
    pub clickable: bool,
    pub focusable: bool,
    pub focused: bool,
    pub enabled: bool,
}

// Process-Kill Recovery Snapshot (v0.6.2 §6.5):
// Carries ONLY durable logical recovery state (committed non-password document bytes,
// draft revision, business-key scroll anchor + offset).
// STRICTLY EXCLUDES: password plaintext, old RootId, HostViewId, SurfaceId, DeviceId, SessionId!
pub struct ProcessRecoverySnapshot {
    pub snapshot_version: u32,
    pub committed_doc: string.String,
    pub draft_rev: u64,
    pub scroll_anchor_item: zui_abi.ItemKey,
    pub scroll_anchor_offset: f64,
    pub excluded_password_fields: i64,
}

pub enum RecoveryError {
    InvalidMagic,
    InvalidVersion,
    Truncated,
    InvalidUtf8,
    ChecksumMismatch,
}

pub struct AndroidRestoredState {
    pub host: AndroidHost,
    pub session: zui_host.TextSession,
    pub restored_draft_rev: u64,
    pub restored_scroll_item: zui_abi.ItemKey,
    pub restored_scroll_offset: f64,
}

fn utf8_byte_to_utf16_units(bytes: [u8]^, byte_off: i64) -> i64 {
    var pos: i64 = 0;
    var u16_units: i64 = 0;
    let limit = zui_abi.i64_min(byte_off, bytes.len());
    while pos < limit {
        let sc = utf8.decode(bytes, pos);
        if sc.status != 1 || sc.next <= pos { break; }
        u16_units += if sc.value > 65535 { 2 } else { 1 };
        pos = sc.next;
    }
    return u16_units;
}

pub fn capture_recovery_snapshot(
    session: zui_host.TextSession^,
    draft_rev: u64,
    scroll_anchor_item: zui_abi.ItemKey,
    scroll_anchor_offset: f64,
) -> ProcessRecoverySnapshot {
    var doc = string.empty();
    var excluded_pw: i64 = 0;
    if session.is_password {
        // Hard §6.5 invariant: NEVER serialize password plaintext into recovery snapshots!
        excluded_pw = 1;
    } else {
        string.clone(session.committed^, 1048576) match {
            .ok(s) => { doc = s; }
            .err(_) => {}
        };
    }
    return ProcessRecoverySnapshot {
        snapshot_version: package_version(),
        committed_doc: doc,
        draft_rev: draft_rev,
        scroll_anchor_item: scroll_anchor_item,
        scroll_anchor_offset: scroll_anchor_offset,
        excluded_password_fields: excluded_pw,
    };
}

pub fn encode_recovery_snapshot(snap: ProcessRecoverySnapshot^) -> Vec<u8> {
    var payload: Vec<u8> = Vec.new();
    let doc_bytes = string.as_bytes(snap.committed_doc^);
    push_u32_le(payload~, doc_bytes.len():>u32);
    var i: i64 = 0;
    while i < doc_bytes.len() {
        payload.push(doc_bytes[i]);
        i += 1;
    }
    push_u64_le(payload~, snap.draft_rev);
    push_u64_le(payload~, snap.scroll_anchor_item.source_id);
    push_u64_le(payload~, snap.scroll_anchor_item.source_gen);
    push_u64_le(payload~, snap.scroll_anchor_item.item_id);
    push_u64_le(payload~, snap.scroll_anchor_item.item_gen);
    push_f64_q16(payload~, snap.scroll_anchor_offset);
    push_i64_le(payload~, snap.excluded_password_fields);

    let csum = fnv1a_32(payload.as_slice(), 0, payload.len());
    var out: Vec<u8> = Vec.new();
    push_u32_le(out~, recovery_snapshot_magic());
    push_u32_le(out~, snap.snapshot_version);
    push_u32_le(out~, payload.len():>u32);
    push_u32_le(out~, csum);
    var j: i64 = 0;
    let ps = payload.as_slice();
    while j < ps.len() {
        out.push(ps[j]);
        j += 1;
    }
    return out;
}

pub fn decode_recovery_snapshot(buf: [u8]^) -> ProcessRecoverySnapshot!RecoveryError {
    if buf.len() < 16 { return .err(RecoveryError.Truncated); }
    var rd = WireReader.new(0);
    let magic = rd.read_u32_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    if magic != recovery_snapshot_magic() { return .err(RecoveryError.InvalidMagic); }
    let ver = rd.read_u32_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    if ver != package_version() { return .err(RecoveryError.InvalidVersion); }
    let plen = rd.read_u32_le(buf) match { .ok(v) => v:>i64, .err(_) => { return .err(RecoveryError.Truncated); } };
    let expected_csum = rd.read_u32_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    if plen < 0 || 16 + plen > buf.len() { return .err(RecoveryError.Truncated); }
    if fnv1a_32(buf, 16, 16 + plen) != expected_csum { return .err(RecoveryError.ChecksumMismatch); }

    let doc_len = rd.read_u32_le(buf) match { .ok(v) => v:>i64, .err(_) => { return .err(RecoveryError.Truncated); } };
    if doc_len < 0 || rd.pos + doc_len > 16 + plen { return .err(RecoveryError.Truncated); }
    var raw_doc: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < doc_len {
        raw_doc.push(buf[rd.pos + i]);
        i += 1;
    }
    rd.pos += doc_len;
    let doc = string.from_utf8(raw_doc.as_slice(), 1048576) match {
        .ok(s) => s,
        .err(_) => { return .err(RecoveryError.InvalidUtf8); }
    };

    let draft_rev = rd.read_u64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let src_id = rd.read_u64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let src_gen = rd.read_u64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let item_id = rd.read_u64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let item_gen = rd.read_u64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let offset = rd.read_f64_q16(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };
    let excl_pw = rd.read_i64_le(buf) match { .ok(v) => v, .err(_) => { return .err(RecoveryError.Truncated); } };

    return ProcessRecoverySnapshot {
        snapshot_version: ver,
        committed_doc: doc,
        draft_rev: draft_rev,
        scroll_anchor_item: zui_abi.ItemKey.new(src_id, src_gen, item_id, item_gen),
        scroll_anchor_offset: offset,
        excluded_password_fields: excl_pw,
    };
}

pub struct AndroidHost {
    pub driver: zui_host.HostDriver,
    pub in_flight_surface_renders: i64,
    pub surface_destroy_count: i64,
    pub touches: Vec<ActiveTouchPointer>,
    pub virtual_nodes: Vec<AndroidVirtualNode>,
    pub next_pointer_seq: u64,
    pub next_text_req_seq: u64,
}

impl AndroidHost {
    pub fn new(root_id: u64, width: f64, height: f64, density_scale: f64) -> AndroidHost {
        return AndroidHost {
            driver: zui_host.HostDriver.new_with_caps(root_id, width, height, density_scale, android_capabilities()),
            in_flight_surface_renders: 0,
            surface_destroy_count: 0,
            touches: Vec.new(),
            virtual_nodes: Vec.new(),
            next_pointer_seq: 1u64,
            next_text_req_seq: 1u64,
        };
    }

    pub fn begin_surface_render(self~) -> bool {
        if !self.driver.surface_attached || self.driver.closed {
            return false;
        }
        self.in_flight_surface_renders += 1;
        return true;
    }

    pub fn end_surface_render(self~) {
        if self.in_flight_surface_renders > 0 {
            self.in_flight_surface_renders -= 1;
        }
    }

    // Android SurfaceHolder.Callback.surfaceDestroyed synchronous deadline (§6.5):
    // MUST stop ALL surface access, abort in-flight renders, and cancel surface-bound pointers
    // BEFORE this callback returns — WITHOUT destroying Root or committed edits!
    pub fn on_surface_destroyed_sync(self~) -> SurfaceDestroyReceipt {
        let old_surface = self.driver.surface;
        let aborted_renders = self.in_flight_surface_renders;
        self.in_flight_surface_renders = 0;

        var cancelled_ptrs: i64 = 0;
        var kept_touches: Vec<ActiveTouchPointer> = Vec.new();
        var i: i64 = 0;
        while i < self.touches.len() {
            let t = self.touches.at(i).*;
            if t.surface.eq(old_surface) {
                cancelled_ptrs += 1;
            } else {
                kept_touches.push(t);
            }
            i += 1;
        }
        self.touches = kept_touches;

        self.driver.detach_surface();
        self.surface_destroy_count += 1;

        return SurfaceDestroyReceipt {
            surface_stopped_before_return: (self.in_flight_surface_renders == 0) && !self.driver.surface_attached,
            surface_attached_after: self.driver.surface_attached,
            in_flight_renders_aborted: aborted_renders,
            active_pointers_cancelled: cancelled_ptrs,
            root_preserved: !self.driver.closed && self.driver.root.is_valid(),
            old_surface: old_surface,
        };
    }

    pub fn on_surface_created(self~, width: f64, height: f64, density_scale: f64) -> zui_abi.SurfaceId {
        return self.driver.attach_surface(width, height, density_scale);
    }

    // GM Rule #4: fractional-DPI physical-edge snapping (e.g. Android 2.625x / 420dpi).
    pub fn snap_logical_rect(self^, rect: zui_abi.RectF) -> zui_abi.RectI {
        return zui_abi.snap_rect_physical(rect, self.driver.env.scale);
    }

    // Multi-touch tracking strictly keyed by Android `pointerId` (NEVER `actionIndex`!).
    pub fn on_motion_touch(
        self~,
        pointer_id: u64,
        action_index: i32,
        phase: zui_abi.PointerPhase,
        pos: zui_abi.PointF,
        timestamp_ns: u64,
    ) -> Option<zui_abi.PointerEvent> {
        if !self.driver.surface_attached || self.driver.closed {
            return Option.<zui_abi.PointerEvent>.None();
        }
        let seq = self.next_pointer_seq;
        self.next_pointer_seq += 1u64;

        var existing_idx: i64 = -1;
        var i: i64 = 0;
        while i < self.touches.len() {
            if self.touches.at(i).pointer_id == pointer_id {
                existing_idx = i;
                break;
            }
            i += 1;
        }

        phase match {
            zui_abi.PointerPhase.Down => {
                let rec = ActiveTouchPointer {
                    pointer_id: pointer_id,
                    surface: self.driver.surface,
                    down_pos: pos,
                    pos: pos,
                    last_action_index: action_index,
                    active: true,
                };
                if existing_idx >= 0 {
                    self.touches.at_mut(existing_idx).* = rec;
                } else {
                    self.touches.push(rec);
                }
                return Option.<zui_abi.PointerEvent>.Some(
                    zui_abi.PointerEvent.touch(pointer_id, phase, pos, self.driver.env.rev, seq, timestamp_ns)
                );
            }
            zui_abi.PointerPhase.Move => {
                if existing_idx < 0 { return Option.<zui_abi.PointerEvent>.None(); }
                if !self.touches.at(existing_idx).surface.eq(self.driver.surface) {
                    return Option.<zui_abi.PointerEvent>.None();
                }
                self.touches.at_mut(existing_idx).pos = pos;
                self.touches.at_mut(existing_idx).last_action_index = action_index;
                return Option.<zui_abi.PointerEvent>.Some(
                    zui_abi.PointerEvent.touch(pointer_id, phase, pos, self.driver.env.rev, seq, timestamp_ns)
                );
            }
            zui_abi.PointerPhase.Up => {
                if existing_idx < 0 { return Option.<zui_abi.PointerEvent>.None(); }
                let same_surface = self.touches.at(existing_idx).surface.eq(self.driver.surface);
                var kept: Vec<ActiveTouchPointer> = Vec.new();
                var k: i64 = 0;
                while k < self.touches.len() {
                    if k != existing_idx { kept.push(self.touches.at(k).*); }
                    k += 1;
                }
                self.touches = kept;
                if !same_surface {
                    return Option.<zui_abi.PointerEvent>.None();
                }
                return Option.<zui_abi.PointerEvent>.Some(
                    zui_abi.PointerEvent.touch(pointer_id, phase, pos, self.driver.env.rev, seq, timestamp_ns)
                );
            }
            zui_abi.PointerPhase.Cancel => {
                if existing_idx >= 0 {
                    var kept: Vec<ActiveTouchPointer> = Vec.new();
                    var k: i64 = 0;
                    while k < self.touches.len() {
                        if k != existing_idx { kept.push(self.touches.at(k).*); }
                        k += 1;
                    }
                    self.touches = kept;
                }
                return Option.<zui_abi.PointerEvent>.Some(
                    zui_abi.PointerEvent.touch(pointer_id, phase, pos, self.driver.env.rev, seq, timestamp_ns)
                );
            }
            _ => {
                return Option.<zui_abi.PointerEvent>.None();
            }
        };
    }

    pub fn active_touch_count(self^) -> i64 {
        return self.touches.len();
    }

    pub fn find_touch_by_pointer_id(self^, pointer_id: u64) -> Option<ActiveTouchPointer> {
        var i: i64 = 0;
        while i < self.touches.len() {
            let t = self.touches.at(i).*;
            if t.pointer_id == pointer_id {
                return Option.<ActiveTouchPointer>.Some(t);
            }
            i += 1;
        }
        return Option.<ActiveTouchPointer>.None();
    }

    // Android InputConnection nested beginBatchEdit / endBatchEdit + UTF-16 operations -> zui_host.TextSession.
    pub fn ic_begin_batch_edit(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
    ) -> zui_host.EditStatus {
        let _ = self;
        return session.begin_batch(caller);
    }

    pub fn ic_end_batch_edit(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
    ) -> bool {
        let _ = self;
        return session.end_batch(caller);
    }

    pub fn ic_set_composing_text_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        composing_utf8: [u8]^,
        cursor_utf16: i64,
    ) -> zui_host.EditStatus {
        let cursor_b = zui_host.utf16_to_utf8_byte(composing_utf8, cursor_utf16);
        if cursor_b < 0 { return zui_host.EditStatus.InvalidRange; }
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.set_preedit(caller, session.doc_rev, seq, composing_utf8, cursor_b);
    }

    pub fn ic_commit_text_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        text_utf8: [u8]^,
    ) -> zui_host.EditStatus {
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.commit_preedit(caller, session.doc_rev, seq, text_utf8);
    }

    pub fn ic_delete_surrounding_text_utf16(
        self~,
        session: zui_host.TextSession~,
        caller: zui_abi.SessionId,
        before_u16: i64,
        after_u16: i64,
    ) -> zui_host.EditStatus {
        if before_u16 < 0 || after_u16 < 0 {
            return zui_host.EditStatus.InvalidRange;
        }
        let bytes = session.committed_bytes();
        let caret_u16 = utf8_byte_to_utf16_units(bytes, session.sel_active_byte);
        let total_u16 = utf8_byte_to_utf16_units(bytes, bytes.len());
        let start_u16 = zui_abi.i64_max(0, caret_u16 - before_u16);
        let end_u16 = zui_abi.i64_min(total_u16, caret_u16 + after_u16);
        let seq = self.next_text_req_seq;
        self.next_text_req_seq += 1u64;
        return session.replace_range(
            caller,
            session.doc_rev,
            seq,
            zui_host.TextIndexUnit.Utf16CodeUnit,
            start_u16,
            end_u16,
            "",
        );
    }

    // Android Virtual A11y (AccessibilityNodeProvider) sync & action dispatch.
    pub fn sync_virtual_a11y(self~) -> i64 {
        var out: Vec<AndroidVirtualNode> = Vec.new();
        let src = self.driver.a11y.nodes.as_slice();
        var i: i64 = 0;
        while i < src.len() {
            let n = src[i]^;
            var lbl = string.empty();
            if !n.flags.password {
                string.clone(n.name^, 65536) match { .ok(c) => { lbl = c; } .err(_) => {} };
            }
            out.push(AndroidVirtualNode {
                virtual_view_id: (i + 1):>i32,
                node_id: n.node_id,
                binding: n.binding,
                label: lbl,
                bounds: n.bounds,
                has_bounds: n.has_bounds,
                clickable: (n.action_mask & zui_host.act_click()) != 0u32,
                focusable: n.flags.focusable,
                focused: n.flags.focused,
                enabled: n.flags.enabled,
            });
            i += 1;
        }
        self.virtual_nodes = out;
        return self.virtual_nodes.len();
    }

    pub fn perform_virtual_a11y_action(
        self^,
        virtual_view_id: i32,
        action_bit: u32,
    ) -> zui_host.SemanticsActionOutcome {
        var i: i64 = 0;
        let vs = self.virtual_nodes.as_slice();
        while i < vs.len() {
            if vs[i].virtual_view_id == virtual_view_id {
                let req = zui_host.SemanticsActionRequest {
                    root: self.driver.root,
                    tree_gen: self.driver.a11y.tree_gen,
                    node_id: vs[i].node_id,
                    binding: vs[i].binding,
                    action_bit: action_bit,
                    item_key: zui_abi.ItemKey.invalid(),
                };
                return self.driver.a11y.validate_action(req);
            }
            i += 1;
        }
        return zui_host.SemanticsActionOutcome.RejectedRevokedNode;
    }
}

// Restores an AndroidHost + TextSession after OS process kill onto FRESHLY MINTED
// RootId / HostViewId / SurfaceId / SessionId without relying on onDestroy (§6.5).
pub fn restore_android_after_process_kill(
    snap: ProcessRecoverySnapshot^,
    fresh_root_id: u64,
    fresh_root_gen: u64,
    width: f64,
    height: f64,
    density_scale: f64,
    editor_slot: u32,
) -> AndroidRestoredState {
    var host = AndroidHost.new(fresh_root_id, width, height, density_scale);
    let rgen = if fresh_root_gen == 0u64 { 2u64 } else { fresh_root_gen };
    host.driver.root = zui_abi.RootId.new(fresh_root_id, rgen);
    host.driver.services.root = host.driver.root;
    host.driver.a11y.root = host.driver.root;
    let _new_view = host.driver.swap_host_view();
    let _new_surf = host.on_surface_created(width, height, density_scale);

    let fresh_session_id = host.driver.mint_text_session_id(editor_slot);
    let fresh_binding = zui_abi.BindingId.new(host.driver.root, editor_slot, 1u64, 1u64);
    let session = zui_host.TextSession.open(
        fresh_session_id,
        fresh_binding,
        string.as_bytes(snap.committed_doc^),
        snap.draft_rev,
        false,
    );
    return AndroidRestoredState {
        host: host,
        session: session,
        restored_draft_rev: snap.draft_rev,
        restored_scroll_item: snap.scroll_anchor_item,
        restored_scroll_offset: snap.scroll_anchor_offset,
    };
}
