// ZUI Same-Source ZIT+ZSS TS Desktop Adapter & Portable Subset Contract (v0.6.2 §6.4 & Goal §3).
// Canonical single-module export (`packages/zui_ts_bridge/lib.zil`) per ZIL-MOD-DEDUP invariant.
//
// Keeps pure-ZIL binaries 100% free of any JS runtime while providing the exact typed bridge,
// wire batch commit protocol, support-level audit table, and first three formal same-source
// components (Expander Filter, Controlled Search Input, Splitter) for the optional QuickJS-NG
// desktop adapter.

import std.string;
import zui_abi;
import zui_style;
import zui_host;

pub fn ts_bridge_version() -> u32 {
    return 602u32;
}

// ============================================================================
// Internal Byte Helpers
// ============================================================================

fn copy_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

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

fn copy_u64_vec(s: [u64]^) -> Vec<u64> {
    var out: Vec<u64> = Vec.new();
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

// ============================================================================
// UTF-8 Boundary & Selection Remapping Helpers (Defense-in-Depth Invariants)
// ============================================================================

// Returns true iff `off` is a valid UTF-8 character boundary in `s`
// (i.e., `0`, `s.len()`, or pointing to a non-continuation byte `(b & 0xC0) != 0x80`).
pub fn is_utf8_char_boundary(s: [u8]^, off: i64) -> bool {
    if off < 0 || off > s.len() {
        return false;
    }
    if off == 0 || off == s.len() {
        return true;
    }
    return (s[off] & 0xC0u8) != 0x80u8;
}

// Clamps `off` to `[0, s.len()]` and snaps backward past any UTF-8 continuation bytes
// (`0x80..0xBF`) so no selection offset can EVER land inside a multi-byte UTF-8 sequence.
pub fn clamp_to_utf8_boundary(s: [u8]^, off: i64) -> i64 {
    var pos = off;
    if pos < 0 { pos = 0; }
    if pos > s.len() { pos = s.len(); }
    while pos > 0 && pos < s.len() && (s[pos] & 0xC0u8) == 0x80u8 {
        pos -= 1;
    }
    return pos;
}

// Returns the Unicode scalar character index corresponding to `byte_off` (snapped to UTF-8 boundary).
pub fn utf8_char_index_at_byte(s: [u8]^, byte_off: i64) -> i64 {
    let limit = clamp_to_utf8_boundary(s, byte_off);
    var chars: i64 = 0;
    var i: i64 = 0;
    while i < limit {
        if (s[i] & 0xC0u8) != 0x80u8 {
            chars += 1;
        }
        i += 1;
    }
    return chars;
}

// Maps Unicode scalar character index `char_idx` (clamped to `[0, char_len]`) to its exact UTF-8 byte offset.
pub fn utf8_char_index_to_byte(s: [u8]^, char_idx: i64) -> i64 {
    if char_idx <= 0 {
        return 0;
    }
    var chars: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        if (s[i] & 0xC0u8) != 0x80u8 {
            if chars == char_idx {
                return i;
            }
            chars += 1;
        }
        i += 1;
    }
    return s.len();
}

// Explicit UTF-8-safe selection remapping policy on accepted controlled rewrites:
// Preserves the Unicode scalar character offset (clamped to `new_text`'s character length),
// matching browser `<input>` char-offset behavior on BMP/CJK text and guaranteeing a valid
// UTF-8 character boundary (never landing on continuation bytes `0x80..0xBF`).
pub fn remap_selection_on_controlled_rewrite(old_text: [u8]^, old_byte: i64, new_text: [u8]^) -> i64 {
    let char_idx = utf8_char_index_at_byte(old_text, old_byte);
    let mapped = utf8_char_index_to_byte(new_text, char_idx);
    return clamp_to_utf8_boundary(new_text, mapped);
}

// ============================================================================
// PART 1: Portable Component & Prop Schema, SupportLevel Audit & Diagnostics
// ============================================================================

// Explicit v0.6.2 §6.4 classification: 原样 (AsIs) / 改造 (Adapted) / 仅 Web 或未支持 (UnsupportedWebOnly).
pub enum SupportLevel {
    AsIs,
    Adapted,
    UnsupportedWebOnly,
}

pub fn support_level_id(s: SupportLevel) -> u8 {
    s match {
        SupportLevel.AsIs => { return 0u8; }
        SupportLevel.Adapted => { return 1u8; }
        SupportLevel.UnsupportedWebOnly => { return 2u8; }
    };
    return 2u8;
}

pub fn support_level_eq(a: SupportLevel, b: SupportLevel) -> bool {
    return support_level_id(a) == support_level_id(b);
}

pub enum PortableTag {
    Div,
    Span,
    Button,
    Switch,
    Input,
    Section,
    Splitter,
    Canvas2D,
    WebOnlyIframe,
    WebOnlySvgForeignObject,
    WebOnlyCustomDom,
}

pub fn tag_support_level(tag: PortableTag) -> SupportLevel {
    tag match {
        PortableTag.Div => { return SupportLevel.AsIs; }
        PortableTag.Span => { return SupportLevel.AsIs; }
        PortableTag.Button => { return SupportLevel.AsIs; }
        PortableTag.Switch => { return SupportLevel.AsIs; }
        PortableTag.Input => { return SupportLevel.AsIs; }
        PortableTag.Section => { return SupportLevel.AsIs; }
        PortableTag.Splitter => { return SupportLevel.Adapted; }
        PortableTag.Canvas2D => { return SupportLevel.Adapted; }
        PortableTag.WebOnlyIframe => { return SupportLevel.UnsupportedWebOnly; }
        PortableTag.WebOnlySvgForeignObject => { return SupportLevel.UnsupportedWebOnly; }
        PortableTag.WebOnlyCustomDom => { return SupportLevel.UnsupportedWebOnly; }
    };
    return SupportLevel.UnsupportedWebOnly;
}

pub fn tag_semantics_role(tag: PortableTag) -> zui_host.SemanticsRole {
    tag match {
        PortableTag.Div => { return zui_host.SemanticsRole.Panel; }
        PortableTag.Span => { return zui_host.SemanticsRole.Status; }
        PortableTag.Button => { return zui_host.SemanticsRole.Button; }
        PortableTag.Switch => { return zui_host.SemanticsRole.Checkbox; }
        PortableTag.Input => { return zui_host.SemanticsRole.TextInput; }
        PortableTag.Section => { return zui_host.SemanticsRole.Panel; }
        PortableTag.Splitter => { return zui_host.SemanticsRole.SplitPane; }
        PortableTag.Canvas2D => { return zui_host.SemanticsRole.Canvas; }
        _ => { return zui_host.SemanticsRole.Panel; }
    };
    return zui_host.SemanticsRole.Panel;
}

// Stable cross-boundary numeric property IDs (v0.6.2 §6.4).
pub enum PropId {
    ClassZss,
    TextContent,
    Disabled,
    Hidden,
    AriaExpanded,
    AriaLabel,
    Value,
    Placeholder,
    ReadOnly,
    SplitRatio,
    SplitMinFirst,
    SplitMaxFirst,
    SplitMinSecond,
    SplitAxisVertical,
    EditSeqAck,
    TabIndex,
    Checked,
    WidthPx,
    HeightPx,
    NodeKey,
    DomInnerHtml,
    DomStyleInlineRaw,
    DomGetBoundingClientRectSync,
}

pub fn prop_id_code(p: PropId) -> u16 {
    p match {
        PropId.ClassZss => { return 1u16; }
        PropId.TextContent => { return 2u16; }
        PropId.Disabled => { return 3u16; }
        PropId.Hidden => { return 4u16; }
        PropId.AriaExpanded => { return 5u16; }
        PropId.AriaLabel => { return 6u16; }
        PropId.Value => { return 7u16; }
        PropId.Placeholder => { return 8u16; }
        PropId.ReadOnly => { return 9u16; }
        PropId.SplitRatio => { return 10u16; }
        PropId.SplitMinFirst => { return 11u16; }
        PropId.SplitMaxFirst => { return 12u16; }
        PropId.SplitMinSecond => { return 13u16; }
        PropId.SplitAxisVertical => { return 14u16; }
        PropId.EditSeqAck => { return 15u16; }
        PropId.TabIndex => { return 16u16; }
        PropId.Checked => { return 17u16; }
        PropId.WidthPx => { return 18u16; }
        PropId.HeightPx => { return 19u16; }
        PropId.NodeKey => { return 20u16; }
        PropId.DomInnerHtml => { return 900u16; }
        PropId.DomStyleInlineRaw => { return 901u16; }
        PropId.DomGetBoundingClientRectSync => { return 902u16; }
    };
    return 0u16;
}

pub enum PropValueKind {
    Bool,
    I64,
    F64,
    Utf8,
    ZssTokens,
    Clear,
    ExplicitNone,
}

pub struct PropValue {
    pub kind: PropValueKind,
    pub bool_val: bool,
    pub i64_val: i64,
    pub f64_val: f64,
    pub bytes_val: Vec<u8>,
}

impl PropValue {
    pub fn bool_v(v: bool) -> PropValue {
        return PropValue { kind: PropValueKind.Bool, bool_val: v, i64_val: 0, f64_val: 0.0, bytes_val: Vec.new() };
    }
    pub fn i64_v(v: i64) -> PropValue {
        return PropValue { kind: PropValueKind.I64, bool_val: false, i64_val: v, f64_val: 0.0, bytes_val: Vec.new() };
    }
    pub fn f64_v(v: f64) -> PropValue {
        return PropValue { kind: PropValueKind.F64, bool_val: false, i64_val: 0, f64_val: v, bytes_val: Vec.new() };
    }
    pub fn utf8_v(s: [u8]^) -> PropValue {
        return PropValue { kind: PropValueKind.Utf8, bool_val: false, i64_val: 0, f64_val: 0.0, bytes_val: copy_bytes(s) };
    }
    pub fn zss_tokens(s: [u8]^) -> PropValue {
        return PropValue { kind: PropValueKind.ZssTokens, bool_val: false, i64_val: 0, f64_val: 0.0, bytes_val: copy_bytes(s) };
    }
    pub fn clear_v() -> PropValue {
        return PropValue { kind: PropValueKind.Clear, bool_val: false, i64_val: 0, f64_val: 0.0, bytes_val: Vec.new() };
    }
    pub fn explicit_none() -> PropValue {
        return PropValue { kind: PropValueKind.ExplicitNone, bool_val: false, i64_val: 0, f64_val: 0.0, bytes_val: Vec.new() };
    }
}

pub struct PropSchemaEntry {
    pub prop: PropId,
    pub code: u16,
    pub expected_kind: PropValueKind,
    pub support: SupportLevel,
    pub default_bool: bool,
    pub default_i64: i64,
    pub default_f64: f64,
    pub invalidation: zui_style.InvalidationScope,
    pub allows_clear: bool,
    pub allows_explicit_none: bool,
}

pub fn lookup_prop_schema(prop: PropId) -> PropSchemaEntry {
    prop match {
        PropId.ClassZss => {
            return PropSchemaEntry {
                prop: prop, code: 1u16, expected_kind: PropValueKind.ZssTokens,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Full, allows_clear: true, allows_explicit_none: true,
            };
        }
        PropId.TextContent => {
            return PropSchemaEntry {
                prop: prop, code: 2u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.Disabled => {
            return PropSchemaEntry {
                prop: prop, code: 3u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Full, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.Hidden => {
            return PropSchemaEntry {
                prop: prop, code: 4u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Full, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.AriaExpanded => {
            return PropSchemaEntry {
                prop: prop, code: 5u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.AriaLabel => {
            return PropSchemaEntry {
                prop: prop, code: 6u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.Value => {
            return PropSchemaEntry {
                prop: prop, code: 7u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.Placeholder => {
            return PropSchemaEntry {
                prop: prop, code: 8u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.ReadOnly => {
            return PropSchemaEntry {
                prop: prop, code: 9u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.SplitRatio => {
            return PropSchemaEntry {
                prop: prop, code: 10u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.5,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.SplitMinFirst => {
            return PropSchemaEntry {
                prop: prop, code: 11u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.SplitMaxFirst => {
            return PropSchemaEntry {
                prop: prop, code: 12u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: true,
            };
        }
        PropId.SplitMinSecond => {
            return PropSchemaEntry {
                prop: prop, code: 13u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.SplitAxisVertical => {
            return PropSchemaEntry {
                prop: prop, code: 14u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.EditSeqAck => {
            return PropSchemaEntry {
                prop: prop, code: 15u16, expected_kind: PropValueKind.I64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.None, allows_clear: false, allows_explicit_none: false,
            };
        }
        PropId.TabIndex => {
            return PropSchemaEntry {
                prop: prop, code: 16u16, expected_kind: PropValueKind.I64,
                support: SupportLevel.AsIs, default_bool: false, default_i64: -1, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.Checked => {
            return PropSchemaEntry {
                prop: prop, code: 17u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.PaintOnly, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.WidthPx => {
            return PropSchemaEntry {
                prop: prop, code: 18u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.HeightPx => {
            return PropSchemaEntry {
                prop: prop, code: 19u16, expected_kind: PropValueKind.F64,
                support: SupportLevel.Adapted, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.Layout, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.NodeKey => {
            return PropSchemaEntry {
                prop: prop, code: 20u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.AsIs, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.None, allows_clear: true, allows_explicit_none: false,
            };
        }
        PropId.DomInnerHtml => {
            return PropSchemaEntry {
                prop: prop, code: 900u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.UnsupportedWebOnly, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.None, allows_clear: false, allows_explicit_none: false,
            };
        }
        PropId.DomStyleInlineRaw => {
            return PropSchemaEntry {
                prop: prop, code: 901u16, expected_kind: PropValueKind.Utf8,
                support: SupportLevel.UnsupportedWebOnly, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.None, allows_clear: false, allows_explicit_none: false,
            };
        }
        PropId.DomGetBoundingClientRectSync => {
            return PropSchemaEntry {
                prop: prop, code: 902u16, expected_kind: PropValueKind.Bool,
                support: SupportLevel.UnsupportedWebOnly, default_bool: false, default_i64: 0, default_f64: 0.0,
                invalidation: zui_style.InvalidationScope.None, allows_clear: false, allows_explicit_none: false,
            };
        }
    };
    return PropSchemaEntry {
        prop: prop, code: 0u16, expected_kind: PropValueKind.Bool,
        support: SupportLevel.UnsupportedWebOnly, default_bool: false, default_i64: 0, default_f64: 0.0,
        invalidation: zui_style.InvalidationScope.None, allows_clear: false, allows_explicit_none: false,
    };
}

pub enum ApiCapability {
    ExpanderAriaHiddenPair,
    ControlledSearchInput,
    ZssPortableSubset,
    LastPublishedRect,
    PointerDownFrameSplitter,
    AsyncClipboardBridge,
    SyncForcedLayoutAfterStyleWrite,
    SyncGetBoundingClientRect,
    RawDomInnerHtml,
    ArbitraryDescendantSelector,
}

pub fn api_support_level(cap: ApiCapability) -> SupportLevel {
    cap match {
        ApiCapability.ExpanderAriaHiddenPair => { return SupportLevel.AsIs; }
        ApiCapability.ControlledSearchInput => { return SupportLevel.AsIs; }
        ApiCapability.ZssPortableSubset => { return SupportLevel.AsIs; }
        ApiCapability.LastPublishedRect => { return SupportLevel.Adapted; }
        ApiCapability.PointerDownFrameSplitter => { return SupportLevel.Adapted; }
        ApiCapability.AsyncClipboardBridge => { return SupportLevel.Adapted; }
        ApiCapability.SyncForcedLayoutAfterStyleWrite => { return SupportLevel.UnsupportedWebOnly; }
        ApiCapability.SyncGetBoundingClientRect => { return SupportLevel.UnsupportedWebOnly; }
        ApiCapability.RawDomInnerHtml => { return SupportLevel.UnsupportedWebOnly; }
        ApiCapability.ArbitraryDescendantSelector => { return SupportLevel.UnsupportedWebOnly; }
    };
    return SupportLevel.UnsupportedWebOnly;
}

pub struct SupportAuditRow {
    pub cap: ApiCapability,
    pub level: SupportLevel,
    pub name: Vec<u8>,
}

// Formal published SupportLevel matrix (v0.6.2 §6.4: 原样 / 改造 / 未支持).
pub fn portable_support_audit_table() -> Vec<SupportAuditRow> {
    var rows: Vec<SupportAuditRow> = Vec.new();
    rows.push(SupportAuditRow { cap: ApiCapability.ExpanderAriaHiddenPair, level: SupportLevel.AsIs, name: copy_bytes("expander:aria-expanded+hidden") });
    rows.push(SupportAuditRow { cap: ApiCapability.ControlledSearchInput, level: SupportLevel.AsIs, name: copy_bytes("input:controlled-edit-seq") });
    rows.push(SupportAuditRow { cap: ApiCapability.ZssPortableSubset, level: SupportLevel.AsIs, name: copy_bytes("zss:portable-subset") });
    rows.push(SupportAuditRow { cap: ApiCapability.LastPublishedRect, level: SupportLevel.Adapted, name: copy_bytes("geom:lastPublishedRect") });
    rows.push(SupportAuditRow { cap: ApiCapability.PointerDownFrameSplitter, level: SupportLevel.Adapted, name: copy_bytes("splitter:pointer-down-frame") });
    rows.push(SupportAuditRow { cap: ApiCapability.AsyncClipboardBridge, level: SupportLevel.Adapted, name: copy_bytes("clipboard:async-ticket") });
    rows.push(SupportAuditRow { cap: ApiCapability.SyncForcedLayoutAfterStyleWrite, level: SupportLevel.UnsupportedWebOnly, name: copy_bytes("dom:sync-forced-layout") });
    rows.push(SupportAuditRow { cap: ApiCapability.SyncGetBoundingClientRect, level: SupportLevel.UnsupportedWebOnly, name: copy_bytes("dom:getBoundingClientRect-sync") });
    rows.push(SupportAuditRow { cap: ApiCapability.RawDomInnerHtml, level: SupportLevel.UnsupportedWebOnly, name: copy_bytes("dom:innerHTML") });
    rows.push(SupportAuditRow { cap: ApiCapability.ArbitraryDescendantSelector, level: SupportLevel.UnsupportedWebOnly, name: copy_bytes("css:arbitrary-descendant") });
    return rows;
}

pub enum DiagReason {
    None,
    UnsupportedTag,
    UnsupportedProp,
    SyncForcedLayoutAfterStyleWrite,
    BaseRevMismatch,
    HandlerThrew,
    PendingAsyncYield,
    NodeNotFound,
    DuplicateNodeId,
    InvalidRootId,
    ViewportEnvRevChanged,
}

pub fn diag_reason_id(r: DiagReason) -> u16 {
    r match {
        DiagReason.None => { return 0u16; }
        DiagReason.UnsupportedTag => { return 1u16; }
        DiagReason.UnsupportedProp => { return 2u16; }
        DiagReason.SyncForcedLayoutAfterStyleWrite => { return 3u16; }
        DiagReason.BaseRevMismatch => { return 4u16; }
        DiagReason.HandlerThrew => { return 5u16; }
        DiagReason.PendingAsyncYield => { return 6u16; }
        DiagReason.NodeNotFound => { return 7u16; }
        DiagReason.DuplicateNodeId => { return 8u16; }
        DiagReason.InvalidRootId => { return 9u16; }
        DiagReason.ViewportEnvRevChanged => { return 10u16; }
    };
    return 0u16;
}

pub struct CallSiteDiag {
    pub file_id: u32,
    pub line: u32,
    pub col: u32,
    pub reason: DiagReason,
    pub prop_code: u16,
}

impl CallSiteDiag {
    pub fn none() -> CallSiteDiag {
        return CallSiteDiag { file_id: 0u32, line: 0u32, col: 0u32, reason: DiagReason.None, prop_code: 0u16 };
    }

    pub fn at(file_id: u32, line: u32, col: u32, reason: DiagReason, prop_code: u16) -> CallSiteDiag {
        return CallSiteDiag { file_id: file_id, line: line, col: col, reason: reason, prop_code: prop_code };
    }

    pub fn is_ok(self^) -> bool {
        return diag_reason_id(self.reason) == 0u16;
    }
}

// ============================================================================
// PART 2: Ordered Atomic Batch Commit Protocol (`TsCommitBatch`, `TsBridgeRoot`)
// ============================================================================

pub enum BridgeOpKind {
    CreateNode,
    RemoveNode,
    SetProp,
    ClearProp,
    SetChildren,
    BindHandler,
    SetAriaExpanded,
    SetHidden,
}

pub enum EventKind {
    Click,
    Input,
    PointerDown,
    PointerMove,
    PointerUp,
    Toggle,
    KeyDown,
}

pub struct BridgeOp {
    pub kind: BridgeOpKind,
    pub node_id: u64,
    pub tag: PortableTag,
    pub prop: PropId,
    pub value: PropValue,
    pub children: Vec<u64>,
    pub event_kind: EventKind,
    pub handler_id: u64,
    pub flag_val: bool,
    pub site: CallSiteDiag,
}

impl BridgeOp {
    pub fn create_node(node_id: u64, tag: PortableTag, file_id: u32, line: u32, col: u32) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.CreateNode,
            node_id: node_id,
            tag: tag,
            prop: PropId.ClassZss,
            value: PropValue.clear_v(),
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: false,
            site: CallSiteDiag.at(file_id, line, col, DiagReason.None, 0u16),
        };
    }

    pub fn remove_node(node_id: u64) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.RemoveNode,
            node_id: node_id,
            tag: PortableTag.Div,
            prop: PropId.ClassZss,
            value: PropValue.clear_v(),
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: false,
            site: CallSiteDiag.none(),
        };
    }

    pub fn set_prop(node_id: u64, prop: PropId, value: PropValue, file_id: u32, line: u32, col: u32) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.SetProp,
            node_id: node_id,
            tag: PortableTag.Div,
            prop: prop,
            value: value,
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: false,
            site: CallSiteDiag.at(file_id, line, col, DiagReason.None, prop_id_code(prop)),
        };
    }

    pub fn clear_prop(node_id: u64, prop: PropId, file_id: u32, line: u32, col: u32) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.ClearProp,
            node_id: node_id,
            tag: PortableTag.Div,
            prop: prop,
            value: PropValue.clear_v(),
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: false,
            site: CallSiteDiag.at(file_id, line, col, DiagReason.None, prop_id_code(prop)),
        };
    }

    pub fn set_children(node_id: u64, children: Vec<u64>) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.SetChildren,
            node_id: node_id,
            tag: PortableTag.Div,
            prop: PropId.ClassZss,
            value: PropValue.clear_v(),
            children: children,
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: false,
            site: CallSiteDiag.none(),
        };
    }

    pub fn bind_handler(node_id: u64, event_kind: EventKind, handler_id: u64) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.BindHandler,
            node_id: node_id,
            tag: PortableTag.Div,
            prop: PropId.ClassZss,
            value: PropValue.clear_v(),
            children: Vec.new(),
            event_kind: event_kind,
            handler_id: handler_id,
            flag_val: false,
            site: CallSiteDiag.none(),
        };
    }

    pub fn set_aria_expanded(node_id: u64, expanded: bool) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.SetAriaExpanded,
            node_id: node_id,
            tag: PortableTag.Button,
            prop: PropId.AriaExpanded,
            value: PropValue.bool_v(expanded),
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: expanded,
            site: CallSiteDiag.none(),
        };
    }

    pub fn set_hidden(node_id: u64, hidden: bool) -> BridgeOp {
        return BridgeOp {
            kind: BridgeOpKind.SetHidden,
            node_id: node_id,
            tag: PortableTag.Section,
            prop: PropId.Hidden,
            value: PropValue.bool_v(hidden),
            children: Vec.new(),
            event_kind: EventKind.Click,
            handler_id: 0u64,
            flag_val: hidden,
            site: CallSiteDiag.none(),
        };
    }
}

pub enum BatchStatus {
    Committed,
    RejectedBaseMismatch,
    RejectedUnsupportedProp,
    RejectedHandlerThrow,
    PendingYield,
}

pub enum FlushOutcomeHint {
    Complete,
    HandlerThrew,
    YieldedPending,
}

pub struct TsCommitBatch {
    pub root: zui_abi.RootId,
    pub base_rev: u64,
    pub next_rev: u64,
    pub handler_gen: u64,
    pub flush_hint: FlushOutcomeHint,
    pub fault_site: CallSiteDiag,
    pub ops: Vec<BridgeOp>,
}

impl TsCommitBatch {
    pub fn new(root: zui_abi.RootId, base_rev: u64, next_rev: u64, handler_gen: u64) -> TsCommitBatch {
        return TsCommitBatch {
            root: root,
            base_rev: base_rev,
            next_rev: next_rev,
            handler_gen: handler_gen,
            flush_hint: FlushOutcomeHint.Complete,
            fault_site: CallSiteDiag.none(),
            ops: Vec.new(),
        };
    }

    pub fn push_op(self~, op: BridgeOp) {
        self.ops.push(op);
    }

    pub fn mark_handler_throw(self~, file_id: u32, line: u32, col: u32) {
        self.flush_hint = FlushOutcomeHint.HandlerThrew;
        self.fault_site = CallSiteDiag.at(file_id, line, col, DiagReason.HandlerThrew, 0u16);
    }

    pub fn mark_pending_yield(self~, file_id: u32, line: u32, col: u32) {
        self.flush_hint = FlushOutcomeHint.YieldedPending;
        self.fault_site = CallSiteDiag.at(file_id, line, col, DiagReason.PendingAsyncYield, 0u16);
    }
}

pub struct BatchCommitReceipt {
    pub status: BatchStatus,
    pub published_rev: u64,
    pub handler_gen: u64,
    pub invalidation: zui_style.InvalidationScope,
    pub diag: CallSiteDiag,
}

pub struct PublishedRectInfo {
    pub rect: zui_abi.RectF,
    pub published_rev: u64,
    pub env_rev: u64,
}

pub struct BridgeNode {
    pub node_id: u64,
    pub tag: PortableTag,
    pub binding: zui_abi.BindingId,
    pub parent_id: u64,
    pub children: Vec<u64>,
    pub zss_tokens: Vec<u8>,
    pub resolved_style: zui_style.ResolvedStyle,
    pub text_content: Vec<u8>,
    pub value_text: Vec<u8>,
    pub placeholder_text: Vec<u8>,
    pub aria_label: Vec<u8>,
    pub node_key: Vec<u8>,
    pub disabled: bool,
    pub hidden: bool,
    pub checked: bool,
    pub aria_expanded: bool,
    pub read_only: bool,
    pub tab_index: i64,
    pub width_px: f64,
    pub height_px: f64,
    pub split_ratio: f64,
    pub split_min_first: f64,
    pub split_max_first: f64,
    pub has_split_max_first: bool,
    pub split_min_second: f64,
    pub split_vertical: bool,
    pub last_ack_edit_seq: u64,
    pub click_handler_id: u64,
    pub input_handler_id: u64,
    pub pointer_handler_id: u64,
    pub handler_gen: u64,
    pub published_rect: zui_abi.RectF,
    pub published_env_rev: u64,
    pub has_published_rect: bool,
}

fn contains_u64(v: [u64]^, target: u64) -> bool {
    var i: i64 = 0;
    while i < v.len() {
        if v[i] == target {
            return true;
        }
        i += 1;
    }
    return false;
}

fn remove_u64(v: Vec<u64>~, target: u64) {
    var rebuilt: Vec<u64> = Vec.new();
    var i: i64 = 0;
    let s = v.as_slice();
    while i < s.len() {
        if s[i] != target {
            rebuilt.push(s[i]);
        }
        i += 1;
    }
    v.* = rebuilt;
}

pub struct TsBridgeRoot {
    pub root: zui_abi.RootId,
    pub published_rev: u64,
    pub handler_gen: u64,
    pub next_binding_gen: u64,
    pub env_rev: u64,
    pub style_mutated_in_turn: bool,
    pub theme: zui_style.Theme,
    pub style_registry: zui_style.StyleRegistry,
    pub semantics: zui_host.SemanticsTree,
    pub nodes: Vec<BridgeNode>,
}

impl TsBridgeRoot {
    pub fn new(root: zui_abi.RootId) -> TsBridgeRoot {
        return TsBridgeRoot {
            root: root,
            published_rev: 0u64,
            handler_gen: 0u64,
            next_binding_gen: 1u64,
            env_rev: 1u64,
            style_mutated_in_turn: false,
            theme: zui_style.Theme.dark(),
            style_registry: zui_style.StyleRegistry.new(),
            semantics: zui_host.SemanticsTree.new(root),
            nodes: Vec.new(),
        };
    }

    pub fn node_count(self^) -> i64 {
        return self.nodes.len();
    }

    pub fn find_node_index(self^, node_id: u64) -> i64 {
        let s = self.nodes.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if s[i].node_id == node_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_node_by_key(self^, key: [u8]^) -> u64 {
        let s = self.nodes.as_slice();
        var i: i64 = 0;
        while i < s.len() {
            if bytes_eq(s[i].node_key.as_slice(), key) {
                return s[i].node_id;
            }
            i += 1;
        }
        return 0u64;
    }

    pub fn has_node(self^, node_id: u64) -> bool {
        return self.find_node_index(node_id) >= 0;
    }

    pub fn click_handler_of(self^, node_id: u64) -> u64 {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return 0u64; }
        return self.nodes.as_slice()[idx].click_handler_id;
    }

    pub fn input_handler_of(self^, node_id: u64) -> u64 {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return 0u64; }
        return self.nodes.as_slice()[idx].input_handler_id;
    }

    pub fn resolved_style_of(self^, node_id: u64) -> zui_style.ResolvedStyle {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return zui_style.ResolvedStyle.defaults(self.theme^, 16.0); }
        return self.nodes.as_slice()[idx].resolved_style;
    }

    pub fn is_node_hidden(self^, node_id: u64) -> bool {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return true; }
        return self.nodes.as_slice()[idx].hidden;
    }

    pub fn is_node_disabled(self^, node_id: u64) -> bool {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return true; }
        return self.nodes.as_slice()[idx].disabled;
    }

    pub fn is_node_checked(self^, node_id: u64) -> bool {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return false; }
        return self.nodes.as_slice()[idx].checked;
    }

    pub fn is_node_aria_expanded(self^, node_id: u64) -> bool {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return false; }
        return self.nodes.as_slice()[idx].aria_expanded;
    }

    pub fn value_bytes_of(self^, node_id: u64) -> [u8]^ {
        let idx = self.find_node_index(node_id);
        return self.nodes.as_slice()[idx].value_text.as_slice();
    }

    pub fn publish_node_rect(self~, node_id: u64, rect: zui_abi.RectF, env_rev: u64) -> bool {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return false; }
        self.nodes.as_mut_slice()[idx].published_rect = rect;
        self.nodes.as_mut_slice()[idx].published_env_rev = env_rev;
        self.nodes.as_mut_slice()[idx].has_published_rect = true;
        self.env_rev = env_rev;
        return true;
    }

    // Explicit `Adapted` API (v0.6.2 §6.4): returns the last published rect tagged with revision & env_rev.
    pub fn last_published_rect(self^, node_id: u64) -> Option<PublishedRectInfo> {
        let idx = self.find_node_index(node_id);
        if idx < 0 { return Option.None(); }
        let n = self.nodes.as_slice()[idx]^;
        if !n.has_published_rect { return Option.None(); }
        return Option.Some(PublishedRectInfo {
            rect: n.published_rect,
            published_rev: self.published_rev,
            env_rev: n.published_env_rev,
        });
    }

    // Callback turn lifecycle tracking for sync-forced-layout rejection (§6.4).
    pub fn begin_ts_callback_turn(self~) {
        self.style_mutated_in_turn = false;
    }

    pub fn note_style_mutation_in_callback(self~) {
        self.style_mutated_in_turn = true;
    }

    pub fn end_ts_callback_turn(self~) {
        self.style_mutated_in_turn = false;
    }

    // Strictly rejects synchronous DOM `getBoundingClientRect()` — NEVER silently returns stale geometry!
    pub fn reject_sync_dom_rect_query(self^, file_id: u32, line: u32, col: u32) -> CallSiteDiag {
        if self.style_mutated_in_turn {
            return CallSiteDiag.at(file_id, line, col, DiagReason.SyncForcedLayoutAfterStyleWrite, 902u16);
        }
        return CallSiteDiag.at(file_id, line, col, DiagReason.UnsupportedProp, 902u16);
    }

    fn rebuild_semantics_snapshot(self~) {
        self.semantics.clear_nodes();
        let n = self.nodes.len();
        var i: i64 = 0;
        while i < n {
            let nd = self.nodes.as_slice()[i]^;
            var flags = zui_host.SemanticsFlags.default_flags();
            flags.enabled = !nd.disabled;
            flags.hidden = nd.hidden;
            flags.checked = nd.checked;
            flags.expanded = nd.aria_expanded;
            flags.read_only = nd.read_only;
            flags.focusable = nd.tab_index >= 0 || (nd.tag match {
                PortableTag.Button => { true }
                PortableTag.Switch => { true }
                PortableTag.Input => { true }
                PortableTag.Splitter => { true }
                _ => { false }
            });

            var act_mask: u32 = 0u32;
            if flags.focusable { act_mask = act_mask | zui_host.act_focus(); }
            if nd.click_handler_id != 0u64 { act_mask = act_mask | zui_host.act_click(); }
            nd.tag match {
                PortableTag.Button => {
                    act_mask = act_mask | zui_host.act_click() | zui_host.act_expand() | zui_host.act_collapse();
                }
                PortableTag.Switch => {
                    act_mask = act_mask | zui_host.act_click() | zui_host.act_toggle();
                }
                PortableTag.Input => {
                    act_mask = act_mask | zui_host.act_set_value();
                }
                _ => {}
            };

            let name_slice = if nd.aria_label.len() > 0 {
                nd.aria_label.as_slice()
            } else {
                nd.text_content.as_slice()
            };
            var snode = zui_host.SemanticsNode.new(
                nd.node_id,
                nd.binding,
                tag_semantics_role(nd.tag),
                name_slice,
                nd.value_text.as_slice(),
                flags,
                act_mask,
                nd.parent_id,
            );
            if nd.has_published_rect {
                snode.has_bounds = true;
                snode.bounds = nd.published_rect;
            }
            self.semantics.push_node(snode);
            i += 1;
        }
        let _ = self.semantics.publish_snapshot();
    }

    // Two-phase atomic batch commit (v0.6.2 §6.4):
    // Phase 1 validates root, flush outcome, base_rev, and EVERY op without mutating state.
    // Phase 2 applies all ops, compiles ZSS tokens, and publishes an atomic SemanticsTree snapshot.
    // On ANY rejection, previous nodes, handlers, published_rev, and semantics stay 100% intact!
    pub fn commit_batch(self~, batch: TsCommitBatch^, env: zui_abi.LayoutEnv^) -> BatchCommitReceipt {
        // 1. Root liveness check
        if !self.root.eq(batch.root) {
            return BatchCommitReceipt {
                status: BatchStatus.RejectedBaseMismatch,
                published_rev: self.published_rev,
                handler_gen: self.handler_gen,
                invalidation: zui_style.InvalidationScope.None,
                diag: CallSiteDiag.at(0u32, 0u32, 0u32, DiagReason.InvalidRootId, 0u16),
            };
        }

        // 2. Distinguish TS flush failure / async yield from true completion (§6.4)
        batch.flush_hint match {
            FlushOutcomeHint.HandlerThrew => {
                return BatchCommitReceipt {
                    status: BatchStatus.RejectedHandlerThrow,
                    published_rev: self.published_rev,
                    handler_gen: self.handler_gen,
                    invalidation: zui_style.InvalidationScope.None,
                    diag: batch.fault_site,
                };
            }
            FlushOutcomeHint.YieldedPending => {
                return BatchCommitReceipt {
                    status: BatchStatus.PendingYield,
                    published_rev: self.published_rev,
                    handler_gen: self.handler_gen,
                    invalidation: zui_style.InvalidationScope.None,
                    diag: batch.fault_site,
                };
            }
            FlushOutcomeHint.Complete => {}
        };

        // 3. Monotonic base_rev / next_rev check
        if batch.base_rev != self.published_rev || batch.next_rev <= batch.base_rev {
            return BatchCommitReceipt {
                status: BatchStatus.RejectedBaseMismatch,
                published_rev: self.published_rev,
                handler_gen: self.handler_gen,
                invalidation: zui_style.InvalidationScope.None,
                diag: CallSiteDiag.at(0u32, 0u32, 0u32, DiagReason.BaseRevMismatch, 0u16),
            };
        }

        // 4. Phase 1 dry-run validation across ALL ops before touching a single byte of published state.
        var sim_ids: Vec<u64> = Vec.new();
        var ni: i64 = 0;
        while ni < self.nodes.len() {
            sim_ids.push(self.nodes.as_slice()[ni].node_id);
            ni += 1;
        }

        let ops = batch.ops.as_slice();
        var oi: i64 = 0;
        while oi < ops.len() {
            let op = ops[oi]^;
            op.kind match {
                BridgeOpKind.CreateNode => {
                    if support_level_eq(tag_support_level(op.tag), SupportLevel.UnsupportedWebOnly) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.UnsupportedTag, 0u16),
                        };
                    }
                    if contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.DuplicateNodeId, 0u16),
                        };
                    }
                    sim_ids.push(op.node_id);
                }
                BridgeOpKind.RemoveNode => {
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, 0u16),
                        };
                    }
                    remove_u64(sim_ids~, op.node_id);
                }
                BridgeOpKind.SetProp => {
                    let schema = lookup_prop_schema(op.prop);
                    if support_level_eq(schema.support, SupportLevel.UnsupportedWebOnly) {
                        let reason = if schema.code == 902u16 {
                            DiagReason.SyncForcedLayoutAfterStyleWrite
                        } else {
                            DiagReason.UnsupportedProp
                        };
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, reason, schema.code),
                        };
                    }
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, schema.code),
                        };
                    }
                }
                BridgeOpKind.ClearProp => {
                    let schema = lookup_prop_schema(op.prop);
                    if support_level_eq(schema.support, SupportLevel.UnsupportedWebOnly) || !schema.allows_clear {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.UnsupportedProp, schema.code),
                        };
                    }
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, schema.code),
                        };
                    }
                }
                BridgeOpKind.SetChildren => {
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, 0u16),
                        };
                    }
                }
                BridgeOpKind.BindHandler => {
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, 0u16),
                        };
                    }
                }
                BridgeOpKind.SetAriaExpanded => {
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, 5u16),
                        };
                    }
                }
                BridgeOpKind.SetHidden => {
                    if !contains_u64(sim_ids.as_slice(), op.node_id) {
                        return BatchCommitReceipt {
                            status: BatchStatus.RejectedUnsupportedProp,
                            published_rev: self.published_rev,
                            handler_gen: self.handler_gen,
                            invalidation: zui_style.InvalidationScope.None,
                            diag: CallSiteDiag.at(op.site.file_id, op.site.line, op.site.col, DiagReason.NodeNotFound, 4u16),
                        };
                    }
                }
            };
            oi += 1;
        }

        // 5. Phase 2: Atomic Apply (guaranteed valid; all mutations succeed together).
        var total_inval = zui_style.InvalidationScope.None;
        let empty_ov = zui_style.DynamicOverrides.new();
        var ai: i64 = 0;
        while ai < ops.len() {
            let op = ops[ai]^;
            op.kind match {
                BridgeOpKind.CreateNode => {
                    let bgen = self.next_binding_gen;
                    self.next_binding_gen += 1u64;
                    let bid = zui_abi.BindingId.new(self.root, u32(op.node_id), 1u64, bgen);
                    let def_st = zui_style.ResolvedStyle.defaults(self.theme^, env.root_font_px);
                    self.nodes.push(BridgeNode {
                        node_id: op.node_id,
                        tag: op.tag,
                        binding: bid,
                        parent_id: 0u64,
                        children: Vec.new(),
                        zss_tokens: Vec.new(),
                        resolved_style: def_st,
                        text_content: Vec.new(),
                        value_text: Vec.new(),
                        placeholder_text: Vec.new(),
                        aria_label: Vec.new(),
                        node_key: Vec.new(),
                        disabled: false,
                        hidden: false,
                        checked: false,
                        aria_expanded: false,
                        read_only: false,
                        tab_index: -1,
                        width_px: 0.0,
                        height_px: 0.0,
                        split_ratio: 0.5,
                        split_min_first: 0.0,
                        split_max_first: 0.0,
                        has_split_max_first: false,
                        split_min_second: 0.0,
                        split_vertical: false,
                        last_ack_edit_seq: 0u64,
                        click_handler_id: 0u64,
                        input_handler_id: 0u64,
                        pointer_handler_id: 0u64,
                        handler_gen: batch.handler_gen,
                        published_rect: zui_abi.RectF.zero(),
                        published_env_rev: 0u64,
                        has_published_rect: false,
                    });
                    total_inval = zui_style.combine_invalidation(total_inval, zui_style.InvalidationScope.Full);
                }
                BridgeOpKind.RemoveNode => {
                    let rem_idx = self.find_node_index(op.node_id);
                    if rem_idx >= 0 {
                        // Compact vector by swapping last element or filtering (preserving remaining nodes)
                        var kept: Vec<BridgeNode> = Vec.new();
                        var k: i64 = 0;
                        let count = self.nodes.len();
                        while k < count {
                            if k != rem_idx {
                                let src = self.nodes.as_slice()[k]^;
                                kept.push(BridgeNode {
                                    node_id: src.node_id,
                                    tag: src.tag,
                                    binding: src.binding,
                                    parent_id: src.parent_id,
                                    children: copy_u64_vec(src.children.as_slice()),
                                    zss_tokens: copy_bytes(src.zss_tokens.as_slice()),
                                    resolved_style: src.resolved_style,
                                    text_content: copy_bytes(src.text_content.as_slice()),
                                    value_text: copy_bytes(src.value_text.as_slice()),
                                    placeholder_text: copy_bytes(src.placeholder_text.as_slice()),
                                    aria_label: copy_bytes(src.aria_label.as_slice()),
                                    node_key: copy_bytes(src.node_key.as_slice()),
                                    disabled: src.disabled,
                                    hidden: src.hidden,
                                    checked: src.checked,
                                    aria_expanded: src.aria_expanded,
                                    read_only: src.read_only,
                                    tab_index: src.tab_index,
                                    width_px: src.width_px,
                                    height_px: src.height_px,
                                    split_ratio: src.split_ratio,
                                    split_min_first: src.split_min_first,
                                    split_max_first: src.split_max_first,
                                    has_split_max_first: src.has_split_max_first,
                                    split_min_second: src.split_min_second,
                                    split_vertical: src.split_vertical,
                                    last_ack_edit_seq: src.last_ack_edit_seq,
                                    click_handler_id: src.click_handler_id,
                                    input_handler_id: src.input_handler_id,
                                    pointer_handler_id: src.pointer_handler_id,
                                    handler_gen: src.handler_gen,
                                    published_rect: src.published_rect,
                                    published_env_rev: src.published_env_rev,
                                    has_published_rect: src.has_published_rect,
                                });
                            }
                            k += 1;
                        }
                        self.nodes = kept;
                        total_inval = zui_style.combine_invalidation(total_inval, zui_style.InvalidationScope.Full);
                    }
                }
                BridgeOpKind.SetProp => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        let schema = lookup_prop_schema(op.prop);
                        op.prop match {
                            PropId.ClassZss => {
                                let tokens_copy = copy_bytes(op.value.bytes_val.as_slice());
                                let prev_style = self.nodes.as_slice()[idx].resolved_style;
                                let is_dis = self.nodes.as_slice()[idx].disabled;
                                var st = zui_style.StyleState.from_env(self.theme^, env);
                                st.disabled = is_dis;
                                let next_style = self.style_registry.resolve_tokens(
                                    tokens_copy.as_slice(),
                                    self.theme^,
                                    env.root_font_px,
                                    st,
                                    empty_ov^,
                                );
                                let diff = zui_style.diff_resolved_style(prev_style^, next_style^);
                                self.nodes.as_mut_slice()[idx].zss_tokens = tokens_copy;
                                self.nodes.as_mut_slice()[idx].resolved_style = next_style;
                                total_inval = zui_style.combine_invalidation(total_inval, diff);
                            }
                            PropId.TextContent => {
                                self.nodes.as_mut_slice()[idx].text_content = copy_bytes(op.value.bytes_val.as_slice());
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.Disabled => {
                                self.nodes.as_mut_slice()[idx].disabled = op.value.bool_val;
                                let tok_copy = copy_bytes(self.nodes.as_slice()[idx].zss_tokens.as_slice());
                                var st = zui_style.StyleState.from_env(self.theme^, env);
                                st.disabled = op.value.bool_val;
                                let next_style = self.style_registry.resolve_tokens(
                                    tok_copy.as_slice(),
                                    self.theme^,
                                    env.root_font_px,
                                    st,
                                    empty_ov^,
                                );
                                self.nodes.as_mut_slice()[idx].resolved_style = next_style;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.Hidden => {
                                self.nodes.as_mut_slice()[idx].hidden = op.value.bool_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.AriaExpanded => {
                                self.nodes.as_mut_slice()[idx].aria_expanded = op.value.bool_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.AriaLabel => {
                                self.nodes.as_mut_slice()[idx].aria_label = copy_bytes(op.value.bytes_val.as_slice());
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.Value => {
                                self.nodes.as_mut_slice()[idx].value_text = copy_bytes(op.value.bytes_val.as_slice());
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.Placeholder => {
                                self.nodes.as_mut_slice()[idx].placeholder_text = copy_bytes(op.value.bytes_val.as_slice());
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.ReadOnly => {
                                self.nodes.as_mut_slice()[idx].read_only = op.value.bool_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.SplitRatio => {
                                self.nodes.as_mut_slice()[idx].split_ratio = zui_abi.f64_clamp(op.value.f64_val, 0.0, 1.0);
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.SplitMinFirst => {
                                self.nodes.as_mut_slice()[idx].split_min_first = zui_abi.f64_max(0.0, op.value.f64_val);
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.SplitMaxFirst => {
                                op.value.kind match {
                                    PropValueKind.ExplicitNone => {
                                        self.nodes.as_mut_slice()[idx].has_split_max_first = false;
                                        self.nodes.as_mut_slice()[idx].split_max_first = 0.0;
                                    }
                                    _ => {
                                        self.nodes.as_mut_slice()[idx].has_split_max_first = true;
                                        self.nodes.as_mut_slice()[idx].split_max_first = zui_abi.f64_max(0.0, op.value.f64_val);
                                    }
                                };
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.SplitMinSecond => {
                                self.nodes.as_mut_slice()[idx].split_min_second = zui_abi.f64_max(0.0, op.value.f64_val);
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.SplitAxisVertical => {
                                self.nodes.as_mut_slice()[idx].split_vertical = op.value.bool_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.EditSeqAck => {
                                if op.value.i64_val >= 0 {
                                    self.nodes.as_mut_slice()[idx].last_ack_edit_seq = u64(op.value.i64_val);
                                }
                            }
                            PropId.TabIndex => {
                                self.nodes.as_mut_slice()[idx].tab_index = op.value.i64_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.Checked => {
                                self.nodes.as_mut_slice()[idx].checked = op.value.bool_val;
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.WidthPx => {
                                self.nodes.as_mut_slice()[idx].width_px = zui_abi.f64_max(0.0, op.value.f64_val);
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.HeightPx => {
                                self.nodes.as_mut_slice()[idx].height_px = zui_abi.f64_max(0.0, op.value.f64_val);
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            PropId.NodeKey => {
                                self.nodes.as_mut_slice()[idx].node_key = copy_bytes(op.value.bytes_val.as_slice());
                                total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                            }
                            _ => {}
                        };
                    }
                }
                BridgeOpKind.ClearProp => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        let schema = lookup_prop_schema(op.prop);
                        op.prop match {
                            PropId.ClassZss => {
                                self.nodes.as_mut_slice()[idx].zss_tokens.truncate(0);
                                self.nodes.as_mut_slice()[idx].resolved_style = zui_style.ResolvedStyle.defaults(self.theme^, env.root_font_px);
                            }
                            PropId.TextContent => { self.nodes.as_mut_slice()[idx].text_content.truncate(0); }
                            PropId.Disabled => { self.nodes.as_mut_slice()[idx].disabled = false; }
                            PropId.Hidden => { self.nodes.as_mut_slice()[idx].hidden = false; }
                            PropId.AriaExpanded => { self.nodes.as_mut_slice()[idx].aria_expanded = false; }
                            PropId.AriaLabel => { self.nodes.as_mut_slice()[idx].aria_label.truncate(0); }
                            PropId.Value => { self.nodes.as_mut_slice()[idx].value_text.truncate(0); }
                            PropId.Placeholder => { self.nodes.as_mut_slice()[idx].placeholder_text.truncate(0); }
                            PropId.ReadOnly => { self.nodes.as_mut_slice()[idx].read_only = false; }
                            PropId.SplitRatio => { self.nodes.as_mut_slice()[idx].split_ratio = 0.5; }
                            PropId.SplitMinFirst => { self.nodes.as_mut_slice()[idx].split_min_first = 0.0; }
                            PropId.SplitMaxFirst => { self.nodes.as_mut_slice()[idx].has_split_max_first = false; self.nodes.as_mut_slice()[idx].split_max_first = 0.0; }
                            PropId.SplitMinSecond => { self.nodes.as_mut_slice()[idx].split_min_second = 0.0; }
                            PropId.SplitAxisVertical => { self.nodes.as_mut_slice()[idx].split_vertical = false; }
                            PropId.TabIndex => { self.nodes.as_mut_slice()[idx].tab_index = -1; }
                            PropId.Checked => { self.nodes.as_mut_slice()[idx].checked = false; }
                            PropId.WidthPx => { self.nodes.as_mut_slice()[idx].width_px = 0.0; }
                            PropId.HeightPx => { self.nodes.as_mut_slice()[idx].height_px = 0.0; }
                            PropId.NodeKey => { self.nodes.as_mut_slice()[idx].node_key.truncate(0); }
                            _ => {}
                        };
                        total_inval = zui_style.combine_invalidation(total_inval, schema.invalidation);
                    }
                }
                BridgeOpKind.SetChildren => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        let new_kids = copy_u64_vec(op.children.as_slice());
                        self.nodes.as_mut_slice()[idx].children = copy_u64_vec(new_kids.as_slice());
                        var ci: i64 = 0;
                        while ci < new_kids.len() {
                            let cidx = self.find_node_index(new_kids.as_slice()[ci]);
                            if cidx >= 0 {
                                self.nodes.as_mut_slice()[cidx].parent_id = op.node_id;
                            }
                            ci += 1;
                        }
                        total_inval = zui_style.combine_invalidation(total_inval, zui_style.InvalidationScope.Full);
                    }
                }
                BridgeOpKind.BindHandler => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        op.event_kind match {
                            EventKind.Click => { self.nodes.as_mut_slice()[idx].click_handler_id = op.handler_id; }
                            EventKind.Toggle => { self.nodes.as_mut_slice()[idx].click_handler_id = op.handler_id; }
                            EventKind.Input => { self.nodes.as_mut_slice()[idx].input_handler_id = op.handler_id; }
                            EventKind.PointerDown => { self.nodes.as_mut_slice()[idx].pointer_handler_id = op.handler_id; }
                            EventKind.PointerMove => { self.nodes.as_mut_slice()[idx].pointer_handler_id = op.handler_id; }
                            EventKind.PointerUp => { self.nodes.as_mut_slice()[idx].pointer_handler_id = op.handler_id; }
                            EventKind.KeyDown => { self.nodes.as_mut_slice()[idx].input_handler_id = op.handler_id; }
                        };
                        self.nodes.as_mut_slice()[idx].handler_gen = batch.handler_gen;
                    }
                }
                BridgeOpKind.SetAriaExpanded => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        self.nodes.as_mut_slice()[idx].aria_expanded = op.flag_val;
                        total_inval = zui_style.combine_invalidation(total_inval, zui_style.InvalidationScope.PaintOnly);
                    }
                }
                BridgeOpKind.SetHidden => {
                    let idx = self.find_node_index(op.node_id);
                    if idx >= 0 {
                        self.nodes.as_mut_slice()[idx].hidden = op.flag_val;
                        total_inval = zui_style.combine_invalidation(total_inval, zui_style.InvalidationScope.Full);
                    }
                }
            };
            ai += 1;
        }

        self.published_rev = batch.next_rev;
        self.handler_gen = batch.handler_gen;
        self.env_rev = env.rev;
        self.rebuild_semantics_snapshot();

        return BatchCommitReceipt {
            status: BatchStatus.Committed,
            published_rev: self.published_rev,
            handler_gen: self.handler_gen,
            invalidation: total_inval,
            diag: CallSiteDiag.none(),
        };
    }
}

// ============================================================================
// PART 3: First Three Formal Same-Source Components (v0.6.2 §6.4 Milestone)
// ============================================================================

// --- Component 1: Expander Filter (`aria-expanded` + `hidden` driven from ONE shared boolean) ---

pub struct ExpanderFilter {
    pub container_id: u64,
    pub button_id: u64,
    pub panel_id: u64,
    pub expanded: bool,
    pub toggle_handler_id: u64,
}

impl ExpanderFilter {
    pub fn new(container_id: u64, button_id: u64, panel_id: u64, initial_expanded: bool, toggle_handler_id: u64) -> ExpanderFilter {
        return ExpanderFilter {
            container_id: container_id,
            button_id: button_id,
            panel_id: panel_id,
            expanded: initial_expanded,
            toggle_handler_id: toggle_handler_id,
        };
    }

    // Mounts container + toggle button + collapsible panel in ONE atomic batch.
    pub fn build_mount_batch(
        self^,
        root: zui_abi.RootId,
        base_rev: u64,
        next_rev: u64,
        handler_gen: u64,
        label_utf8: [u8]^,
    ) -> TsCommitBatch {
        var b = TsCommitBatch.new(root, base_rev, next_rev, handler_gen);
        b.push_op(BridgeOp.create_node(self.container_id, PortableTag.Div, 1u32, 10u32, 1u32));
        b.push_op(BridgeOp.set_prop(self.container_id, PropId.ClassZss, PropValue.zss_tokens("col gap-8"), 1u32, 11u32, 1u32));

        b.push_op(BridgeOp.create_node(self.button_id, PortableTag.Button, 1u32, 12u32, 1u32));
        b.push_op(BridgeOp.set_prop(self.button_id, PropId.ClassZss, PropValue.zss_tokens("Act px-12 py-8"), 1u32, 13u32, 1u32));
        b.push_op(BridgeOp.set_prop(self.button_id, PropId.AriaLabel, PropValue.utf8_v(label_utf8), 1u32, 14u32, 1u32));
        b.push_op(BridgeOp.bind_handler(self.button_id, EventKind.Click, self.toggle_handler_id));

        b.push_op(BridgeOp.create_node(self.panel_id, PortableTag.Section, 1u32, 15u32, 1u32));
        b.push_op(BridgeOp.set_prop(self.panel_id, PropId.ClassZss, PropValue.zss_tokens("Panel p-16"), 1u32, 16u32, 1u32));

        // Single bound boolean drives BOTH `aria-expanded` on button AND `hidden` on panel!
        b.push_op(BridgeOp.set_aria_expanded(self.button_id, self.expanded));
        b.push_op(BridgeOp.set_hidden(self.panel_id, !self.expanded));

        var kids: Vec<u64> = Vec.new();
        kids.push(self.button_id);
        kids.push(self.panel_id);
        b.push_op(BridgeOp.set_children(self.container_id, kids));
        return b;
    }

    // Toggles shared boolean and produces ONE atomic batch updating both `aria-expanded` and `hidden`.
    pub fn toggle_and_build_batch(
        self~,
        root: zui_abi.RootId,
        base_rev: u64,
        next_rev: u64,
        handler_gen: u64,
    ) -> TsCommitBatch {
        self.expanded = !self.expanded;
        var b = TsCommitBatch.new(root, base_rev, next_rev, handler_gen);
        b.push_op(BridgeOp.set_aria_expanded(self.button_id, self.expanded));
        b.push_op(BridgeOp.set_hidden(self.panel_id, !self.expanded));
        return b;
    }
}

// Verify atomic parity in `zui_host.SemanticsTree`: button `expanded` == `!panel.hidden` == `expected_expanded`.
pub fn verify_expander_semantics_parity(
    bridge: TsBridgeRoot^,
    button_id: u64,
    panel_id: u64,
    expected_expanded: bool,
) -> bool {
    let nodes = bridge.semantics.nodes.as_slice();
    var found_btn = false;
    var found_panel = false;
    var btn_exp = false;
    var panel_hid = false;
    var i: i64 = 0;
    while i < nodes.len() {
        let sn = nodes[i]^;
        if sn.node_id == button_id {
            found_btn = true;
            btn_exp = sn.flags.expanded;
        }
        if sn.node_id == panel_id {
            found_panel = true;
            panel_hid = sn.flags.hidden;
        }
        i += 1;
    }
    if !found_btn || !found_panel {
        return false;
    }
    return btn_exp == expected_expanded && panel_hid == !expected_expanded;
}

// --- Component 2: Controlled Search Input (Native IME Feedback + `edit_seq` Controlled Ack) ---

pub enum ControlledAckOutcome {
    AppliedConfirmed,
    IgnoredStaleAck,
    RejectedRevokedSession,
}

pub struct ControlledSearchInput {
    pub node_id: u64,
    pub session: zui_host.TextSession,
    pub last_ts_ack_seq: u64,
    pub ts_confirmed_value: Vec<u8>,
}

impl ControlledSearchInput {
    pub fn open(
        node_id: u64,
        session_id: zui_abi.SessionId,
        binding: zui_abi.BindingId,
        initial_query: [u8]^,
    ) -> ControlledSearchInput {
        return ControlledSearchInput {
            node_id: node_id,
            session: zui_host.TextSession.open(session_id, binding, initial_query, 1u64, false),
            last_ts_ack_seq: 1u64,
            ts_confirmed_value: copy_bytes(initial_query),
        };
    }

    pub fn current_edit_seq(self^) -> u64 {
        return self.session.edit_seq;
    }

    pub fn visible_committed_bytes(self^) -> [u8]^ {
        return self.session.committed_bytes();
    }

    pub fn visible_preedit_bytes(self^) -> [u8]^ {
        return self.session.preedit_bytes();
    }

    pub fn selection_start_byte(self^) -> i64 {
        return clamp_to_utf8_boundary(self.session.committed_bytes(), self.session.sel_anchor_byte);
    }

    pub fn selection_end_byte(self^) -> i64 {
        return clamp_to_utf8_boundary(self.session.committed_bytes(), self.session.sel_active_byte);
    }

    pub fn binding_id(self^) -> zui_abi.BindingId {
        return self.session.binding;
    }

    pub fn has_unacked_local_edits(self^) -> bool {
        return self.last_ts_ack_seq < self.session.edit_seq;
    }

    // Revoke this editing session and clear all retained text buffers and identity metadata
    // so an unmounted/replaced input field can never leak old user text or be matched again.
    pub fn revoke_and_clear(self~) {
        self.session.revoke();
        self.session.committed = string.empty();
        self.session.preedit = string.empty();
        self.session.sel_anchor_byte = 0;
        self.session.sel_active_byte = 0;
        self.session.preedit_replace_start = 0;
        self.session.preedit_replace_end = 0;
        self.session.preedit_cursor_byte = 0;
        self.session.local_candidate_preserved = false;
        self.session.binding = zui_abi.BindingId.invalid();
        self.node_id = 0u64;
        self.last_ts_ack_seq = 0u64;
        self.ts_confirmed_value = Vec.new();
    }

    // Update canonical caret/selection in the editing session, strictly snapped to valid
    // UTF-8 character boundaries, WITHOUT mutating document text or bumping `edit_seq`
    // (so caret navigation does not cause in-flight controlled text acks to be misclassified as stale).
    pub fn set_native_selection(
        self~,
        caller: zui_abi.SessionId,
        start_byte: i64,
        end_byte: i64,
    ) -> bool {
        if !self.session.active || !self.session.session.eq(caller) {
            return false;
        }
        let bytes = self.session.committed_bytes();
        let sb = clamp_to_utf8_boundary(bytes, start_byte);
        let eb = clamp_to_utf8_boundary(bytes, end_byte);
        self.session.sel_anchor_byte = sb;
        self.session.sel_active_byte = eb;
        return true;
    }

    // Immediate native IME preedit feedback without waiting for TS round-trip (§6.4).
    pub fn on_native_preedit(
        self~,
        caller: zui_abi.SessionId,
        req_seq: u64,
        preedit_utf8: [u8]^,
        cursor_byte: i64,
    ) -> zui_host.EditStatus {
        let rev = self.session.doc_rev;
        return self.session.set_preedit(caller, rev, req_seq, preedit_utf8, cursor_byte);
    }

    // Immediate native IME commit / typing -> replaces `[sel_anchor..sel_active)` in the canonical
    // editing session, advances caret to `sel_lo + committed_utf8.len()`, and increments `edit_seq`!
    pub fn on_native_commit(
        self~,
        caller: zui_abi.SessionId,
        req_seq: u64,
        committed_utf8: [u8]^,
    ) -> zui_host.EditStatus {
        let rev = self.session.doc_rev;
        return self.session.commit_preedit(caller, rev, req_seq, committed_utf8);
    }

    // Controlled acknowledgement back from TS carrying `ack_edit_seq` and TS's canonical value.
    // v0.6.2 §6.4 Invariant: A stale TS ack (`ack_edit_seq < self.session.edit_seq`) MUST NOT
    // overwrite newer user typing or active IME composition!
    // On an accepted controlled rewrite, selection endpoints are remapped via
    // `remap_selection_on_controlled_rewrite` (preserving Unicode char offset clamped to
    // new length and guaranteeing valid UTF-8 boundaries — NEVER landing on continuation bytes).
    pub fn apply_ts_controlled_ack(
        self~,
        caller: zui_abi.SessionId,
        ack_edit_seq: u64,
        ts_value_utf8: [u8]^,
    ) -> ControlledAckOutcome {
        if !self.session.active || !self.session.session.eq(caller) {
            return ControlledAckOutcome.RejectedRevokedSession;
        }
        if ack_edit_seq < self.session.edit_seq {
            return ControlledAckOutcome.IgnoredStaleAck;
        }
        // Only reconcile native buffer when TS acknowledged the latest edit_seq AND no preedit is mid-flight.
        self.last_ts_ack_seq = ack_edit_seq;
        self.ts_confirmed_value = copy_bytes(ts_value_utf8);
        if !self.session.preedit_active && !bytes_eq(self.session.committed_bytes(), ts_value_utf8) {
            let old_bytes = self.session.committed_bytes();
            let old_anchor_char = utf8_char_index_at_byte(old_bytes, self.session.sel_anchor_byte);
            let old_active_char = utf8_char_index_at_byte(old_bytes, self.session.sel_active_byte);
            let cur_len = old_bytes.len();
            let rev = self.session.doc_rev;
            let _ = self.session.replace_range(
                caller,
                rev,
                0u64,
                zui_host.TextIndexUnit.Utf8Byte,
                0,
                cur_len,
                ts_value_utf8,
            );
            let new_bytes = self.session.committed_bytes();
            let remapped_anchor = clamp_to_utf8_boundary(
                new_bytes,
                utf8_char_index_to_byte(new_bytes, old_anchor_char),
            );
            let remapped_active = clamp_to_utf8_boundary(
                new_bytes,
                utf8_char_index_to_byte(new_bytes, old_active_char),
            );
            self.session.sel_anchor_byte = remapped_anchor;
            self.session.sel_active_byte = remapped_active;
            self.last_ts_ack_seq = self.session.edit_seq;
        }
        return ControlledAckOutcome.AppliedConfirmed;
    }

    // Unified controlled-prop reconciliation when a TS commit batch sets `Value` and/or `EditSeqAck`:
    // - Explicit `EditSeqAck > 0`: applies standard `apply_ts_controlled_ack` (`ack < edit_seq` => stale).
    // - Programmatic external `Value` update without `EditSeqAck` (or `ack == 0`):
    //   * Rejects as `IgnoredStaleAck` if unacked local edits are still in-flight (`last_ts_ack_seq < edit_seq`).
    //   * Accepts as a controlled rewrite at `current_edit_seq()` when idle (remapping selection UTF-8-safely).
    pub fn apply_ts_controlled_prop(
        self~,
        caller: zui_abi.SessionId,
        has_ack_seq: bool,
        ack_edit_seq: u64,
        ts_value_utf8: [u8]^,
    ) -> ControlledAckOutcome {
        if has_ack_seq && ack_edit_seq > 0u64 {
            return self.apply_ts_controlled_ack(caller, ack_edit_seq, ts_value_utf8);
        }
        if self.has_unacked_local_edits() {
            return ControlledAckOutcome.IgnoredStaleAck;
        }
        return self.apply_ts_controlled_ack(caller, self.session.edit_seq, ts_value_utf8);
    }

    pub fn build_sync_batch(
        self^,
        root: zui_abi.RootId,
        base_rev: u64,
        next_rev: u64,
        handler_gen: u64,
    ) -> TsCommitBatch {
        var b = TsCommitBatch.new(root, base_rev, next_rev, handler_gen);
        b.push_op(BridgeOp.set_prop(self.node_id, PropId.Value, PropValue.utf8_v(self.session.committed_bytes()), 2u32, 20u32, 1u32));
        b.push_op(BridgeOp.set_prop(self.node_id, PropId.EditSeqAck, PropValue.i64_v(i64(self.last_ts_ack_seq)), 2u32, 21u32, 1u32));
        return b;
    }
}

// --- Component 3: Portable Splitter (PointerDown Reference Frame + `zui_style.compute_split_panes`) ---

pub struct DragReferenceFrame {
    pub active: bool,
    pub container_rect: zui_abi.RectF,
    pub content_rect: zui_abi.RectF,
    pub transform: zui_abi.Transform2D,
    pub start_pointer: zui_abi.PointF,
    pub start_ratio: f64,
    pub captured_env_rev: u64,
}

impl DragReferenceFrame {
    pub fn inactive() -> DragReferenceFrame {
        return DragReferenceFrame {
            active: false,
            container_rect: zui_abi.RectF.zero(),
            content_rect: zui_abi.RectF.zero(),
            transform: zui_abi.Transform2D.identity(),
            start_pointer: zui_abi.PointF.zero(),
            start_ratio: 0.5,
            captured_env_rev: 0u64,
        };
    }
}

pub enum SplitterDragStatus {
    Updated,
    CancelledViewportChanged,
    NotDragging,
}

pub struct SplitterDragOutcome {
    pub status: SplitterDragStatus,
    pub panes: zui_style.SplitPanes,
    pub ratio: f64,
    pub diag: CallSiteDiag,
}

pub struct PortableSplitter {
    pub node_id: u64,
    pub config: zui_style.SplitConfig,
    pub frame: DragReferenceFrame,
}

impl PortableSplitter {
    pub fn new(node_id: u64, config: zui_style.SplitConfig) -> PortableSplitter {
        return PortableSplitter {
            node_id: node_id,
            config: config,
            frame: DragReferenceFrame.inactive(),
        };
    }

    // At PointerDown: capture published container rect, content rect, transform, and env_rev (§6.4).
    // Holds this reference frame stable throughout the drag.
    pub fn begin_drag(
        self~,
        container_rect: zui_abi.RectF,
        content_rect: zui_abi.RectF,
        transform: zui_abi.Transform2D,
        pointer_pos: zui_abi.PointF,
        env_rev: u64,
    ) {
        self.frame = DragReferenceFrame {
            active: true,
            container_rect: container_rect,
            content_rect: content_rect,
            transform: transform,
            start_pointer: pointer_pos,
            start_ratio: self.config.ratio,
            captured_env_rev: env_rev,
        };
    }

    // Update drag against captured PointerDown reference frame using `zui_style.compute_split_panes`.
    // v0.6.2 §6.4 Invariant: If viewport `env_rev` changes mid-drag, EXPLICITLY cancels drag
    // (never silently computes against stale geometry!).
    pub fn update_drag(
        self~,
        pointer_pos: zui_abi.PointF,
        current_env_rev: u64,
    ) -> SplitterDragOutcome {
        let zero_panes = zui_style.SplitPanes {
            first_extent: 0.0,
            divider_extent: self.config.divider_thickness,
            second_extent: 0.0,
            effective_ratio: self.config.ratio,
        };
        if !self.frame.active {
            return SplitterDragOutcome {
                status: SplitterDragStatus.NotDragging,
                panes: zero_panes,
                ratio: self.config.ratio,
                diag: CallSiteDiag.none(),
            };
        }
        if current_env_rev != self.frame.captured_env_rev {
            // Explicit cancel on mid-drag viewport environment revision change!
            self.frame.active = false;
            return SplitterDragOutcome {
                status: SplitterDragStatus.CancelledViewportChanged,
                panes: zero_panes,
                ratio: self.config.ratio,
                diag: CallSiteDiag.at(3u32, 1u32, 1u32, DiagReason.ViewportEnvRevChanged, 10u16),
            };
        }

        let is_horiz = self.config.axis match {
            zui_style.SplitAxis.Horizontal => { true }
            zui_style.SplitAxis.Vertical => { false }
        };
        // Account for transform scale along drag axis if non-unit.
        let axis_scale = if is_horiz {
            if zui_abi.f64_abs(self.frame.transform.m00) > 0.0001 { self.frame.transform.m00 } else { 1.0 }
        } else {
            if zui_abi.f64_abs(self.frame.transform.m11) > 0.0001 { self.frame.transform.m11 } else { 1.0 }
        };
        let raw_delta = if is_horiz {
            (pointer_pos.x - self.frame.start_pointer.x) / axis_scale
        } else {
            (pointer_pos.y - self.frame.start_pointer.y) / axis_scale
        };
        let total_extent = if is_horiz { self.frame.content_rect.w } else { self.frame.content_rect.h };

        var eval_cfg = self.config;
        eval_cfg.ratio = self.frame.start_ratio;
        eval_cfg.drag_delta = raw_delta;
        let panes = zui_style.compute_split_panes(total_extent, eval_cfg);
        self.config.ratio = panes.effective_ratio;

        return SplitterDragOutcome {
            status: SplitterDragStatus.Updated,
            panes: panes,
            ratio: panes.effective_ratio,
            diag: CallSiteDiag.none(),
        };
    }

    // Explicit viewport remap option (§6.4: "视口变更时显式重映射或取消").
    pub fn remap_drag_frame(
        self~,
        new_container_rect: zui_abi.RectF,
        new_content_rect: zui_abi.RectF,
        new_transform: zui_abi.Transform2D,
        pointer_pos: zui_abi.PointF,
        new_env_rev: u64,
    ) {
        self.frame = DragReferenceFrame {
            active: true,
            container_rect: new_container_rect,
            content_rect: new_content_rect,
            transform: new_transform,
            start_pointer: pointer_pos,
            start_ratio: self.config.ratio,
            captured_env_rev: new_env_rev,
        };
    }

    pub fn end_drag(self~) {
        self.frame.active = false;
    }

    pub fn build_ratio_batch(
        self^,
        root: zui_abi.RootId,
        base_rev: u64,
        next_rev: u64,
        handler_gen: u64,
    ) -> TsCommitBatch {
        var b = TsCommitBatch.new(root, base_rev, next_rev, handler_gen);
        b.push_op(BridgeOp.set_prop(self.node_id, PropId.SplitRatio, PropValue.f64_v(self.config.ratio), 3u32, 42u32, 1u32));
        return b;
    }
}
