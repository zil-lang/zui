// ZUI Developer Diagnostics Inspector & Public Backend Capability Matrix (`zui_devtools`):
// Optional zero-cost diagnostics package (v0.6.2 Goal §1, §3, §4):
// 1. Bounded ring-buffer Trace Recorder (`DiagRecorder`) with strict password/confidential redaction.
// 2. Pixel (reverse paint order) & ItemKey -> Declaration Inspector (`InspectIndex` / `InspectSnapshot`).
// 3. Machine-checkable Cross-Platform Backend Capability Matrix (`PlatformCapabilityRow`, `build_capability_matrix`).
//
// All public types and functions are exported from canonical `lib.zil` (ZIL-MOD-DEDUP).

import zui_abi;
import zui_core;
import zui_style;
import zui_2d;
import zui_gfx;
import zui_host;
import std.string as string;
import std.int as std_int;

pub fn package_version() -> u32 {
    return 602u32;
}

fn make_string(bytes: [u8]^) -> string.String {
    var out = string.empty();
    string.append(out~, bytes, 65536) match { .ok(_) => {} .err(_) => {} };
    return out;
}

fn clone_string(src: string.String^) -> string.String {
    return make_string(string.as_bytes(src));
}

fn append_u64_ascii(dst: string.String~, val: u64) {
    let dec = std_int.format_u64(val);
    var tmp: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < dec.len {
        tmp.push(dec.bytes[i]);
        i += 1;
    }
    string.append(dst, tmp.as_slice(), 65536) match { .ok(_) => {} .err(_) => {} };
}

fn append_i64_ascii(dst: string.String~, val: i64) {
    let dec = std_int.format_i64(val);
    var tmp: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < dec.len {
        tmp.push(dec.bytes[i]);
        i += 1;
    }
    string.append(dst, tmp.as_slice(), 65536) match { .ok(_) => {} .err(_) => {} };
}

// ============================================================================
// Part 1: Bounded Trace Recorder (`DiagRecorder`, v0.6.2 §5.6 & Goal §4)
// ============================================================================

pub enum TraceEventKind {
    InputPointer,
    InputKey,
    InputText,
    Invalidation,
    LayoutPass,
    ActionDispatch,
    FramePresent,
    LifecycleTransition,
}

pub fn trace_event_kind_tag(k: TraceEventKind) -> u32 {
    k match {
        TraceEventKind.InputPointer => { return 1u32; }
        TraceEventKind.InputKey => { return 2u32; }
        TraceEventKind.InputText => { return 3u32; }
        TraceEventKind.Invalidation => { return 4u32; }
        TraceEventKind.LayoutPass => { return 5u32; }
        TraceEventKind.ActionDispatch => { return 6u32; }
        TraceEventKind.FramePresent => { return 7u32; }
        TraceEventKind.LifecycleTransition => { return 8u32; }
    };
}

pub fn trace_event_kind_eq(a: TraceEventKind, b: TraceEventKind) -> bool {
    return trace_event_kind_tag(a) == trace_event_kind_tag(b);
}

pub enum SensitivityLevel {
    Public,
    Confidential,
    Password,
}

pub fn is_sensitive(level: SensitivityLevel, is_password_node: bool) -> bool {
    if is_password_node { return true; }
    level match {
        SensitivityLevel.Public => { return false; }
        SensitivityLevel.Confidential => { return true; }
        SensitivityLevel.Password => { return true; }
    };
}

// Strict Sensitive-Content Filter: password / confidential payloads are ALWAYS replaced
// with "[REDACTED]" before entering any diagnostic ring buffer.
pub fn redact_payload(payload: [u8]^, sensitivity: SensitivityLevel, is_password_node: bool) -> string.String {
    if is_sensitive(sensitivity, is_password_node) {
        return make_string("[REDACTED]");
    }
    return make_string(payload);
}

pub struct DiagEntry {
    pub seq: u64,
    pub timestamp_ns: u64,
    pub kind: TraceEventKind,
    pub root: zui_abi.RootId,
    pub node_id: u64,
    pub item_key: zui_abi.ItemKey,
    pub invalidation: zui_style.InvalidationScope,
    pub layout_depth: i32,
    pub batch_count: i64,
    pub culled_ops: i64,
    pub output_seq: zui_abi.OutputSeq,
    pub redacted: bool,
    pub summary: string.String,
}

fn clone_diag_entry(e: DiagEntry^) -> DiagEntry {
    return DiagEntry {
        seq: e.seq,
        timestamp_ns: e.timestamp_ns,
        kind: e.kind,
        root: e.root,
        node_id: e.node_id,
        item_key: e.item_key,
        invalidation: e.invalidation,
        layout_depth: e.layout_depth,
        batch_count: e.batch_count,
        culled_ops: e.culled_ops,
        output_seq: e.output_seq,
        redacted: e.redacted,
        summary: clone_string(e.summary^),
    };
}

pub struct DiagRecorder {
    pub enabled: bool,
    pub max_entries: i64,
    pub write_cursor: i64,
    pub total_recorded: u64,
    pub dropped_overwritten: u64,
    pub redacted_count: u64,
    pub next_seq: u64,
    pub ring: Vec<DiagEntry>,
}

impl DiagRecorder {
    pub fn new(max_entries: i64, enabled: bool) -> DiagRecorder {
        let cap = zui_abi.i64_max(1, max_entries);
        return DiagRecorder {
            enabled: enabled,
            max_entries: cap,
            write_cursor: 0,
            total_recorded: 0u64,
            dropped_overwritten: 0u64,
            redacted_count: 0u64,
            next_seq: 1u64,
            ring: Vec.new(),
        };
    }

    pub fn disabled() -> DiagRecorder {
        return DiagRecorder.new(64, false);
    }

    pub fn len(self^) -> i64 { return self.ring.len(); }

    pub fn clear(self~) {
        self.ring.clear();
        self.write_cursor = 0;
    }

    pub fn record(
        self~,
        timestamp_ns: u64,
        kind: TraceEventKind,
        root: zui_abi.RootId,
        node_id: u64,
        item_key: zui_abi.ItemKey,
        invalidation: zui_style.InvalidationScope,
        layout_depth: i32,
        batch_count: i64,
        culled_ops: i64,
        output_seq: zui_abi.OutputSeq,
        payload: [u8]^,
        sensitivity: SensitivityLevel,
        is_password_node: bool
    ) -> u64 {
        if !self.enabled {
            return 0u64;
        }
        let seq = self.next_seq;
        self.next_seq += 1u64;
        self.total_recorded += 1u64;

        let was_redacted = is_sensitive(sensitivity, is_password_node);
        if was_redacted {
            self.redacted_count += 1u64;
        }
        let filtered = redact_payload(payload, sensitivity, is_password_node);

        let entry = DiagEntry {
            seq: seq,
            timestamp_ns: timestamp_ns,
            kind: kind,
            root: root,
            node_id: node_id,
            item_key: item_key,
            invalidation: invalidation,
            layout_depth: layout_depth,
            batch_count: batch_count,
            culled_ops: culled_ops,
            output_seq: output_seq,
            redacted: was_redacted,
            summary: filtered,
        };

        if self.ring.len() < self.max_entries {
            self.ring.push(entry);
            self.write_cursor = self.ring.len() % self.max_entries;
        } else {
            let slot = self.write_cursor % self.max_entries;
            self.ring.as_mut_slice()[slot] = entry;
            self.write_cursor = (slot + 1) % self.max_entries;
            self.dropped_overwritten += 1u64;
        }
        return seq;
    }

    pub fn record_input(
        self~,
        timestamp_ns: u64,
        root: zui_abi.RootId,
        kind: TraceEventKind,
        node_id: u64,
        payload: [u8]^,
        sensitivity: SensitivityLevel,
        is_password_node: bool
    ) -> u64 {
        return self.record(
            timestamp_ns,
            kind,
            root,
            node_id,
            zui_abi.ItemKey.invalid(),
            zui_style.InvalidationScope.None,
            0,
            0,
            0,
            zui_abi.OutputSeq { seq: 0u64 },
            payload,
            sensitivity,
            is_password_node
        );
    }

    // Automatically enforces password redaction from live zui_host.TextSession (§5.6).
    pub fn record_text_session_edit(
        self~,
        timestamp_ns: u64,
        session: zui_host.TextSession^,
        payload: [u8]^
    ) -> u64 {
        let sens = if session.is_password { SensitivityLevel.Password } else { SensitivityLevel.Public };
        return self.record(
            timestamp_ns,
            TraceEventKind.InputText,
            session.session.root,
            u64(session.binding.node_slot),
            zui_abi.ItemKey.invalid(),
            zui_style.InvalidationScope.Layout,
            1,
            0,
            0,
            zui_abi.OutputSeq { seq: 0u64 },
            payload,
            sens,
            session.is_password
        );
    }

    pub fn record_invalidation(
        self~,
        timestamp_ns: u64,
        root: zui_abi.RootId,
        node_id: u64,
        item_key: zui_abi.ItemKey,
        scope: zui_style.InvalidationScope,
        layout_depth: i32,
        reason: [u8]^
    ) -> u64 {
        return self.record(
            timestamp_ns,
            TraceEventKind.Invalidation,
            root,
            node_id,
            item_key,
            scope,
            layout_depth,
            0,
            0,
            zui_abi.OutputSeq { seq: 0u64 },
            reason,
            SensitivityLevel.Public,
            false
        );
    }

    pub fn record_action(
        self~,
        timestamp_ns: u64,
        root: zui_abi.RootId,
        node_id: u64,
        item_key: zui_abi.ItemKey,
        action_name: [u8]^,
        sensitivity: SensitivityLevel
    ) -> u64 {
        return self.record(
            timestamp_ns,
            TraceEventKind.ActionDispatch,
            root,
            node_id,
            item_key,
            zui_style.InvalidationScope.None,
            0,
            0,
            0,
            zui_abi.OutputSeq { seq: 0u64 },
            action_name,
            sensitivity,
            false
        );
    }

    pub fn record_prepared_frame(
        self~,
        timestamp_ns: u64,
        frame: zui_gfx.PreparedFrame^
    ) -> u64 {
        return self.record(
            timestamp_ns,
            TraceEventKind.FramePresent,
            frame.root,
            0u64,
            zui_abi.ItemKey.invalid(),
            zui_style.InvalidationScope.PaintOnly,
            0,
            frame.batches.len(),
            frame.culled_ops,
            frame.output_seq,
            "PreparedFrame",
            SensitivityLevel.Public,
            false
        );
    }

    // Return retained entries in chronological order (oldest -> newest).
    pub fn oldest_to_newest(self^) -> Vec<DiagEntry> {
        var out: Vec<DiagEntry> = Vec.new();
        let n = self.ring.len();
        if n == 0 { return out; }
        let rs = self.ring.as_slice();
        let start = if n < self.max_entries { 0 } else { self.write_cursor % self.max_entries };
        var i: i64 = 0;
        while i < n {
            let idx = (start + i) % n;
            out.push(clone_diag_entry(rs[idx]^));
            i += 1;
        }
        return out;
    }

    pub fn latest(self^) -> Option<DiagEntry> {
        let n = self.ring.len();
        if n == 0 { return Option.<DiagEntry>.None(); }
        let idx = if self.write_cursor == 0 { n - 1 } else { self.write_cursor - 1 };
        return Option.<DiagEntry>.Some(clone_diag_entry(self.ring.as_slice()[idx]^));
    }
}

// ============================================================================
// Part 2: Pixel & ItemKey -> Declaration Inspector (`InspectIndex`, Goal §4)
// ============================================================================

pub struct InspectNodeRecord {
    pub node_id: u64,
    pub item_key: zui_abi.ItemKey,
    pub bounds: zui_abi.RectF,
    pub source_file_id: u32,
    pub source_line: u32,
    pub matched_recipe: string.String,
    pub dep_count: i32,
    pub invalidation: zui_style.InvalidationScope,
    pub layout_propagated: bool,
    pub paint_order: i64,
    pub visible_output_seq: zui_abi.OutputSeq,
    pub batch_index: i64,
    pub last_action: string.String,
    pub hidden: bool,
}

pub struct InspectSnapshot {
    pub node_id: u64,
    pub item_key: zui_abi.ItemKey,
    pub bounds: zui_abi.RectF,
    pub source_file_id: u32,
    pub source_line: u32,
    pub matched_recipe: string.String,
    pub dep_count: i32,
    pub invalidation: zui_style.InvalidationScope,
    pub layout_propagated: bool,
    pub paint_order: i64,
    pub visible_output_seq: zui_abi.OutputSeq,
    pub batch_index: i64,
    pub last_action: string.String,
    pub explanation: string.String,
}

fn invalidation_label(scope: zui_style.InvalidationScope) -> [u8]^ {
    scope match {
        zui_style.InvalidationScope.None => { return "none"; }
        zui_style.InvalidationScope.PaintOnly => { return "paint-only"; }
        zui_style.InvalidationScope.Layout => { return "layout"; }
        zui_style.InvalidationScope.Full => { return "full"; }
    };
}

fn build_inspect_snapshot(rec: InspectNodeRecord^) -> InspectSnapshot {
    var exp = string.empty();
    string.append(exp~, "recipe=", 65536) match { .ok(_) => {} .err(_) => {} };
    string.append(exp~, string.as_bytes(rec.matched_recipe^), 65536) match { .ok(_) => {} .err(_) => {} };
    string.append(exp~, " invalidation=", 65536) match { .ok(_) => {} .err(_) => {} };
    string.append(exp~, invalidation_label(rec.invalidation), 65536) match { .ok(_) => {} .err(_) => {} };
    string.append(exp~, " layout_propagated=", 65536) match { .ok(_) => {} .err(_) => {} };
    if rec.layout_propagated {
        string.append(exp~, "true", 65536) match { .ok(_) => {} .err(_) => {} };
    } else {
        string.append(exp~, "false", 65536) match { .ok(_) => {} .err(_) => {} };
    }
    string.append(exp~, " deps=", 65536) match { .ok(_) => {} .err(_) => {} };
    append_i64_ascii(exp~, i64(rec.dep_count));
    string.append(exp~, " batch=", 65536) match { .ok(_) => {} .err(_) => {} };
    append_i64_ascii(exp~, rec.batch_index);
    string.append(exp~, " out_seq=", 65536) match { .ok(_) => {} .err(_) => {} };
    append_u64_ascii(exp~, rec.visible_output_seq.seq);

    return InspectSnapshot {
        node_id: rec.node_id,
        item_key: rec.item_key,
        bounds: rec.bounds,
        source_file_id: rec.source_file_id,
        source_line: rec.source_line,
        matched_recipe: clone_string(rec.matched_recipe^),
        dep_count: rec.dep_count,
        invalidation: rec.invalidation,
        layout_propagated: rec.layout_propagated,
        paint_order: rec.paint_order,
        visible_output_seq: rec.visible_output_seq,
        batch_index: rec.batch_index,
        last_action: clone_string(rec.last_action^),
        explanation: exp,
    };
}

pub struct InspectIndex {
    pub root: zui_abi.RootId,
    pub current_output_seq: zui_abi.OutputSeq,
    pub records: Vec<InspectNodeRecord>,
}

impl InspectIndex {
    pub fn new(root: zui_abi.RootId, output_seq: zui_abi.OutputSeq) -> InspectIndex {
        return InspectIndex {
            root: root,
            current_output_seq: output_seq,
            records: Vec.new(),
        };
    }

    pub fn clear(self~) {
        self.records.clear();
    }

    pub fn len(self^) -> i64 { return self.records.len(); }

    pub fn register_node(
        self~,
        node_id: u64,
        item_key: zui_abi.ItemKey,
        bounds: zui_abi.RectF,
        source_file_id: u32,
        source_line: u32,
        matched_recipe: [u8]^,
        dep_count: i32,
        invalidation: zui_style.InvalidationScope,
        layout_propagated: bool,
        visible_output_seq: zui_abi.OutputSeq,
        batch_index: i64,
        last_action: [u8]^,
        hidden: bool
    ) {
        let order = self.records.len();
        self.records.push(InspectNodeRecord {
            node_id: node_id,
            item_key: item_key,
            bounds: bounds,
            source_file_id: source_file_id,
            source_line: source_line,
            matched_recipe: make_string(matched_recipe),
            dep_count: dep_count,
            invalidation: invalidation,
            layout_propagated: layout_propagated,
            paint_order: order,
            visible_output_seq: visible_output_seq,
            batch_index: batch_index,
            last_action: make_string(last_action),
            hidden: hidden,
        });
    }

    // Reverse paint order hit-pick: topmost visible painted node covering (x, y) wins!
    pub fn pick_by_pixel(self^, x: f64, y: f64) -> Option<InspectSnapshot> {
        let pt = zui_abi.PointF.new(x, y);
        let rs = self.records.as_slice();
        var i = rs.len() - 1;
        while i >= 0 {
            let rec = rs[i]^;
            if !rec.hidden && rec.bounds.contains(pt) {
                return Option.<InspectSnapshot>.Some(build_inspect_snapshot(rec));
            }
            i -= 1;
        }
        return Option.<InspectSnapshot>.None();
    }

    // Business key lookup -> declaration site, matched recipe, invalidation & batch index.
    pub fn find_by_item_key(self^, key: zui_abi.ItemKey) -> Option<InspectSnapshot> {
        if !key.is_valid() {
            return Option.<InspectSnapshot>.None();
        }
        let rs = self.records.as_slice();
        var i: i64 = 0;
        while i < rs.len() {
            let rec = rs[i]^;
            if rec.item_key.eq(key) {
                return Option.<InspectSnapshot>.Some(build_inspect_snapshot(rec));
            }
            i += 1;
        }
        return Option.<InspectSnapshot>.None();
    }

    pub fn find_by_node_id(self^, node_id: u64) -> Option<InspectSnapshot> {
        let rs = self.records.as_slice();
        var i: i64 = 0;
        while i < rs.len() {
            let rec = rs[i]^;
            if rec.node_id == node_id {
                return Option.<InspectSnapshot>.Some(build_inspect_snapshot(rec));
            }
            i += 1;
        }
        return Option.<InspectSnapshot>.None();
    }

    pub fn count_layout_propagated(self^) -> i64 {
        let rs = self.records.as_slice();
        var count: i64 = 0;
        var i: i64 = 0;
        while i < rs.len() {
            if rs[i].layout_propagated {
                count += 1;
            }
            i += 1;
        }
        return count;
    }
}

// ============================================================================
// Part 3: Cross-Platform Backend Capability Matrix (v0.6.2 Goal §1 & §3)
// ============================================================================

pub enum TargetPlatform {
    LinuxHeadless,
    LinuxWaylandVulkan,
    WindowsWin32D3D12,
    AppleMacOsMetal,
    AppleIosMetal,
    AndroidVulkan,
    WebCanvasWebGpu,
    GameHudBorrowedPass,
}

pub fn target_platform_tag(p: TargetPlatform) -> u32 {
    p match {
        TargetPlatform.LinuxHeadless => { return 1u32; }
        TargetPlatform.LinuxWaylandVulkan => { return 2u32; }
        TargetPlatform.WindowsWin32D3D12 => { return 3u32; }
        TargetPlatform.AppleMacOsMetal => { return 4u32; }
        TargetPlatform.AppleIosMetal => { return 5u32; }
        TargetPlatform.AndroidVulkan => { return 6u32; }
        TargetPlatform.WebCanvasWebGpu => { return 7u32; }
        TargetPlatform.GameHudBorrowedPass => { return 8u32; }
    };
}

pub fn target_platform_eq(a: TargetPlatform, b: TargetPlatform) -> bool {
    return target_platform_tag(a) == target_platform_tag(b);
}

pub enum VerificationStatus {
    NativeVerified,
    ContractOnly,
}

pub fn verification_status_eq(a: VerificationStatus, b: VerificationStatus) -> bool {
    let ta: u32 = a match { VerificationStatus.NativeVerified => { 1u32 } VerificationStatus.ContractOnly => { 2u32 } };
    let tb: u32 = b match { VerificationStatus.NativeVerified => { 1u32 } VerificationStatus.ContractOnly => { 2u32 } };
    return ta == tb;
}

pub enum FeatureSupport {
    Supported,
    FallbackSoftware,
    ContractOnly,
    Unsupported,
}

pub fn feature_support_tag(s: FeatureSupport) -> u32 {
    s match {
        FeatureSupport.Supported => { return 1u32; }
        FeatureSupport.FallbackSoftware => { return 2u32; }
        FeatureSupport.ContractOnly => { return 3u32; }
        FeatureSupport.Unsupported => { return 4u32; }
    };
}

pub fn feature_support_eq(a: FeatureSupport, b: FeatureSupport) -> bool {
    return feature_support_tag(a) == feature_support_tag(b);
}

pub enum SurfaceCategory {
    DesktopNative,
    MobileNative,
    BrowserWeb,
    EngineEmbedded,
    HeadlessConsumer,
}

pub fn surface_category_eq(a: SurfaceCategory, b: SurfaceCategory) -> bool {
    let ta: u32 = a match {
        SurfaceCategory.DesktopNative => { 1u32 }
        SurfaceCategory.MobileNative => { 2u32 }
        SurfaceCategory.BrowserWeb => { 3u32 }
        SurfaceCategory.EngineEmbedded => { 4u32 }
        SurfaceCategory.HeadlessConsumer => { 5u32 }
    };
    let tb: u32 = b match {
        SurfaceCategory.DesktopNative => { 1u32 }
        SurfaceCategory.MobileNative => { 2u32 }
        SurfaceCategory.BrowserWeb => { 3u32 }
        SurfaceCategory.EngineEmbedded => { 4u32 }
        SurfaceCategory.HeadlessConsumer => { 5u32 }
    };
    return ta == tb;
}

pub struct PlatformCapabilityRow {
    pub platform: TargetPlatform,
    pub name: string.String,
    pub category: SurfaceCategory,
    pub verification: VerificationStatus,
    pub caps: zui_abi.HostCapabilities,
    pub gpu_backend: string.String,
    pub ime_support: FeatureSupport,
    pub a11y_support: FeatureSupport,
    pub same_source_ts: FeatureSupport,
    pub unsupported_notes: string.String,
}

impl PlatformCapabilityRow {
    // Goal §1 honesty check: NEVER claim "Supported" when IME/A11y is missing or only contract-verified!
    pub fn claims_supported_honestly(self^) -> bool {
        if !self.caps.has_ime && !feature_support_eq(self.ime_support, FeatureSupport.Unsupported) {
            return false;
        }
        if !self.caps.has_a11y && !feature_support_eq(self.a11y_support, FeatureSupport.Unsupported) {
            return false;
        }
        if self.caps.has_ime && feature_support_eq(self.ime_support, FeatureSupport.Unsupported) {
            return false;
        }
        if self.caps.has_a11y && feature_support_eq(self.a11y_support, FeatureSupport.Unsupported) {
            return false;
        }
        // ContractOnly targets MUST NOT claim NativeVerified IME/A11y as `Supported`.
        if verification_status_eq(self.verification, VerificationStatus.ContractOnly) {
            if feature_support_eq(self.ime_support, FeatureSupport.Supported) {
                return false;
            }
            if feature_support_eq(self.a11y_support, FeatureSupport.Supported) {
                return false;
            }
        }
        return true;
    }
}

fn mobile_caps(has_system_fonts: bool) -> zui_abi.HostCapabilities {
    return zui_abi.HostCapabilities {
        has_window: true,
        has_clipboard_async: true,
        has_file_pick_async: true,
        has_dnd_async: true,
        has_ime: true,
        has_a11y: true,
        has_system_fonts: has_system_fonts,
        popup_mode: zui_abi.PopupMode.InSurfaceOverlay,
        pass_authority: zui_abi.PassAuthority.FullFrameGraph,
        can_hover_mouse: false,
        supports_touch: true,
        supports_gpu: true,
    };
}

fn web_canvas_caps() -> zui_abi.HostCapabilities {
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

fn macos_caps() -> zui_abi.HostCapabilities {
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

pub fn build_capability_matrix() -> Vec<PlatformCapabilityRow> {
    var rows: Vec<PlatformCapabilityRow> = Vec.new();

    // 1. LinuxHeadless (NativeVerified on Linux host)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.LinuxHeadless,
        name: make_string("LinuxHeadless"),
        category: SurfaceCategory.HeadlessConsumer,
        verification: VerificationStatus.NativeVerified,
        caps: zui_abi.HostCapabilities.headless(),
        gpu_backend: make_string("Software (zui_2d linear-light)"),
        ime_support: FeatureSupport.Unsupported,
        a11y_support: FeatureSupport.Supported,
        same_source_ts: FeatureSupport.Unsupported,
        unsupported_notes: make_string("No OS window, clipboard, file-pick, DnD, IME, or GPU; headless software + SemanticsTree verified."),
    });

    // 2. LinuxWaylandVulkan (NativeVerified on Linux host)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.LinuxWaylandVulkan,
        name: make_string("LinuxWaylandVulkan"),
        category: SurfaceCategory.DesktopNative,
        verification: VerificationStatus.NativeVerified,
        caps: zui_abi.HostCapabilities.desktop_wayland(),
        gpu_backend: make_string("Vulkan 1.3 + wl_shm ARGB8888"),
        ime_support: FeatureSupport.Supported,
        a11y_support: FeatureSupport.Supported,
        same_source_ts: FeatureSupport.ContractOnly,
        unsupported_notes: make_string("No global screen coords (GM #1 xdg_positioner); falls back to headless when WAYLAND_DISPLAY unset."),
    });

    // 3. WindowsWin32D3D12 (ContractOnly on Linux CI; native verification on Windows x64)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.WindowsWin32D3D12,
        name: make_string("WindowsWin32D3D12"),
        category: SurfaceCategory.DesktopNative,
        verification: VerificationStatus.ContractOnly,
        caps: zui_abi.HostCapabilities.desktop_win32(),
        gpu_backend: make_string("D3D12 + Win32 GDI DIB"),
        ime_support: FeatureSupport.ContractOnly,
        a11y_support: FeatureSupport.ContractOnly,
        same_source_ts: FeatureSupport.ContractOnly,
        unsupported_notes: make_string("Win32 HWND/TSF/UIA/D3D12 contracts verified; live OS execution requires Windows x64 runner."),
    });

    // 4. AppleMacOsMetal (ContractOnly)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.AppleMacOsMetal,
        name: make_string("AppleMacOsMetal"),
        category: SurfaceCategory.DesktopNative,
        verification: VerificationStatus.ContractOnly,
        caps: macos_caps(),
        gpu_backend: make_string("Metal"),
        ime_support: FeatureSupport.ContractOnly,
        a11y_support: FeatureSupport.ContractOnly,
        same_source_ts: FeatureSupport.Unsupported,
        unsupported_notes: make_string("Contract-aligned (AppKit/NSTextInputClient/NSAccessibility/Metal); requires macOS host for native verification."),
    });

    // 5. AppleIosMetal (ContractOnly)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.AppleIosMetal,
        name: make_string("AppleIosMetal"),
        category: SurfaceCategory.MobileNative,
        verification: VerificationStatus.ContractOnly,
        caps: mobile_caps(true),
        gpu_backend: make_string("Metal (Tile TBDR)"),
        ime_support: FeatureSupport.ContractOnly,
        a11y_support: FeatureSupport.ContractOnly,
        same_source_ts: FeatureSupport.Unsupported,
        unsupported_notes: make_string("Single-surface InSurfaceOverlay + safe insets; no hover mouse; requires iOS device verification."),
    });

    // 6. AndroidVulkan (ContractOnly)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.AndroidVulkan,
        name: make_string("AndroidVulkan"),
        category: SurfaceCategory.MobileNative,
        verification: VerificationStatus.ContractOnly,
        caps: mobile_caps(true),
        gpu_backend: make_string("Vulkan (Tile TBDR transient MSAA/stencil)"),
        ime_support: FeatureSupport.ContractOnly,
        a11y_support: FeatureSupport.ContractOnly,
        same_source_ts: FeatureSupport.Unsupported,
        unsupported_notes: make_string("Single-surface InSurfaceOverlay + 2.625x fractional DPI; no hover mouse; requires Android device verification."),
    });

    // 7. WebCanvasWebGpu (ContractOnly)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.WebCanvasWebGpu,
        name: make_string("WebCanvasWebGpu"),
        category: SurfaceCategory.BrowserWeb,
        verification: VerificationStatus.ContractOnly,
        caps: web_canvas_caps(),
        gpu_backend: make_string("WebGPU (DiscardPrevious -> Clear)"),
        ime_support: FeatureSupport.ContractOnly,
        a11y_support: FeatureSupport.ContractOnly,
        same_source_ts: FeatureSupport.ContractOnly,
        unsupported_notes: make_string("No system font enumeration; WebGPU DiscardPrevious lowered to Clear; requires browser/Wasm Tier-2 runtime."),
    });

    // 8. GameHudBorrowedPass (NativeVerified)
    rows.push(PlatformCapabilityRow {
        platform: TargetPlatform.GameHudBorrowedPass,
        name: make_string("GameHudBorrowedPass"),
        category: SurfaceCategory.EngineEmbedded,
        verification: VerificationStatus.NativeVerified,
        caps: zui_abi.HostCapabilities.game_hud_borrowed(),
        gpu_backend: make_string("Host Borrowed Pass (Vulkan/D3D12/Metal)"),
        ime_support: FeatureSupport.Unsupported,
        a11y_support: FeatureSupport.Supported,
        same_source_ts: FeatureSupport.Unsupported,
        unsupported_notes: make_string("BorrowedPass cannot begin/clear/upload; no OS window, clipboard, file-pick, DnD, or IME."),
    });

    return rows;
}

pub fn find_capability_row(matrix: [PlatformCapabilityRow]^, target: TargetPlatform) -> i64 {
    var i: i64 = 0;
    while i < matrix.len() {
        if target_platform_eq(matrix[i].platform, target) {
            return i;
        }
        i += 1;
    }
    return -1;
}

// Machine-checkable matrix validator returning 0 on pass or a specific non-zero failure code.
pub fn validate_capability_matrix(matrix: [PlatformCapabilityRow]^) -> i32 {
    if matrix.len() != 8 { return 1; }

    var i: i64 = 0;
    while i < matrix.len() {
        let row = matrix[i]^;
        if !row.claims_supported_honestly() { return 2; }

        // Every DesktopNative host MUST advertise HostPositionedSubsurface (GM #1) + async clipboard (GM #2).
        if surface_category_eq(row.category, SurfaceCategory.DesktopNative) {
            let is_sub = row.caps.popup_mode match {
                zui_abi.PopupMode.HostPositionedSubsurface => { true }
                _ => { false }
            };
            if !is_sub { return 3; }
            if !row.caps.has_clipboard_async { return 4; }
        }

        // GameHudBorrowedPass MUST advertise BorrowedPass + InSurfaceOverlay + no IME.
        if target_platform_eq(row.platform, TargetPlatform.GameHudBorrowedPass) {
            let is_borrowed = row.caps.pass_authority match {
                zui_abi.PassAuthority.BorrowedPass => { true }
                _ => { false }
            };
            let is_overlay = row.caps.popup_mode match {
                zui_abi.PopupMode.InSurfaceOverlay => { true }
                _ => { false }
            };
            if !is_borrowed { return 5; }
            if !is_overlay { return 6; }
            if row.caps.has_ime { return 7; }
        }
        i += 1;
    }
    return 0;
}
