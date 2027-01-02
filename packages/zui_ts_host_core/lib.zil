// Platform-neutral Native Desktop Host Core for Same-Source TypeScript Components (`packages/zui_ts_host_core`).
//
// Shared verbatim by BOTH Linux (`apps/ts_native_host`) and Windows x64 (`apps/ts_native_host_win`):
// ZERO OS-specific FFI, ZERO `dlopen`, ZERO POSIX/Win32 bindings!
// Font rasterizer is injected via `TsNativeHost.new_with_fonts(width, height, fonts)`:
//   - Linux:   `zui_platform_linux.create_linux_font_registry()` (FreeType + HarfBuzz)
//   - Windows: `zui_win32_font.gdi32_win_bindings.create_native_win32_gdi_font_registry()` (Win32 GDI32)

import std.fs;
import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_controls;
import zui_host;
import zui_ts_bridge;

// ============================================================================
// Byte, Number & Minimal JSON-Lines Helpers
// ============================================================================

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

pub fn push_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

pub fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn is_ws(b: u8) -> bool {
    return b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8;
}

fn tokens_has_word(tokens: [u8]^, word: [u8]^) -> bool {
    let wlen = word.len();
    if wlen == 0 || tokens.len() < wlen { return false; }
    var pos: i64 = 0;
    while pos < tokens.len() {
        while pos < tokens.len() && is_ws(tokens[pos]) { pos += 1; }
        let start = pos;
        while pos < tokens.len() && !is_ws(tokens[pos]) { pos += 1; }
        if pos - start == wlen {
            var ok = true;
            var k: i64 = 0;
            while k < wlen {
                if tokens[start + k] != word[k] {
                    ok = false;
                    break;
                }
                k += 1;
            }
            if ok { return true; }
        }
    }
    return false;
}

fn push_u64_dec(dst: Vec<u8>~, v: u64) {
    if v == 0u64 {
        dst.push(48u8);
        return;
    }
    var digits: Vec<u8> = Vec.new();
    var cur = v;
    while cur > 0u64 {
        let d = u8(cur % 10u64);
        digits.push(48u8 + d);
        cur = cur / 10u64;
    }
    var i = digits.len() - 1;
    while i >= 0 {
        dst.push(digits.as_slice()[i]);
        i -= 1;
    }
}

fn push_i64_dec(dst: Vec<u8>~, v: i64) {
    if v < 0 {
        dst.push(45u8);
        push_u64_dec(dst, u64(0 - v));
    } else {
        push_u64_dec(dst, u64(v));
    }
}

fn push_f64_2dec(dst: Vec<u8>~, v: f64) {
    var val = v;
    if !(val == val) || val > 1000000.0 || val < -1000000.0 {
        val = 0.0;
    }
    if val < 0.0 {
        dst.push(45u8);
        val = 0.0 - val;
    }
    let scaled = i64(zui_abi.f64_floor(val * 100.0 + 0.5));
    let whole = scaled / 100;
    let frac = scaled % 100;
    push_i64_dec(dst, whole);
    dst.push(46u8);
    dst.push(48u8 + u8(frac / 10));
    dst.push(48u8 + u8(frac % 10));
}

fn json_push_str(dst: Vec<u8>~, s: [u8]^) {
    dst.push(34u8); // '"'
    var i: i64 = 0;
    while i < s.len() {
        let b = s[i];
        if b == 34u8 {
            dst.push(92u8);
            dst.push(34u8);
        } else if b == 92u8 {
            dst.push(92u8);
            dst.push(92u8);
        } else if b == 10u8 {
            dst.push(92u8);
            dst.push(110u8);
        } else if b == 13u8 {
            dst.push(92u8);
            dst.push(114u8);
        } else if b == 9u8 {
            dst.push(92u8);
            dst.push(116u8);
        } else {
            dst.push(b);
        }
        i += 1;
    }
    dst.push(34u8);
}

fn hex_val(b: u8) -> i64 {
    if b >= 48u8 && b <= 57u8 { return i64(b - 48u8); }
    if b >= 65u8 && b <= 70u8 { return i64(b - 65u8) + 10; }
    if b >= 97u8 && b <= 102u8 { return i64(b - 97u8) + 10; }
    return -1;
}

fn push_utf8_cp(dst: Vec<u8>~, cp: u32) {
    if cp < 0x80u32 {
        dst.push(u8(cp));
    } else if cp < 0x800u32 {
        dst.push(u8(0xC0u32 | (cp >> 6u32)));
        dst.push(u8(0x80u32 | (cp & 0x3Fu32)));
    } else if cp < 0x10000u32 {
        dst.push(u8(0xE0u32 | (cp >> 12u32)));
        dst.push(u8(0x80u32 | ((cp >> 6u32) & 0x3Fu32)));
        dst.push(u8(0x80u32 | (cp & 0x3Fu32)));
    } else {
        dst.push(u8(0xF0u32 | (cp >> 18u32)));
        dst.push(u8(0x80u32 | ((cp >> 12u32) & 0x3Fu32)));
        dst.push(u8(0x80u32 | ((cp >> 6u32) & 0x3Fu32)));
        dst.push(u8(0x80u32 | (cp & 0x3Fu32)));
    }
}

// Find the value start index after `"key":` in a flat JSON object line (respecting string literals).
fn json_find_value_pos(line: [u8]^, key: [u8]^) -> i64 {
    let n = line.len();
    let klen = key.len();
    var i: i64 = 0;
    var depth: i64 = 0;
    while i < n {
        let b = line[i];
        if b == 123u8 { // '{'
            depth += 1;
            i += 1;
        } else if b == 125u8 { // '}'
            depth -= 1;
            i += 1;
        } else if b == 34u8 { // '"'
            let str_start = i + 1;
            var j = str_start;
            while j < n {
                if line[j] == 92u8 && j + 1 < n {
                    j += 2;
                } else if line[j] == 34u8 {
                    break;
                } else {
                    j += 1;
                }
            }
            let str_end = j;
            var after = str_end + 1;
            while after < n && is_ws(line[after]) { after += 1; }
            if depth == 1 && after < n && line[after] == 58u8 && (str_end - str_start == klen) {
                var eq = true;
                var k: i64 = 0;
                while k < klen {
                    if line[str_start + k] != key[k] {
                        eq = false;
                        break;
                    }
                    k += 1;
                }
                if eq {
                    var vpos = after + 1;
                    while vpos < n && is_ws(line[vpos]) { vpos += 1; }
                    return vpos;
                }
            }
            i = str_end + 1;
        } else {
            i += 1;
        }
    }
    return -1;
}

fn json_get_string(line: [u8]^, key: [u8]^) -> (bool, Vec<u8>) {
    var out: Vec<u8> = Vec.new();
    let pos = json_find_value_pos(line, key);
    if pos < 0 || pos >= line.len() || line[pos] != 34u8 {
        return (false, out);
    }
    var i = pos + 1;
    while i < line.len() {
        let b = line[i];
        if b == 34u8 {
            return (true, out);
        }
        if b == 92u8 && i + 1 < line.len() {
            let esc = line[i + 1];
            if esc == 34u8 { out.push(34u8); i += 2; }
            else if esc == 92u8 { out.push(92u8); i += 2; }
            else if esc == 47u8 { out.push(47u8); i += 2; }
            else if esc == 110u8 { out.push(10u8); i += 2; }
            else if esc == 114u8 { out.push(13u8); i += 2; }
            else if esc == 116u8 { out.push(9u8); i += 2; }
            else if esc == 117u8 && i + 5 < line.len() {
                let h0 = hex_val(line[i + 2]);
                let h1 = hex_val(line[i + 3]);
                let h2 = hex_val(line[i + 4]);
                let h3 = hex_val(line[i + 5]);
                if h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0 {
                    let cp = u32((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
                    push_utf8_cp(out~, cp);
                    i += 6;
                } else {
                    i += 2;
                }
            } else {
                out.push(esc);
                i += 2;
            }
        } else {
            out.push(b);
            i += 1;
        }
    }
    return (false, out);
}

fn json_get_i64(line: [u8]^, key: [u8]^) -> (bool, i64) {
    let pos = json_find_value_pos(line, key);
    if pos < 0 || pos >= line.len() { return (false, 0); }
    var i = pos;
    var neg = false;
    if line[i] == 45u8 {
        neg = true;
        i += 1;
    }
    var any = false;
    var acc: i64 = 0;
    while i < line.len() && line[i] >= 48u8 && line[i] <= 57u8 {
        any = true;
        acc = acc * 10 + i64(line[i] - 48u8);
        i += 1;
    }
    if !any { return (false, 0); }
    return (true, if neg { 0 - acc } else { acc });
}

fn json_get_f64(line: [u8]^, key: [u8]^) -> (bool, f64) {
    let pos = json_find_value_pos(line, key);
    if pos < 0 || pos >= line.len() { return (false, 0.0); }
    var i = pos;
    var neg = false;
    if line[i] == 45u8 {
        neg = true;
        i += 1;
    }
    var any = false;
    var whole: f64 = 0.0;
    while i < line.len() && line[i] >= 48u8 && line[i] <= 57u8 {
        any = true;
        whole = whole * 10.0 + f64(line[i] - 48u8);
        i += 1;
    }
    var frac: f64 = 0.0;
    var div: f64 = 1.0;
    if i < line.len() && line[i] == 46u8 {
        i += 1;
        while i < line.len() && line[i] >= 48u8 && line[i] <= 57u8 {
            any = true;
            div = div * 10.0;
            frac = frac + f64(line[i] - 48u8) / div;
            i += 1;
        }
    }
    if !any { return (false, 0.0); }
    let res = whole + frac;
    return (true, if neg { 0.0 - res } else { res });
}

fn json_get_bool(line: [u8]^, key: [u8]^) -> (bool, bool) {
    let pos = json_find_value_pos(line, key);
    if pos < 0 || pos >= line.len() { return (false, false); }
    if pos + 4 <= line.len() && bytes_eq(line[pos..(pos + 4)], "true") {
        return (true, true);
    }
    if pos + 5 <= line.len() && bytes_eq(line[pos..(pos + 5)], "false") {
        return (true, false);
    }
    return (false, false);
}

fn json_get_u64_array(line: [u8]^, key: [u8]^) -> Vec<u64> {
    var out: Vec<u64> = Vec.new();
    let pos = json_find_value_pos(line, key);
    if pos < 0 || pos >= line.len() || line[pos] != 91u8 { // '['
        return out;
    }
    var i = pos + 1;
    while i < line.len() && line[i] != 93u8 { // ']'
        while i < line.len() && (is_ws(line[i]) || line[i] == 44u8) { i += 1; }
        if i >= line.len() || line[i] == 93u8 { break; }
        var acc: u64 = 0u64;
        var any = false;
        while i < line.len() && line[i] >= 48u8 && line[i] <= 57u8 {
            any = true;
            acc = acc * 10u64 + u64(line[i] - 48u8);
            i += 1;
        }
        if any {
            out.push(acc);
        } else {
            i += 1;
        }
    }
    return out;
}

// ============================================================================
// Wire-Protocol Enum Decoders (matching packages/zui_ts_bridge/lib.zil)
// ============================================================================

fn parse_portable_tag(s: [u8]^) -> zui_ts_bridge.PortableTag {
    if bytes_eq(s, "Div") { return zui_ts_bridge.PortableTag.Div; }
    if bytes_eq(s, "Span") { return zui_ts_bridge.PortableTag.Span; }
    if bytes_eq(s, "Button") { return zui_ts_bridge.PortableTag.Button; }
    if bytes_eq(s, "Switch") { return zui_ts_bridge.PortableTag.Switch; }
    if bytes_eq(s, "Input") { return zui_ts_bridge.PortableTag.Input; }
    if bytes_eq(s, "Section") { return zui_ts_bridge.PortableTag.Section; }
    if bytes_eq(s, "Splitter") { return zui_ts_bridge.PortableTag.Splitter; }
    if bytes_eq(s, "Canvas2D") { return zui_ts_bridge.PortableTag.Canvas2D; }
    if bytes_eq(s, "WebOnlyIframe") { return zui_ts_bridge.PortableTag.WebOnlyIframe; }
    if bytes_eq(s, "WebOnlySvgForeignObject") { return zui_ts_bridge.PortableTag.WebOnlySvgForeignObject; }
    return zui_ts_bridge.PortableTag.WebOnlyCustomDom;
}

fn parse_prop_id(s: [u8]^) -> zui_ts_bridge.PropId {
    if bytes_eq(s, "ClassZss") { return zui_ts_bridge.PropId.ClassZss; }
    if bytes_eq(s, "TextContent") { return zui_ts_bridge.PropId.TextContent; }
    if bytes_eq(s, "Disabled") { return zui_ts_bridge.PropId.Disabled; }
    if bytes_eq(s, "Hidden") { return zui_ts_bridge.PropId.Hidden; }
    if bytes_eq(s, "AriaExpanded") { return zui_ts_bridge.PropId.AriaExpanded; }
    if bytes_eq(s, "AriaLabel") { return zui_ts_bridge.PropId.AriaLabel; }
    if bytes_eq(s, "Value") { return zui_ts_bridge.PropId.Value; }
    if bytes_eq(s, "Placeholder") { return zui_ts_bridge.PropId.Placeholder; }
    if bytes_eq(s, "ReadOnly") { return zui_ts_bridge.PropId.ReadOnly; }
    if bytes_eq(s, "SplitRatio") { return zui_ts_bridge.PropId.SplitRatio; }
    if bytes_eq(s, "SplitMinFirst") { return zui_ts_bridge.PropId.SplitMinFirst; }
    if bytes_eq(s, "SplitMaxFirst") { return zui_ts_bridge.PropId.SplitMaxFirst; }
    if bytes_eq(s, "SplitMinSecond") { return zui_ts_bridge.PropId.SplitMinSecond; }
    if bytes_eq(s, "SplitAxisVertical") { return zui_ts_bridge.PropId.SplitAxisVertical; }
    if bytes_eq(s, "EditSeqAck") { return zui_ts_bridge.PropId.EditSeqAck; }
    if bytes_eq(s, "TabIndex") { return zui_ts_bridge.PropId.TabIndex; }
    if bytes_eq(s, "Checked") { return zui_ts_bridge.PropId.Checked; }
    if bytes_eq(s, "WidthPx") { return zui_ts_bridge.PropId.WidthPx; }
    if bytes_eq(s, "HeightPx") { return zui_ts_bridge.PropId.HeightPx; }
    if bytes_eq(s, "NodeKey") { return zui_ts_bridge.PropId.NodeKey; }
    if bytes_eq(s, "DomInnerHtml") { return zui_ts_bridge.PropId.DomInnerHtml; }
    if bytes_eq(s, "DomStyleInlineRaw") { return zui_ts_bridge.PropId.DomStyleInlineRaw; }
    return zui_ts_bridge.PropId.DomGetBoundingClientRectSync;
}

fn parse_event_kind(s: [u8]^) -> zui_ts_bridge.EventKind {
    if bytes_eq(s, "Click") { return zui_ts_bridge.EventKind.Click; }
    if bytes_eq(s, "Input") { return zui_ts_bridge.EventKind.Input; }
    if bytes_eq(s, "PointerDown") { return zui_ts_bridge.EventKind.PointerDown; }
    if bytes_eq(s, "PointerMove") { return zui_ts_bridge.EventKind.PointerMove; }
    if bytes_eq(s, "PointerUp") { return zui_ts_bridge.EventKind.PointerUp; }
    if bytes_eq(s, "Toggle") { return zui_ts_bridge.EventKind.Toggle; }
    return zui_ts_bridge.EventKind.KeyDown;
}

fn semantics_role_name(r: zui_host.SemanticsRole) -> [u8]^ {
    r match {
        zui_host.SemanticsRole.Root => { return "root"; }
        zui_host.SemanticsRole.Panel => { return "panel"; }
        zui_host.SemanticsRole.Button => { return "button"; }
        zui_host.SemanticsRole.TextInput => { return "text_input"; }
        zui_host.SemanticsRole.Checkbox => { return "checkbox"; }
        zui_host.SemanticsRole.List => { return "list"; }
        zui_host.SemanticsRole.ListItem => { return "list_item"; }
        zui_host.SemanticsRole.TabList => { return "tab_list"; }
        zui_host.SemanticsRole.Tab => { return "tab"; }
        zui_host.SemanticsRole.SplitPane => { return "split_pane"; }
        zui_host.SemanticsRole.Popup => { return "popup"; }
        zui_host.SemanticsRole.Status => { return "status"; }
        zui_host.SemanticsRole.Canvas => { return "canvas"; }
    };
    return "panel";
}

fn batch_status_name(st: zui_ts_bridge.BatchStatus) -> [u8]^ {
    st match {
        zui_ts_bridge.BatchStatus.Committed => { return "Committed"; }
        zui_ts_bridge.BatchStatus.RejectedBaseMismatch => { return "RejectedBaseMismatch"; }
        zui_ts_bridge.BatchStatus.RejectedUnsupportedProp => { return "RejectedUnsupportedProp"; }
        zui_ts_bridge.BatchStatus.RejectedHandlerThrow => { return "RejectedHandlerThrow"; }
        zui_ts_bridge.BatchStatus.PendingYield => { return "PendingYield"; }
    };
    return "RejectedUnsupportedProp";
}

fn diag_reason_name(r: zui_ts_bridge.DiagReason) -> [u8]^ {
    r match {
        zui_ts_bridge.DiagReason.None => { return "None"; }
        zui_ts_bridge.DiagReason.UnsupportedTag => { return "UnsupportedTag"; }
        zui_ts_bridge.DiagReason.UnsupportedProp => { return "UnsupportedProp"; }
        zui_ts_bridge.DiagReason.SyncForcedLayoutAfterStyleWrite => { return "SyncForcedLayoutAfterStyleWrite"; }
        zui_ts_bridge.DiagReason.BaseRevMismatch => { return "BaseRevMismatch"; }
        zui_ts_bridge.DiagReason.HandlerThrew => { return "HandlerThrew"; }
        zui_ts_bridge.DiagReason.PendingAsyncYield => { return "PendingAsyncYield"; }
        zui_ts_bridge.DiagReason.NodeNotFound => { return "NodeNotFound"; }
        zui_ts_bridge.DiagReason.DuplicateNodeId => { return "DuplicateNodeId"; }
        zui_ts_bridge.DiagReason.InvalidRootId => { return "InvalidRootId"; }
        zui_ts_bridge.DiagReason.ViewportEnvRevChanged => { return "ViewportEnvRevChanged"; }
    };
    return "None";
}

// ============================================================================
// Native ZUI Desktop Host Engine (ZERO WebView!)
// ============================================================================

pub struct InputSessionSlot {
    pub active: bool,
    pub node_id: u64,
    pub binding: zui_abi.BindingId,
    pub session: zui_ts_bridge.ControlledSearchInput,
}

pub struct TsNativeHost {
    pub root_id: zui_abi.RootId,
    pub env: zui_abi.LayoutEnv,
    pub bridge: zui_ts_bridge.TsBridgeRoot,
    pub tree: zui_controls.ControlTree,
    pub focus: zui_controls.FocusManager,
    pub styles: zui_style.StyleRegistry,
    pub theme: zui_style.Theme,
    pub fonts: zui_text.FontRegistry,
    pub unicode: zui_text.UnicodeProvider,
    pub raster_cache: zui_text.GlyphRasterCache,
    pub a11y_tree: zui_host.SemanticsTree,
    pub root_bridge_node_id: u64,
    pub pending_batch: zui_ts_bridge.TsCommitBatch,
    pub in_batch: bool,
    // Canonical per-input editing sessions (`ControlledSearchInput` wrapping `zui_host.TextSession`),
    // strictly owned by `(node_id, BindingId)` so reusing a `node_id` across RemoveNode+CreateNode
    // can NEVER inherit an old unmounted field's unacked text, edit_seq, or caret!
    // `ControlTree` and `SemanticsTree` ALWAYS project from these sessions (zero split-brain!).
    pub input_sessions: Vec<InputSessionSlot>,
    pub search_session_id: zui_abi.SessionId,
    pub next_req_seq: u64,
    pub total_commits: u64,
    pub total_renders: u64,
    pub tree_rebuilds: u64,
    pub incremental_updates: u64,
    pub stale_acks_ignored: u64,
}

fn utf8_char_index_at_byte(s: [u8]^, byte_off: i64) -> i64 {
    return zui_ts_bridge.utf8_char_index_at_byte(s, byte_off);
}

fn utf8_prev_char_boundary(s: [u8]^, byte_off: i64) -> i64 {
    var pos = zui_ts_bridge.clamp_to_utf8_boundary(s, byte_off);
    if pos <= 0 {
        return 0;
    }
    pos -= 1;
    while pos > 0 && (s[pos] & 0xC0u8) == 0x80u8 {
        pos -= 1;
    }
    return pos;
}

fn utf8_next_char_boundary(s: [u8]^, byte_off: i64) -> i64 {
    var pos = zui_ts_bridge.clamp_to_utf8_boundary(s, byte_off);
    let n = s.len();
    if pos >= n {
        return n;
    }
    pos += 1;
    while pos < n && (s[pos] & 0xC0u8) == 0x80u8 {
        pos += 1;
    }
    return pos;
}

impl TsNativeHost {
    pub fn new_with_fonts(width: f64, height: f64, fonts: zui_text.FontRegistry) -> TsNativeHost {
        let root_id = zui_abi.RootId.new(10u64, 1u64);
        let hv = zui_abi.HostViewId.new(1u64, 1u64);
        let sid = zui_abi.SessionId.new(root_id, hv, 1u32, 1u64);
        return TsNativeHost {
            root_id: root_id,
            env: zui_abi.LayoutEnv.desktop(width, height, 1.0, 1u64),
            bridge: zui_ts_bridge.TsBridgeRoot.new(root_id),
            tree: zui_controls.ControlTree.empty(root_id),
            focus: zui_controls.FocusManager.new(),
            styles: zui_style.StyleRegistry.new(),
            theme: zui_style.Theme.dark(),
            fonts: fonts,
            unicode: zui_text.UnicodeProvider.builtin(),
            raster_cache: zui_text.GlyphRasterCache.new(1048576),
            a11y_tree: zui_host.SemanticsTree.new(root_id),
            root_bridge_node_id: 0u64,
            pending_batch: zui_ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64),
            in_batch: false,
            input_sessions: Vec.new(),
            search_session_id: sid,
            next_req_seq: 1u64,
            total_commits: 0u64,
            total_renders: 0u64,
            tree_rebuilds: 0u64,
            incremental_updates: 0u64,
            stale_acks_ignored: 0u64,
        };
    }

    pub fn live_input_session_count(self^) -> i64 {
        var count: i64 = 0;
        let slots = self.input_sessions.as_slice();
        var i: i64 = 0;
        while i < slots.len() {
            if slots[i].active {
                count += 1;
            }
            i += 1;
        }
        return count;
    }

    pub fn input_session_capacity(self^) -> i64 {
        return self.input_sessions.len();
    }

    pub fn find_input_session_for_binding(self^, node_id: u64, binding: zui_abi.BindingId) -> i64 {
        if node_id == 0u64 || !binding.is_valid() {
            return -1;
        }
        let slots = self.input_sessions.as_slice();
        var i: i64 = 0;
        while i < slots.len() {
            if slots[i].active
                && slots[i].node_id == node_id
                && slots[i].binding.eq(binding)
                && slots[i].session.session.active
                && slots[i].session.binding_id().eq(binding)
            {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_input_session(self^, node_id: u64) -> i64 {
        if node_id == 0u64 {
            return -1;
        }
        let bidx = self.bridge.find_node_index(node_id);
        if bidx < 0 {
            return -1;
        }
        let bn = self.bridge.nodes.as_slice()[bidx]^;
        let is_input = bn.tag match {
            zui_ts_bridge.PortableTag.Input => { true }
            _ => { false }
        };
        if !is_input {
            return -1;
        }
        return self.find_input_session_for_binding(node_id, bn.binding);
    }

    fn trim_trailing_inactive_input_sessions(self~) {
        while self.input_sessions.len() > 0 {
            let last = self.input_sessions.len() - 1;
            if self.input_sessions.as_slice()[last].active {
                break;
            }
            let _ = self.input_sessions.pop();
        }
    }

    fn ensure_input_session(self~, node_id: u64) -> i64 {
        let bidx = self.bridge.find_node_index(node_id);
        if bidx < 0 {
            return -1;
        }
        let is_input = self.bridge.nodes.as_slice()[bidx].tag match {
            zui_ts_bridge.PortableTag.Input => { true }
            _ => { false }
        };
        if !is_input {
            return -1;
        }
        let bnd = self.bridge.nodes.as_slice()[bidx].binding;
        let existing = self.find_input_session_for_binding(node_id, bnd);
        if existing >= 0 {
            return existing;
        }
        let init_val = clone_bytes(self.bridge.nodes.as_slice()[bidx].value_text.as_slice());
        let sess = zui_ts_bridge.ControlledSearchInput.open(
            node_id,
            self.search_session_id,
            bnd,
            init_val.as_slice(),
        );
        let new_slot = InputSessionSlot {
            active: true,
            node_id: node_id,
            binding: bnd,
            session: sess,
        };
        // Reuse the first reclaimed inactive slot so `input_sessions` stays bounded across
        // repeated mount/unmount cycles without leaking old field buffers.
        var free_idx: i64 = -1;
        var fi: i64 = 0;
        while fi < self.input_sessions.len() {
            if !self.input_sessions.as_slice()[fi].active {
                free_idx = fi;
                break;
            }
            fi += 1;
        }
        if free_idx >= 0 {
            self.input_sessions.as_mut_slice()[free_idx] = new_slot;
            return free_idx;
        }
        self.input_sessions.push(new_slot);
        return self.input_sessions.len() - 1;
    }

    // Project text & ordered UTF-8 selection [lo, hi] for `node_id` strictly FROM its canonical
    // editing session into `self.tree` (never allowing `ControlTree` to diverge from `ControlledSearchInput`,
    // while preserving directed `sel_anchor_byte`/`sel_active_byte` inside `TextSession` for Shift+Arrow).
    fn project_input_node_from_session(self~, node_id: u64) {
        let sidx = self.find_input_session(node_id);
        let tidx = self.tree.find_index_by_node_id(node_id);
        if sidx < 0 || tidx < 0 {
            return;
        }
        let txt_copy = clone_bytes(self.input_sessions.as_slice()[sidx].session.visible_committed_bytes());
        let raw_sb = self.input_sessions.as_slice()[sidx].session.selection_start_byte();
        let raw_eb = self.input_sessions.as_slice()[sidx].session.selection_end_byte();
        let sb = zui_abi.i64_min(raw_sb, raw_eb);
        let eb = zui_abi.i64_max(raw_sb, raw_eb);
        let _ = self.tree.set_node_text_and_selection_at(tidx, txt_copy.as_slice(), sb, eb);
    }

    // Reconcile canonical editing sessions against `self.pending_batch` right after `bridge.commit_batch`
    // succeeds:
    // - Revokes AND clears/reclaims sessions whenever:
    //   1. `node_id` no longer exists in `bridge` OR is no longer `PortableTag.Input`, OR
    //   2. `!slot.binding.eq(bridge_node.binding)` (node was removed & recreated with a fresh
    //      `BindingId` generation, even when reusing the exact same `node_id`!).
    // - For surviving input sessions (same live `node_id` AND same `BindingId`) whose `Value` or
    //   `EditSeqAck` was touched in this batch, routes reconciliation through
    //   `ControlledSearchInput.apply_ts_controlled_prop`:
    //   * Stale acks (`ack < edit_seq` or unacked local edits in-flight) are REJECTED without clobbering
    //     canonical text or selection.
    //   * Accepted controlled rewrites update canonical text and remap selection strictly onto valid
    //     UTF-8 character boundaries (never landing inside a multi-byte sequence).
    // - Opens canonical sessions for newly mounted `PortableTag.Input` nodes (reusing reclaimed slots)
    //   and trims trailing inactive slots so `input_sessions` stays bounded.
    fn reconcile_input_sessions_after_commit(self~) {
        var si: i64 = 0;
        while si < self.input_sessions.len() {
            if self.input_sessions.as_slice()[si].active {
                let nid = self.input_sessions.as_slice()[si].node_id;
                let slot_binding = self.input_sessions.as_slice()[si].binding;
                let bidx = self.bridge.find_node_index(nid);
                var is_live_same_input = false;
                if bidx >= 0 {
                    let bn = self.bridge.nodes.as_slice()[bidx]^;
                    let is_input = bn.tag match {
                        zui_ts_bridge.PortableTag.Input => { true }
                        _ => { false }
                    };
                    if is_input && slot_binding.eq(bn.binding) {
                        is_live_same_input = true;
                    }
                }
                if !is_live_same_input {
                    self.input_sessions.as_mut_slice()[si].session.revoke_and_clear();
                    self.input_sessions.as_mut_slice()[si].active = false;
                    self.input_sessions.as_mut_slice()[si].node_id = 0u64;
                    self.input_sessions.as_mut_slice()[si].binding = zui_abi.BindingId.invalid();
                } else {
                    var has_value_op = false;
                    var has_ack_op = false;
                    var batch_ack_seq: u64 = 0u64;
                    let ops = self.pending_batch.ops.as_slice();
                    var oi: i64 = 0;
                    while oi < ops.len() {
                        let op = ops[oi]^;
                        if op.node_id == nid {
                            op.kind match {
                                zui_ts_bridge.BridgeOpKind.SetProp => {
                                    op.prop match {
                                        zui_ts_bridge.PropId.Value => { has_value_op = true; }
                                        zui_ts_bridge.PropId.EditSeqAck => {
                                            has_ack_op = true;
                                            if op.value.i64_val > 0 {
                                                batch_ack_seq = u64(op.value.i64_val);
                                            }
                                        }
                                        _ => {}
                                    };
                                }
                                zui_ts_bridge.BridgeOpKind.ClearProp => {
                                    op.prop match {
                                        zui_ts_bridge.PropId.Value => { has_value_op = true; }
                                        _ => {}
                                    };
                                }
                                _ => {}
                            };
                        }
                        oi += 1;
                    }
                    if has_value_op || has_ack_op {
                        let val_copy = clone_bytes(self.bridge.nodes.as_slice()[bidx].value_text.as_slice());
                        let outcome = self.input_sessions.as_mut_slice()[si].session.apply_ts_controlled_prop(
                            self.search_session_id,
                            has_ack_op,
                            batch_ack_seq,
                            val_copy.as_slice(),
                        );
                        outcome match {
                            zui_ts_bridge.ControlledAckOutcome.IgnoredStaleAck => {
                                self.stale_acks_ignored += 1u64;
                            }
                            _ => {}
                        };
                    }
                }
            }
            si += 1;
        }

        // Open canonical editing sessions for any newly created `PortableTag.Input` nodes
        // (reusing reclaimed slots when available).
        let n = self.bridge.nodes.len();
        var bi: i64 = 0;
        while bi < n {
            let is_input = self.bridge.nodes.as_slice()[bi].tag match {
                zui_ts_bridge.PortableTag.Input => { true }
                _ => { false }
            };
            if is_input {
                let bnid = self.bridge.nodes.as_slice()[bi].node_id;
                let _ = self.ensure_input_session(bnid);
            }
            bi += 1;
        }

        // Trim any trailing inactive slots so unmounting fields reclaims vector length.
        self.trim_trailing_inactive_input_sessions();
    }

    fn bridge_tag_to_control_kind(tag: zui_ts_bridge.PortableTag, zss_tokens: [u8]^) -> zui_controls.ControlKind {
        tag match {
            zui_ts_bridge.PortableTag.Div => {
                return if tokens_has_word(zss_tokens, "row") { zui_controls.ControlKind.Row } else { zui_controls.ControlKind.Col };
            }
            zui_ts_bridge.PortableTag.Section => {
                return if tokens_has_word(zss_tokens, "row") { zui_controls.ControlKind.Row } else { zui_controls.ControlKind.Col };
            }
            zui_ts_bridge.PortableTag.Span => { return zui_controls.ControlKind.Text; }
            zui_ts_bridge.PortableTag.Button => { return zui_controls.ControlKind.Button; }
            zui_ts_bridge.PortableTag.Switch => { return zui_controls.ControlKind.Checkbox; }
            zui_ts_bridge.PortableTag.Input => { return zui_controls.ControlKind.TextInput; }
            zui_ts_bridge.PortableTag.Splitter => { return zui_controls.ControlKind.Split; }
            _ => { return zui_controls.ControlKind.Col; }
        };
    }

    fn can_update_tree_in_place(self^, root_idx: i64) -> bool {
        let bnodes = self.bridge.nodes.as_slice();
        let tnodes = self.tree.nodes.as_slice();
        let n = bnodes.len();
        if n == 0 || tnodes.len() != n || self.tree.root_idx != root_idx {
            return false;
        }
        var i: i64 = 0;
        while i < n {
            let bn = bnodes[i]^;
            let cn = tnodes[i]^;
            if bn.node_id != cn.node_id || bn.parent_id != cn.parent_id || !bn.binding.eq(cn.binding) {
                return false;
            }
            let expected_kind = TsNativeHost.bridge_tag_to_control_kind(bn.tag, bn.zss_tokens.as_slice());
            if zui_controls.control_kind_tag(expected_kind) != zui_controls.control_kind_tag(cn.kind) {
                return false;
            }
            let bkids = bn.children.as_slice();
            let ckids = cn.children.as_slice();
            if bkids.len() != ckids.len() {
                return false;
            }
            var k: i64 = 0;
            while k < bkids.len() {
                let cidx = ckids[k];
                if cidx < 0 || cidx >= n || tnodes[cidx].node_id != bkids[k] {
                    return false;
                }
                k += 1;
            }
            i += 1;
        }
        return true;
    }

    // Reconcile committed `TsBridgeRoot` into `zui_controls.ControlTree` IN PLACE on prop-only updates
    // (preserving `FocusManager` focus, `TextInput` caret/selection, and node identity with ZERO destructive
    // tree rebuilds!), then run `zui_controls.layout_controls` (FreeType + HarfBuzz CJK) and `sync_semantics`.
    pub fn project_and_layout(self~) {
        let bnodes = self.bridge.nodes.as_slice();
        let n = bnodes.len();
        var i: i64 = 0;
        var root_idx: i64 = -1;
        while i < n {
            let bn = bnodes[i]^;
            if bn.node_id == self.root_bridge_node_id || (root_idx < 0 && bn.parent_id == 0u64) {
                root_idx = i;
            }
            i += 1;
        }

        if self.can_update_tree_in_place(root_idx) {
            // Fast incremental in-place prop reconciliation — NO destructive ControlTree rebuild!
            // For `PortableTag.Input` nodes, text & UTF-8 selection ALWAYS project strictly FROM the
            // canonical `ControlledSearchInput` session (never raw bridge `value_text`, which may
            // hold a stale ack that the editing session rejected!).
            self.tree.round = self.bridge.published_rev + 1u64;
            i = 0;
            while i < n {
                let bn = bnodes[i]^;
                let is_input = bn.tag match {
                    zui_ts_bridge.PortableTag.Input => { true }
                    _ => { false }
                };
                var dyn_params = zui_style.DynamicStyleParams.none();
                if bn.width_px > 0.0 {
                    dyn_params.has_width = true;
                    dyn_params.width = bn.width_px;
                }
                if bn.height_px > 0.0 {
                    dyn_params.has_height = true;
                    dyn_params.height = bn.height_px;
                }

                let sess_idx = if is_input { self.find_input_session_for_binding(bn.node_id, bn.binding) } else { -1 };
                var next_sel_start = self.tree.nodes.as_slice()[i].sel_start_byte;
                var next_sel_end = self.tree.nodes.as_slice()[i].sel_end_byte;
                if sess_idx >= 0 {
                    let sess = self.input_sessions.as_slice()[sess_idx].session^;
                    let canonical_txt = sess.visible_committed_bytes();
                    let raw_sb = zui_ts_bridge.clamp_to_utf8_boundary(
                        canonical_txt,
                        sess.selection_start_byte(),
                    );
                    let raw_eb = zui_ts_bridge.clamp_to_utf8_boundary(
                        canonical_txt,
                        sess.selection_end_byte(),
                    );
                    next_sel_start = zui_abi.i64_min(raw_sb, raw_eb);
                    next_sel_end = zui_abi.i64_max(raw_sb, raw_eb);
                    let _ = self.tree.update_projected_node_at(
                        i,
                        bn.binding,
                        bn.zss_tokens.as_slice(),
                        dyn_params,
                        canonical_txt,
                        bn.placeholder_text.as_slice(),
                        bn.aria_label.as_slice(),
                        u32(bn.click_handler_id),
                        bn.checked,
                        bn.aria_expanded,
                        bn.disabled,
                        bn.hidden,
                        bn.split_ratio,
                        bn.split_min_first,
                        bn.split_min_second,
                        next_sel_start,
                        next_sel_end,
                    );
                } else {
                    let next_txt = if is_input {
                        bn.value_text.as_slice()
                    } else {
                        bn.text_content.as_slice()
                    };
                    if !bytes_eq(self.tree.nodes.as_slice()[i].text.as_slice(), next_txt) {
                        next_sel_start = zui_ts_bridge.remap_selection_on_controlled_rewrite(
                            self.tree.nodes.as_slice()[i].text.as_slice(),
                            next_sel_start,
                            next_txt,
                        );
                        next_sel_end = zui_ts_bridge.remap_selection_on_controlled_rewrite(
                            self.tree.nodes.as_slice()[i].text.as_slice(),
                            next_sel_end,
                            next_txt,
                        );
                    }
                    let _ = self.tree.update_projected_node_at(
                        i,
                        bn.binding,
                        bn.zss_tokens.as_slice(),
                        dyn_params,
                        next_txt,
                        bn.placeholder_text.as_slice(),
                        bn.aria_label.as_slice(),
                        u32(bn.click_handler_id),
                        bn.checked,
                        bn.aria_expanded,
                        bn.disabled,
                        bn.hidden,
                        bn.split_ratio,
                        bn.split_min_first,
                        bn.split_min_second,
                        next_sel_start,
                        next_sel_end,
                    );
                }
                i += 1;
            }
            self.incremental_updates += 1u64;
        } else {
            // Structural mount / topology change: rebuild ControlTree while projecting surviving
            // input text & UTF-8 selection strictly from canonical `ControlledSearchInput` sessions.
            var new_tree = zui_controls.ControlTree.empty(self.root_id);
            new_tree.round = self.bridge.published_rev + 1u64;

            i = 0;
            while i < n {
                let bn = bnodes[i]^;
                let kind = TsNativeHost.bridge_tag_to_control_kind(bn.tag, bn.zss_tokens.as_slice());
                let is_input = bn.tag match {
                    zui_ts_bridge.PortableTag.Input => { true }
                    _ => { false }
                };
                let is_focusable = bn.tag match {
                    zui_ts_bridge.PortableTag.Button => { true }
                    zui_ts_bridge.PortableTag.Switch => { true }
                    zui_ts_bridge.PortableTag.Input => { true }
                    _ => { false }
                };

                var dyn_params = zui_style.DynamicStyleParams.none();
                if bn.width_px > 0.0 {
                    dyn_params.has_width = true;
                    dyn_params.width = bn.width_px;
                }
                if bn.height_px > 0.0 {
                    dyn_params.has_height = true;
                    dyn_params.height = bn.height_px;
                }

                let sess_idx = if is_input { self.find_input_session_for_binding(bn.node_id, bn.binding) } else { -1 };
                var txt_vec: Vec<u8> = Vec.new();
                var preserved_sel_start: i64 = 0;
                var preserved_sel_end: i64 = 0;
                if sess_idx >= 0 {
                    let sess = self.input_sessions.as_slice()[sess_idx].session^;
                    txt_vec = clone_bytes(sess.visible_committed_bytes());
                    let raw_sb = zui_ts_bridge.clamp_to_utf8_boundary(
                        txt_vec.as_slice(),
                        sess.selection_start_byte(),
                    );
                    let raw_eb = zui_ts_bridge.clamp_to_utf8_boundary(
                        txt_vec.as_slice(),
                        sess.selection_end_byte(),
                    );
                    preserved_sel_start = zui_abi.i64_min(raw_sb, raw_eb);
                    preserved_sel_end = zui_abi.i64_max(raw_sb, raw_eb);
                } else {
                    txt_vec = if is_input {
                        clone_bytes(bn.value_text.as_slice())
                    } else {
                        clone_bytes(bn.text_content.as_slice())
                    };
                    let prev_idx = self.tree.find_index_by_node_id(bn.node_id);
                    if prev_idx >= 0 && self.tree.nodes.as_slice()[prev_idx].binding.eq(bn.binding) {
                        let prev_nd = self.tree.nodes.as_slice()[prev_idx]^;
                        preserved_sel_start = zui_ts_bridge.remap_selection_on_controlled_rewrite(
                            prev_nd.text.as_slice(),
                            prev_nd.sel_start_byte,
                            txt_vec.as_slice(),
                        );
                        preserved_sel_end = zui_ts_bridge.remap_selection_on_controlled_rewrite(
                            prev_nd.text.as_slice(),
                            prev_nd.sel_end_byte,
                            txt_vec.as_slice(),
                        );
                    }
                }

                let _ = new_tree.append_projected_node(
                    bn.node_id,
                    u32(i + 1),
                    bn.binding,
                    bn.parent_id,
                    kind,
                    bn.zss_tokens.as_slice(),
                    dyn_params,
                    txt_vec.as_slice(),
                    bn.placeholder_text.as_slice(),
                    bn.aria_label.as_slice(),
                    u32(bn.click_handler_id),
                    bn.checked,
                    bn.aria_expanded,
                    bn.disabled,
                    bn.hidden,
                    is_focusable,
                    bn.split_ratio,
                    bn.split_min_first,
                    bn.split_min_second,
                    preserved_sel_start,
                    preserved_sel_end,
                );
                i += 1;
            }

            // Resolve child index vectors from BridgeNode.children
            i = 0;
            while i < n {
                let bkids = bnodes[i].children.as_slice();
                var c_indices: Vec<i64> = Vec.new();
                var k: i64 = 0;
                while k < bkids.len() {
                    let cidx = new_tree.find_index_by_node_id(bkids[k]);
                    if cidx >= 0 {
                        c_indices.push(cidx);
                    }
                    k += 1;
                }
                new_tree.set_node_children_at(i, c_indices);
                i += 1;
            }

            new_tree.root_idx = root_idx;
            new_tree.next_node_id = u64(n + 100);
            new_tree.next_slot = u32(n + 1);
            self.tree = new_tree;
            self.tree_rebuilds += 1u64;
        }

        // Reconcile FocusManager: preserve focus if focused node remains live/visible/enabled,
        // and cleanly revoke focus if it became disabled, hidden, or unmounted!
        self.focus.reconcile_after_rebuild(self.tree~);

        // Run REAL native ZUI layout engine (with real Linux FreeType + HarfBuzz CJK shaping + caret_rect!)
        zui_controls.layout_controls(
            self.tree~,
            self.env^,
            self.styles~,
            self.theme^,
            self.fonts~,
            self.unicode^,
        );

        // Publish computed native layout rects back into TsBridgeRoot (`lastPublishedRect`)
        var ri: i64 = 0;
        while ri < self.tree.nodes.len() {
            let cn = self.tree.nodes.as_slice()[ri]^;
            let _ = self.bridge.publish_node_rect(cn.node_id, cn.rect, self.env.rev);
            ri += 1;
        }

        // Sync REAL native `zui_host.SemanticsTree`
        let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
    }

    fn key_bytes_for_node(self^, node_id: u64) -> Vec<u8> {
        let idx = self.bridge.find_node_index(node_id);
        if idx >= 0 && self.bridge.nodes.as_slice()[idx].node_key.len() > 0 {
            return clone_bytes(self.bridge.nodes.as_slice()[idx].node_key.as_slice());
        }
        var fallback: Vec<u8> = Vec.new();
        push_bytes(fallback~, "node_");
        push_u64_dec(fallback~, node_id);
        return fallback;
    }

    fn build_snapshot_json(self^) -> Vec<u8> {
        var out: Vec<u8> = Vec.new();
        push_bytes(out~, "{\"ok\":true,\"published_rev\":");
        push_u64_dec(out~, self.bridge.published_rev);
        push_bytes(out~, ",\"semantics_nodes\":");
        push_i64_dec(out~, self.a11y_tree.nodes.len());

        let snodes = self.a11y_tree.nodes.as_slice();
        let scount = snodes.len();

        // roles
        push_bytes(out~, ",\"roles\":{");
        var i: i64 = 0;
        while i < scount {
            if i > 0 { out.push(44u8); }
            let sn = snodes[i]^;
            let k = self.key_bytes_for_node(sn.node_id);
            json_push_str(out~, k.as_slice());
            out.push(58u8);
            json_push_str(out~, semantics_role_name(sn.role));
            i += 1;
        }
        out.push(125u8);

        // labels
        push_bytes(out~, ",\"labels\":{");
        var first_lbl = true;
        var derived_status: Vec<u8> = Vec.new();
        i = 0;
        while i < scount {
            let sn = snodes[i]^;
            let nm = string.as_bytes(sn.name^);
            let k = self.key_bytes_for_node(sn.node_id);
            if bytes_eq(k.as_slice(), "status_label") {
                derived_status = clone_bytes(nm);
            }
            if nm.len() > 0 {
                if !first_lbl { out.push(44u8); }
                first_lbl = false;
                json_push_str(out~, k.as_slice());
                out.push(58u8);
                json_push_str(out~, nm);
            }
            i += 1;
        }
        out.push(125u8);

        // checked (all checkbox/switch roles)
        push_bytes(out~, ",\"checked\":{");
        var first_chk = true;
        i = 0;
        while i < scount {
            let sn = snodes[i]^;
            let is_chk = sn.role match {
                zui_host.SemanticsRole.Checkbox => { true }
                _ => { false }
            };
            if is_chk {
                if !first_chk { out.push(44u8); }
                first_chk = false;
                let k = self.key_bytes_for_node(sn.node_id);
                json_push_str(out~, k.as_slice());
                out.push(58u8);
                push_bytes(out~, if sn.flags.checked { "true" } else { "false" });
            }
            i += 1;
        }
        out.push(125u8);

        // disabled (interactive controls: checkbox, button, text_input)
        push_bytes(out~, ",\"disabled\":{");
        var first_dis = true;
        i = 0;
        while i < scount {
            let sn = snodes[i]^;
            let is_interactive = sn.role match {
                zui_host.SemanticsRole.Checkbox => { true }
                zui_host.SemanticsRole.Button => { true }
                zui_host.SemanticsRole.TextInput => { true }
                _ => { false }
            };
            if is_interactive {
                if !first_dis { out.push(44u8); }
                first_dis = false;
                let k = self.key_bytes_for_node(sn.node_id);
                json_push_str(out~, k.as_slice());
                out.push(58u8);
                push_bytes(out~, if !sn.flags.enabled { "true" } else { "false" });
            }
            i += 1;
        }
        out.push(125u8);

        // text_values (text_input roles)
        push_bytes(out~, ",\"text_values\":{");
        var first_tv = true;
        i = 0;
        while i < scount {
            let sn = snodes[i]^;
            let is_ti = sn.role match {
                zui_host.SemanticsRole.TextInput => { true }
                _ => { false }
            };
            if is_ti {
                if !first_tv { out.push(44u8); }
                first_tv = false;
                let k = self.key_bytes_for_node(sn.node_id);
                json_push_str(out~, k.as_slice());
                out.push(58u8);
                json_push_str(out~, string.as_bytes(sn.value^));
            }
            i += 1;
        }
        out.push(125u8);

        // derived_status
        push_bytes(out~, ",\"derived_status\":");
        json_push_str(out~, derived_status.as_slice());

        // rects (native computed layout rects for real pointer hit-testing!)
        push_bytes(out~, ",\"rects\":{");
        i = 0;
        while i < scount {
            if i > 0 { out.push(44u8); }
            let sn = snodes[i]^;
            let k = self.key_bytes_for_node(sn.node_id);
            json_push_str(out~, k.as_slice());
            push_bytes(out~, ":{\"x\":");
            push_f64_2dec(out~, sn.bounds.x);
            push_bytes(out~, ",\"y\":");
            push_f64_2dec(out~, sn.bounds.y);
            push_bytes(out~, ",\"w\":");
            push_f64_2dec(out~, sn.bounds.w);
            push_bytes(out~, ",\"h\":");
            push_f64_2dec(out~, sn.bounds.h);
            out.push(125u8);
            i += 1;
        }
        out.push(125u8);

        // Incremental reconciliation & focus/caret telemetry
        push_bytes(out~, ",\"tree_rebuilds\":");
        push_u64_dec(out~, self.tree_rebuilds);
        push_bytes(out~, ",\"incremental_updates\":");
        push_u64_dec(out~, self.incremental_updates);
        push_bytes(out~, ",\"focused_key\":");
        var focused_has_caret = false;
        if self.focus.focused_node_id != 0u64 {
            let fk = self.key_bytes_for_node(self.focus.focused_node_id);
            json_push_str(out~, fk.as_slice());
            let fidx = self.tree.find_index_by_node_id(self.focus.focused_node_id);
            if fidx >= 0 {
                focused_has_caret = self.tree.nodes.as_slice()[fidx].has_caret;
            }
        } else {
            push_bytes(out~, "\"\"");
        }
        push_bytes(out~, ",\"focused_has_caret\":");
        push_bytes(out~, if focused_has_caret { "true" } else { "false" });

        // selections (for all TextInput nodes: UTF-8 byte offsets + Unicode scalar char indices)
        push_bytes(out~, ",\"selections\":{");
        var first_sel = true;
        let tnodes = self.tree.nodes.as_slice();
        i = 0;
        while i < tnodes.len() {
            let cn = tnodes[i]^;
            if zui_controls.control_kind_tag(cn.kind) == 7 {
                if !first_sel { out.push(44u8); }
                first_sel = false;
                let k = self.key_bytes_for_node(cn.node_id);
                json_push_str(out~, k.as_slice());
                push_bytes(out~, ":{\"start_byte\":");
                push_i64_dec(out~, cn.sel_start_byte);
                push_bytes(out~, ",\"end_byte\":");
                push_i64_dec(out~, cn.sel_end_byte);
                push_bytes(out~, ",\"char_start\":");
                push_i64_dec(out~, utf8_char_index_at_byte(cn.text.as_slice(), cn.sel_start_byte));
                push_bytes(out~, ",\"char_end\":");
                push_i64_dec(out~, utf8_char_index_at_byte(cn.text.as_slice(), cn.sel_end_byte));
                push_bytes(out~, ",\"has_caret\":");
                push_bytes(out~, if cn.has_caret { "true" } else { "false" });
                out.push(125u8);
            }
            i += 1;
        }
        out.push(125u8);

        // preedits (active IME composition state per TextInput node)
        push_bytes(out~, ",\"preedits\":{");
        var first_pre = true;
        i = 0;
        while i < tnodes.len() {
            let cn = tnodes[i]^;
            if zui_controls.control_kind_tag(cn.kind) == 7 {
                if !first_pre { out.push(44u8); }
                first_pre = false;
                let k = self.key_bytes_for_node(cn.node_id);
                json_push_str(out~, k.as_slice());
                let sidx = self.find_input_session(cn.node_id);
                var pre_active = false;
                var pre_bytes: Vec<u8> = Vec.new();
                if sidx >= 0 {
                    let sess = self.input_sessions.as_slice()[sidx].session^;
                    pre_active = sess.session.preedit_active;
                    pre_bytes = clone_bytes(sess.visible_preedit_bytes());
                }
                push_bytes(out~, ":{\"active\":");
                push_bytes(out~, if pre_active { "true" } else { "false" });
                push_bytes(out~, ",\"text\":");
                json_push_str(out~, pre_bytes.as_slice());
                out.push(125u8);
            }
            i += 1;
        }
        out.push(125u8);

        out.push(125u8);
        return out;
    }

    pub fn handle_line(self~, line: [u8]^) -> (bool, Vec<u8>) {
        let (has_cmd, cmd_vec) = json_get_string(line, "cmd");
        if !has_cmd {
            return (true, clone_bytes("{\"ok\":false,\"error\":\"missing cmd\"}"));
        }
        let cmd = cmd_vec.as_slice();

        if bytes_eq(cmd, "QUIT") {
            return (false, clone_bytes("{\"ok\":true,\"cmd\":\"QUIT\"}"));
        }

        if bytes_eq(cmd, "BEGIN_BATCH") {
            let (_, base_rev) = json_get_i64(line, "base_rev");
            let (_, next_rev) = json_get_i64(line, "next_rev");
            let (_, handler_gen) = json_get_i64(line, "handler_gen");
            let (has_root, root_nid) = json_get_i64(line, "root_node_id");
            if has_root && root_nid > 0 {
                self.root_bridge_node_id = u64(root_nid);
            }
            self.pending_batch = zui_ts_bridge.TsCommitBatch.new(
                self.root_id,
                u64(base_rev),
                u64(next_rev),
                u64(handler_gen),
            );
            self.in_batch = true;
            return (true, clone_bytes("{\"ok\":true,\"cmd\":\"BEGIN_BATCH\"}"));
        }

        if bytes_eq(cmd, "OP") {
            if !self.in_batch {
                return (true, clone_bytes("{\"ok\":false,\"error\":\"OP outside batch\"}"));
            }
            let (_, op_name_vec) = json_get_string(line, "op");
            let op_name = op_name_vec.as_slice();
            let (_, nid_i) = json_get_i64(line, "node_id");
            let nid = u64(nid_i);
            let (_, fid_i) = json_get_i64(line, "file_id");
            let (_, ln_i) = json_get_i64(line, "line");
            let (_, col_i) = json_get_i64(line, "col");
            let fid = u32(if fid_i > 0 { fid_i } else { 1 });
            let ln = u32(if ln_i > 0 { ln_i } else { 1 });
            let col = u32(if col_i > 0 { col_i } else { 1 });

            if bytes_eq(op_name, "CreateNode") {
                let (_, tag_vec) = json_get_string(line, "tag");
                let tag = parse_portable_tag(tag_vec.as_slice());
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.create_node(nid, tag, fid, ln, col));
            } else if bytes_eq(op_name, "RemoveNode") {
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.remove_node(nid));
            } else if bytes_eq(op_name, "SetProp") {
                let (_, prop_vec) = json_get_string(line, "prop");
                let (_, kind_vec) = json_get_string(line, "kind");
                let prop = parse_prop_id(prop_vec.as_slice());
                let kind = kind_vec.as_slice();
                var pv = zui_ts_bridge.PropValue.clear_v();
                if bytes_eq(kind, "Bool") {
                    let (_, bv) = json_get_bool(line, "b");
                    pv = zui_ts_bridge.PropValue.bool_v(bv);
                } else if bytes_eq(kind, "F64") {
                    let (_, fv) = json_get_f64(line, "f");
                    pv = zui_ts_bridge.PropValue.f64_v(fv);
                } else if bytes_eq(kind, "I64") {
                    let (_, iv) = json_get_i64(line, "i");
                    pv = zui_ts_bridge.PropValue.i64_v(iv);
                } else if bytes_eq(kind, "ZssTokens") {
                    let (_, sv) = json_get_string(line, "s");
                    pv = zui_ts_bridge.PropValue.zss_tokens(sv.as_slice());
                } else {
                    let (_, sv) = json_get_string(line, "s");
                    pv = zui_ts_bridge.PropValue.utf8_v(sv.as_slice());
                }
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.set_prop(nid, prop, pv, fid, ln, col));
            } else if bytes_eq(op_name, "ClearProp") {
                let (_, prop_vec) = json_get_string(line, "prop");
                let prop = parse_prop_id(prop_vec.as_slice());
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.clear_prop(nid, prop, fid, ln, col));
            } else if bytes_eq(op_name, "SetChildren") {
                let kids = json_get_u64_array(line, "children");
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.set_children(nid, kids));
            } else if bytes_eq(op_name, "BindHandler") {
                let (_, ev_vec) = json_get_string(line, "event");
                let (_, hid_i) = json_get_i64(line, "handler_id");
                let ev = parse_event_kind(ev_vec.as_slice());
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.bind_handler(nid, ev, u64(hid_i)));
            } else if bytes_eq(op_name, "SetAriaExpanded") {
                let (_, bv) = json_get_bool(line, "b");
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.set_aria_expanded(nid, bv));
            } else if bytes_eq(op_name, "SetHidden") {
                let (_, bv) = json_get_bool(line, "b");
                self.pending_batch.push_op(zui_ts_bridge.BridgeOp.set_hidden(nid, bv));
            } else {
                return (true, clone_bytes("{\"ok\":false,\"error\":\"unknown op\"}"));
            }
            return (true, clone_bytes("{\"ok\":true,\"cmd\":\"OP\"}"));
        }

        if bytes_eq(cmd, "COMMIT_BATCH") {
            if !self.in_batch {
                return (true, clone_bytes("{\"ok\":false,\"error\":\"COMMIT_BATCH without BEGIN_BATCH\"}"));
            }
            self.in_batch = false;
            let receipt = self.bridge.commit_batch(self.pending_batch^, self.env^);
            let committed = receipt.status match {
                zui_ts_bridge.BatchStatus.Committed => { true }
                _ => { false }
            };
            if committed {
                self.total_commits += 1u64;
                // Reconcile canonical per-input editing sessions (`ControlledSearchInput`) BEFORE
                // projecting into `ControlTree` so stale acks NEVER overwrite local edits and
                // accepted controlled rewrites remap selection onto valid UTF-8 boundaries!
                self.reconcile_input_sessions_after_commit();
                self.project_and_layout();
            }

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":");
            push_bytes(out~, if committed { "true" } else { "false" });
            push_bytes(out~, ",\"status\":");
            json_push_str(out~, batch_status_name(receipt.status));
            push_bytes(out~, ",\"published_rev\":");
            push_u64_dec(out~, receipt.published_rev);
            push_bytes(out~, ",\"handler_gen\":");
            push_u64_dec(out~, receipt.handler_gen);
            push_bytes(out~, ",\"diag_reason\":");
            json_push_str(out~, diag_reason_name(receipt.diag.reason));
            push_bytes(out~, ",\"prop_code\":");
            push_u64_dec(out~, u64(receipt.diag.prop_code));
            push_bytes(out~, ",\"file_id\":");
            push_u64_dec(out~, u64(receipt.diag.file_id));
            push_bytes(out~, ",\"line\":");
            push_u64_dec(out~, u64(receipt.diag.line));
            push_bytes(out~, ",\"col\":");
            push_u64_dec(out~, u64(receipt.diag.col));
            push_bytes(out~, ",\"tree_rebuilds\":");
            push_u64_dec(out~, self.tree_rebuilds);
            push_bytes(out~, ",\"incremental_updates\":");
            push_u64_dec(out~, self.incremental_updates);
            push_bytes(out~, ",\"stale_acks_ignored\":");
            push_u64_dec(out~, self.stale_acks_ignored);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "RENDER") {
            let (has_ppm, ppm_path) = json_get_string(line, "ppm");
            let w_px = i64(zui_abi.f64_round(self.env.viewport.w * self.env.scale));
            let h_px = i64(zui_abi.f64_round(self.env.viewport.h * self.env.scale));
            var dl = zui_2d.DrawList.new();
            let bg_rect = zui_abi.RectF.new(0.0, 0.0, self.env.viewport.w, self.env.viewport.h);
            dl.fill_rect(bg_rect, zui_abi.CornerRadiiF.zero(), self.theme.back.default_shade());
            zui_controls.paint_controls(
                self.tree^,
                self.styles^,
                self.theme^,
                self.fonts~,
                self.raster_cache~,
                dl~,
            );
            var surf = zui_2d.SoftwareSurface.new(w_px, h_px, self.env.scale, zui_abi.SurfaceId.new(1u64, 1u64));
            surf.clear(self.theme.back.default_shade());
            surf.rasterize(dl^);
            let checksum = surf.checksum_u64();
            var ppm_ok = false;
            if has_ppm && ppm_path.len() > 0 {
                surf.write_ppm(ppm_path.as_slice()) match {
                    .ok(_) => { ppm_ok = true; }
                    .err(_) => { ppm_ok = false; }
                };
            }
            self.total_renders += 1u64;

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"width\":");
            push_i64_dec(out~, w_px);
            push_bytes(out~, ",\"height\":");
            push_i64_dec(out~, h_px);
            push_bytes(out~, ",\"draw_ops\":");
            push_i64_dec(out~, dl.op_count());
            push_bytes(out~, ",\"glyphs\":");
            push_i64_dec(out~, dl.glyph_count());
            push_bytes(out~, ",\"masks\":");
            push_i64_dec(out~, dl.mask_count());
            push_bytes(out~, ",\"freetype\":");
            push_bytes(out~, if self.fonts.has_freetype() { "true" } else { "false" });
            push_bytes(out~, ",\"harfbuzz\":");
            push_bytes(out~, if self.fonts.has_harfbuzz() { "true" } else { "false" });
            push_bytes(out~, ",\"system_glyph_backend\":");
            push_bytes(out~, if self.fonts.has_system_glyph_backend() { "true" } else { "false" });
            push_bytes(out~, ",\"system_glyphs\":");
            push_bytes(out~, if self.fonts.has_system_glyphs() { "true" } else { "false" });
            push_bytes(out~, ",\"checksum\":");
            push_u64_dec(out~, checksum);
            push_bytes(out~, ",\"ppm_written\":");
            push_bytes(out~, if ppm_ok { "true" } else { "false" });
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "FOCUS") {
            let (_, key_vec) = json_get_string(line, "key");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"focus\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let focused_ok = self.focus.focus_node(self.tree~, nid);
            if !focused_ok {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"focus\",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\"}");
                return (true, out);
            }
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            let tidx = self.tree.find_index_by_node_id(nid);
            var sb: i64 = 0;
            var eb: i64 = 0;
            if tidx >= 0 {
                sb = self.tree.nodes.as_slice()[tidx].sel_start_byte;
                eb = self.tree.nodes.as_slice()[tidx].sel_end_byte;
            }
            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"focus\",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"sel_start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"sel_end_byte\":");
            push_i64_dec(out~, eb);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "SET_SELECTION") {
            let (_, key_vec) = json_get_string(line, "key");
            let (_, raw_start) = json_get_i64(line, "start_byte");
            let (_, raw_end) = json_get_i64(line, "end_byte");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"set_selection\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let tidx = self.tree.find_index_by_node_id(nid);
            if tidx < 0 || self.tree.is_effectively_disabled(tidx) {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"set_selection\",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\"}");
                return (true, out);
            }
            // Update canonical editing session (single source of truth), snapping strictly to
            // valid UTF-8 character boundaries, then project into ControlTree!
            let sess_idx = self.ensure_input_session(nid);
            var sb: i64 = 0;
            var eb: i64 = 0;
            if sess_idx >= 0 {
                let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(
                    self.search_session_id,
                    raw_start,
                    raw_end,
                );
                let raw_sb = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
                let raw_eb = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
                sb = zui_abi.i64_min(raw_sb, raw_eb);
                eb = zui_abi.i64_max(raw_sb, raw_eb);
                self.project_input_node_from_session(nid);
            } else {
                let txt_sl = self.tree.nodes.as_slice()[tidx].text.as_slice();
                let raw_sb = zui_ts_bridge.clamp_to_utf8_boundary(txt_sl, raw_start);
                let raw_eb = zui_ts_bridge.clamp_to_utf8_boundary(txt_sl, raw_end);
                sb = zui_abi.i64_min(raw_sb, raw_eb);
                eb = zui_abi.i64_max(raw_sb, raw_eb);
                let _ = self.tree.set_node_selection_at(tidx, sb, eb);
            }
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let cs = utf8_char_index_at_byte(self.tree.nodes.as_slice()[tidx].text.as_slice(), sb);
            let ce = utf8_char_index_at_byte(self.tree.nodes.as_slice()[tidx].text.as_slice(), eb);
            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"set_selection\",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"end_byte\":");
            push_i64_dec(out~, eb);
            push_bytes(out~, ",\"char_start\":");
            push_i64_dec(out~, cs);
            push_bytes(out~, ",\"char_end\":");
            push_i64_dec(out~, ce);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "POINTER_CLICK_XY") {
            let (_, px) = json_get_f64(line, "x");
            let (_, py) = json_get_f64(line, "y");
            let (has_pf, preserve_focus) = json_get_bool(line, "preserve_focus");
            let hit_idx = zui_controls.hit_test_tree(self.tree^, self.focus^, zui_abi.PointF.new(px, py));
            if hit_idx < 0 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"click\",\"accepted\":false,\"reason\":\"miss\",\"hit_node_id\":0,\"key\":\"\",\"handler_id\":0}"));
            }
            let hit_nid = self.tree.nodes.as_slice()[hit_idx].node_id;
            let hit_key = self.key_bytes_for_node(hit_nid);
            let is_dis = self.tree.is_effectively_disabled(hit_idx);
            let hid = self.bridge.click_handler_of(hit_nid);

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"click\",\"hit_node_id\":");
            push_u64_dec(out~, hit_nid);
            push_bytes(out~, ",\"key\":");
            json_push_str(out~, hit_key.as_slice());
            if is_dis {
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\",\"handler_id\":0}");
                return (true, out);
            }
            if !(has_pf && preserve_focus) && self.tree.nodes.as_slice()[hit_idx].focusable {
                let _ = self.focus.focus_node(self.tree~, hit_nid);
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
            }
            if hid == 0u64 {
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"no_handler\",\"handler_id\":0}");
                return (true, out);
            }
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"handler_id\":");
            push_u64_dec(out~, hid);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "TEXT_INPUT") {
            let (_, key_vec) = json_get_string(line, "key");
            let (_, text_vec) = json_get_string(line, "text");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"input\",\"accepted\":false,\"reason\":\"not_found\",\"hit_node_id\":0,\"handler_id\":0}"));
            }
            let tidx = self.tree.find_index_by_node_id(nid);
            if tidx < 0 || self.tree.is_effectively_disabled(tidx) {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"input\",\"hit_node_id\":");
                push_u64_dec(out~, nid);
                push_bytes(out~, ",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\",\"handler_id\":0}");
                return (true, out);
            }
            let hid = self.bridge.input_handler_of(nid);
            if hid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"input\",\"accepted\":false,\"reason\":\"no_handler\",\"handler_id\":0}"));
            }

            // Focus target input & route real UTF-8 text commit through canonical `ControlledSearchInput`
            // (replaces `[sel_start..sel_end)` in the canonical session and moves caret to `sel_lo + inserted.len()`)
            let _ = self.focus.focus_node(self.tree~, nid);
            let sess_idx = self.ensure_input_session(nid);
            if sess_idx < 0 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"input\",\"accepted\":false,\"reason\":\"not_found\",\"hit_node_id\":0,\"handler_id\":0}"));
            }
            let rseq = self.next_req_seq;
            self.next_req_seq += 1u64;
            let _ = self.input_sessions.as_mut_slice()[sess_idx].session.on_native_commit(
                self.search_session_id,
                rseq,
                text_vec.as_slice(),
            );
            let edit_seq = self.input_sessions.as_slice()[sess_idx].session.current_edit_seq();
            let committed = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_committed_bytes());
            let sb = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
            let eb = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
            let cs = utf8_char_index_at_byte(committed.as_slice(), sb);
            let ce = utf8_char_index_at_byte(committed.as_slice(), eb);

            // Immediately project canonical session text & caret into ControlTree + SemanticsTree
            // (native immediate feedback §6.4; survives any subsequent stale TS ack!)
            self.project_input_node_from_session(nid);
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"input\",\"hit_node_id\":");
            push_u64_dec(out~, nid);
            push_bytes(out~, ",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"handler_id\":");
            push_u64_dec(out~, hid);
            push_bytes(out~, ",\"edit_seq\":");
            push_u64_dec(out~, edit_seq);
            push_bytes(out~, ",\"value\":");
            json_push_str(out~, committed.as_slice());
            push_bytes(out~, ",\"start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"end_byte\":");
            push_i64_dec(out~, eb);
            push_bytes(out~, ",\"char_start\":");
            push_i64_dec(out~, cs);
            push_bytes(out~, ",\"char_end\":");
            push_i64_dec(out~, ce);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "KEY_EDIT") {
            let (_, key_vec) = json_get_string(line, "key");
            let (_, edit_key_vec) = json_get_string(line, "edit_key");
            let (_, shift_flag) = json_get_bool(line, "shift");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"key_edit\",\"accepted\":false,\"reason\":\"not_found\",\"mutated\":false,\"handler_id\":0}"));
            }
            let tidx = self.tree.find_index_by_node_id(nid);
            if tidx < 0 || self.tree.is_effectively_disabled(tidx) {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"key_edit\",\"hit_node_id\":");
                push_u64_dec(out~, nid);
                push_bytes(out~, ",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\",\"mutated\":false,\"handler_id\":0}");
                return (true, out);
            }
            let _ = self.focus.focus_node(self.tree~, nid);
            let sess_idx = self.ensure_input_session(nid);
            if sess_idx < 0 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"key_edit\",\"accepted\":false,\"reason\":\"not_found\",\"mutated\":false,\"handler_id\":0}"));
            }
            let cur_bytes = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_committed_bytes());
            let anchor = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
            let active = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
            let lo = zui_abi.i64_min(anchor, active);
            let hi = zui_abi.i64_max(anchor, active);
            let ek = edit_key_vec.as_slice();
            var mutated = false;
            var handled = true;

            if bytes_eq(ek, "Home") {
                if shift_flag {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, anchor, 0);
                } else {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, 0, 0);
                }
            } else if bytes_eq(ek, "End") {
                let end_pos = cur_bytes.len();
                if shift_flag {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, anchor, end_pos);
                } else {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, end_pos, end_pos);
                }
            } else if bytes_eq(ek, "ArrowLeft") {
                if shift_flag {
                    let next_active = utf8_prev_char_boundary(cur_bytes.as_slice(), active);
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, anchor, next_active);
                } else if lo != hi {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, lo, lo);
                } else {
                    let prev_pos = utf8_prev_char_boundary(cur_bytes.as_slice(), lo);
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, prev_pos, prev_pos);
                }
            } else if bytes_eq(ek, "ArrowRight") {
                if shift_flag {
                    let next_active = utf8_next_char_boundary(cur_bytes.as_slice(), active);
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, anchor, next_active);
                } else if lo != hi {
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, hi, hi);
                } else {
                    let next_pos = utf8_next_char_boundary(cur_bytes.as_slice(), hi);
                    let _ = self.input_sessions.as_mut_slice()[sess_idx].session.set_native_selection(self.search_session_id, next_pos, next_pos);
                }
            } else if bytes_eq(ek, "Backspace") {
                var del_lo: i64 = 0;
                var del_hi: i64 = 0;
                if lo < hi {
                    del_lo = lo;
                    del_hi = hi;
                } else if lo > 0 {
                    del_lo = utf8_prev_char_boundary(cur_bytes.as_slice(), lo);
                    del_hi = lo;
                }
                if del_lo < del_hi {
                    let rev = self.input_sessions.as_slice()[sess_idx].session.session.doc_rev;
                    let rseq = self.next_req_seq;
                    self.next_req_seq += 1u64;
                    let st = self.input_sessions.as_mut_slice()[sess_idx].session.session.replace_range(
                        self.search_session_id,
                        rev,
                        rseq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        del_lo,
                        del_hi,
                        "",
                    );
                    st match {
                        zui_host.EditStatus.Accepted => { mutated = true; }
                        _ => {}
                    };
                }
            } else if bytes_eq(ek, "Delete") {
                var del_lo: i64 = 0;
                var del_hi: i64 = 0;
                if lo < hi {
                    del_lo = lo;
                    del_hi = hi;
                } else if hi < cur_bytes.len() {
                    del_lo = hi;
                    del_hi = utf8_next_char_boundary(cur_bytes.as_slice(), hi);
                }
                if del_lo < del_hi {
                    let rev = self.input_sessions.as_slice()[sess_idx].session.session.doc_rev;
                    let rseq = self.next_req_seq;
                    self.next_req_seq += 1u64;
                    let st = self.input_sessions.as_mut_slice()[sess_idx].session.session.replace_range(
                        self.search_session_id,
                        rev,
                        rseq,
                        zui_host.TextIndexUnit.Utf8Byte,
                        del_lo,
                        del_hi,
                        "",
                    );
                    st match {
                        zui_host.EditStatus.Accepted => { mutated = true; }
                        _ => {}
                    };
                }
            } else {
                handled = false;
            }

            if !handled {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"key_edit\",\"accepted\":false,\"reason\":\"unsupported_key\",\"mutated\":false,\"handler_id\":0}"));
            }

            let hid = self.bridge.input_handler_of(nid);
            let edit_seq = self.input_sessions.as_slice()[sess_idx].session.current_edit_seq();
            let committed = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_committed_bytes());
            let raw_sb = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
            let raw_eb = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
            let sb = zui_abi.i64_min(raw_sb, raw_eb);
            let eb = zui_abi.i64_max(raw_sb, raw_eb);
            let cs = utf8_char_index_at_byte(committed.as_slice(), sb);
            let ce = utf8_char_index_at_byte(committed.as_slice(), eb);

            self.project_input_node_from_session(nid);
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"key_edit\",\"hit_node_id\":");
            push_u64_dec(out~, nid);
            push_bytes(out~, ",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"mutated\":");
            push_bytes(out~, if mutated { "true" } else { "false" });
            push_bytes(out~, ",\"handler_id\":");
            push_u64_dec(out~, hid);
            push_bytes(out~, ",\"edit_seq\":");
            push_u64_dec(out~, edit_seq);
            push_bytes(out~, ",\"value\":");
            json_push_str(out~, committed.as_slice());
            push_bytes(out~, ",\"start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"end_byte\":");
            push_i64_dec(out~, eb);
            push_bytes(out~, ",\"char_start\":");
            push_i64_dec(out~, cs);
            push_bytes(out~, ",\"char_end\":");
            push_i64_dec(out~, ce);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "IME_PREEDIT") {
            let (_, key_vec) = json_get_string(line, "key");
            let (_, pre_vec) = json_get_string(line, "text");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"ime_preedit\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let tidx = self.tree.find_index_by_node_id(nid);
            if tidx < 0 || self.tree.is_effectively_disabled(tidx) {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"ime_preedit\",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\"}");
                return (true, out);
            }
            let _ = self.focus.focus_node(self.tree~, nid);
            let sess_idx = self.ensure_input_session(nid);
            if sess_idx < 0 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"ime_preedit\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let rseq = self.next_req_seq;
            self.next_req_seq += 1u64;
            let _ = self.input_sessions.as_mut_slice()[sess_idx].session.on_native_preedit(
                self.search_session_id,
                rseq,
                pre_vec.as_slice(),
                pre_vec.len(),
            );
            let committed = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_committed_bytes());
            let preedit = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_preedit_bytes());
            let pre_active = self.input_sessions.as_slice()[sess_idx].session.session.preedit_active;
            let raw_sb = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
            let raw_eb = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
            let sb = zui_abi.i64_min(raw_sb, raw_eb);
            let eb = zui_abi.i64_max(raw_sb, raw_eb);
            let cs = utf8_char_index_at_byte(committed.as_slice(), sb);
            let ce = utf8_char_index_at_byte(committed.as_slice(), eb);

            self.project_input_node_from_session(nid);
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"ime_preedit\",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"preedit_active\":");
            push_bytes(out~, if pre_active { "true" } else { "false" });
            push_bytes(out~, ",\"preedit\":");
            json_push_str(out~, preedit.as_slice());
            push_bytes(out~, ",\"value\":");
            json_push_str(out~, committed.as_slice());
            push_bytes(out~, ",\"start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"end_byte\":");
            push_i64_dec(out~, eb);
            push_bytes(out~, ",\"char_start\":");
            push_i64_dec(out~, cs);
            push_bytes(out~, ",\"char_end\":");
            push_i64_dec(out~, ce);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "IME_CANCEL") {
            let (_, key_vec) = json_get_string(line, "key");
            let nid = self.bridge.find_node_by_key(key_vec.as_slice());
            if nid == 0u64 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"ime_cancel\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let tidx = self.tree.find_index_by_node_id(nid);
            if tidx < 0 || self.tree.is_effectively_disabled(tidx) {
                var out: Vec<u8> = Vec.new();
                push_bytes(out~, "{\"ok\":true,\"event\":\"ime_cancel\",\"key\":");
                json_push_str(out~, key_vec.as_slice());
                push_bytes(out~, ",\"accepted\":false,\"reason\":\"disabled\"}");
                return (true, out);
            }
            let sess_idx = self.ensure_input_session(nid);
            if sess_idx < 0 {
                return (true, clone_bytes("{\"ok\":true,\"event\":\"ime_cancel\",\"accepted\":false,\"reason\":\"not_found\"}"));
            }
            let rseq = self.next_req_seq;
            self.next_req_seq += 1u64;
            let _ = self.input_sessions.as_mut_slice()[sess_idx].session.session.cancel_preedit(
                self.search_session_id,
                rseq,
            );
            // Cancelling uncommitted composition does NOT mutate committed text: if committed text
            // already matches `ts_confirmed_value`, realign `last_ts_ack_seq` so no phantom unacked
            // local edit lingers after cancel (while preserving real unacked edits if they differ).
            let committed = clone_bytes(self.input_sessions.as_slice()[sess_idx].session.visible_committed_bytes());
            if !self.input_sessions.as_slice()[sess_idx].session.session.preedit_active
                && bytes_eq(
                    committed.as_slice(),
                    self.input_sessions.as_slice()[sess_idx].session.ts_confirmed_value.as_slice(),
                )
            {
                let cur_seq = self.input_sessions.as_slice()[sess_idx].session.session.edit_seq;
                self.input_sessions.as_mut_slice()[sess_idx].session.last_ts_ack_seq = cur_seq;
            }
            let raw_sb = self.input_sessions.as_slice()[sess_idx].session.selection_start_byte();
            let raw_eb = self.input_sessions.as_slice()[sess_idx].session.selection_end_byte();
            let sb = zui_abi.i64_min(raw_sb, raw_eb);
            let eb = zui_abi.i64_max(raw_sb, raw_eb);
            let cs = utf8_char_index_at_byte(committed.as_slice(), sb);
            let ce = utf8_char_index_at_byte(committed.as_slice(), eb);

            self.project_input_node_from_session(nid);
            zui_controls.layout_controls(
                self.tree~,
                self.env^,
                self.styles~,
                self.theme^,
                self.fonts~,
                self.unicode^,
            );
            let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);

            var out: Vec<u8> = Vec.new();
            push_bytes(out~, "{\"ok\":true,\"event\":\"ime_cancel\",\"key\":");
            json_push_str(out~, key_vec.as_slice());
            push_bytes(out~, ",\"accepted\":true,\"reason\":\"ok\",\"preedit_active\":false,\"preedit\":\"\",\"value\":");
            json_push_str(out~, committed.as_slice());
            push_bytes(out~, ",\"start_byte\":");
            push_i64_dec(out~, sb);
            push_bytes(out~, ",\"end_byte\":");
            push_i64_dec(out~, eb);
            push_bytes(out~, ",\"char_start\":");
            push_i64_dec(out~, cs);
            push_bytes(out~, ",\"char_end\":");
            push_i64_dec(out~, ce);
            out.push(125u8);
            return (true, out);
        }

        if bytes_eq(cmd, "SNAPSHOT") {
            return (true, self.build_snapshot_json());
        }

        return (true, clone_bytes("{\"ok\":false,\"error\":\"unknown cmd\"}"));
    }
}

