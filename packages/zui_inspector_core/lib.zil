// ZUI Shared Cross-Platform Replay Inspector Core (`zui_inspector_core`, v0.6.2).
//
// Single-writer platform-agnostic application core shared identically by:
//   - `apps/replay_inspector` (Linux X11 live window + headless CLI + Vulkan + AT-SPI)
//   - `apps/inspector_win32` (Win32 DPI/DIB + TSF + UIA + D3D12)
//
// Architectural guarantees enforced directly in the runtime path:
//   - UI-1: Strict `.zrec` v1 decoding (line/field errors on malformed rows), symmetric
//           bilateral diff/filter entries with real present-side ItemKeys, dual-source
//           stale query rejection, and selection strictly obeying visible filtered results.
//   - UI-2: Key-stable virtual list instance reconciliation (`reconcile_virtual_list_slots`),
//           `ItemKey`-tracked `FocusManager` (scroll never steals focus to a neighbor),
//           non-overscan screen bounds (`screen_start..screen_end`), and full last-row visibility.
//   - UI-3: Real `zui_core.ReactiveGraph` `Sig` -> `Calc` property subscriptions (zero
//           write-only signals), partial single-node paragraph relayout (theme button label
//           updates with zero full layout), independent live semantics sync on focus change,
//           coalesced layout (layout runs at render/hit-test boundary, never per keystroke),
//           and real `env_rev` propagation into `RenderPlan` / `FrameTicket`.

import std.env;
import std.fs;
import std.string;
import std.task;
import std.time;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_data;
import zui_controls;
import zui_timeline;
import zui_devtools;

// ============================================================================
// 1. Canonical Action IDs (Identical across Linux, Win32, Mouse, Keyboard, Touch, A11y)
// ============================================================================

pub fn act_search_submit() -> u32 { return 1001u32; }
pub fn act_toggle_filter_bar() -> u32 { return 1002u32; }
pub fn act_toggle_only_diff() -> u32 { return 1003u32; }
pub fn act_toggle_only_failed() -> u32 { return 1004u32; }
pub fn act_locate_first_diff() -> u32 { return 1005u32; }
pub fn act_copy_location() -> u32 { return 1006u32; }
pub fn act_toggle_theme() -> u32 { return 1007u32; }
pub fn act_toggle_detail_popup() -> u32 { return 1008u32; }
pub fn act_select_event() -> u32 { return 1009u32; }
pub fn act_tab_overview() -> u32 { return 1010u32; }
pub fn act_tab_diff() -> u32 { return 1011u32; }
pub fn act_close_popup() -> u32 { return 1012u32; }
pub fn act_open_swap_b() -> u32 { return 1013u32; }
pub fn act_submit_swap_b() -> u32 { return 1014u32; }
pub fn act_cancel_swap_b() -> u32 { return 1015u32; }
pub fn act_focus_search() -> u32 { return 1016u32; }
pub fn act_toggle_recorded_flag() -> u32 { return 1017u32; }

pub fn tab_key_overview() -> u32 { return 1u32; }
pub fn tab_key_diff() -> u32 { return 2u32; }

// ============================================================================
// 2. Real Reactive `Calc` Subscribers (`zui_core.ReactiveGraph` v0.6.2 §2.2)
// ============================================================================

fn calc_theme_id_fn(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let s_dark = g.calc_input_sig(me, 0)!;
    let is_dark = g.track_sig_bool(me, s_dark)!;
    return zui_core.SigVal.I64(if is_dark { 1 } else { 2 });
}

// Reactive dirty-trigger Calc subscribing to `(sig_selected_step, sig_active_tab, sig_source_rev)`.
// Never used as a lossy identity key: exact collision-free equality is checked via `DetailContentIdentity`.
fn calc_detail_trigger_fn(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let s_step = g.calc_input_sig(me, 0)!;
    let s_tab = g.calc_input_sig(me, 1)!;
    let s_src = g.calc_input_sig(me, 2)!;
    let _step = g.track_sig_i64(me, s_step)!;
    let _tab = g.track_sig_i64(me, s_tab)!;
    let src = g.track_sig_i64(me, s_src)!;
    return zui_core.SigVal.I64(src);
}

// Exact, zero-collision dependency identity for the right-hand detail panel (P0-2).
// Compares every content input field explicitly instead of packing integers that could collide
// on large recordings (e.g., delta_src=+1, delta_step=-131072). Layout/width invalidation is tracked separately.
pub struct DetailContentIdentity {
    pub valid: bool,
    pub source_a_gen: u64,
    pub source_b_gen: u64,
    pub source_rev: i64,
    pub selected_step: i64,
    pub selected_instance: zui_abi.InstanceKey,
    pub active_tab: u32,
    pub mode_tag: u8,
    pub total_diff_steps: i64,
    pub first_diff_step: i64,
    pub has_error: bool,
}

impl DetailContentIdentity {
    pub fn empty() -> DetailContentIdentity {
        return DetailContentIdentity {
            valid: false,
            source_a_gen: 0u64,
            source_b_gen: 0u64,
            source_rev: 0,
            selected_step: -2,
            selected_instance: zui_abi.InstanceKey.invalid(),
            active_tab: 0u32,
            mode_tag: 0u8,
            total_diff_steps: -1,
            first_diff_step: -2,
            has_error: false,
        };
    }

    pub fn eq(self^, other: DetailContentIdentity) -> bool {
        return self.valid == other.valid
            && self.source_a_gen == other.source_a_gen
            && self.source_b_gen == other.source_b_gen
            && self.source_rev == other.source_rev
            && self.selected_step == other.selected_step
            && self.selected_instance.eq(other.selected_instance)
            && self.active_tab == other.active_tab
            && self.mode_tag == other.mode_tag
            && self.total_diff_steps == other.total_diff_steps
            && self.first_diff_step == other.first_diff_step
            && self.has_error == other.has_error;
    }
}

// ============================================================================
// 3. Compare Mode, Trusted Load Outcome, Preferences, and Render Bundle
// ============================================================================

pub enum CompareMode {
    BuiltinDemo,
    DualCompare,
    SingleFile,
}

impl CompareMode {
    pub fn is_single_file(self^) -> bool {
        return self.* match {
            CompareMode.SingleFile => true,
            _ => false,
        };
    }

    pub fn is_dual(self^) -> bool {
        return self.* match {
            CompareMode.DualCompare => true,
            CompareMode.BuiltinDemo => true,
            CompareMode.SingleFile => false,
        };
    }

    pub fn tag(self^) -> u8 {
        return self.* match {
            CompareMode.BuiltinDemo => 1u8,
            CompareMode.DualCompare => 2u8,
            CompareMode.SingleFile => 3u8,
        };
    }
}

pub struct LoadOutcome {
    pub ok: bool,
    pub error_code: i32,
    pub status_a: zui_data.LoadRecordingStatus,
    pub status_b: zui_data.LoadRecordingStatus,
    pub error_line: i64,
    pub error_field: i64,
    pub preserved_previous: bool,
    pub message: string.String,
}

pub struct InspectorPrefs {
    pub split_ratio: f64,
    pub dark_theme: bool,
    pub only_diff: bool,
    pub only_recorded_flag: bool,
    pub only_failed: bool,
    pub filter_panel_open: bool,
    pub active_tab: u32,
}

impl InspectorPrefs {
    pub fn defaults() -> InspectorPrefs {
        return InspectorPrefs {
            split_ratio: 0.46,
            dark_theme: true,
            only_diff: false,
            only_recorded_flag: false,
            only_failed: false,
            filter_panel_open: true,
            active_tab: tab_key_overview(),
        };
    }
}

fn parse_pref_i64(s: [u8]^) -> (bool, i64) {
    if s.len() == 0 { return (false, 0); }
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        let ch = s[i];
        if ch < 48u8 || ch > 57u8 { return (false, 0); }
        acc = acc * 10 + i64(ch - 48u8);
        i += 1;
    }
    return (true, acc);
}

fn bytes_eq_ascii(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn encode_prefs_v1(p: InspectorPrefs) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let ratio_milli = i64(zui_abi.f64_round(zui_abi.f64_clamp(p.split_ratio, 0.30, 0.70) * 1000.0));
    push_bytes(out~, "ZUI_PREFS_V1\n");
    push_bytes(out~, "split_ratio_milli=");
    push_i64(out~, ratio_milli);
    push_bytes(out~, "\ndark_theme=");
    push_i64(out~, if p.dark_theme { 1 } else { 0 });
    push_bytes(out~, "\nonly_diff=");
    push_i64(out~, if p.only_diff { 1 } else { 0 });
    push_bytes(out~, "\nonly_recorded_flag=");
    push_i64(out~, if p.only_recorded_flag { 1 } else { 0 });
    push_bytes(out~, "\nonly_failed=");
    push_i64(out~, if p.only_failed { 1 } else { 0 });
    push_bytes(out~, "\nfilter_panel_open=");
    push_i64(out~, if p.filter_panel_open { 1 } else { 0 });
    push_bytes(out~, "\nactive_tab=");
    push_i64(out~, i64(p.active_tab));
    push_bytes(out~, "\n");
    return out;
}

pub enum PrefsLoadStatus {
    Loaded,
    MissingFile,
    IncompatibleVersion,
    UnrecognizedFormat,
    MalformedContent,
    ReadError,
}

impl PrefsLoadStatus {
    fn tag(self^) -> u32 {
        return self.* match {
            PrefsLoadStatus.Loaded => 1u32,
            PrefsLoadStatus.MissingFile => 2u32,
            PrefsLoadStatus.IncompatibleVersion => 3u32,
            PrefsLoadStatus.UnrecognizedFormat => 4u32,
            PrefsLoadStatus.MalformedContent => 5u32,
            PrefsLoadStatus.ReadError => 6u32,
        };
    }

    pub fn eq(self^, other: PrefsLoadStatus) -> bool {
        return self.tag() == other.tag();
    }
}

pub struct PrefsLoadResult {
    pub status: PrefsLoadStatus,
    pub prefs: InspectorPrefs,
    pub found_version: u32,
    pub message: string.String,
}

pub enum PrefsSaveStatus {
    Saved,
    RefusedOverwriteUnknown,
    RefusedIncompatibleVersion,
    RefusedDirectoryTarget,
    PathConflict,
    WriteTempFailed,
    RenameFailed,
    ExclusiveCreateUnavailable,
}

impl PrefsSaveStatus {
    fn tag(self^) -> u32 {
        return self.* match {
            PrefsSaveStatus.Saved => 1u32,
            PrefsSaveStatus.RefusedOverwriteUnknown => 2u32,
            PrefsSaveStatus.RefusedIncompatibleVersion => 3u32,
            PrefsSaveStatus.RefusedDirectoryTarget => 4u32,
            PrefsSaveStatus.PathConflict => 5u32,
            PrefsSaveStatus.WriteTempFailed => 6u32,
            PrefsSaveStatus.RenameFailed => 7u32,
            PrefsSaveStatus.ExclusiveCreateUnavailable => 8u32,
        };
    }

    pub fn eq(self^, other: PrefsSaveStatus) -> bool {
        return self.tag() == other.tag();
    }

    pub fn is_ok(self^) -> bool {
        return self.tag() == 1u32;
    }
}

pub struct PrefsSaveResult {
    pub status: PrefsSaveStatus,
    pub message: string.String,
}

impl PrefsSaveResult {
    pub fn is_ok(self^) -> bool {
        return self.status.is_ok();
    }
}

fn bytes_starts_with_ascii(s: [u8]^, prefix: [u8]^) -> bool {
    if s.len() < prefix.len() { return false; }
    var i: i64 = 0;
    while i < prefix.len() {
        if s[i] != prefix[i] { return false; }
        i += 1;
    }
    return true;
}

fn make_prefs_diag(prefix: [u8]^, path: [u8]^, suffix: [u8]^) -> string.String {
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, prefix);
    if path.len() > 0 {
        push_bytes(buf~, " [");
        push_bytes(buf~, path);
        push_bytes(buf~, "]");
    }
    if suffix.len() > 0 {
        push_bytes(buf~, suffix);
    }
    return zui_data.string_from_bytes_lossless(buf.as_slice());
}

pub fn decode_prefs_checked(data: [u8]^, path: [u8]^) -> PrefsLoadResult {
    if data.len() < 12 {
        return PrefsLoadResult {
            status: PrefsLoadStatus.UnrecognizedFormat,
            prefs: InspectorPrefs.defaults(),
            found_version: 0u32,
            message: make_prefs_diag("偏好文件格式无法识别（不是 ZUI_PREFS_V1）", path, "，原文件已保持不变"),
        };
    }
    var p = InspectorPrefs.defaults();
    var saw_header = false;
    var pos: i64 = 0;
    while pos < data.len() {
        var end = pos;
        while end < data.len() && data[end] != 10u8 && data[end] != 13u8 {
            end += 1;
        }
        if end > pos {
            let line = data[pos..end];
            if !saw_header {
                if bytes_eq_ascii(line, "ZUI_PREFS_V1") {
                    saw_header = true;
                } else if bytes_starts_with_ascii(line, "ZUI_PREFS_V") && line.len() > 11 {
                    let (ok_v, ver_n) = parse_pref_i64(line[11..line.len()]);
                    if ok_v && ver_n > 0 {
                        var mb: Vec<u8> = Vec.new();
                        push_bytes(mb~, "偏好文件版本不兼容 (ZUI_PREFS_V");
                        push_i64(mb~, ver_n);
                        push_bytes(mb~, "，当前仅支持 V1)");
                        if path.len() > 0 {
                            push_bytes(mb~, " [");
                            push_bytes(mb~, path);
                            push_bytes(mb~, "]");
                        }
                        push_bytes(mb~, "，拒绝覆盖并保持原文件不变");
                        return PrefsLoadResult {
                            status: PrefsLoadStatus.IncompatibleVersion,
                            prefs: InspectorPrefs.defaults(),
                            found_version: u32(ver_n),
                            message: zui_data.string_from_bytes_lossless(mb.as_slice()),
                        };
                    }
                    return PrefsLoadResult {
                        status: PrefsLoadStatus.UnrecognizedFormat,
                        prefs: InspectorPrefs.defaults(),
                        found_version: 0u32,
                        message: make_prefs_diag("偏好文件头格式无法识别（不是 ZUI_PREFS_V1）", path, "，拒绝覆盖并保持原文件不变"),
                    };
                } else {
                    return PrefsLoadResult {
                        status: PrefsLoadStatus.UnrecognizedFormat,
                        prefs: InspectorPrefs.defaults(),
                        found_version: 0u32,
                        message: make_prefs_diag("现有文件不是 ZUI_PREFS_V1 偏好文件", path, "，拒绝覆盖并保持原文件不变"),
                    };
                }
            } else {
                var eq_i: i64 = -1;
                var j: i64 = 0;
                while j < line.len() {
                    if line[j] == 61u8 {
                        eq_i = j;
                        break;
                    }
                    j += 1;
                }
                if eq_i <= 0 || eq_i + 1 >= line.len() {
                    return PrefsLoadResult {
                        status: PrefsLoadStatus.MalformedContent,
                        prefs: InspectorPrefs.defaults(),
                        found_version: 1u32,
                        message: make_prefs_diag("偏好文件内容损坏（缺少合法键值项）", path, "，拒绝覆盖并保持原文件不变"),
                    };
                }
                let k = line[0..eq_i];
                let v = line[(eq_i + 1)..line.len()];
                let (ok_n, num) = parse_pref_i64(v);
                if !ok_n {
                    return PrefsLoadResult {
                        status: PrefsLoadStatus.MalformedContent,
                        prefs: InspectorPrefs.defaults(),
                        found_version: 1u32,
                        message: make_prefs_diag("偏好文件字段值非法", path, "，拒绝覆盖并保持原文件不变"),
                    };
                }
                if bytes_eq_ascii(k, "split_ratio_milli") {
                    p.split_ratio = zui_abi.f64_clamp(f64(num) / 1000.0, 0.30, 0.70);
                } else if bytes_eq_ascii(k, "dark_theme") {
                    p.dark_theme = num != 0;
                } else if bytes_eq_ascii(k, "only_diff") {
                    p.only_diff = num != 0;
                } else if bytes_eq_ascii(k, "only_recorded_flag") {
                    p.only_recorded_flag = num != 0;
                } else if bytes_eq_ascii(k, "only_failed") {
                    p.only_failed = num != 0;
                } else if bytes_eq_ascii(k, "filter_panel_open") {
                    p.filter_panel_open = num != 0;
                } else if bytes_eq_ascii(k, "active_tab") {
                    p.active_tab = if num == i64(tab_key_diff()) { tab_key_diff() } else { tab_key_overview() };
                } else {
                    return PrefsLoadResult {
                        status: PrefsLoadStatus.MalformedContent,
                        prefs: InspectorPrefs.defaults(),
                        found_version: 1u32,
                        message: make_prefs_diag("偏好文件包含未知配置项", path, "，拒绝覆盖并保持原文件不变"),
                    };
                }
            }
        }
        pos = end + 1;
    }
    if !saw_header {
        return PrefsLoadResult {
            status: PrefsLoadStatus.UnrecognizedFormat,
            prefs: InspectorPrefs.defaults(),
            found_version: 0u32,
            message: make_prefs_diag("偏好文件为空或缺少 ZUI_PREFS_V1 文件头", path, "，拒绝覆盖并保持原文件不变"),
        };
    }
    return PrefsLoadResult {
        status: PrefsLoadStatus.Loaded,
        prefs: p,
        found_version: 1u32,
        message: string.empty(),
    };
}

pub fn decode_prefs_v1(data: [u8]^) -> Option<InspectorPrefs> {
    let r = decode_prefs_checked(data, "");
    if r.status.eq(PrefsLoadStatus.Loaded) {
        return Option.Some(r.prefs);
    }
    return Option.None();
}

pub fn load_prefs_file_checked(path: [u8]^) -> PrefsLoadResult {
    if !fs.exists(path) {
        return PrefsLoadResult {
            status: PrefsLoadStatus.MissingFile,
            prefs: InspectorPrefs.defaults(),
            found_version: 0u32,
            message: string.empty(),
        };
    }
    if fs.is_dir(path) {
        return PrefsLoadResult {
            status: PrefsLoadStatus.ReadError,
            prefs: InspectorPrefs.defaults(),
            found_version: 0u32,
            message: make_prefs_diag("偏好路径指向目录而非文件", path, "，拒绝读取或写入"),
        };
    }
    return fs.read_to_bytes(path) match {
        .ok(bytes) => decode_prefs_checked(bytes.as_slice(), path),
        .err(_) => PrefsLoadResult {
            status: PrefsLoadStatus.ReadError,
            prefs: InspectorPrefs.defaults(),
            found_version: 0u32,
            message: make_prefs_diag("无法读取现有偏好文件（请检查权限）", path, "，拒绝覆盖并保持原文件不变"),
        },
    };
}

// Atomic, overwrite-protected preference save (P0 · UI-1):
// 1. Initializes ONLY when target does not exist, OR updates ONLY when existing file is valid ZUI_PREFS_V1.
// 2. Refuses overwriting any unknown format (e.g. ZUI_REPLAY_V1), incompatible version (e.g. ZUI_PREFS_V2),
//    malformed file, unreadable file, or directory target — leaving original bytes 100% untouched!
// 3. Uses unified exclusive-create atomic file writer (no fixed `.zui_prefs_tmp` path!).
// ============================================================================
// Unified Exclusive-Create Atomic File Writer (Shared by Prefs & PPM Export)
// Never uses fixed `.zui_prefs_tmp`/`.zui_ppm_tmp` filenames; generates unique
// same-directory candidates, exclusively creates a fresh temp file via OS hook
// (e.g. POSIX O_CREAT|O_EXCL) or existence-checked fallback, never touches/moves
// pre-existing files, and cleans up ONLY the file this call exclusively created.
// ============================================================================

pub enum AtomicWriteStatus {
    Written,
    EmptyPath,
    TargetIsDirectory,
    ParentUnwritable,
    ExclusiveCollision,
    RenameFailed,
    ExclusiveCreateUnavailable,
}

impl AtomicWriteStatus {
    pub fn eq(self^, other: AtomicWriteStatus) -> bool {
        let a = self.* match {
            AtomicWriteStatus.Written => 0,
            AtomicWriteStatus.EmptyPath => 1,
            AtomicWriteStatus.TargetIsDirectory => 2,
            AtomicWriteStatus.ParentUnwritable => 3,
            AtomicWriteStatus.ExclusiveCollision => 4,
            AtomicWriteStatus.RenameFailed => 5,
            AtomicWriteStatus.ExclusiveCreateUnavailable => 6,
        };
        let b = other match {
            AtomicWriteStatus.Written => 0,
            AtomicWriteStatus.EmptyPath => 1,
            AtomicWriteStatus.TargetIsDirectory => 2,
            AtomicWriteStatus.ParentUnwritable => 3,
            AtomicWriteStatus.ExclusiveCollision => 4,
            AtomicWriteStatus.RenameFailed => 5,
            AtomicWriteStatus.ExclusiveCreateUnavailable => 6,
        };
        return a == b;
    }
}

pub struct AtomicWriteResult {
    pub status: AtomicWriteStatus,
    pub message: string.String,
}

impl AtomicWriteResult {
    pub fn is_ok(self^) -> bool {
        return self.status.eq(AtomicWriteStatus.Written);
    }
}

fn fnv1a_bytes(data: [u8]^) -> u64 {
    var h: u64 = 2166136261u64;
    var i: i64 = 0;
    while i < data.len() {
        h = ((h |^ u64(data[i])) % 4294967291u64) * 16777619u64 + 1315423911u64;
        i += 1;
    }
    return h;
}

fn push_hex_u64(dst: Vec<u8>~, v: u64) {
    let hex = "0123456789abcdef";
    var shift: u64 = 60u64;
    var step: i32 = 0;
    while step < 16 {
        let nib = i64((v >> shift) & 15u64);
        dst.push(hex[nib]);
        if shift >= 4u64 {
            shift -= 4u64;
        }
        step += 1;
    }
}

// Builds a unique same-directory temp candidate `<dir>.zui_atomic.<tag>.<base>.<hash16>.<attempt>`.
// Never collides with fixed `.zui_prefs_tmp`/`.zui_ppm_tmp` names; kept in the same directory
// so rename(2) stays atomic on the same filesystem.
pub fn build_exclusive_temp_candidate(
    target_path: [u8]^,
    tag: [u8]^,
    salt: u64,
    attempt: i64,
) -> Vec<u8> {
    var last_sep: i64 = -1;
    var i: i64 = 0;
    while i < target_path.len() {
        if target_path[i] == 47u8 || target_path[i] == 92u8 {
            last_sep = i;
        }
        i += 1;
    }
    var out: Vec<u8> = Vec.new();
    if last_sep >= 0 {
        var j: i64 = 0;
        while j <= last_sep {
            out.push(target_path[j]);
            j += 1;
        }
    }
    push_bytes(out~, ".zui_atomic.");
    push_bytes(out~, tag);
    push_bytes(out~, ".");
    var base_start = last_sep + 1;
    var base_end = target_path.len();
    // Clamp base component so temp filename never exceeds filesystem NAME_MAX (255 bytes).
    if base_end - base_start > 96 {
        base_end = base_start + 96;
    }
    var k = base_start;
    while k < base_end {
        let ch = target_path[k];
        if ch != 0u8 && ch != 47u8 && ch != 92u8 {
            out.push(ch);
        }
        k += 1;
    }
    push_bytes(out~, ".");
    let step_mix = u64((attempt + 1) % 1048576) * 2654435761u64;
    let mixed = salt |^ step_mix;
    push_hex_u64(out~, mixed);
    push_bytes(out~, ".");
    push_i64(out~, attempt);
    return out;
}

// Exclusive-create contract for OS hooks:
//   0 => brand-new file exclusively created (kernel O_CREAT|O_EXCL or Win32 CREATE_NEW) and all bytes written
//   1 => file/symlink already exists at path (untouched; caller MUST retry next candidate)
//   2 => unrecoverable I/O error (e.g. parent dir missing/unwritable; nothing left behind)
//   3 => OS atomic exclusive-create capability unavailable (fail closed; NEVER fall back to racy check-then-truncate!)
pub fn default_exclusive_create_file(_tmp_path: [u8]^, _data: [u8]^) -> i32 {
    return 3;
}

pub fn compute_exclusive_temp_salt(target_path: [u8]^, data: [u8]^, tag: [u8]^, nonce: u64) -> u64 {
    let tag_h = (fnv1a_bytes(tag) % 4294967291u64) * 2654435761u64;
    let len_h = u64(data.len() % 4294967291) * 40503u64;
    // Sample up to 256 payload bytes (head + tail) so identical-length payloads with distinct content diverge fast.
    let sample_n = if data.len() > 256 { 256 } else { data.len() };
    let head_h = fnv1a_bytes(data[0..sample_n]);
    let tail_h = if data.len() > 256 {
        fnv1a_bytes(data[(data.len() - 128)..data.len()])
    } else {
        0u64
    };
    let nonce_h = ((nonce % 4294967291u64) * 16777619u64) + 1315423911u64;
    return fnv1a_bytes(target_path) |^ tag_h |^ len_h |^ head_h |^ tail_h |^ nonce_h;
}

pub fn write_file_atomic_exclusive_with_nonce(
    target_path: [u8]^,
    data: [u8]^,
    tag: [u8]^,
    nonce: u64,
    create_excl_fn: fn([u8]^, [u8]^) -> i32,
) -> AtomicWriteResult {
    if target_path.len() == 0 {
        return AtomicWriteResult {
            status: AtomicWriteStatus.EmptyPath,
            message: zui_data.string_from_bytes_lossless("原子写入失败: 目标路径为空"),
        };
    }
    if fs.is_dir(target_path) {
        return AtomicWriteResult {
            status: AtomicWriteStatus.TargetIsDirectory,
            message: make_prefs_diag("原子写入失败: 目标路径是目录", target_path, ""),
        };
    }

    let base_salt = compute_exclusive_temp_salt(target_path, data, tag, nonce);
    var owned_tmp: Vec<u8> = Vec.new();
    var created = false;
    var attempt: i64 = 0;
    while attempt < 64 {
        let cand = build_exclusive_temp_candidate(target_path, tag, base_salt, attempt);
        let rc = create_excl_fn(cand.as_slice(), data);
        if rc == 0 {
            owned_tmp = cand;
            created = true;
            break;
        }
        if rc == 1 {
            // Candidate already exists: NEVER touch or unlink it; try another unique name!
            attempt += 1;
            continue;
        }
        if rc == 3 {
            return AtomicWriteResult {
                status: AtomicWriteStatus.ExclusiveCreateUnavailable,
                message: make_prefs_diag(
                    "原子写入拒绝: 当前未注入操作系统独占创建后端（POSIX O_CREAT|O_EXCL 或 Win32 CREATE_NEW），禁止退回非原子覆写，原文件未改动",
                    target_path,
                    "",
                ),
            };
        }
        return AtomicWriteResult {
            status: AtomicWriteStatus.ParentUnwritable,
            message: make_prefs_diag("原子写入失败: 无法在目标目录独占创建临时文件（请确认父目录存在且可写）", target_path, ""),
        };
    }

    if !created {
        return AtomicWriteResult {
            status: AtomicWriteStatus.ExclusiveCollision,
            message: make_prefs_diag("原子写入失败: 同目录临时文件命名冲突次数超限，原文件保持不变", target_path, ""),
        };
    }

    let renamed = fs.rename(owned_tmp.as_slice(), target_path) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !renamed {
        // ONLY remove the exact temp file exclusively created by THIS invocation!
        let _ = fs.remove_file(owned_tmp.as_slice());
        return AtomicWriteResult {
            status: AtomicWriteStatus.RenameFailed,
            message: make_prefs_diag("原子写入失败: 原子替换目标文件失败（原文件未改动）", target_path, ""),
        };
    }

    return AtomicWriteResult {
        status: AtomicWriteStatus.Written,
        message: string.empty(),
    };
}

pub fn write_file_atomic_exclusive_with(
    target_path: [u8]^,
    data: [u8]^,
    tag: [u8]^,
    create_excl_fn: fn([u8]^, [u8]^) -> i32,
) -> AtomicWriteResult {
    return write_file_atomic_exclusive_with_nonce(target_path, data, tag, 1u64, create_excl_fn);
}

pub fn save_prefs_file_checked_with_nonce(
    path: [u8]^,
    p: InspectorPrefs,
    nonce: u64,
    create_excl_fn: fn([u8]^, [u8]^) -> i32,
) -> PrefsSaveResult {
    if path.len() == 0 {
        return PrefsSaveResult {
            status: PrefsSaveStatus.WriteTempFailed,
            message: zui_data.string_from_bytes_lossless("偏好保存失败: 路径为空"),
        };
    }
    if fs.is_dir(path) {
        return PrefsSaveResult {
            status: PrefsSaveStatus.RefusedDirectoryTarget,
            message: make_prefs_diag("偏好保存失败: 目标路径是目录", path, ""),
        };
    }
    if fs.exists(path) {
        let existing = load_prefs_file_checked(path);
        if existing.status.eq(PrefsLoadStatus.IncompatibleVersion) {
            return PrefsSaveResult {
                status: PrefsSaveStatus.RefusedIncompatibleVersion,
                message: existing.message,
            };
        }
        if !existing.status.eq(PrefsLoadStatus.Loaded) {
            return PrefsSaveResult {
                status: PrefsSaveStatus.RefusedOverwriteUnknown,
                message: existing.message,
            };
        }
    }

    let buf = encode_prefs_v1(p);
    let wr = write_file_atomic_exclusive_with_nonce(path, buf.as_slice(), "prefs", nonce, create_excl_fn);
    if wr.is_ok() {
        return PrefsSaveResult {
            status: PrefsSaveStatus.Saved,
            message: string.empty(),
        };
    }
    if wr.status.eq(AtomicWriteStatus.ExclusiveCreateUnavailable) {
        return PrefsSaveResult {
            status: PrefsSaveStatus.ExclusiveCreateUnavailable,
            message: wr.message,
        };
    }
    if wr.status.eq(AtomicWriteStatus.RenameFailed) {
        return PrefsSaveResult {
            status: PrefsSaveStatus.RenameFailed,
            message: wr.message,
        };
    }
    return PrefsSaveResult {
        status: PrefsSaveStatus.WriteTempFailed,
        message: wr.message,
    };
}

pub fn save_prefs_file_checked_with(
    path: [u8]^,
    p: InspectorPrefs,
    create_excl_fn: fn([u8]^, [u8]^) -> i32,
) -> PrefsSaveResult {
    return save_prefs_file_checked_with_nonce(path, p, 1u64, create_excl_fn);
}

// Fail-closed default: refuses to write without an OS atomic exclusive-create backend!
pub fn save_prefs_file_checked(path: [u8]^, p: InspectorPrefs) -> PrefsSaveResult {
    return save_prefs_file_checked_with(path, p, default_exclusive_create_file);
}

pub fn save_prefs_file(path: [u8]^, p: InspectorPrefs) -> bool {
    return save_prefs_file_checked(path, p).is_ok();
}

pub fn load_prefs_file(path: [u8]^) -> Option<InspectorPrefs> {
    let r = load_prefs_file_checked(path);
    if r.status.eq(PrefsLoadStatus.Loaded) {
        return Option.Some(r.prefs);
    }
    return Option.None();
}

// ============================================================================
// Cross-Platform Host-Aware Path Normalization & OS-Identity Conflict Guard (UI-4)
// ============================================================================

pub enum PathMatchPolicy {
    Auto,
    PosixCaseSensitive,
    WindowsCaseInsensitive,
}

impl PathMatchPolicy {
    pub fn tag(self^) -> u32 {
        return self.* match {
            PathMatchPolicy.Auto => 0u32,
            PathMatchPolicy.PosixCaseSensitive => 1u32,
            PathMatchPolicy.WindowsCaseInsensitive => 2u32,
        };
    }

    pub fn eq(self^, other: PathMatchPolicy) -> bool {
        return self.tag() == other.tag();
    }

    pub fn is_windows(self^) -> bool {
        return self.* match {
            PathMatchPolicy.WindowsCaseInsensitive => true,
            _ => false,
        };
    }
}

pub enum PathIdentityKind {
    ExistingFile,
    MissingWithParent,
    Unresolvable,
}

impl PathIdentityKind {
    pub fn tag(self^) -> u32 {
        return self.* match {
            PathIdentityKind.ExistingFile => 1u32,
            PathIdentityKind.MissingWithParent => 2u32,
            PathIdentityKind.Unresolvable => 3u32,
        };
    }

    pub fn eq(self^, other: PathIdentityKind) -> bool {
        return self.tag() == other.tag();
    }
}

pub struct ResolvedPathIdentity {
    pub kind: PathIdentityKind,
    pub dev_or_vol: u64,
    pub id_hi: u64,
    pub id_lo: u64,
    pub parent_dev_or_vol: u64,
    pub parent_id_hi: u64,
    pub parent_id_lo: u64,
    // Per-directory case sensitivity reported by OS (e.g. Win32 FileCaseSensitiveInfo):
    //   -1 => unknown / use host PathMatchPolicy default
    //    0 => case-insensitive directory
    //    1 => case-sensitive directory
    pub parent_case_sensitive: i32,
    pub leaf_name: Vec<u8>,
    pub canonical_path: Vec<u8>,
}

impl ResolvedPathIdentity {
    pub fn empty() -> ResolvedPathIdentity {
        return ResolvedPathIdentity {
            kind: PathIdentityKind.Unresolvable,
            dev_or_vol: 0u64,
            id_hi: 0u64,
            id_lo: 0u64,
            parent_dev_or_vol: 0u64,
            parent_id_hi: 0u64,
            parent_id_lo: 0u64,
            parent_case_sensitive: -1,
            leaf_name: Vec.new(),
            canonical_path: Vec.new(),
        };
    }

    pub fn existing(
        dev_or_vol: u64,
        id_hi: u64,
        id_lo: u64,
        parent_dev_or_vol: u64,
        parent_id_hi: u64,
        parent_id_lo: u64,
        leaf_name: Vec<u8>,
        canonical_path: Vec<u8>,
    ) -> ResolvedPathIdentity {
        return ResolvedPathIdentity {
            kind: PathIdentityKind.ExistingFile,
            dev_or_vol: dev_or_vol,
            id_hi: id_hi,
            id_lo: id_lo,
            parent_dev_or_vol: parent_dev_or_vol,
            parent_id_hi: parent_id_hi,
            parent_id_lo: parent_id_lo,
            parent_case_sensitive: -1,
            leaf_name: leaf_name,
            canonical_path: canonical_path,
        };
    }

    pub fn missing_with_parent(
        parent_dev_or_vol: u64,
        parent_id_hi: u64,
        parent_id_lo: u64,
        leaf_name: Vec<u8>,
        canonical_path: Vec<u8>,
    ) -> ResolvedPathIdentity {
        return ResolvedPathIdentity {
            kind: PathIdentityKind.MissingWithParent,
            dev_or_vol: 0u64,
            id_hi: 0u64,
            id_lo: 0u64,
            parent_dev_or_vol: parent_dev_or_vol,
            parent_id_hi: parent_id_hi,
            parent_id_lo: parent_id_lo,
            parent_case_sensitive: -1,
            leaf_name: leaf_name,
            canonical_path: canonical_path,
        };
    }

    // Nonexistent parent directory (all-zero IDs): lexical collisions still conflict (5),
    // while lexically disjoint nonexistent-parent output paths pass through to write-time error (6).
    pub fn missing_parent(leaf_name: Vec<u8>, canonical_path: Vec<u8>) -> ResolvedPathIdentity {
        return ResolvedPathIdentity {
            kind: PathIdentityKind.Unresolvable,
            dev_or_vol: 0u64,
            id_hi: 0u64,
            id_lo: 0u64,
            parent_dev_or_vol: 0u64,
            parent_id_hi: 0u64,
            parent_id_lo: 0u64,
            parent_case_sensitive: -1,
            leaf_name: leaf_name,
            canonical_path: canonical_path,
        };
    }

    // Existing file or inaccessible parent whose OS identity could not be queried (e.g. EACCES /
    // ERROR_ACCESS_DENIED / ERROR_SHARING_VIOLATION / GetFileInformationByHandle failure):
    // non-zero `id_lo` marks it indeterminate so conflict checks fail closed with exit code 5.
    pub fn unresolvable_indeterminate(canonical_path: Vec<u8>) -> ResolvedPathIdentity {
        return ResolvedPathIdentity {
            kind: PathIdentityKind.Unresolvable,
            dev_or_vol: 0u64,
            id_hi: 0u64,
            id_lo: 1u64,
            parent_dev_or_vol: 0u64,
            parent_id_hi: 0u64,
            parent_id_lo: 0u64,
            parent_case_sensitive: -1,
            leaf_name: Vec.new(),
            canonical_path: canonical_path,
        };
    }

    pub fn set_parent_case_sensitive(self~, mode: i32) {
        self.parent_case_sensitive = mode;
    }
}

fn is_ascii_alpha(ch: u8) -> bool {
    return (ch >= 65u8 && ch <= 90u8) || (ch >= 97u8 && ch <= 122u8);
}

fn ascii_to_lower(ch: u8) -> u8 {
    if ch >= 65u8 && ch <= 90u8 {
        return ch + 32u8;
    }
    return ch;
}

fn is_win_sep(ch: u8) -> bool {
    return ch == 47u8 || ch == 92u8;
}

pub fn path_looks_like_windows(p: [u8]^) -> bool {
    if p.len() >= 2 && is_ascii_alpha(p[0]) && p[1] == 58u8 {
        return true;
    }
    if p.len() >= 2 && p[0] == 92u8 && p[1] == 92u8 {
        return true;
    }
    var i: i64 = 0;
    while i < p.len() {
        if p[i] == 92u8 {
            return true;
        }
        i += 1;
    }
    return false;
}

pub fn resolve_path_policy_for_pair(
    policy: PathMatchPolicy,
    cwd: [u8]^,
    p1: [u8]^,
    p2: [u8]^,
) -> PathMatchPolicy {
    return policy match {
        PathMatchPolicy.PosixCaseSensitive => PathMatchPolicy.PosixCaseSensitive,
        PathMatchPolicy.WindowsCaseInsensitive => PathMatchPolicy.WindowsCaseInsensitive,
        PathMatchPolicy.Auto => {
            if path_looks_like_windows(cwd)
                || path_looks_like_windows(p1)
                || path_looks_like_windows(p2)
            {
                PathMatchPolicy.WindowsCaseInsensitive
            } else {
                PathMatchPolicy.PosixCaseSensitive
            }
        },
    };
}

fn resolve_path_policy_for_set(
    policy: PathMatchPolicy,
    cwd: [u8]^,
    path_a: [u8]^,
    path_b: [u8]^,
    swap_b: [u8]^,
    prefs_path: [u8]^,
    ppm_path: [u8]^,
) -> PathMatchPolicy {
    return policy match {
        PathMatchPolicy.PosixCaseSensitive => PathMatchPolicy.PosixCaseSensitive,
        PathMatchPolicy.WindowsCaseInsensitive => PathMatchPolicy.WindowsCaseInsensitive,
        PathMatchPolicy.Auto => {
            if path_looks_like_windows(cwd)
                || path_looks_like_windows(path_a)
                || path_looks_like_windows(path_b)
                || path_looks_like_windows(swap_b)
                || path_looks_like_windows(prefs_path)
                || path_looks_like_windows(ppm_path)
            {
                PathMatchPolicy.WindowsCaseInsensitive
            } else {
                PathMatchPolicy.PosixCaseSensitive
            }
        },
    };
}

// Case-folds ASCII A-Z -> a-z only (no hand-written Unicode folding tables in shared core;
// non-ASCII Windows case-insensitive comparison is delegated to Win32 CompareStringOrdinal
// or fails closed when no host OS comparator is injected).
fn push_win_folded_bytes(out: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        out.push(ascii_to_lower(src[i]));
        i += 1;
    }
}

// Strips Windows trailing spaces (' ') and dots ('.') from non-dot/non-dotdot path components.
fn win_trim_component_len(s: [u8]^, st: i64, ln: i64) -> i64 {
    if ln == 0 {
        return 0;
    }
    if ln == 1 && s[st] == 46u8 {
        return 1;
    }
    if ln == 2 && s[st] == 46u8 && s[st + 1] == 46u8 {
        return 2;
    }
    var eff = ln;
    while eff > 0 && (s[st + eff - 1] == 32u8 || s[st + eff - 1] == 46u8) {
        eff -= 1;
    }
    return if eff > 0 { eff } else { ln };
}

pub fn win_trim_leaf_slice(leaf: [u8]^) -> [u8]^ {
    let eff = win_trim_component_len(leaf, 0, leaf.len());
    return leaf[0..eff];
}

fn normalize_posix_path(cwd: [u8]^, raw_path: [u8]^) -> Vec<u8> {
    var combined: Vec<u8> = Vec.new();
    if raw_path.len() == 0 {
        return combined;
    }
    let raw_abs = raw_path[0] == 47u8;
    if !raw_abs && cwd.len() > 0 {
        push_bytes(combined~, cwd);
        combined.push(47u8);
    }
    push_bytes(combined~, raw_path);

    let s = combined.as_slice();
    let leading_slash = s.len() > 0 && s[0] == 47u8;
    var seg_starts: Vec<i64> = Vec.new();
    var seg_lens: Vec<i64> = Vec.new();
    var pos: i64 = 0;
    while pos < s.len() {
        while pos < s.len() && s[pos] == 47u8 {
            pos += 1;
        }
        let st = pos;
        while pos < s.len() && s[pos] != 47u8 {
            pos += 1;
        }
        let ln = pos - st;
        if ln == 0 {
            continue;
        }
        if ln == 1 && s[st] == 46u8 {
            continue;
        }
        if ln == 2 && s[st] == 46u8 && s[st + 1] == 46u8 {
            let cur_n = seg_starts.len();
            if cur_n > 0 {
                let last_st = seg_starts.as_slice()[cur_n - 1];
                let last_ln = seg_lens.as_slice()[cur_n - 1];
                let last_is_dotdot = last_ln == 2 && s[last_st] == 46u8 && s[last_st + 1] == 46u8;
                if !last_is_dotdot {
                    seg_starts.truncate(cur_n - 1);
                    seg_lens.truncate(cur_n - 1);
                    continue;
                }
            }
            if !leading_slash {
                seg_starts.push(st);
                seg_lens.push(ln);
            }
            continue;
        }
        seg_starts.push(st);
        seg_lens.push(ln);
    }

    var out: Vec<u8> = Vec.new();
    if leading_slash {
        out.push(47u8);
    }
    var k: i64 = 0;
    while k < seg_starts.len() {
        if k > 0 {
            out.push(47u8);
        }
        let st = seg_starts.as_slice()[k];
        let ln = seg_lens.as_slice()[k];
        push_bytes(out~, s[st..(st + ln)]);
        k += 1;
    }
    return out;
}

// Parsed Windows root metadata:
//   kind = 0: plain relative (`Clip.zrec`, `./sub/a`)
//   kind = 1: drive-absolute (`C:\...`, `C:/...`, `\\?\C:\...`)
//   kind = 2: drive-root-relative (`\work\clip.zrec`, `/work/clip.zrec`)
//   kind = 3: drive-cwd-relative (`C:clip.zrec`, `D:sub\a.zrec`)
//   kind = 4: UNC (`\\server\share...`, `//server/share...`, `\\?\UNC\server\share...`)
struct WinParsedRoot {
    kind: i32,
    drive_lower: u8,
    body_start: i64,
    unc_root: Vec<u8>,
}

fn parse_win_root(p: [u8]^) -> WinParsedRoot {
    if p.len() == 0 {
        return WinParsedRoot { kind: 0, drive_lower: 0u8, body_start: 0, unc_root: Vec.new() };
    }
    var off: i64 = 0;
    var is_unc = false;
    // Strip extended-length / device prefixes: `\\?\UNC\...`, `\\?\X:\...`, `\\.\X:\...`
    if p.len() >= 4
        && is_win_sep(p[0])
        && is_win_sep(p[1])
        && (p[2] == 63u8 || p[2] == 46u8)
        && is_win_sep(p[3])
    {
        if p.len() >= 8
            && ascii_to_lower(p[4]) == 117u8
            && ascii_to_lower(p[5]) == 110u8
            && ascii_to_lower(p[6]) == 99u8
            && is_win_sep(p[7])
        {
            is_unc = true;
            off = 8;
        } else if p.len() >= 6
            && is_ascii_alpha(p[4])
            && p[5] == 58u8
            && (p.len() == 6 || is_win_sep(p[6]))
        {
            off = 4;
        } else {
            is_unc = true;
            off = 2;
        }
    } else if p.len() >= 2 && is_win_sep(p[0]) && is_win_sep(p[1]) {
        is_unc = true;
        off = 2;
    }

    if is_unc {
        var pos = off;
        while pos < p.len() && is_win_sep(p[pos]) {
            pos += 1;
        }
        let srv_st = pos;
        while pos < p.len() && !is_win_sep(p[pos]) {
            pos += 1;
        }
        let srv_end = pos;
        while pos < p.len() && is_win_sep(p[pos]) {
            pos += 1;
        }
        let shr_st = pos;
        while pos < p.len() && !is_win_sep(p[pos]) {
            pos += 1;
        }
        let shr_end = pos;
        var uroot: Vec<u8> = Vec.new();
        push_bytes(uroot~, "//");
        if srv_end > srv_st {
            let srv_ln = win_trim_component_len(p, srv_st, srv_end - srv_st);
            push_win_folded_bytes(uroot~, p[srv_st..(srv_st + srv_ln)]);
        }
        if shr_end > shr_st {
            uroot.push(47u8);
            let shr_ln = win_trim_component_len(p, shr_st, shr_end - shr_st);
            push_win_folded_bytes(uroot~, p[shr_st..(shr_st + shr_ln)]);
        }
        return WinParsedRoot {
            kind: 4,
            drive_lower: 0u8,
            body_start: shr_end,
            unc_root: uroot,
        };
    }

    if off + 2 <= p.len() && is_ascii_alpha(p[off]) && p[off + 1] == 58u8 {
        let drv = ascii_to_lower(p[off]);
        if off + 2 < p.len() && is_win_sep(p[off + 2]) {
            return WinParsedRoot {
                kind: 1,
                drive_lower: drv,
                body_start: off + 3,
                unc_root: Vec.new(),
            };
        }
        return WinParsedRoot {
            kind: 3,
            drive_lower: drv,
            body_start: off + 2,
            unc_root: Vec.new(),
        };
    }

    if off < p.len() && is_win_sep(p[off]) {
        return WinParsedRoot {
            kind: 2,
            drive_lower: 0u8,
            body_start: off + 1,
            unc_root: Vec.new(),
        };
    }

    return WinParsedRoot {
        kind: 0,
        drive_lower: 0u8,
        body_start: off,
        unc_root: Vec.new(),
    };
}

fn normalize_windows_path(cwd: [u8]^, raw_path: [u8]^) -> Vec<u8> {
    if raw_path.len() == 0 {
        return Vec.new();
    }
    let rr = parse_win_root(raw_path);
    let cr = parse_win_root(cwd);

    // Output root kind:
    //   1 => `<d>:/`
    //   4 => `//server/share`
    //   2 => `/`
    //   3 => `<d>:` (unanchored drive-relative)
    //   0 => `` (relative)
    var out_root_kind: i32 = 0;
    var out_drive: u8 = 0u8;
    var out_unc: Vec<u8> = Vec.new();
    var can_escape_root = true;
    var body: Vec<u8> = Vec.new();

    if rr.kind == 1 {
        out_root_kind = 1;
        out_drive = rr.drive_lower;
        can_escape_root = false;
        if rr.body_start < raw_path.len() {
            push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
        }
    } else if rr.kind == 4 {
        out_root_kind = 4;
        out_unc = rr.unc_root;
        can_escape_root = false;
        if rr.body_start < raw_path.len() {
            push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
        }
    } else if rr.kind == 2 {
        can_escape_root = false;
        if cr.kind == 1 || cr.kind == 3 {
            out_root_kind = 1;
            out_drive = cr.drive_lower;
        } else if cr.kind == 4 {
            out_root_kind = 4;
            out_unc = cr.unc_root;
        } else {
            out_root_kind = 2;
        }
        if rr.body_start < raw_path.len() {
            push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
        }
    } else if rr.kind == 3 {
        if cr.kind == 1 && cr.drive_lower == rr.drive_lower {
            out_root_kind = 1;
            out_drive = cr.drive_lower;
            can_escape_root = false;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            if rr.body_start < raw_path.len() {
                push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
            }
        } else if cr.kind == 3 && cr.drive_lower == rr.drive_lower {
            out_root_kind = 3;
            out_drive = rr.drive_lower;
            can_escape_root = true;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            if rr.body_start < raw_path.len() {
                push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
            }
        } else {
            out_root_kind = 3;
            out_drive = rr.drive_lower;
            can_escape_root = true;
            if rr.body_start < raw_path.len() {
                push_bytes(body~, raw_path[rr.body_start..raw_path.len()]);
            }
        }
    } else {
        // Plain relative raw_path
        if cwd.len() == 0 {
            out_root_kind = 0;
            can_escape_root = true;
            push_bytes(body~, raw_path);
        } else if cr.kind == 1 {
            out_root_kind = 1;
            out_drive = cr.drive_lower;
            can_escape_root = false;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            push_bytes(body~, raw_path);
        } else if cr.kind == 4 {
            out_root_kind = 4;
            out_unc = cr.unc_root;
            can_escape_root = false;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            push_bytes(body~, raw_path);
        } else if cr.kind == 2 {
            out_root_kind = 2;
            can_escape_root = false;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            push_bytes(body~, raw_path);
        } else if cr.kind == 3 {
            out_root_kind = 3;
            out_drive = cr.drive_lower;
            can_escape_root = true;
            if cr.body_start < cwd.len() {
                push_bytes(body~, cwd[cr.body_start..cwd.len()]);
                body.push(47u8);
            }
            push_bytes(body~, raw_path);
        } else {
            out_root_kind = 0;
            can_escape_root = true;
            push_bytes(body~, cwd);
            body.push(47u8);
            push_bytes(body~, raw_path);
        }
    }

    let s = body.as_slice();
    var seg_starts: Vec<i64> = Vec.new();
    var seg_lens: Vec<i64> = Vec.new();
    var pos: i64 = 0;
    while pos < s.len() {
        while pos < s.len() && is_win_sep(s[pos]) {
            pos += 1;
        }
        let st = pos;
        while pos < s.len() && !is_win_sep(s[pos]) {
            pos += 1;
        }
        let raw_ln = pos - st;
        if raw_ln == 0 {
            continue;
        }
        if raw_ln == 1 && s[st] == 46u8 {
            continue;
        }
        if raw_ln == 2 && s[st] == 46u8 && s[st + 1] == 46u8 {
            let cur_n = seg_starts.len();
            if cur_n > 0 {
                let last_st = seg_starts.as_slice()[cur_n - 1];
                let last_ln = seg_lens.as_slice()[cur_n - 1];
                let last_is_dotdot = last_ln == 2 && s[last_st] == 46u8 && s[last_st + 1] == 46u8;
                if !last_is_dotdot {
                    seg_starts.truncate(cur_n - 1);
                    seg_lens.truncate(cur_n - 1);
                    continue;
                }
            }
            if can_escape_root {
                seg_starts.push(st);
                seg_lens.push(raw_ln);
            }
            continue;
        }
        let eff_ln = win_trim_component_len(s, st, raw_ln);
        seg_starts.push(st);
        seg_lens.push(eff_ln);
    }

    var out: Vec<u8> = Vec.new();
    if out_root_kind == 1 {
        out.push(out_drive);
        out.push(58u8);
        out.push(47u8);
    } else if out_root_kind == 4 {
        push_bytes(out~, out_unc.as_slice());
    } else if out_root_kind == 2 {
        out.push(47u8);
    } else if out_root_kind == 3 {
        out.push(out_drive);
        out.push(58u8);
    }

    var k: i64 = 0;
    while k < seg_starts.len() {
        if k > 0 || out_root_kind == 4 {
            out.push(47u8);
        }
        let st = seg_starts.as_slice()[k];
        let ln = seg_lens.as_slice()[k];
        push_win_folded_bytes(out~, s[st..(st + ln)]);
        k += 1;
    }
    return out;
}

pub fn normalize_path_lexical_with_policy(
    cwd: [u8]^,
    raw_path: [u8]^,
    policy: PathMatchPolicy,
) -> Vec<u8> {
    if raw_path.len() == 0 {
        return Vec.new();
    }
    let eff = resolve_path_policy_for_pair(policy, cwd, raw_path, "");
    if eff.is_windows() {
        return normalize_windows_path(cwd, raw_path);
    }
    return normalize_posix_path(cwd, raw_path);
}

pub fn normalize_path_lexical(cwd: [u8]^, raw_path: [u8]^) -> Vec<u8> {
    return normalize_path_lexical_with_policy(cwd, raw_path, PathMatchPolicy.Auto);
}

// Splits a path into `(parent_dir, leaf_name)` under the chosen host policy.
// Preserves root prefixes (`/` on POSIX, `C:\` / `\\?\C:\` / `\\server\share` on Windows).
pub fn split_parent_and_leaf(path: [u8]^, policy: PathMatchPolicy) -> (Vec<u8>, Vec<u8>) {
    var parent: Vec<u8> = Vec.new();
    var leaf: Vec<u8> = Vec.new();
    if path.len() == 0 {
        return (parent, leaf);
    }
    let eff = resolve_path_policy_for_pair(policy, "", path, "");
    if !eff.is_windows() {
        var end = path.len();
        while end > 1 && path[end - 1] == 47u8 {
            end -= 1;
        }
        if end == 1 && path[0] == 47u8 {
            parent.push(47u8);
            return (parent, leaf);
        }
        var last_sep: i64 = -1;
        var i: i64 = 0;
        while i < end {
            if path[i] == 47u8 {
                last_sep = i;
            }
            i += 1;
        }
        if last_sep < 0 {
            push_bytes(leaf~, path[0..end]);
            return (parent, leaf);
        }
        if last_sep == 0 {
            parent.push(47u8);
        } else {
            push_bytes(parent~, path[0..last_sep]);
        }
        if last_sep + 1 < end {
            push_bytes(leaf~, path[(last_sep + 1)..end]);
        }
        return (parent, leaf);
    }

    // Windows path parent/leaf split
    let pr = parse_win_root(path);
    var min_end: i64 = 1;
    if pr.kind == 1 {
        min_end = pr.body_start; // keep `X:\` or `\\?\X:\`
    } else if pr.kind == 4 {
        min_end = pr.body_start; // keep `\\server\share`
    }
    var end = path.len();
    while end > min_end && is_win_sep(path[end - 1]) {
        end -= 1;
    }
    if pr.kind == 1 && end <= pr.body_start {
        push_bytes(parent~, path[0..end]);
        return (parent, leaf);
    }
    if pr.kind == 4 && end <= pr.body_start {
        push_bytes(parent~, path[0..end]);
        return (parent, leaf);
    }
    if end == 1 && is_win_sep(path[0]) {
        parent.push(path[0]);
        return (parent, leaf);
    }
    var last_sep: i64 = -1;
    var i: i64 = 0;
    while i < end {
        if is_win_sep(path[i]) {
            last_sep = i;
        }
        i += 1;
    }
    if last_sep < 0 {
        push_bytes(leaf~, path[0..end]);
        return (parent, leaf);
    }
    if pr.kind == 1 && last_sep < pr.body_start {
        push_bytes(parent~, path[0..pr.body_start]);
    } else if last_sep == 0 {
        parent.push(path[0]);
    } else {
        push_bytes(parent~, path[0..last_sep]);
    }
    if last_sep + 1 < end {
        push_bytes(leaf~, path[(last_sep + 1)..end]);
    }
    return (parent, leaf);
}

pub fn current_working_dir_bytes() -> Vec<u8> {
    return env.current_dir() match {
        .ok(d) => d,
        .err(_) => Vec.new(),
    };
}

fn is_unanchored_win_drive_rel(norm: [u8]^) -> bool {
    return norm.len() >= 2
        && norm[0] >= 97u8
        && norm[0] <= 122u8
        && norm[1] == 58u8
        && (norm.len() == 2 || norm[2] != 47u8);
}

fn win_norm_drive(norm: [u8]^) -> u8 {
    if norm.len() >= 2 && norm[0] >= 97u8 && norm[0] <= 122u8 && norm[1] == 58u8 {
        return norm[0];
    }
    return 0u8;
}

pub fn paths_lexically_equivalent_with_policy(
    cwd: [u8]^,
    p1: [u8]^,
    p2: [u8]^,
    policy: PathMatchPolicy,
) -> bool {
    if p1.len() == 0 || p2.len() == 0 {
        return false;
    }
    let eff = resolve_path_policy_for_pair(policy, cwd, p1, p2);
    let n1 = normalize_path_lexical_with_policy(cwd, p1, eff);
    let n2 = normalize_path_lexical_with_policy(cwd, p2, eff);
    let s1 = n1.as_slice();
    let s2 = n2.as_slice();
    if bytes_eq_ascii(s1, s2) {
        return true;
    }
    // Fail-closed on Windows for unanchored drive-relative paths (e.g. `D:foo` when cwd is on `C:`)
    // whenever both paths target the same drive letter and per-drive cwd is unknown lexically.
    if eff.is_windows() {
        let d1 = win_norm_drive(s1);
        let d2 = win_norm_drive(s2);
        if d1 != 0u8 && d1 == d2 && (is_unanchored_win_drive_rel(s1) || is_unanchored_win_drive_rel(s2)) {
            return true;
        }
    }
    return false;
}

pub fn paths_lexically_equivalent(cwd: [u8]^, p1: [u8]^, p2: [u8]^) -> bool {
    return paths_lexically_equivalent_with_policy(cwd, p1, p2, PathMatchPolicy.Auto);
}

fn identity_has_file_id(id: ResolvedPathIdentity^) -> bool {
    return id.dev_or_vol != 0u64 || id.id_hi != 0u64 || id.id_lo != 0u64;
}

fn identity_has_parent_id(id: ResolvedPathIdentity^) -> bool {
    return id.parent_dev_or_vol != 0u64 || id.parent_id_hi != 0u64 || id.parent_id_lo != 0u64;
}

fn identity_same_file_id(a: ResolvedPathIdentity^, b: ResolvedPathIdentity^) -> bool {
    return identity_has_file_id(a)
        && identity_has_file_id(b)
        && a.dev_or_vol == b.dev_or_vol
        && a.id_hi == b.id_hi
        && a.id_lo == b.id_lo;
}

fn identity_same_parent_id(a: ResolvedPathIdentity^, b: ResolvedPathIdentity^) -> bool {
    return identity_has_parent_id(a)
        && identity_has_parent_id(b)
        && a.parent_dev_or_vol == b.parent_dev_or_vol
        && a.parent_id_hi == b.parent_id_hi
        && a.parent_id_lo == b.parent_id_lo;
}

fn has_non_ascii_byte(s: [u8]^) -> bool {
    var i: i64 = 0;
    while i < s.len() {
        if s[i] >= 128u8 {
            return true;
        }
        i += 1;
    }
    return false;
}

// Builds a case-invariant structural skeleton for Windows fallback comparison when no host OS
// Unicode comparator (`CompareStringOrdinal`) is injected:
//   - ASCII bytes (0x00..0x7F) -> `ascii_to_lower(b)`
//   - Valid multi-byte UTF-8 codepoint -> single sentinel byte `0xFFu8`
// Returns `false` if invalid UTF-8 is encountered so the caller fails closed.
fn build_win_ascii_skeleton(src: [u8]^, out: Vec<u8>~) -> bool {
    var i: i64 = 0;
    while i < src.len() {
        let b0 = src[i];
        if b0 < 128u8 {
            out.push(ascii_to_lower(b0));
            i += 1;
        } else if b0 >= 194u8 && b0 <= 223u8 {
            if i + 1 >= src.len() || (src[i + 1] & 192u8) != 128u8 {
                return false;
            }
            out.push(255u8);
            i += 2;
        } else if b0 >= 224u8 && b0 <= 239u8 {
            if i + 2 >= src.len()
                || (src[i + 1] & 192u8) != 128u8
                || (src[i + 2] & 192u8) != 128u8
            {
                return false;
            }
            out.push(255u8);
            i += 3;
        } else if b0 >= 240u8 && b0 <= 244u8 {
            if i + 3 >= src.len()
                || (src[i + 1] & 192u8) != 128u8
                || (src[i + 2] & 192u8) != 128u8
                || (src[i + 3] & 192u8) != 128u8
            {
                return false;
            }
            out.push(255u8);
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

// Default leaf-name conflict predicate when no host OS comparator is injected:
//   - PosixCaseSensitive: exact byte equality.
//   - WindowsCaseInsensitive (pure ASCII): Windows trailing space/dot trim + ASCII case-folding.
//   - WindowsCaseInsensitive (non-ASCII UTF-8 without Win32 CompareStringOrdinal): compares
//     lowercased ASCII skeleton + UTF-8 codepoint counts; provably distinct skeletons (e.g.
//     `Данные.prefs` vs `Данные.ppm`, `中文A.txt` vs `中文B.txt`) are allowed, while matching
//     skeletons (e.g. `Данные.prefs` vs `данные.prefs`, `Σ.txt` vs `σ.txt`) FAIL CLOSED (`true`)
//     because shared core carries ZERO hand-written Unicode folding tables.
pub fn leaf_names_conflict_default(a_leaf: [u8]^, b_leaf: [u8]^, policy: PathMatchPolicy) -> bool {
    // Same parent directory without valid leaf names -> fail-closed!
    if a_leaf.len() == 0 || b_leaf.len() == 0 {
        return true;
    }
    if !policy.is_windows() {
        return bytes_eq_ascii(a_leaf, b_leaf);
    }
    let sa = win_trim_leaf_slice(a_leaf);
    let sb = win_trim_leaf_slice(b_leaf);
    if bytes_eq_ascii(sa, sb) {
        return true;
    }
    if !has_non_ascii_byte(sa) && !has_non_ascii_byte(sb) {
        if sa.len() != sb.len() {
            return false;
        }
        var i: i64 = 0;
        while i < sa.len() {
            if ascii_to_lower(sa[i]) != ascii_to_lower(sb[i]) {
                return false;
            }
            i += 1;
        }
        return true;
    }
    var sk_a: Vec<u8> = Vec.new();
    var sk_b: Vec<u8> = Vec.new();
    if !build_win_ascii_skeleton(sa, sk_a~) || !build_win_ascii_skeleton(sb, sk_b~) {
        return true;
    }
    return bytes_eq_ascii(sk_a.as_slice(), sk_b.as_slice());
}

fn effective_leaf_policy(
    id1: ResolvedPathIdentity^,
    id2: ResolvedPathIdentity^,
    policy: PathMatchPolicy,
) -> PathMatchPolicy {
    // Only treat a directory as case-sensitive when BOTH resolved identities confirm it (`1`).
    if id1.parent_case_sensitive == 1 && id2.parent_case_sensitive == 1 {
        return PathMatchPolicy.PosixCaseSensitive;
    }
    if id1.parent_case_sensitive == 0 || id2.parent_case_sensitive == 0 {
        return PathMatchPolicy.WindowsCaseInsensitive;
    }
    return policy;
}

// Compares two non-empty paths using OS file/parent identities, per-directory case policy,
// and an injectable host leaf-name comparator (e.g. Win32 `CompareStringOrdinal`).
// Guarantee:
//   - Hard links, symlinks, junctions, 8.3 short names, and case-insensitive aliases -> CONFLICT (true).
//   - Distinct-case files on POSIX or case-sensitive NTFS directories -> NO CONFLICT (false).
//   - Symlink + `..` parent resolution uses OS parent IDs instead of premature lexical `..` collapse.
//   - Indeterminate/unqueryable existing file (`Unresolvable` with non-zero file-id sentinel) -> CONFLICT (true).
//   - Nonexistent-parent output path (`Unresolvable` with all-zero IDs) that is lexically distinct -> NO CONFLICT (false)
//     so exclusive-create writer reports exit code 6 instead of a false path-conflict exit code 5!
pub fn resolved_paths_conflict_with_leaf_cmp(
    cwd: [u8]^,
    p1: [u8]^,
    id1: ResolvedPathIdentity^,
    p2: [u8]^,
    id2: ResolvedPathIdentity^,
    policy: PathMatchPolicy,
    leaf_conflict_fn: fn([u8]^, [u8]^, PathMatchPolicy) -> bool,
) -> bool {
    if p1.len() == 0 || p2.len() == 0 {
        return false;
    }
    let eff = resolve_path_policy_for_pair(policy, cwd, p1, p2);
    let k1 = id1.kind.tag();
    let k2 = id2.kind.tag();

    // Unresolvable handling:
    //   - Non-zero file ID sentinel => existing file or inaccessible parent whose OS identity failed => fail-closed!
    //   - All-zero IDs => missing parent directory => fall back to lexical checks so identical missing-parent
    //     paths still conflict (5), while disjoint missing-parent outputs pass through to write-time error (6).
    if k1 == 3u32 || k2 == 3u32 {
        if (k1 == 3u32 && identity_has_file_id(id1)) || (k2 == 3u32 && identity_has_file_id(id2)) {
            return true;
        }
        if paths_lexically_equivalent_with_policy(cwd, p1, p2, eff) {
            return true;
        }
        let c1 = id1.canonical_path.as_slice();
        let c2 = id2.canonical_path.as_slice();
        if c1.len() > 0 && c2.len() > 0 && paths_lexically_equivalent_with_policy(cwd, c1, c2, eff) {
            return true;
        }
        return false;
    }

    let leaf_eff = effective_leaf_policy(id1, id2, eff);

    // Both exist on disk: compare exact OS file identity `(dev_or_vol, id_hi, id_lo)`.
    if k1 == 1u32 && k2 == 1u32 {
        if identity_same_file_id(id1, id2) {
            return true;
        }
        if !identity_has_file_id(id1) || !identity_has_file_id(id2) {
            if identity_same_parent_id(id1, id2) {
                return leaf_conflict_fn(id1.leaf_name.as_slice(), id2.leaf_name.as_slice(), leaf_eff);
            }
            return true;
        }
        return false;
    }

    // At least one side is `MissingWithParent` (and the other is `ExistingFile` or `MissingWithParent`):
    // compare OS parent directory identity + directory-policy leaf name via host/default comparator.
    if identity_same_parent_id(id1, id2) {
        return leaf_conflict_fn(id1.leaf_name.as_slice(), id2.leaf_name.as_slice(), leaf_eff);
    }
    if !identity_has_parent_id(id1) || !identity_has_parent_id(id2) {
        if paths_lexically_equivalent_with_policy(cwd, p1, p2, leaf_eff) {
            return true;
        }
        let c1 = id1.canonical_path.as_slice();
        let c2 = id2.canonical_path.as_slice();
        if c1.len() > 0 && c2.len() > 0 && paths_lexically_equivalent_with_policy(cwd, c1, c2, leaf_eff) {
            return true;
        }
        if k1 == 2u32 && k2 == 2u32 {
            return leaf_conflict_fn(id1.leaf_name.as_slice(), id2.leaf_name.as_slice(), leaf_eff);
        }
    }
    return false;
}

pub fn resolved_paths_conflict(
    cwd: [u8]^,
    p1: [u8]^,
    id1: ResolvedPathIdentity^,
    p2: [u8]^,
    id2: ResolvedPathIdentity^,
    policy: PathMatchPolicy,
) -> bool {
    return resolved_paths_conflict_with_leaf_cmp(
        cwd,
        p1,
        id1,
        p2,
        id2,
        policy,
        leaf_names_conflict_default,
    );
}

pub struct PathConflictReport {
    pub ok: bool,
    pub message: string.String,
}

fn make_conflict_err(role1: [u8]^, p1: [u8]^, role2: [u8]^, p2: [u8]^) -> PathConflictReport {
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, "错误: 输出路径冲突 — ");
    push_bytes(buf~, role1);
    push_bytes(buf~, " [");
    push_bytes(buf~, p1);
    push_bytes(buf~, "] 与 ");
    push_bytes(buf~, role2);
    push_bytes(buf~, " [");
    push_bytes(buf~, p2);
    push_bytes(buf~, "] 指向同一文件，拒绝写入以保护只读录制及输出数据");
    return PathConflictReport {
        ok: false,
        message: zui_data.string_from_bytes_lossless(buf.as_slice()),
    };
}

fn identity_is_indeterminate(id: ResolvedPathIdentity^) -> bool {
    return id.kind.tag() == 3u32 && identity_has_file_id(id);
}

fn make_indeterminate_err(role: [u8]^, p: [u8]^) -> PathConflictReport {
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, "错误: 输出路径无法证明独立性 — ");
    push_bytes(buf~, role);
    push_bytes(buf~, " [");
    push_bytes(buf~, p);
    push_bytes(buf~, "] 为不可解析路径或悬空/循环符号链接，保守拒绝写入并保留现有目录项");
    return PathConflictReport {
        ok: false,
        message: zui_data.string_from_bytes_lossless(buf.as_slice()),
    };
}

// Centralized path-conflict validator with explicit host `PathMatchPolicy` (lexical normalization).
pub fn check_output_path_conflicts_with_policy(
    cwd: [u8]^,
    policy: PathMatchPolicy,
    path_a: [u8]^,
    path_b: [u8]^,
    swap_b: [u8]^,
    prefs_path: [u8]^,
    ppm_path: [u8]^,
) -> PathConflictReport {
    let eff = resolve_path_policy_for_set(policy, cwd, path_a, path_b, swap_b, prefs_path, ppm_path);
    if prefs_path.len() > 0 {
        if paths_lexically_equivalent_with_policy(cwd, prefs_path, path_a, eff) {
            return make_conflict_err("--prefs", prefs_path, "只读录制 --a", path_a);
        }
        if paths_lexically_equivalent_with_policy(cwd, prefs_path, path_b, eff) {
            return make_conflict_err("--prefs", prefs_path, "只读录制 --b", path_b);
        }
        if paths_lexically_equivalent_with_policy(cwd, prefs_path, swap_b, eff) {
            return make_conflict_err("--prefs", prefs_path, "只读替换源 --swap-b", swap_b);
        }
    }
    if ppm_path.len() > 0 {
        if paths_lexically_equivalent_with_policy(cwd, ppm_path, path_a, eff) {
            return make_conflict_err("--ppm", ppm_path, "只读录制 --a", path_a);
        }
        if paths_lexically_equivalent_with_policy(cwd, ppm_path, path_b, eff) {
            return make_conflict_err("--ppm", ppm_path, "只读录制 --b", path_b);
        }
        if paths_lexically_equivalent_with_policy(cwd, ppm_path, swap_b, eff) {
            return make_conflict_err("--ppm", ppm_path, "只读替换源 --swap-b", swap_b);
        }
    }
    if prefs_path.len() > 0 && ppm_path.len() > 0 {
        if paths_lexically_equivalent_with_policy(cwd, prefs_path, ppm_path, eff) {
            return make_conflict_err("--prefs", prefs_path, "截图输出 --ppm", ppm_path);
        }
    }
    return PathConflictReport {
        ok: true,
        message: string.empty(),
    };
}

// Centralized path-conflict validator using `PathMatchPolicy.Auto` (detects Windows vs POSIX paths).
pub fn check_output_path_conflicts(
    cwd: [u8]^,
    path_a: [u8]^,
    path_b: [u8]^,
    swap_b: [u8]^,
    prefs_path: [u8]^,
    ppm_path: [u8]^,
) -> PathConflictReport {
    return check_output_path_conflicts_with_policy(
        cwd,
        PathMatchPolicy.Auto,
        path_a,
        path_b,
        swap_b,
        prefs_path,
        ppm_path,
    );
}

// Centralized path-conflict validator combining OS file/parent identities, per-directory case policy,
// and an injectable host leaf-name comparator (e.g. Win32 `CompareStringOrdinal`).
pub fn check_output_path_conflicts_resolved_with_leaf_cmp(
    cwd: [u8]^,
    policy: PathMatchPolicy,
    path_a: [u8]^,
    id_a: ResolvedPathIdentity^,
    path_b: [u8]^,
    id_b: ResolvedPathIdentity^,
    swap_b: [u8]^,
    id_swap_b: ResolvedPathIdentity^,
    prefs_path: [u8]^,
    id_prefs: ResolvedPathIdentity^,
    ppm_path: [u8]^,
    id_ppm: ResolvedPathIdentity^,
    leaf_conflict_fn: fn([u8]^, [u8]^, PathMatchPolicy) -> bool,
) -> PathConflictReport {
    let eff = resolve_path_policy_for_set(policy, cwd, path_a, path_b, swap_b, prefs_path, ppm_path);
    if prefs_path.len() > 0 && identity_is_indeterminate(id_prefs) {
        return make_indeterminate_err("--prefs", prefs_path);
    }
    if ppm_path.len() > 0 && identity_is_indeterminate(id_ppm) {
        return make_indeterminate_err("--ppm", ppm_path);
    }
    if prefs_path.len() > 0 {
        if resolved_paths_conflict_with_leaf_cmp(cwd, prefs_path, id_prefs, path_a, id_a, eff, leaf_conflict_fn) {
            return make_conflict_err("--prefs", prefs_path, "只读录制 --a", path_a);
        }
        if resolved_paths_conflict_with_leaf_cmp(cwd, prefs_path, id_prefs, path_b, id_b, eff, leaf_conflict_fn) {
            return make_conflict_err("--prefs", prefs_path, "只读录制 --b", path_b);
        }
        if resolved_paths_conflict_with_leaf_cmp(cwd, prefs_path, id_prefs, swap_b, id_swap_b, eff, leaf_conflict_fn) {
            return make_conflict_err("--prefs", prefs_path, "只读替换源 --swap-b", swap_b);
        }
    }
    if ppm_path.len() > 0 {
        if resolved_paths_conflict_with_leaf_cmp(cwd, ppm_path, id_ppm, path_a, id_a, eff, leaf_conflict_fn) {
            return make_conflict_err("--ppm", ppm_path, "只读录制 --a", path_a);
        }
        if resolved_paths_conflict_with_leaf_cmp(cwd, ppm_path, id_ppm, path_b, id_b, eff, leaf_conflict_fn) {
            return make_conflict_err("--ppm", ppm_path, "只读录制 --b", path_b);
        }
        if resolved_paths_conflict_with_leaf_cmp(cwd, ppm_path, id_ppm, swap_b, id_swap_b, eff, leaf_conflict_fn) {
            return make_conflict_err("--ppm", ppm_path, "只读替换源 --swap-b", swap_b);
        }
    }
    if prefs_path.len() > 0 && ppm_path.len() > 0 {
        if resolved_paths_conflict_with_leaf_cmp(cwd, prefs_path, id_prefs, ppm_path, id_ppm, eff, leaf_conflict_fn) {
            return make_conflict_err("--prefs", prefs_path, "截图输出 --ppm", ppm_path);
        }
    }
    return PathConflictReport {
        ok: true,
        message: string.empty(),
    };
}

// Centralized path-conflict validator combining OS file/parent identities with the default leaf comparator.
pub fn check_output_path_conflicts_resolved(
    cwd: [u8]^,
    policy: PathMatchPolicy,
    path_a: [u8]^,
    id_a: ResolvedPathIdentity^,
    path_b: [u8]^,
    id_b: ResolvedPathIdentity^,
    swap_b: [u8]^,
    id_swap_b: ResolvedPathIdentity^,
    prefs_path: [u8]^,
    id_prefs: ResolvedPathIdentity^,
    ppm_path: [u8]^,
    id_ppm: ResolvedPathIdentity^,
) -> PathConflictReport {
    return check_output_path_conflicts_resolved_with_leaf_cmp(
        cwd,
        policy,
        path_a,
        id_a,
        path_b,
        id_b,
        swap_b,
        id_swap_b,
        prefs_path,
        id_prefs,
        ppm_path,
        id_ppm,
        leaf_names_conflict_default,
    );
}

pub struct FrameMetrics {
    pub width_px: i64,
    pub height_px: i64,
    pub scale: f64,
    pub draw_ops: i64,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub timeline_drawn_items: i64,
    pub timeline_culled_items: i64,
    pub timeline_labels_drawn: i64,
    pub render_passes: i64,
    pub a11y_nodes: i64,
    pub checksum_u64: u64,
    pub ppm_written: bool,
    pub ppm_bytes: i64,
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
    pub partial_text_updates: u64,
    pub semantics_updates: u64,
    pub detail_text_updates: u64,
    pub detail_text_skips: u64,
}

pub struct RenderedFrameBundle {
    pub surface: zui_2d.SoftwareSurface,
    pub prepared: zui_gfx.PreparedFrame,
    pub metrics: FrameMetrics,
    pub ppm_error: string.String,
}

pub struct InputResult {
    pub handled: bool,
    pub needs_redraw: bool,
    pub activated_action_id: u32,
    pub wants_clipboard_copy: bool,
    pub wants_popup_open: bool,
}

impl InputResult {
    pub fn none() -> InputResult {
        return InputResult {
            handled: false,
            needs_redraw: false,
            activated_action_id: 0u32,
            wants_clipboard_copy: false,
            wants_popup_open: false,
        };
    }
}

// ============================================================================
// 4. UTF-8 Formatting & Responsive Layout Geometry Helpers
// ============================================================================

pub fn push_bytes(buf: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        buf.push(src[i]);
        i += 1;
    }
}

pub fn push_i64(buf: Vec<u8>~, val: i64) {
    if val == 0 {
        buf.push(48u8);
        return;
    }
    var n = val;
    if n < 0 {
        buf.push(45u8);
        n = -n;
    }
    var digits: Vec<u8> = Vec.new();
    while n > 0 {
        digits.push(48u8 + u8(n % 10));
        n = n / 10;
    }
    var k = digits.len();
    let ds = digits.as_slice();
    while k > 0 {
        k -= 1;
        buf.push(ds[k]);
    }
}

pub fn push_u64(buf: Vec<u8>~, val: u64) {
    if val == 0u64 {
        buf.push(48u8);
        return;
    }
    var n = val;
    var digits: Vec<u8> = Vec.new();
    while n > 0u64 {
        digits.push(48u8 + u8(n % 10u64));
        n = n / 10u64;
    }
    var k = digits.len();
    let ds = digits.as_slice();
    while k > 0 {
        k -= 1;
        buf.push(ds[k]);
    }
}

pub fn make_size_tokens(prefix: [u8]^, w: i64, h: i64) -> Vec<u8> {
    var buf: Vec<u8> = Vec.new();
    if prefix.len() > 0 {
        push_bytes(buf~, prefix);
        buf.push(32u8);
    }
    push_bytes(buf~, "w-");
    push_i64(buf~, zui_abi.i64_max(16, w));
    push_bytes(buf~, " h-");
    push_i64(buf~, zui_abi.i64_max(16, h));
    return buf;
}

pub fn diff_reason_cn(reason: zui_data.DiffReason) -> [u8]^ {
    return reason match {
        zui_data.DiffReason.None => "无差异",
        zui_data.DiffReason.StateHashMismatch => "状态哈希不一致 (StateHashMismatch)",
        zui_data.DiffReason.SeverityMismatch => "事件严重级别不一致 (SeverityMismatch)",
        zui_data.DiffReason.CategoryMismatch => "事件分类不一致 (CategoryMismatch)",
        zui_data.DiffReason.TitleMismatch => "事件标题不一致 (TitleMismatch)",
        zui_data.DiffReason.HitTargetMismatch => "命中目标不一致 (HitTargetMismatch)",
        zui_data.DiffReason.DetailMismatch => "事件详情不一致 (DetailMismatch)",
        zui_data.DiffReason.KeyMismatch => "业务键不一致 (KeyMismatch)",
        zui_data.DiffReason.LengthMismatch => "录制长度不一致 (LengthMismatch)",
    };
}

pub fn load_status_cn(st: zui_data.LoadRecordingStatus) -> [u8]^ {
    return st match {
        zui_data.LoadRecordingStatus.Ok => "读取成功",
        zui_data.LoadRecordingStatus.MissingFile => "文件不存在或无法读取 (MissingRecording)",
        zui_data.LoadRecordingStatus.IncompatibleVersion => "录制版本不兼容 (IncompatibleFormat)",
        zui_data.LoadRecordingStatus.UnrecognizedFormat => "录制文件头无法识别 (IncompatibleFormat)",
        zui_data.LoadRecordingStatus.MalformedRow => "录制记录行残缺或字段非法 (MalformedRow)",
    };
}

fn format_load_error(
    label: [u8]^,
    path: [u8]^,
    st: zui_data.LoadRecordingStatus,
    found_ver: u32,
    err_line: i64,
    err_field: i64,
    preserved: bool,
) -> string.String {
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, label);
    push_bytes(buf~, ": ");
    push_bytes(buf~, load_status_cn(st));
    if st.eq(zui_data.LoadRecordingStatus.IncompatibleVersion) {
        push_bytes(buf~, " v");
        push_u64(buf~, u64(found_ver));
    }
    if err_line > 0 {
        push_bytes(buf~, " 第 ");
        push_i64(buf~, err_line);
        push_bytes(buf~, " 行");
        if err_field > 0 {
            push_bytes(buf~, "第 ");
            push_i64(buf~, err_field);
            push_bytes(buf~, " 字段");
        }
    }
    if path.len() > 0 {
        push_bytes(buf~, " [");
        push_bytes(buf~, path);
        push_bytes(buf~, "]");
    }
    if preserved {
        push_bytes(buf~, "（已保留上一有效比对结果）");
    }
    return zui_data.string_from_bytes_lossless(buf.as_slice());
}

fn build_demo_candidate_b() -> zui_data.ReplayDocument {
    var doc_b = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 520);
    if doc_b.len() > 42 {
        let old_h42 = doc_b.events.at(42).state_hash;
        doc_b.events.at_mut(42).state_hash = old_h42 |^ 274877906944u64;
    }
    if doc_b.len() > 198 {
        doc_b.events.at_mut(198).severity = zui_data.EventSeverity.Error;
    }
    return doc_b;
}

fn empty_control_tree(root: zui_abi.RootId) -> zui_controls.ControlTree {
    var u = zui_controls.UiBuilder.begin(root, 0u64);
    let placeholder = u.txt("", "");
    return u.finish_build(placeholder) match {
        .ok(t) => t,
        .err(_) => zui_controls.ControlTree.empty(root),
    };
}

fn timeline_category_color(trk: i32, is_diff: bool, is_err: bool) -> zui_abi.LinearRgba {
    if is_err {
        return zui_abi.LinearRgba.from_straight(0.90f32, 0.22f32, 0.24f32, 0.96f32);
    }
    if is_diff {
        return zui_abi.LinearRgba.from_straight(0.95f32, 0.65f32, 0.12f32, 0.96f32);
    }
    if trk == 0 { return zui_abi.LinearRgba.from_straight(0.24f32, 0.64f32, 0.95f32, 0.92f32); }
    if trk == 1 { return zui_abi.LinearRgba.from_straight(0.32f32, 0.78f32, 0.56f32, 0.92f32); }
    if trk == 2 { return zui_abi.LinearRgba.from_straight(0.62f32, 0.44f32, 0.94f32, 0.92f32); }
    if trk == 3 { return zui_abi.LinearRgba.from_straight(0.20f32, 0.76f32, 0.80f32, 0.92f32); }
    if trk == 4 { return zui_abi.LinearRgba.from_straight(0.86f32, 0.46f32, 0.72f32, 0.92f32); }
    return zui_abi.LinearRgba.from_straight(0.54f32, 0.64f32, 0.76f32, 0.92f32);
}

fn event_is_failed(doc: zui_data.ReplayDocument^, idx: i64) -> bool {
    if idx < 0 || idx >= doc.len() {
        return false;
    }
    let ev = doc.events.at(idx);
    return ev.severity.is_failed();
}

fn event_has_diff(doc: zui_data.ReplayDocument^, idx: i64) -> bool {
    if idx < 0 || idx >= doc.len() {
        return false;
    }
    let ev = doc.events.at(idx);
    return ev.has_diff;
}

fn make_timeline_item_from_doc(
    doc: zui_data.ReplayDocument^,
    idx: i64,
    is_d: bool,
    extra_err: bool,
    b_only: bool,
) -> zui_timeline.TimelineItem {
    let ev = doc.events.at(idx);
    let ev_key = ev.item_key;
    let ev_ts = ev.timestamp_us;
    let trk = i32(ev.category.code());
    let is_err = ev.severity.is_failed() || extra_err;
    var dur: i64 = 11000;
    if b_only || is_d {
        dur = 14000;
    } else if is_err {
        dur = 15500;
    }
    let col = timeline_category_color(trk, is_d, is_err);
    return zui_timeline.TimelineItem.new(
        ev_key,
        idx,
        trk,
        ev_ts,
        ev_ts + dur,
        col,
        is_d,
        is_err,
    );
}

fn finalize_bilateral_timeline_viewport(view: zui_timeline.TimelineView~) {
    if view.items.len() <= 0 {
        return;
    }
    let first_ts = view.items.as_slice()[0].start_us;
    view.focused_index = 0;
    view.selected_index = 0;
    view.playhead_us = f64(first_ts);
    let span_us = 400000.0;
    let w = zui_abi.f64_max(100.0, view.content_width());
    view.px_per_us = zui_abi.f64_clamp(w / span_us, view.min_px_per_us, view.max_px_per_us);
    view.view_start_us = f64(first_ts);
}

fn build_bilateral_timeline(
    doc_a: zui_data.ReplayDocument^,
    doc_b: zui_data.ReplayDocument^,
    report: zui_data.DiffReport^,
    is_dual: bool,
    viewport: zui_abi.RectF,
) -> zui_timeline.TimelineView {
    var view = zui_timeline.TimelineView.new(viewport, 6);
    let a_len = doc_a.len();
    let has_doc_b = is_dual && doc_b.is_present();
    var b_len: i64 = 0;
    var total = a_len;
    if has_doc_b {
        b_len = doc_b.len();
        total = zui_abi.i64_max(a_len, b_len);
    }
    let _ = view.items.reserve(total);
    var i: i64 = 0;
    while i < a_len {
        let is_d = if is_dual {
            zui_data.diff_report_has_step(report, i)
        } else {
            event_has_diff(doc_a, i)
        };
        var b_err = false;
        if has_doc_b && i < b_len {
            b_err = event_is_failed(doc_b, i);
        }
        let item = make_timeline_item_from_doc(doc_a, i, is_d, b_err, false);
        view.push_item(item);
        i += 1;
    }
    if has_doc_b {
        var j = a_len;
        while j < b_len {
            let is_d = zui_data.diff_report_has_step(report, j);
            let item = make_timeline_item_from_doc(doc_b, j, is_d, false, true);
            view.push_item(item);
            j += 1;
        }
    }
    finalize_bilateral_timeline_viewport(view~);
    return view;
}

pub struct LayoutMetrics {
    pub compact: bool,
    pub toolbar_h: f64,
    pub banner_h: f64,
    pub swap_h: f64,
    pub filter_h: f64,
    pub split_w: i64,
    pub split_h: i64,
    pub left_inner_w: i64,
    pub right_inner_w: i64,
    pub list_body_h: f64,
    pub visible_row_capacity: i64,
    pub timeline_rect: zui_abi.RectF,
}

pub fn compute_responsive_layout(
    vp: zui_abi.RectF,
    split_ratio: f64,
    filter_open: bool,
    has_error: bool,
    swap_open: bool,
) -> LayoutMetrics {
    let w = zui_abi.f64_max(320.0, vp.w);
    let h = zui_abi.f64_max(240.0, vp.h);
    let compact = w < 780.0;
    let pad = 8.0;
    let gap = 6.0;
    let toolbar_h = if compact { 32.0 } else { 36.0 };
    let toolbar_box_h = toolbar_h + 8.0;
    let banner_h = if has_error { 34.0 } else { 0.0 };
    let swap_h = if swap_open { 38.0 } else { 0.0 };
    let filter_h = if filter_open { 34.0 } else { 0.0 };

    let tl_h = zui_abi.f64_clamp(h * 0.24, 88.0, 140.0);
    let tl_y = zui_abi.f64_max(pad + toolbar_box_h + 100.0, h - tl_h - pad);
    let tl_rect = zui_abi.RectF.new(pad, tl_y, zui_abi.f64_max(160.0, w - pad * 2.0), zui_abi.f64_max(64.0, h - tl_y - pad));

    var visible_blocks: f64 = 2.0;
    if has_error { visible_blocks += 1.0; }
    if swap_open { visible_blocks += 1.0; }
    if filter_open { visible_blocks += 1.0; }

    let top_used = pad + toolbar_box_h + banner_h + swap_h + filter_h + (visible_blocks - 1.0) * gap;
    let avail_split_h = zui_abi.f64_max(96.0, tl_y - top_used - 8.0);
    let split_w = i64(zui_abi.f64_floor(zui_abi.f64_max(240.0, w - pad * 2.0)));
    let split_h = i64(zui_abi.f64_floor(avail_split_h));

    let clamped_ratio = zui_abi.f64_clamp(split_ratio, 0.30, 0.70);
    let left_w = f64(split_w) * clamped_ratio;
    let right_w = f64(split_w) - left_w - 4.0;
    let left_inner_w = zui_abi.i64_max(120, i64(zui_abi.f64_floor(left_w)) - 20);
    let right_inner_w = zui_abi.i64_max(140, i64(zui_abi.f64_floor(right_w)) - 20);

    let list_inner_h = zui_abi.f64_max(30.0, avail_split_h - 12.0);
    let cap = zui_abi.i64_clamp(i64(zui_abi.f64_floor((list_inner_h + 2.0) / 30.0)), 1, 24);
    let list_body_h = f64(cap) * 30.0;

    return LayoutMetrics {
        compact: compact,
        toolbar_h: toolbar_h,
        banner_h: banner_h,
        swap_h: swap_h,
        filter_h: filter_h,
        split_w: split_w,
        split_h: split_h,
        left_inner_w: left_inner_w,
        right_inner_w: right_inner_w,
        list_body_h: list_body_h,
        visible_row_capacity: cap,
        timeline_rect: tl_rect,
    };
}

// ============================================================================
// 4b. Real Background Search Worker (Zero Per-Keystroke Recording Copy,
//     Bounded Single-Latest Queue, Immediate Cancellation & Clean Shutdown)
// ============================================================================

// Calibrated via paired O2 threshold sweep (520..131,073 rows):
// - <= 16,384 rows: Sync p95 stays 0.20-3.39ms (well under 8.3ms half-frame), avoiding snapshot build (0.1-3.6ms) and RSS overhead.
// - > 16,384 rows (32k/65k/131k): Sync hits 5.8-29.4ms while Async cuts UI stall to ~0.03ms and 1ms-poll q2r beats Sync ~2x end-to-end.
pub fn default_async_search_threshold() -> i64 {
    return 16384;
}

pub enum SearchExecutionMode {
    Auto,
    ForceSync,
    ForceSyncSnapshot,
    ForceAsync,
}

impl SearchExecutionMode {
    pub fn eq(self^, other: SearchExecutionMode) -> bool {
        let a: i32 = self.* match {
            SearchExecutionMode.Auto => 0,
            SearchExecutionMode.ForceSync => 1,
            SearchExecutionMode.ForceSyncSnapshot => 2,
            SearchExecutionMode.ForceAsync => 3,
        };
        let b: i32 = other match {
            SearchExecutionMode.Auto => 0,
            SearchExecutionMode.ForceSync => 1,
            SearchExecutionMode.ForceSyncSnapshot => 2,
            SearchExecutionMode.ForceAsync => 3,
        };
        return a == b;
    }
}

pub struct BgSearchJob {
    pub job_seq: i64,
    pub receipt: zui_data.QueryReceipt,
    pub opts: zui_data.PairFilterOptions,
    pub source_rev: i64,
    pub doc_a_gen: u64,
    pub doc_b_gen: u64,
    pub result_rev: u64,
    pub submitted_ns: u64,
    pub test_delay_ms: u64,
}

pub struct BgSearchResult {
    pub job_seq: i64,
    pub receipt: zui_data.QueryReceipt,
    pub source_rev: i64,
    pub doc_a_gen: u64,
    pub doc_b_gen: u64,
    pub submitted_ns: u64,
    pub completed_ns: u64,
    pub filter_result: zui_data.PairFilterResult,
}

pub struct BgWorkerStats {
    pub snapshots_installed: i64,
    pub jobs_started: i64,
    pub jobs_completed: i64,
    pub jobs_cancelled_in_flight: i64,
    pub jobs_cancelled_queued: i64,
}

pub enum BgSearchCommand {
    InstallSnapshot(zui_data.BilateralSearchSnapshot),
    RunQuery(BgSearchJob),
    Shutdown,
}

pub struct BgSearchBus {
    pub cmd_chan: task.Chan<BgSearchCommand>,
    pub result_chan: task.Chan<BgSearchResult>,
    pub latest_job_seq: AtomicI64,
    pub latest_source_rev: AtomicI64,
    pub stop_flag: AtomicI32,
    pub worker_busy: AtomicI32,
    pub snapshots_installed: AtomicI64,
    pub jobs_started: AtomicI64,
    pub jobs_completed: AtomicI64,
    pub jobs_cancelled_in_flight: AtomicI64,
    pub jobs_cancelled_queued: AtomicI64,
    // Optional deterministic test-only barrier hooks (0 = disabled, zero cost in production).
    // mode 1: pause worker before draining cmd_chan
    // mode 2: pause worker immediately after installing a snapshot
    // mode 3: pause worker immediately after starting a job (mid-flight)
    pub test_barrier_mode: AtomicI32,
    pub test_barrier_reached: AtomicI32,
    pub test_barrier_release: AtomicI32,
}

impl BgSearchBus {
    pub fn new() -> BgSearchBus {
        return BgSearchBus {
            cmd_chan: task.Chan.<BgSearchCommand>.new(64i64),
            result_chan: task.Chan.<BgSearchResult>.new(4i64),
            latest_job_seq: AtomicI64.new(0i64),
            latest_source_rev: AtomicI64.new(0i64),
            stop_flag: AtomicI32.new(0),
            worker_busy: AtomicI32.new(0),
            snapshots_installed: AtomicI64.new(0i64),
            jobs_started: AtomicI64.new(0i64),
            jobs_completed: AtomicI64.new(0i64),
            jobs_cancelled_in_flight: AtomicI64.new(0i64),
            jobs_cancelled_queued: AtomicI64.new(0i64),
            test_barrier_mode: AtomicI32.new(0),
            test_barrier_reached: AtomicI32.new(0),
            test_barrier_release: AtomicI32.new(0),
        };
    }

    pub fn stats(self^) -> BgWorkerStats {
        return BgWorkerStats {
            snapshots_installed: atomic_load_ordered(self.snapshots_installed^, MemoryOrder.Acquire),
            jobs_started: atomic_load_ordered(self.jobs_started^, MemoryOrder.Acquire),
            jobs_completed: atomic_load_ordered(self.jobs_completed^, MemoryOrder.Acquire),
            jobs_cancelled_in_flight: atomic_load_ordered(self.jobs_cancelled_in_flight^, MemoryOrder.Acquire),
            jobs_cancelled_queued: atomic_load_ordered(self.jobs_cancelled_queued^, MemoryOrder.Acquire),
        };
    }

    pub fn is_busy(self^) -> bool {
        return atomic_load_ordered(self.worker_busy^, MemoryOrder.Acquire) != 0;
    }

    pub fn try_recv_result(self^) -> Option<BgSearchResult> {
        return self.result_chan.try_recv();
    }

    pub fn recv_result_blocking(self^) -> Option<BgSearchResult> {
        return self.result_chan.recv();
    }

    pub fn arm_test_barrier(self^, mode: i32) {
        atomic_store_ordered(self.test_barrier_reached^, 0, MemoryOrder.Release);
        atomic_store_ordered(self.test_barrier_release^, 0, MemoryOrder.Release);
        atomic_store_ordered(self.test_barrier_mode^, mode, MemoryOrder.Release);
    }

    pub fn release_test_barrier(self^) {
        atomic_store_ordered(self.test_barrier_release^, 1, MemoryOrder.Release);
    }

    pub fn wait_test_barrier_reached(self^, timeout_ms: u64) -> bool {
        let deadline = time.monotonic_ns() +% timeout_ms * 1000000u64;
        while atomic_load_ordered(self.test_barrier_reached^, MemoryOrder.Acquire) == 0 {
            if time.monotonic_ns() >= deadline {
                return false;
            }
            task.sleep_ms(1u64);
        }
        return true;
    }
}

fn push_coalesced_result<@a>(bus: BgSearchBus@a, res: BgSearchResult) {
    bus.result_chan.try_send(res) match {
        Option.None() => {}
        Option.Some(returned) => {
            let _ = bus.result_chan.try_recv();
            let _ = bus.result_chan.try_send(returned);
        }
    };
}

fn apply_bg_search_command<@a>(
    bus: BgSearchBus@a,
    cmd: BgSearchCommand,
    active_snap: zui_data.BilateralSearchSnapshot~,
    has_snap: bool~,
    pending_job: Option<BgSearchJob>~,
    stopping: bool~,
) {
    cmd match {
        BgSearchCommand.InstallSnapshot(next_snap) => {
            active_snap.* = next_snap;
            has_snap.* = true;
            let _ = atomic_fetch_add_ordered(bus.snapshots_installed^, 1i64, MemoryOrder.Relaxed);
            // Discard pending_job ONLY if it is strictly older than the newly installed snapshot.
            let old_pj = replace(pending_job.*, Option.None());
            old_pj match {
                Option.Some(pj) => {
                    if pj.source_rev < active_snap.source_rev {
                        let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_queued^, 1i64, MemoryOrder.Relaxed);
                    } else {
                        pending_job.* = Option.Some(pj);
                    }
                }
                Option.None() => {}
            };
            // Optional deterministic test barrier mode 2: pause immediately after installing snapshot.
            if atomic_load_ordered(bus.test_barrier_mode^, MemoryOrder.Acquire) == 2 {
                atomic_store_ordered(bus.test_barrier_reached^, 1, MemoryOrder.Release);
                while atomic_load_ordered(bus.test_barrier_release^, MemoryOrder.Acquire) == 0
                    && atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) == 0
                    && !is_cancelled()
                {
                    task.sleep_ms(1u64);
                }
                atomic_store_ordered(bus.test_barrier_mode^, 0, MemoryOrder.Release);
            }
        }
        BgSearchCommand.RunQuery(next_job) => {
            pending_job.* match {
                Option.Some(_) => {
                    let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_queued^, 1i64, MemoryOrder.Relaxed);
                }
                Option.None() => {}
            };
            pending_job.* = Option.Some(next_job);
        }
        BgSearchCommand.Shutdown => {
            stopping.* = true;
        }
    };
}

// Persistent single-worker background search loop designed for ZIL `go@scope bg_search_worker_loop(bus)`.
// - Unified single FIFO `cmd_chan` guarantees `InstallSnapshot(rev)` is ALWAYS observed before `RunQuery(rev)`.
// - Defense-in-depth: NEVER discards a `pending_job` whose `source_rev > active_snap.source_rev` (or while
//   snapshot is absent); keeps `pending_job` intact and parks on `cmd_chan.recv()` until matching snapshot arrives.
// - Coalesces rapid bursts to the single latest job and aborts in-flight scans every 1024 steps (<0.1ms).
// - Parks with zero CPU when idle via `cmd_chan.recv()` and exits cleanly when `Shutdown` / `stop_flag` / close fires.
pub fn bg_search_worker_loop<@a>(bus: BgSearchBus@a) -> BgWorkerStats {
    var active_snap = zui_data.BilateralSearchSnapshot.empty();
    var has_snap = false;
    var pending_job: Option<BgSearchJob> = Option.None();
    var stopping = false;

    loop {
        if stopping || atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) != 0 || is_cancelled() {
            break;
        }

        // Optional deterministic test barrier mode 1: pause before draining cmd_chan.
        if atomic_load_ordered(bus.test_barrier_mode^, MemoryOrder.Acquire) == 1 {
            atomic_store_ordered(bus.test_barrier_reached^, 1, MemoryOrder.Release);
            while atomic_load_ordered(bus.test_barrier_release^, MemoryOrder.Acquire) == 0
                && atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) == 0
                && !is_cancelled()
            {
                task.sleep_ms(1u64);
            }
            atomic_store_ordered(bus.test_barrier_mode^, 0, MemoryOrder.Release);
            if atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) != 0 || is_cancelled() {
                break;
            }
        }

        // 1. Drain all currently queued commands from the single FIFO cmd_chan in order.
        var draining = true;
        while draining && !stopping {
            bus.cmd_chan.try_recv() match {
                Option.Some(cmd) => {
                    apply_bg_search_command(bus, cmd, active_snap~, has_snap~, pending_job~, stopping~);
                }
                Option.None() => {
                    draining = false;
                }
            };
        }

        if stopping || atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) != 0 || is_cancelled() {
            break;
        }

        // 2. Decide whether pending_job is stale, ready to run, or waiting for a newer snapshot.
        var job_to_run: Option<BgSearchJob> = Option.None();
        let cand = replace(pending_job, Option.None());
        cand match {
            Option.Some(job) => {
                let cur_seq = atomic_load_ordered(bus.latest_job_seq^, MemoryOrder.Acquire);
                let cur_rev = atomic_load_ordered(bus.latest_source_rev^, MemoryOrder.Acquire);
                let stale_seq = cur_seq > 0i64 && job.job_seq < cur_seq;
                let stale_rev = cur_rev > 0i64 && job.source_rev < cur_rev;
                let stale_vs_snap = has_snap && job.source_rev < active_snap.source_rev;
                if stale_seq || stale_rev || stale_vs_snap {
                    let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_queued^, 1i64, MemoryOrder.Relaxed);
                } else if has_snap && active_snap.is_valid() && active_snap.source_rev == job.source_rev {
                    job_to_run = Option.Some(job);
                } else {
                    // CRITICAL DEFENSE-IN-DEPTH INVARIANT:
                    // active_snap is absent or older than job.source_rev -> NEVER discard pending_job!
                    // Keep pending_job intact and park on cmd_chan.recv() until InstallSnapshot arrives.
                    pending_job = Option.Some(job);
                }
            }
            Option.None() => {}
        };

        job_to_run match {
            Option.Some(job) => {
                atomic_store_ordered(bus.worker_busy^, 1, MemoryOrder.Release);
                let _ = atomic_fetch_add_ordered(bus.jobs_started^, 1i64, MemoryOrder.Relaxed);

                // Optional deterministic test barrier mode 3: pause mid-flight right after job starts.
                var aborted_mid = false;
                if atomic_load_ordered(bus.test_barrier_mode^, MemoryOrder.Acquire) == 3 {
                    atomic_store_ordered(bus.test_barrier_reached^, 1, MemoryOrder.Release);
                    while atomic_load_ordered(bus.test_barrier_release^, MemoryOrder.Acquire) == 0 {
                        if atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) != 0
                            || is_cancelled()
                            || atomic_load_ordered(bus.latest_job_seq^, MemoryOrder.Acquire) != job.job_seq
                            || atomic_load_ordered(bus.latest_source_rev^, MemoryOrder.Acquire) != job.source_rev
                        {
                            aborted_mid = true;
                            break;
                        }
                        task.sleep_ms(1u64);
                    }
                    atomic_store_ordered(bus.test_barrier_mode^, 0, MemoryOrder.Release);
                }

                // Optional deterministic test delay (0 in production) broken into 1ms cancellable steps.
                if !aborted_mid && job.test_delay_ms > 0u64 {
                    var waited: u64 = 0u64;
                    while waited < job.test_delay_ms {
                        if atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) != 0
                            || is_cancelled()
                            || atomic_load_ordered(bus.latest_job_seq^, MemoryOrder.Acquire) != job.job_seq
                            || atomic_load_ordered(bus.latest_source_rev^, MemoryOrder.Acquire) != job.source_rev
                        {
                            aborted_mid = true;
                            break;
                        }
                        task.sleep_ms(1u64);
                        waited += 1u64;
                    }
                }

                if aborted_mid {
                    let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_in_flight^, 1i64, MemoryOrder.Relaxed);
                    atomic_store_ordered(bus.worker_busy^, 0, MemoryOrder.Release);
                    continue;
                }

                let fres_opt = zui_data.filter_search_snapshot_cancellable(
                    active_snap^,
                    job.opts^,
                    job.result_rev,
                    bus.latest_job_seq^,
                    job.job_seq,
                    bus.latest_source_rev^,
                    job.source_rev,
                    bus.stop_flag^,
                );
                atomic_store_ordered(bus.worker_busy^, 0, MemoryOrder.Release);

                fres_opt match {
                    Option.Some(fres) => {
                        let still_live = atomic_load_ordered(bus.stop_flag^, MemoryOrder.Acquire) == 0
                            && !is_cancelled()
                            && atomic_load_ordered(bus.latest_job_seq^, MemoryOrder.Acquire) == job.job_seq
                            && atomic_load_ordered(bus.latest_source_rev^, MemoryOrder.Acquire) == job.source_rev;
                        if still_live {
                            let done_ns = time.monotonic_ns();
                            let _ = atomic_fetch_add_ordered(bus.jobs_completed^, 1i64, MemoryOrder.Relaxed);
                            push_coalesced_result(bus, BgSearchResult {
                                job_seq: job.job_seq,
                                receipt: job.receipt,
                                source_rev: job.source_rev,
                                doc_a_gen: job.doc_a_gen,
                                doc_b_gen: job.doc_b_gen,
                                submitted_ns: job.submitted_ns,
                                completed_ns: done_ns,
                                filter_result: fres,
                            });
                        } else {
                            let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_in_flight^, 1i64, MemoryOrder.Relaxed);
                        }
                    }
                    Option.None() => {
                        let _ = atomic_fetch_add_ordered(bus.jobs_cancelled_in_flight^, 1i64, MemoryOrder.Relaxed);
                    }
                };
            }
            Option.None() => {
                // Zero-CPU park until a new InstallSnapshot, RunQuery, or Shutdown/close arrives.
                bus.cmd_chan.recv() match {
                    Option.None() => { break; }
                    Option.Some(cmd) => {
                        apply_bg_search_command(bus, cmd, active_snap~, has_snap~, pending_job~, stopping~);
                    }
                };
            }
        };
    }

    bus.result_chan.close();
    return bus.stats();
}

// ============================================================================
// 5. Shared Cross-Platform InspectorCore
// ============================================================================

// Single-source-of-truth declarative label resolvers (W1): declared ONCE and consumed
// directly by `u.bound_btn` / `u.controlled_switch` (eliminates 3x duplicate label branches!).
fn resolve_theme_btn_label(dark_i: i64, compact_i: i64) -> [u8]^ {
    if compact_i != 0 {
        return if dark_i != 0 { "浅色" } else { "深色" };
    }
    return if dark_i != 0 { "切换浅色" } else { "切换深色" };
}

fn resolve_only_diff_label(compact_i: i64, single_i: i64) -> [u8]^ {
    if single_i != 0 {
        return if compact_i != 0 { "仅标记" } else { "仅看录制标记" };
    }
    return if compact_i != 0 { "仅差异" } else { "仅看差异" };
}

pub struct InspectorCore {
    // Recordings, Mode, Error State & Bilateral Offline First-Diff Engine
    pub mode: CompareMode,
    pub doc_a: zui_data.ReplayDocument,
    pub doc_b: zui_data.ReplayDocument,
    pub path_a: string.String,
    pub path_b: string.String,
    pub protected_prefs_path: string.String,
    pub protected_ppm_path: string.String,
    pub path_match_policy: PathMatchPolicy,
    pub diff_report: zui_data.DiffReport,
    pub has_error: bool,
    pub error_banner: string.String,
    pub query_coord: zui_data.AsyncQueryCoordinator,
    pub vlist: zui_data.VirtualList,
    pub visible_entries: Vec<zui_data.VisibleRowEntry>,
    pub filtered_indices: Vec<i64>,
    pub filtered_keys: Vec<zui_abi.InstanceKey>,
    pub list_order_rev: u64,
    pub list_scroll_y: f64,

    // Real Background Search State & Version/Close Gating (G9.11)
    pub search_exec_mode: SearchExecutionMode,
    pub async_search_threshold: i64,
    pub bg_search_attached: bool,
    pub search_in_flight: bool,
    pub search_snapshot_dirty: bool,
    pub closing: bool,
    pub next_bg_job_seq: i64,
    pub active_bg_job_seq: i64,
    pub bg_test_delay_ms: u64,
    pub last_sent_snapshot_rev: i64,
    pub pending_bg_snapshot: Option<zui_data.BilateralSearchSnapshot>,
    pub pending_bg_job: Option<BgSearchJob>,
    pub cached_search_snapshot: zui_data.BilateralSearchSnapshot,
    pub async_jobs_submitted: u64,
    pub async_results_accepted: u64,
    pub async_stale_query_discards: u64,
    pub async_stale_source_discards: u64,
    pub async_close_discards: u64,
    pub last_snapshot_copy_bytes: i64,
    pub total_query_copy_bytes: i64,

    // Real Reactive Graph (`Sig` -> `Calc` & W1 Declarative Bindings — single source of truth!)
    pub core_root: zui_core.Root,
    pub ui_scope: zui_core.ScopeHandle,
    pub graph: zui_core.ReactiveGraph,
    pub sig_dark_theme: zui_core.SigHandle,
    pub sig_compact_width: zui_core.SigHandle,
    pub sig_only_diff: zui_core.SigHandle,
    pub sig_single_file_mode: zui_core.SigHandle,
    pub sig_theme_disabled: zui_core.SigHandle,
    pub sig_theme_btn_w: zui_core.SigHandle,
    pub sig_theme_btn_h: zui_core.SigHandle,
    pub sig_only_diff_w: zui_core.SigHandle,
    pub calc_theme_id: zui_core.CalcHandle,
    pub sig_selected_step: zui_core.SigHandle,
    pub sig_active_tab: zui_core.SigHandle,
    pub sig_source_rev: zui_core.SigHandle,
    pub source_rev: i64,
    pub calc_detail_key: zui_core.CalcHandle,
    pub applied_theme_id: i64,
    pub applied_detail_identity: DetailContentIdentity,
    pub last_detail_width: i64,
    pub last_detail_compact: bool,

    // Stable Business-Key & Event-Instance Selection (`KeySel` + `InstanceKey`)
    pub selection: zui_core.KeySel,
    pub selected_key: zui_abi.ItemKey,
    pub selected_instance_key: zui_abi.InstanceKey,
    pub selected_step: i64,

    // Persistent Controls, Focus, Actions, Gestures & Shared Text Editors
    pub search_editor: zui_controls.SharedTextEditor,
    pub swap_editor: zui_controls.SharedTextEditor,
    pub focus: zui_controls.FocusManager,
    pub return_focus_is_dynamic: bool,
    pub return_focus_node_id: u64,
    pub return_focus_binding: zui_abi.BindingId,
    pub return_focus_instance_key: zui_abi.InstanceKey,
    pub router: zui_controls.ActionRouter,
    pub arena: zui_controls.GestureArena,
    pub tree: zui_controls.ControlTree,
    pub tree_built: bool,
    pub allocated_row_slots: i64,
    pub build_round: u64,

    // Fine-Grained Dirty Flags & Real Cost Counters
    pub dirty_tree: bool,
    pub dirty_layout: bool,
    pub dirty_paint: bool,
    pub dirty_semantics: bool,
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
    pub partial_text_updates: u64,
    pub semantics_updates: u64,
    pub detail_text_updates: u64,
    pub detail_text_skips: u64,
    pub binding_paint_only_updates: u64,
    pub binding_layout_updates: u64,
    pub binding_zss_reparses: u64,
    pub pending_text_relayout_ids: Vec<u64>,

    // Style, Theme, Fonts, Text, Timeline, Semantics & DevTools
    pub styles: zui_style.StyleRegistry,
    pub themes: zui_style.ThemeRegistry,
    pub fonts: zui_text.FontRegistry,
    pub unicode: zui_text.UnicodeProvider,
    pub raster_cache: zui_text.GlyphRasterCache,
    pub timeline: zui_timeline.TimelineView,
    pub a11y_tree: zui_host.SemanticsTree,
    pub diag: zui_devtools.DiagRecorder,
    pub inspect_index: zui_devtools.InspectIndex,

    // Plain Local UI State (only properties with downstream reactive Calc use Sig!)
    pub split_ratio: f64,
    pub dark_theme: bool,
    pub filter_panel_open: bool,
    pub only_diff: bool,
    pub only_recorded_flag: bool,
    pub only_failed: bool,
    pub active_tab: u32,
    pub popup_open: bool,
    pub swap_bar_open: bool,
    pub form_submit_count: u64,
    pub last_copied_location: string.String,
    pub last_output_seq: u64,

    // Stable Persistent Control Handles
    pub toolbar_el: zui_controls.El,
    pub search_el: zui_controls.El,
    pub filter_toggle_el: zui_controls.El,
    pub locate_diff_el: zui_controls.El,
    pub swap_btn_el: zui_controls.El,
    pub copy_loc_el: zui_controls.El,
    pub theme_btn_el: zui_controls.El,
    pub popup_btn_el: zui_controls.El,
    pub badge_el: zui_controls.El,
    pub error_banner_el: zui_controls.El,
    pub swap_bar_el: zui_controls.El,
    pub swap_input_el: zui_controls.El,
    pub swap_submit_el: zui_controls.El,
    pub swap_cancel_el: zui_controls.El,
    pub filter_bar_el: zui_controls.El,
    pub only_diff_el: zui_controls.El,
    pub only_failed_el: zui_controls.El,
    pub filter_hint_el: zui_controls.El,
    pub split_el: zui_controls.El,
    pub left_pane_el: zui_controls.El,
    pub empty_list_el: zui_controls.El,
    pub tab_overview_btn_el: zui_controls.El,
    pub tab_diff_btn_el: zui_controls.El,
    pub tabs_el: zui_controls.El,
    pub ov_t1_el: zui_controls.El,
    pub ov_t2_el: zui_controls.El,
    pub ov_t3_el: zui_controls.El,
    pub ov_t4_el: zui_controls.El,
    pub df_t1_el: zui_controls.El,
    pub df_t2_el: zui_controls.El,
    pub df_t3_el: zui_controls.El,
    pub df_t4_el: zui_controls.El,
    pub popup_el: zui_controls.El,
    pub popup_close_el: zui_controls.El,
    pub row_slot_els: Vec<zui_controls.El>,
    pub row_slot_node_ids: Vec<u64>,
    pub visible_row_els: Vec<zui_controls.El>,
    pub visible_row_steps: Vec<i64>,
    pub visible_row_instances: Vec<zui_abi.InstanceKey>,
    pub last_sync_bindings_scanned: i64,
    pub last_sync_dirty_signals: i64,
    pub last_sync_total_bindings: i64,
    pub last_sync_buckets_scanned: i64,
    pub last_sync_used_incremental: bool,
}

impl InspectorCore {
    pub fn new(driver: zui_host.HostDriver~) -> InspectorCore {
        return InspectorCore.new_with_fonts(driver, zui_text.FontRegistry.with_procedural_fallback());
    }

    pub fn new_with_fonts(driver: zui_host.HostDriver~, fonts: zui_text.FontRegistry) -> InspectorCore {
        let root = driver.root;
        let vp = driver.env.viewport;

        let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
        let doc_b = build_demo_candidate_b();
        let diff_report = zui_data.compare_recordings(doc_a^, doc_b^);

        let search_sid = driver.mint_text_session_id(1u32);
        let search_binding = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
        let search_editor = zui_controls.SharedTextEditor.open(search_sid, search_binding, "", false);

        let swap_sid = driver.mint_text_session_id(2u32);
        let swap_binding = zui_abi.BindingId.new(root, 2u32, 1u64, 1u64);
        let swap_editor = zui_controls.SharedTextEditor.open(swap_sid, swap_binding, "", false);

        let lm = compute_responsive_layout(vp, 0.46, true, false, false);
        let timeline = build_bilateral_timeline(doc_a^, doc_b^, diff_report^, true, lm.timeline_rect);

        var first_key = zui_abi.ItemKey.invalid();
        var first_inst = zui_abi.InstanceKey.invalid();
        var first_step: i64 = -1;
        var sel = zui_core.KeySel.new();
        if doc_a.len() > 0 {
            first_step = 0;
            first_key = doc_a.events.at(0).item_key;
            let proj = zui_data.bilateral_projection_id(doc_a.source_gen, doc_b.source_gen);
            first_inst = doc_a.event_instance_key(0, 1u32, proj);
            let _ = sel.select_single(first_key);
        }

        // Real ReactiveGraph: single-source-of-truth signals for Calc & W1 Declarative Bindings!
        var core_root = zui_core.Root.new(root.id, root.gen);
        let ui_scope = core_root.create_scope(core_root.root_scope()) match {
            .ok(s) => s,
            .err(_) => core_root.root_scope(),
        };
        let tm_init = zui_style.compute_toolbar_metrics(vp.w);

        var graph = zui_core.ReactiveGraph.new(1u64);
        let sig_dark_theme = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_compact_width = graph.create_sig_bool(tm_init.is_compact()) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_only_diff = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_single_file_mode = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_theme_disabled = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_theme_btn_w = graph.create_sig_f64(tm_init.btn_theme_w) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_theme_btn_h = graph.create_sig_f64(tm_init.toolbar_h) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_only_diff_w = graph.create_sig_f64(tm_init.checkbox_diff_w) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        var theme_in: Vec<zui_core.DepTarget> = Vec.new();
        theme_in.push(zui_core.DepTarget.Sig(sig_dark_theme));
        let calc_theme_id = graph.create_calc(calc_theme_id_fn, theme_in, 1) match {
            .ok(h) => h,
            .err(_) => zui_core.CalcHandle.invalid(),
        };

        let sig_selected_step = graph.create_sig_i64(first_step) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_active_tab = graph.create_sig_i64(i64(tab_key_overview())) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_source_rev = graph.create_sig_i64(1) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        var det_in: Vec<zui_core.DepTarget> = Vec.new();
        det_in.push(zui_core.DepTarget.Sig(sig_selected_step));
        det_in.push(zui_core.DepTarget.Sig(sig_active_tab));
        det_in.push(zui_core.DepTarget.Sig(sig_source_rev));
        let calc_detail_key = graph.create_calc(calc_detail_trigger_fn, det_in, 2) match {
            .ok(h) => h,
            .err(_) => zui_core.CalcHandle.invalid(),
        };

        var router = zui_controls.ActionRouter.new();
        router.find_action_id = act_focus_search();

        var qcoord = zui_data.AsyncQueryCoordinator.new(root, 1u64);
        qcoord.sync_source_gens(doc_a.source_gen, doc_b.source_gen);

        let inv_el = zui_controls.El.invalid();

        var core = InspectorCore {
            mode: CompareMode.BuiltinDemo,
            doc_a: doc_a,
            doc_b: doc_b,
            path_a: string.empty(),
            path_b: string.empty(),
            protected_prefs_path: string.empty(),
            protected_ppm_path: string.empty(),
            path_match_policy: PathMatchPolicy.Auto,
            diff_report: diff_report,
            has_error: false,
            error_banner: string.empty(),
            query_coord: qcoord,
            vlist: zui_data.VirtualList.new_fixed(30.0, 2, 4),
            visible_entries: Vec.new(),
            filtered_indices: Vec.new(),
            filtered_keys: Vec.new(),
            list_order_rev: 0u64,
            list_scroll_y: 0.0,
            search_exec_mode: SearchExecutionMode.Auto,
            async_search_threshold: default_async_search_threshold(),
            bg_search_attached: false,
            search_in_flight: false,
            search_snapshot_dirty: true,
            closing: false,
            next_bg_job_seq: 0i64,
            active_bg_job_seq: 0i64,
            bg_test_delay_ms: 0u64,
            last_sent_snapshot_rev: 0i64,
            pending_bg_snapshot: Option.None(),
            pending_bg_job: Option.None(),
            cached_search_snapshot: zui_data.BilateralSearchSnapshot.empty(),
            async_jobs_submitted: 0u64,
            async_results_accepted: 0u64,
            async_stale_query_discards: 0u64,
            async_stale_source_discards: 0u64,
            async_close_discards: 0u64,
            last_snapshot_copy_bytes: 0,
            total_query_copy_bytes: 0,
            core_root: core_root,
            ui_scope: ui_scope,
            graph: graph,
            sig_dark_theme: sig_dark_theme,
            sig_compact_width: sig_compact_width,
            sig_only_diff: sig_only_diff,
            sig_single_file_mode: sig_single_file_mode,
            sig_theme_disabled: sig_theme_disabled,
            sig_theme_btn_w: sig_theme_btn_w,
            sig_theme_btn_h: sig_theme_btn_h,
            sig_only_diff_w: sig_only_diff_w,
            calc_theme_id: calc_theme_id,
            sig_selected_step: sig_selected_step,
            sig_active_tab: sig_active_tab,
            sig_source_rev: sig_source_rev,
            source_rev: 1,
            calc_detail_key: calc_detail_key,
            applied_theme_id: 0,
            applied_detail_identity: DetailContentIdentity.empty(),
            last_detail_width: -1,
            last_detail_compact: false,
            selection: sel,
            selected_key: first_key,
            selected_instance_key: first_inst,
            selected_step: first_step,
            search_editor: search_editor,
            swap_editor: swap_editor,
            focus: zui_controls.FocusManager.new(),
            return_focus_is_dynamic: false,
            return_focus_node_id: 0u64,
            return_focus_binding: zui_abi.BindingId.invalid(),
            return_focus_instance_key: zui_abi.InstanceKey.invalid(),
            router: router,
            arena: zui_controls.GestureArena.new(),
            tree: empty_control_tree(root),
            tree_built: false,
            allocated_row_slots: 0,
            build_round: 0u64,
            dirty_tree: true,
            dirty_layout: true,
            dirty_paint: true,
            dirty_semantics: true,
            tree_rebuilds: 0u64,
            layout_runs: 0u64,
            paint_runs: 0u64,
            partial_text_updates: 0u64,
            semantics_updates: 0u64,
            detail_text_updates: 0u64,
            detail_text_skips: 0u64,
            binding_paint_only_updates: 0u64,
            binding_layout_updates: 0u64,
            binding_zss_reparses: 0u64,
            pending_text_relayout_ids: Vec.new(),
            styles: zui_style.StyleRegistry.new(),
            themes: zui_style.ThemeRegistry.new(),
            fonts: fonts,
            unicode: zui_text.UnicodeProvider.builtin(),
            raster_cache: zui_text.GlyphRasterCache.new(2097152),
            timeline: timeline,
            a11y_tree: zui_host.SemanticsTree.new(root),
            diag: zui_devtools.DiagRecorder.new(128, true),
            inspect_index: zui_devtools.InspectIndex.new(root, zui_abi.OutputSeq { seq: 0u64 }),
            split_ratio: 0.46,
            dark_theme: true,
            filter_panel_open: true,
            only_diff: false,
            only_recorded_flag: false,
            only_failed: false,
            active_tab: tab_key_overview(),
            popup_open: false,
            swap_bar_open: false,
            form_submit_count: 0u64,
            last_copied_location: string.empty(),
            last_output_seq: 0u64,
            toolbar_el: inv_el,
            search_el: inv_el,
            filter_toggle_el: inv_el,
            locate_diff_el: inv_el,
            swap_btn_el: inv_el,
            copy_loc_el: inv_el,
            theme_btn_el: inv_el,
            popup_btn_el: inv_el,
            badge_el: inv_el,
            error_banner_el: inv_el,
            swap_bar_el: inv_el,
            swap_input_el: inv_el,
            swap_submit_el: inv_el,
            swap_cancel_el: inv_el,
            filter_bar_el: inv_el,
            only_diff_el: inv_el,
            only_failed_el: inv_el,
            filter_hint_el: inv_el,
            split_el: inv_el,
            left_pane_el: inv_el,
            empty_list_el: inv_el,
            tab_overview_btn_el: inv_el,
            tab_diff_btn_el: inv_el,
            tabs_el: inv_el,
            ov_t1_el: inv_el,
            ov_t2_el: inv_el,
            ov_t3_el: inv_el,
            ov_t4_el: inv_el,
            df_t1_el: inv_el,
            df_t2_el: inv_el,
            df_t3_el: inv_el,
            df_t4_el: inv_el,
            popup_el: inv_el,
            popup_close_el: inv_el,
            row_slot_els: Vec.new(),
            row_slot_node_ids: Vec.new(),
            visible_row_els: Vec.new(),
            visible_row_steps: Vec.new(),
            visible_row_instances: Vec.new(),
            last_sync_bindings_scanned: 0,
            last_sync_dirty_signals: 0,
            last_sync_total_bindings: 0,
            last_sync_buckets_scanned: 0,
            last_sync_used_incremental: false,
        };

        core.run_filter_sync(driver);
        core.sync_ui_if_needed(driver);
        return core;
    }

    // ========================================================================
    // Bilateral Step Lookup & Present-Key Helpers (UI-1)
    // ========================================================================

    pub fn bilateral_total_steps(self^) -> i64 {
        if self.mode.is_dual() && self.doc_b.is_present() {
            return zui_abi.i64_max(self.doc_a.len(), self.doc_b.len());
        }
        return self.doc_a.len();
    }

    pub fn present_key_for_step(self^, step: i64) -> zui_abi.ItemKey {
        if step < 0 { return zui_abi.ItemKey.invalid(); }
        if step < self.doc_a.len() {
            return self.doc_a.events.at(step).item_key;
        }
        if self.mode.is_dual() && self.doc_b.is_present() && step < self.doc_b.len() {
            return self.doc_b.events.at(step).item_key;
        }
        return zui_abi.ItemKey.invalid();
    }

    pub fn present_instance_key_for_step(self^, step: i64) -> zui_abi.InstanceKey {
        if step < 0 { return zui_abi.InstanceKey.invalid(); }
        let pos = self.find_filtered_pos(step);
        if pos >= 0 {
            return self.visible_entries.as_slice()[pos].instance_key;
        }
        let proj = zui_data.bilateral_projection_id(self.doc_a.source_gen, self.doc_b.source_gen);
        if step < self.doc_a.len() {
            return self.doc_a.event_instance_key(step, 1u32, proj);
        }
        if self.mode.is_dual() && self.doc_b.is_present() && step < self.doc_b.len() {
            return self.doc_b.event_instance_key(step, 1u32, proj);
        }
        return zui_abi.InstanceKey.invalid();
    }

    pub fn find_step_by_instance_key(self^, inst: zui_abi.InstanceKey) -> i64 {
        if !inst.is_valid() { return -1; }
        let entries = self.visible_entries.as_slice();
        var i: i64 = 0;
        while i < entries.len() {
            if entries[i].instance_key.eq(inst) {
                return entries[i].step_index;
            }
            i += 1;
        }
        let s_a = self.doc_a.find_index_by_instance(inst.item, inst.occurrence);
        if s_a >= 0 { return s_a; }
        if self.mode.is_dual() && self.doc_b.is_present() {
            let s_b = self.doc_b.find_index_by_instance(inst.item, inst.occurrence);
            if s_b >= 0 { return s_b; }
        }
        return -1;
    }

    pub fn find_step_by_item_key(self^, key: zui_abi.ItemKey) -> i64 {
        if !key.is_valid() { return -1; }
        let s_a = self.doc_a.find_step_by_key(key);
        if s_a >= 0 { return s_a; }
        if self.mode.is_dual() && self.doc_b.is_present() {
            let s_b = self.doc_b.find_step_by_key(key);
            if s_b >= 0 { return s_b; }
        }
        return -1;
    }

    fn format_row_title(self^, entry: zui_data.VisibleRowEntry) -> Vec<u8> {
        var out: Vec<u8> = Vec.new();
        if entry.has_a && entry.step_index < self.doc_a.len() {
            if self.mode.is_dual() && !entry.has_b {
                push_bytes(out~, "[仅A] ");
            }
            push_bytes(out~, string.as_bytes(self.doc_a.events.at(entry.step_index).title^));
        } else if entry.has_b && entry.step_index < self.doc_b.len() {
            push_bytes(out~, "[仅B] ");
            push_bytes(out~, string.as_bytes(self.doc_b.events.at(entry.step_index).title^));
        }
        return out;
    }

    fn bump_source_rev(self~) {
        self.source_rev += 1;
        let _ = self.graph.set_i64(self.sig_source_rev, self.source_rev);
        self.search_snapshot_dirty = true;
        self.pending_bg_snapshot = Option.None();
        self.cached_search_snapshot = zui_data.BilateralSearchSnapshot.empty();
        self.pending_bg_job = Option.None();
        self.search_in_flight = false;
    }

    fn clear_selection_state(self~) {
        self.selected_step = -1;
        self.selected_key = zui_abi.ItemKey.invalid();
        self.selected_instance_key = zui_abi.InstanceKey.invalid();
        self.selection = zui_core.KeySel.new();
        let _ = self.graph.set_i64(self.sig_selected_step, -1);
    }

    // ========================================================================
    // UI-1: Strict External Recording Loading, Single-File Mode & Safe Swap-B
    // ========================================================================

    pub fn load_external_pair(self~, driver: zui_host.HostDriver~, path_a: [u8]^, path_b: [u8]^) -> LoadOutcome {
        let res_a = zui_data.load_recording_file_checked(path_a, 1u64, self.doc_a.source_gen + 1u64);
        let res_b = zui_data.load_recording_file_checked(path_b, 2u64, self.doc_b.source_gen + 1u64);
        let st_a = res_a.status;
        let st_b = res_b.status;

        self.mode = CompareMode.DualCompare;
        self.path_a = zui_data.string_from_bytes_lossless(path_a);
        self.path_b = zui_data.string_from_bytes_lossless(path_b);
        self.doc_a = res_a.doc;
        self.doc_b = res_b.doc;
        self.bump_source_rev();
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);
        self.query_coord.sync_source_gens(self.doc_a.source_gen, self.doc_b.source_gen);

        let had_err = !st_a.is_ok() || !st_b.is_ok();
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, had_err, self.swap_bar_open);
        self.timeline = build_bilateral_timeline(self.doc_a^, self.doc_b^, self.diff_report^, true, lm.timeline_rect);

        if !st_a.is_ok() {
            let msg = format_load_error("读取录制 A 失败", path_a, st_a, res_a.found_version, res_a.error_line, res_a.error_field, false);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.clear_selection_state();
            self.run_filter_sync(driver);
            self.mark_layout_dirty(driver);
            let code = if st_a.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome {
                ok: false,
                error_code: code,
                status_a: st_a,
                status_b: st_b,
                error_line: res_a.error_line,
                error_field: res_a.error_field,
                preserved_previous: false,
                message: msg,
            };
        }

        if !st_b.is_ok() {
            let msg = format_load_error("读取录制 B 失败", path_b, st_b, res_b.found_version, res_b.error_line, res_b.error_field, false);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.clear_selection_state();
            self.run_filter_sync(driver);
            self.mark_layout_dirty(driver);
            let code = if st_b.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome {
                ok: false,
                error_code: code,
                status_a: st_a,
                status_b: st_b,
                error_line: res_b.error_line,
                error_field: res_b.error_field,
                preserved_previous: false,
                message: msg,
            };
        }

        self.has_error = false;
        self.error_banner = string.empty();
        self.clear_selection_state();
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: st_a,
            status_b: st_b,
            error_line: 0,
            error_field: 0,
            preserved_previous: false,
            message: string.empty(),
        };
    }

    pub fn load_single_recording(self~, driver: zui_host.HostDriver~, path_a: [u8]^) -> LoadOutcome {
        let res_a = zui_data.load_recording_file_checked(path_a, 1u64, self.doc_a.source_gen + 1u64);
        let st_a = res_a.status;

        self.mode = CompareMode.SingleFile;
        self.path_a = zui_data.string_from_bytes_lossless(path_a);
        self.path_b = string.empty();
        self.doc_a = res_a.doc;
        self.doc_b = zui_data.ReplayDocument.empty_missing();
        self.bump_source_rev();
        self.diff_report = zui_data.DiffReport {
            status: zui_data.DiffStatus.NoDiff(),
            compared_steps: 0,
            total_diff_steps: 0,
            diffs: Vec.new(),
        };
        self.query_coord.sync_source_gens(self.doc_a.source_gen, 0u64);

        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, !st_a.is_ok(), self.swap_bar_open);
        self.timeline = build_bilateral_timeline(self.doc_a^, self.doc_b^, self.diff_report^, false, lm.timeline_rect);

        if !st_a.is_ok() {
            let msg = format_load_error("读取单录制 A 失败", path_a, st_a, res_a.found_version, res_a.error_line, res_a.error_field, false);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.clear_selection_state();
            self.run_filter_sync(driver);
            self.mark_layout_dirty(driver);
            let code = if st_a.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome {
                ok: false,
                error_code: code,
                status_a: st_a,
                status_b: zui_data.LoadRecordingStatus.Ok,
                error_line: res_a.error_line,
                error_field: res_a.error_field,
                preserved_previous: false,
                message: msg,
            };
        }

        self.has_error = false;
        self.error_banner = string.empty();
        self.clear_selection_state();
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: st_a,
            status_b: zui_data.LoadRecordingStatus.Ok,
            error_line: 0,
            error_field: 0,
            preserved_previous: false,
            message: string.empty(),
        };
    }

    pub fn set_protected_output_paths(self~, prefs_path: [u8]^, ppm_path: [u8]^) {
        self.protected_prefs_path = zui_data.string_from_bytes_lossless(prefs_path);
        self.protected_ppm_path = zui_data.string_from_bytes_lossless(ppm_path);
    }

    pub fn set_path_match_policy(self~, policy: PathMatchPolicy) {
        self.path_match_policy = policy;
    }

    // Strict swap-B: rejects PathConflict, MissingFile, IncompatibleVersion, UnrecognizedFormat, AND MalformedRow
    // BEFORE mutating current snapshot so previous valid pair stays 100% intact and usable!
    // On success, resolves ONE canonical target for selection, detail, timeline, semantics, and return-focus (P0-1).
    pub fn swap_recording_b(self~, driver: zui_host.HostDriver~, path_b: [u8]^) -> LoadOutcome {
        let cwd = current_working_dir_bytes();
        let conf = check_output_path_conflicts_with_policy(
            cwd.as_slice(),
            self.path_match_policy,
            "",
            "",
            path_b,
            string.as_bytes(self.protected_prefs_path^),
            string.as_bytes(self.protected_ppm_path^),
        );
        if !conf.ok {
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(conf.message^);
            self.mark_layout_dirty(driver);
            return LoadOutcome {
                ok: false,
                error_code: 5,
                status_a: zui_data.LoadRecordingStatus.Ok,
                status_b: zui_data.LoadRecordingStatus.UnrecognizedFormat,
                error_line: 0,
                error_field: 0,
                preserved_previous: true,
                message: conf.message,
            };
        }

        let res_b = zui_data.load_recording_file_checked(path_b, 2u64, self.doc_b.source_gen + 1u64);
        let st_b = res_b.status;
        if !st_b.is_ok() {
            let msg = format_load_error("替换录制 B 失败", path_b, st_b, res_b.found_version, res_b.error_line, res_b.error_field, true);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.mark_layout_dirty(driver);
            let code = if st_b.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome {
                ok: false,
                error_code: code,
                status_a: zui_data.LoadRecordingStatus.Ok,
                status_b: st_b,
                error_line: res_b.error_line,
                error_field: res_b.error_field,
                preserved_previous: true,
                message: msg,
            };
        }

        // Capture business intent BEFORE mutating doc_b / projection_id!
        let prev_step = self.selected_step;
        let prev_key = self.selected_key;
        let prev_occ = self.selected_instance_key.occurrence;
        let prev_pos = self.find_filtered_pos(prev_step);
        let prev_was_a_event = if prev_pos >= 0 && prev_pos < self.visible_entries.len() {
            self.visible_entries.as_slice()[prev_pos].has_a
        } else {
            prev_step >= 0 && prev_step < self.doc_a.len()
        };
        let was_sel_visible = self.is_selected_row_currently_visible(driver.*^);
        let prev_scroll_y = self.list_scroll_y;

        self.mode = CompareMode.DualCompare;
        self.path_b = zui_data.string_from_bytes_lossless(path_b);
        self.doc_b = res_b.doc;
        self.bump_source_rev();
        self.has_error = false;
        self.error_banner = string.empty();
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);
        self.query_coord.sync_source_gens(self.doc_a.source_gen, self.doc_b.source_gen);

        let tl_rect = self.timeline.viewport;
        self.timeline = build_bilateral_timeline(self.doc_a^, self.doc_b^, self.diff_report^, true, tl_rect);

        // Rebuild filtered entries with the new projection_id, keeping scroll clamped to valid range.
        self.run_filter_sync_with_scroll(driver, prev_scroll_y, true);

        // Resolve ONE canonical target step for the new model:
        // 1. If a new first diff exists and is visible in current filtered results, jump to it.
        // 2. Otherwise, if previous selection belonged to surviving side A, re-resolve its new InstanceKey.
        //    (B-only events from the replaced recording MUST NOT inherit the same index from new B!)
        // 3. Otherwise fall back to the first visible entry, or clear selection if empty.
        var target_step: i64 = -1;
        var should_scroll = false;
        let new_first = self.diff_report.first_diff_step();
        if new_first >= 0 && self.find_filtered_pos(new_first) >= 0 {
            target_step = new_first;
            should_scroll = true;
        } else if prev_was_a_event {
            let entries = self.visible_entries.as_slice();
            var j: i64 = 0;
            while j < entries.len() {
                let ent = entries[j];
                if ent.has_a && ent.item_key.eq(prev_key) && ent.occurrence == prev_occ {
                    target_step = ent.step_index;
                    break;
                }
                j += 1;
            }
            if target_step < 0 && prev_step >= 0 {
                let p2 = self.find_filtered_pos(prev_step);
                if p2 >= 0 && p2 < entries.len() && entries[p2].has_a {
                    target_step = prev_step;
                }
            }
            should_scroll = was_sel_visible;
        }

        if target_step < 0 && self.filtered_indices.len() > 0 {
            target_step = self.filtered_indices.as_slice()[0];
            should_scroll = false;
        }

        // Apply the single resolved target atomically across selection, InstanceKey, timeline, and detail!
        if target_step >= 0 {
            let _ = self.apply_resolved_selection(driver, target_step, should_scroll);
        } else {
            self.clear_selection_state();
            self.timeline.focused_index = -1;
            self.timeline.selected_index = -1;
        }

        // Re-bind pending dynamic return-focus target to the new projection's resolved InstanceKey
        // so closing the swap bar (or pressing Space) targets the EXACT same resolved event!
        if self.return_focus_is_dynamic {
            self.return_focus_instance_key = self.selected_instance_key;
        } else if self.focus.focused_instance_key.is_valid() {
            // If a list row was directly focused when swap_recording_b was invoked programmatically,
            // sync focus to the newly resolved instance on next layout/restore.
            self.return_focus_is_dynamic = true;
            self.return_focus_instance_key = self.selected_instance_key;
        }

        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: zui_data.LoadRecordingStatus.Ok,
            status_b: st_b,
            error_line: 0,
            error_field: 0,
            preserved_previous: false,
            message: string.empty(),
        };
    }

    // ========================================================================
    // Dirty Flag Helpers & Preferences
    // ========================================================================

    pub fn mark_layout_dirty(self~, driver: zui_host.HostDriver~) {
        self.dirty_layout = true;
        self.dirty_paint = true;
        self.dirty_semantics = true;
        driver.mark_layout_dirty();
    }

    pub fn mark_paint_dirty(self~, driver: zui_host.HostDriver~) {
        self.dirty_paint = true;
        driver.mark_paint_dirty();
    }

    pub fn mark_semantics_dirty(self~, driver: zui_host.HostDriver~) {
        self.dirty_semantics = true;
        self.dirty_paint = true;
        driver.mark_paint_dirty();
    }

    fn is_selected_row_currently_visible(self^, driver: zui_host.HostDriver^) -> bool {
        let sel_pos = self.find_filtered_pos(self.selected_step);
        if sel_pos < 0 {
            return false;
        }
        let screen_h = self.effective_list_screen_h(driver);
        let row_top = f64(sel_pos) * 30.0;
        let row_bottom = row_top + 30.0;
        return row_top < self.list_scroll_y + screen_h && row_bottom > self.list_scroll_y;
    }

    pub fn on_viewport_resized(self~, driver: zui_host.HostDriver~, width: f64, height: f64) {
        if width < 320.0 || height < 240.0 { return; }
        let was_selected_visible = self.is_selected_row_currently_visible(driver.*^);
        driver.on_viewport_changed(width, height, driver.env.scale);
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if lm.visible_row_capacity > self.allocated_row_slots {
            self.dirty_tree = true;
        }

        // Preserve previously-visible active row on shrink without overriding intentional off-screen user scroll!
        let new_screen_h = f64(lm.visible_row_capacity) * 30.0;
        let total_h = f64(self.filtered_keys.len()) * 30.0;
        let max_scroll = zui_abi.f64_max(0.0, total_h - new_screen_h);
        self.list_scroll_y = zui_abi.f64_clamp(self.list_scroll_y, 0.0, max_scroll);
        if was_selected_visible {
            let sel_pos = self.find_filtered_pos(self.selected_step);
            if sel_pos >= 0 {
                let row_top = f64(sel_pos) * 30.0;
                let row_bottom = row_top + 30.0;
                if row_top < self.list_scroll_y {
                    self.list_scroll_y = zui_abi.f64_clamp(row_top, 0.0, max_scroll);
                } else if row_bottom > self.list_scroll_y + new_screen_h {
                    self.list_scroll_y = zui_abi.f64_clamp(row_bottom - new_screen_h, 0.0, max_scroll);
                }
            }
        }
        let _ = self.vlist.sync_viewport(self.list_scroll_y, new_screen_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
    }

    // Single-owner signal authority helpers (`self.graph` owns `sig_dark_theme` & `sig_only_diff`!).
    pub fn is_dark_theme(self^) -> bool {
        return self.graph.get_bool(self.sig_dark_theme) match { .ok(v) => v, .err(_) => true };
    }

    pub fn is_only_diff(self^) -> bool {
        return self.graph.get_bool(self.sig_only_diff) match { .ok(v) => v, .err(_) => false };
    }

    fn mirror_compat_fields_from_signals(self~) {
        self.dark_theme = self.is_dark_theme();
        self.only_diff = self.is_only_diff();
    }

    pub fn set_dark_theme(self~, dark: bool) {
        let _ = self.graph.set_bool(self.sig_dark_theme, dark);
        self.mirror_compat_fields_from_signals();
    }

    pub fn set_only_diff(self~, only_diff: bool) {
        let _ = self.graph.set_bool(self.sig_only_diff, only_diff);
        self.mirror_compat_fields_from_signals();
    }

    pub fn save_prefs(self^) -> InspectorPrefs {
        return InspectorPrefs {
            split_ratio: self.split_ratio,
            dark_theme: self.is_dark_theme(),
            only_diff: self.is_only_diff(),
            only_recorded_flag: self.only_recorded_flag,
            only_failed: self.only_failed,
            filter_panel_open: self.filter_panel_open,
            active_tab: self.active_tab,
        };
    }

    pub fn restore_prefs(self~, driver: zui_host.HostDriver~, prefs: InspectorPrefs) {
        self.split_ratio = zui_abi.f64_clamp(prefs.split_ratio, 0.30, 0.70);
        self.only_recorded_flag = prefs.only_recorded_flag;
        self.only_failed = prefs.only_failed;
        self.filter_panel_open = prefs.filter_panel_open;
        self.active_tab = prefs.active_tab;
        let _ = self.graph.begin_batch();
        let _ = self.graph.set_bool(self.sig_dark_theme, prefs.dark_theme);
        let _ = self.graph.set_bool(self.sig_only_diff, prefs.only_diff);
        let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
        let _ = self.graph.end_batch();
        self.mirror_compat_fields_from_signals();
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
    }

    // ========================================================================
    // Bilateral Filtering, Non-Overscan Screen Viewport & Visible-List Selection
    // ========================================================================

    pub fn current_pair_filter(self^) -> zui_data.PairFilterOptions {
        let od = self.is_only_diff();
        let use_compare_diff = self.mode.is_dual() && od;
        let use_rec_flag = if self.mode.is_single_file() { od || self.only_recorded_flag } else { self.only_recorded_flag };
        return zui_data.PairFilterOptions.from_bytes(
            self.search_editor.committed_bytes(),
            use_compare_diff,
            use_rec_flag,
            self.only_failed,
            zui_data.category_mask_all(),
        );
    }

    pub fn current_query_filter(self^) -> zui_data.QueryFilter {
        return zui_data.QueryFilter.from_bytes(
            self.search_editor.committed_bytes(),
            self.is_only_diff(),
            self.only_failed,
            zui_data.category_mask_all(),
        );
    }

    pub fn set_search_execution_mode(self~, mode: SearchExecutionMode) {
        self.search_exec_mode = mode;
        if !mode.eq(SearchExecutionMode.ForceSyncSnapshot) {
            self.cached_search_snapshot = zui_data.BilateralSearchSnapshot.empty();
        }
        if self.bg_search_attached && self.should_use_bg_snapshot() && self.last_sent_snapshot_rev != self.source_rev {
            self.search_snapshot_dirty = true;
        }
    }

    pub fn set_async_search_threshold(self~, threshold: i64) {
        self.async_search_threshold = if threshold > 0 { threshold } else { 0 };
        if self.bg_search_attached && self.should_use_bg_snapshot() && self.last_sent_snapshot_rev != self.source_rev {
            self.search_snapshot_dirty = true;
        }
    }

    pub fn attach_bg_search(self~, attached: bool) {
        self.bg_search_attached = attached;
        self.pending_bg_snapshot = Option.None();
        self.last_sent_snapshot_rev = 0i64;
        if attached {
            self.search_snapshot_dirty = true;
        } else {
            self.pending_bg_job = Option.None();
            self.search_in_flight = false;
        }
    }

    pub fn begin_close(self~) {
        self.closing = true;
        self.pending_bg_snapshot = Option.None();
        self.pending_bg_job = Option.None();
        self.search_in_flight = false;
        self.query_coord.cancel();
    }

    pub fn should_use_bg_snapshot(self^) -> bool {
        if !self.bg_search_attached || self.closing {
            return false;
        }
        return self.search_exec_mode match {
            SearchExecutionMode.ForceAsync => true,
            SearchExecutionMode.Auto => self.bilateral_total_steps() > self.async_search_threshold,
            _ => false,
        };
    }

    pub fn should_dispatch_bg_search(self^) -> bool {
        return self.should_use_bg_snapshot();
    }

    pub fn take_pending_bg_job(self~) -> Option<BgSearchJob> {
        return replace(self.pending_bg_job, Option.None());
    }

    pub fn set_search_query(self~, driver: zui_host.HostDriver~, query_utf8: [u8]^) {
        let _ = self.search_editor.set_text(query_utf8, self.last_output_seq * 16667u64);
        self.request_filter_update(driver);
    }

    pub fn request_filter_update(self~, driver: zui_host.HostDriver~) {
        if self.closing {
            return;
        }
        if self.search_exec_mode.eq(SearchExecutionMode.ForceSyncSnapshot) {
            self.run_filter_sync_snapshot(driver);
            return;
        }
        if !self.should_dispatch_bg_search() {
            self.run_filter_sync(driver);
            return;
        }
        let qf = self.current_query_filter();
        let receipt = self.query_coord.submit_pair(qf, self.doc_a.source_gen, self.doc_b.source_gen);
        let opts = self.current_pair_filter();
        self.next_bg_job_seq += 1i64;
        let seq = self.next_bg_job_seq;
        self.active_bg_job_seq = seq;
        self.total_query_copy_bytes += string.as_bytes(opts.query_text^).len() + 64;
        self.pending_bg_job = Option.Some(BgSearchJob {
            job_seq: seq,
            receipt: receipt,
            opts: opts,
            source_rev: self.source_rev,
            doc_a_gen: self.doc_a.source_gen,
            doc_b_gen: self.doc_b.source_gen,
            result_rev: self.list_order_rev + 1u64,
            submitted_ns: time.monotonic_ns(),
            test_delay_ms: self.bg_test_delay_ms,
        });
        self.search_in_flight = true;
        self.async_jobs_submitted += 1u64;
        // Keep the UI responsive immediately (search box text / checkbox visual feedback).
        self.mark_paint_dirty(driver);
    }

    pub fn apply_bg_search_result(
        self~,
        driver: zui_host.HostDriver~,
        res: BgSearchResult,
    ) -> zui_data.CompleteOutcome {
        // Gate 1: Never publish after window close begins.
        if self.closing {
            self.async_close_discards += 1u64;
            return zui_data.CompleteOutcome.DiscardedCancelled;
        }
        // Gate 2: Reject results computed against an older recording A/B snapshot (`source_rev` + source gens).
        if res.source_rev != self.source_rev
            || res.doc_a_gen != self.doc_a.source_gen
            || res.doc_b_gen != self.doc_b.source_gen
        {
            self.query_coord.stale_discard_count += 1u64;
            self.async_stale_source_discards += 1u64;
            return zui_data.CompleteOutcome.DiscardedStale;
        }
        // Gate 3: Strict monotonic query ticket gating via AsyncQueryCoordinator.
        let outcome = self.query_coord.complete_pair(
            res.receipt,
            res.filter_result.matched_indices,
            res.doc_a_gen,
            res.doc_b_gen,
        );
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.visible_entries = res.filter_result.rows;
            self.search_in_flight = false;
            self.async_results_accepted += 1u64;
            self.apply_committed_query_to_vlist_inner(driver, self.list_scroll_y, false);
        } else {
            self.async_stale_query_discards += 1u64;
        }
        return outcome;
    }

    pub fn submit_async_query(self~, filter: zui_data.QueryFilter) -> zui_data.QueryReceipt {
        return self.query_coord.submit_pair(filter, self.doc_a.source_gen, self.doc_b.source_gen);
    }

    pub fn complete_async_query(
        self~,
        driver: zui_host.HostDriver~,
        receipt: zui_data.QueryReceipt,
        filter: zui_data.QueryFilter^,
    ) -> zui_data.CompleteOutcome {
        let opts = zui_data.PairFilterOptions.from_bytes(
            string.as_bytes(filter.query_text^),
            self.mode.is_dual() && filter.only_diff,
            self.mode.is_single_file() && filter.only_diff,
            filter.only_failed,
            filter.category_mask,
        );
        let fres = zui_data.filter_replay_pair_bilateral(
            self.doc_a^,
            self.doc_b^,
            self.diff_report^,
            opts^,
            self.list_order_rev + 1u64,
        );
        let outcome = self.query_coord.complete_pair(
            receipt,
            fres.matched_indices,
            self.doc_a.source_gen,
            self.doc_b.source_gen,
        );
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.visible_entries = fres.rows;
            self.apply_committed_query_to_vlist(driver);
        }
        return outcome;
    }

    pub fn run_filter_sync_snapshot(self~, driver: zui_host.HostDriver~) {
        if !self.cached_search_snapshot.is_valid() || self.cached_search_snapshot.source_rev != self.source_rev {
            self.cached_search_snapshot = zui_data.build_bilateral_search_snapshot(
                self.doc_a^,
                self.doc_b^,
                self.diff_report^,
                self.source_rev,
            );
            self.last_snapshot_copy_bytes = self.cached_search_snapshot.estimated_bytes();
        }
        let qf = self.current_query_filter();
        let receipt = self.query_coord.submit_pair(qf, self.doc_a.source_gen, self.doc_b.source_gen);
        let opts = self.current_pair_filter();
        let fres = zui_data.filter_search_snapshot_sync(
            self.cached_search_snapshot^,
            opts^,
            self.list_order_rev + 1u64,
        );
        let outcome = self.query_coord.complete_pair(
            receipt,
            fres.matched_indices,
            self.doc_a.source_gen,
            self.doc_b.source_gen,
        );
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.visible_entries = fres.rows;
            self.search_in_flight = false;
            self.apply_committed_query_to_vlist_inner(driver, self.list_scroll_y, false);
        }
    }

    pub fn run_filter_sync(self~, driver: zui_host.HostDriver~) {
        self.run_filter_sync_with_scroll(driver, self.list_scroll_y, false);
    }

    fn run_filter_sync_with_scroll(self~, driver: zui_host.HostDriver~, preserved_scroll_y: f64, keep_scroll_override: bool) {
        let _ = self.graph.set_bool(self.sig_single_file_mode, self.mode.is_single_file());
        let qf = self.current_query_filter();
        let receipt = self.query_coord.submit_pair(qf, self.doc_a.source_gen, self.doc_b.source_gen);
        let opts = self.current_pair_filter();
        let fres = zui_data.filter_replay_pair_bilateral(
            self.doc_a^,
            self.doc_b^,
            self.diff_report^,
            opts^,
            self.list_order_rev + 1u64,
        );
        let outcome = self.query_coord.complete_pair(
            receipt,
            fres.matched_indices,
            self.doc_a.source_gen,
            self.doc_b.source_gen,
        );
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.visible_entries = fres.rows;
            self.search_in_flight = false;
            self.apply_committed_query_to_vlist_inner(driver, preserved_scroll_y, keep_scroll_override);
        }
    }

    fn effective_list_screen_h(self^, driver: zui_host.HostDriver^) -> f64 {
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if self.allocated_row_slots > 0 {
            let max_rows = zui_abi.i64_min(lm.visible_row_capacity, self.allocated_row_slots);
            return f64(max_rows) * 30.0;
        }
        return f64(lm.visible_row_capacity) * 30.0;
    }

    fn apply_committed_query_to_vlist(self~, driver: zui_host.HostDriver~) {
        self.apply_committed_query_to_vlist_inner(driver, self.list_scroll_y, false);
    }

    fn apply_committed_query_to_vlist_inner(
        self~,
        driver: zui_host.HostDriver~,
        preserved_scroll_y: f64,
        keep_scroll_override: bool,
    ) {
        let anchor = if self.filtered_keys.len() > 0 && !keep_scroll_override {
            self.vlist.capture_anchor(self.filtered_keys.as_slice())
        } else {
            zui_data.ViewportAnchor.empty()
        };

        self.filtered_indices.truncate(0);
        self.filtered_keys.truncate(0);
        let entries = self.visible_entries.as_slice();
        let _ = self.filtered_indices.reserve(entries.len());
        let _ = self.filtered_keys.reserve(entries.len());
        var i: i64 = 0;
        while i < entries.len() {
            let ent = entries[i];
            self.filtered_indices.push(ent.step_index);
            self.filtered_keys.push(ent.instance_key);
            i += 1;
        }
        self.list_order_rev += 1u64;

        let screen_h = self.effective_list_screen_h(driver.*^);
        let total_h = f64(self.filtered_keys.len()) * 30.0;
        let max_scroll = zui_abi.f64_max(0.0, total_h - screen_h);
        if keep_scroll_override {
            self.list_scroll_y = zui_abi.f64_clamp(preserved_scroll_y, 0.0, max_scroll);
        } else if anchor.valid && self.filtered_keys.len() > 0 {
            let res = self.vlist.resolve_anchor(anchor, self.filtered_keys.as_slice(), screen_h);
            self.list_scroll_y = res.new_scroll_y;
        } else {
            self.list_scroll_y = 0.0;
        }
        let _ = self.vlist.sync_viewport(self.list_scroll_y, screen_h, self.list_order_rev, self.filtered_keys.as_slice());

        // Selection strictly obeys visible filtered results (UI-1 & P0-1):
        // When `selected_step` survives, ALWAYS re-sync `selected_instance_key` (fresh projection_id!)
        // and timeline focus without forcing scroll.
        if !keep_scroll_override {
            if self.filtered_indices.len() == 0 {
                self.clear_selection_state();
                self.timeline.focused_index = -1;
                self.timeline.selected_index = -1;
            } else {
                let cur_pos = self.find_filtered_pos(self.selected_step);
                if cur_pos < 0 {
                    let first_vis = self.filtered_indices.as_slice()[0];
                    let _ = self.apply_resolved_selection(driver, first_vis, true);
                } else {
                    let _ = self.apply_resolved_selection(driver, self.selected_step, false);
                }
            }
        }

        self.mark_layout_dirty(driver);
    }

    pub fn find_filtered_pos(self^, step: i64) -> i64 {
        let fi = self.filtered_indices.as_slice();
        var i: i64 = 0;
        while i < fi.len() {
            if fi[i] == step { return i; }
            i += 1;
        }
        return -1;
    }

    pub fn reverse_filtered_order(self~, driver: zui_host.HostDriver~) {
        let n = self.filtered_indices.len();
        if n <= 1 { return; }
        let idx_s = self.filtered_indices.as_mut_slice();
        let key_s = self.filtered_keys.as_mut_slice();
        let ent_s = self.visible_entries.as_mut_slice();
        var l: i64 = 0;
        var r = n - 1;
        while l < r {
            let ti = idx_s[l];
            idx_s[l] = idx_s[r];
            idx_s[r] = ti;
            let tk = key_s[l];
            key_s[l] = key_s[r];
            key_s[r] = tk;
            let te = ent_s[l];
            ent_s[l] = ent_s[r];
            ent_s[r] = te;
            l += 1;
            r -= 1;
        }
        self.list_order_rev += 1u64;
        let screen_h = self.effective_list_screen_h(driver.*^);
        let _ = self.vlist.sync_viewport(self.list_scroll_y, screen_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
    }

    pub fn scroll_list_by(self~, driver: zui_host.HostDriver~, dy: f64) -> bool {
        let screen_h = self.effective_list_screen_h(driver.*^);
        let total_h = f64(self.filtered_keys.len()) * 30.0;
        let max_scroll = zui_abi.f64_max(0.0, total_h - screen_h);
        let next_y = zui_abi.f64_clamp(self.list_scroll_y + dy, 0.0, max_scroll);
        if zui_abi.f64_abs(next_y - self.list_scroll_y) < 0.1 {
            return false;
        }
        self.list_scroll_y = next_y;
        let _ = self.vlist.sync_viewport(self.list_scroll_y, screen_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
        return true;
    }

    // Apply a resolved visible step atomically across selection, fresh InstanceKey, timeline, and optional scroll.
    fn apply_resolved_selection(self~, driver: zui_host.HostDriver~, step: i64, scroll_into_view: bool) -> bool {
        let pos = self.find_filtered_pos(step);
        if pos < 0 {
            return false;
        }
        let ent = self.visible_entries.as_slice()[pos];
        let key = ent.item_key;
        self.selected_step = step;
        self.selected_key = key;
        self.selected_instance_key = ent.instance_key;
        let _ = self.selection.select_single(key);
        let _ = self.graph.set_i64(self.sig_selected_step, step);

        // Synchronize bottom TimelineView playhead & focus with selected step!
        if step >= 0 && step < self.timeline.items.len() {
            self.timeline.focused_index = step;
            self.timeline.selected_index = step;
            let ts = f64(self.timeline.items.as_slice()[step].start_us);
            self.timeline.set_playhead(ts);
            self.timeline.center_on_time(ts);
        }

        let screen_h = self.effective_list_screen_h(driver.*^);
        if scroll_into_view {
            let total_h = f64(self.filtered_keys.len()) * 30.0;
            let max_scroll = zui_abi.f64_max(0.0, total_h - screen_h);
            let row_top = f64(pos) * 30.0;
            let row_bottom = row_top + 30.0;
            if row_top < self.list_scroll_y {
                self.list_scroll_y = zui_abi.f64_clamp(row_top, 0.0, max_scroll);
            } else if row_bottom > self.list_scroll_y + screen_h {
                self.list_scroll_y = zui_abi.f64_clamp(row_bottom - screen_h, 0.0, max_scroll);
            }
        }
        let _ = self.vlist.sync_viewport(self.list_scroll_y, screen_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
        return true;
    }

    // Select a step ONLY if it exists in current visible `filtered_indices` (UI-1 & UI-2)!
    // Scrolls `list_scroll_y` so target row (including last row 519!) is GUARANTEED on-screen!
    pub fn select_step(self~, driver: zui_host.HostDriver~, step: i64) -> bool {
        return self.apply_resolved_selection(driver, step, true);
    }

    pub fn move_selection_in_filtered(self~, driver: zui_host.HostDriver~, delta: i64) -> bool {
        let n = self.filtered_indices.len();
        if n <= 0 {
            return false;
        }
        let cur_pos = self.find_filtered_pos(self.selected_step);
        let next_pos = if cur_pos < 0 {
            if delta >= 0 { 0 } else { n - 1 }
        } else {
            zui_abi.i64_clamp(cur_pos + delta, 0, n - 1)
        };
        let target_step = self.filtered_indices.as_slice()[next_pos];
        if target_step == self.selected_step {
            return false;
        }
        return self.select_step(driver, target_step);
    }

    // Locate global first divergence: switches to Diff tab and selects the step ONLY if it is
    // present in the current filtered results (NEVER leaks hidden step into empty filtered selection!).
    pub fn locate_first_diff(self~, driver: zui_host.HostDriver~) -> i64 {
        let step = self.diff_report.first_diff_step();
        self.active_tab = tab_key_diff();
        let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
        if step < 0 || step >= self.bilateral_total_steps() {
            self.mark_layout_dirty(driver);
            return -1;
        }
        // Only update list selection when step is in current visible results!
        if self.find_filtered_pos(step) >= 0 {
            let _ = self.select_step(driver, step);
        } else {
            // Keep timeline centered on global first diff for visual inspection while list selection stays honest!
            if step < self.timeline.items.len() {
                self.timeline.focused_index = step;
                let ts = f64(self.timeline.items.as_slice()[step].start_us);
                self.timeline.set_playhead(ts);
                self.timeline.center_on_time(ts);
            }
            self.mark_layout_dirty(driver);
        }
        let _ = self.diag.record_action(
            self.last_output_seq * 16667u64,
            driver.root,
            self.locate_diff_el.node_id,
            self.present_key_for_step(step),
            "locate_first_diff",
            zui_devtools.SensitivityLevel.Public,
        );
        return step;
    }

    pub fn drag_split_pane(self~, driver: zui_host.HostDriver~, total_width: f64, delta_px: f64) -> zui_style.SplitPanes {
        var cfg = zui_style.SplitConfig.horizontal(self.split_ratio);
        cfg.drag_delta = delta_px;
        cfg.first_min = 120.0;
        cfg.second_min = 120.0;
        let panes = zui_style.compute_split_panes(total_width, cfg);
        self.split_ratio = panes.effective_ratio;
        self.mark_layout_dirty(driver);
        return panes;
    }

    pub fn format_selected_location(self^) -> string.String {
        var buf: Vec<u8> = Vec.new();
        if self.selected_step < 0 || !self.selected_key.is_valid() {
            push_bytes(buf~, "replay://empty");
            return zui_data.string_from_bytes_lossless(buf.as_slice());
        }
        push_bytes(buf~, "replay://step/");
        push_i64(buf~, self.selected_step);
        push_bytes(buf~, "?item_id=");
        push_u64(buf~, self.selected_key.item_id);
        if self.diff_report.first_diff_step() == self.selected_step {
            push_bytes(buf~, "&first_diff=1");
        }
        return zui_data.string_from_bytes_lossless(buf.as_slice());
    }

    // ========================================================================
    // Focus Return (Key-Aware) & Unified Command Dispatcher (UI-2)
    // ========================================================================

    pub fn focused_node_id(self^) -> u64 {
        return self.focus.focused_node_id;
    }

    pub fn focused_item_key(self^) -> zui_abi.ItemKey {
        return self.focus.focused_item_key;
    }

    pub fn is_search_focused(self^) -> bool {
        return self.search_el.node_id != 0u64 && self.focus.focused_node_id == self.search_el.node_id;
    }

    pub fn is_swap_input_focused(self^) -> bool {
        return self.swap_bar_open && self.swap_input_el.node_id != 0u64 && self.focus.focused_node_id == self.swap_input_el.node_id;
    }

    fn preferred_list_focus_node_id(self^) -> u64 {
        let rows = self.visible_row_els.as_slice();
        let steps = self.visible_row_steps.as_slice();
        var i: i64 = 0;
        while i < rows.len() && i < steps.len() {
            if steps[i] == self.selected_step {
                return rows[i].node_id;
            }
            i += 1;
        }
        if rows.len() > 0 {
            return rows[0].node_id;
        }
        return self.locate_diff_el.node_id;
    }

    fn focus_control_id(self~, node_id: u64) -> bool {
        if node_id == 0u64 { return false; }
        let idx = self.tree.find_index_by_node_id(node_id);
        if idx >= 0 && self.focus.can_focus(self.tree^, idx) {
            return self.focus.focus_node(self.tree~, node_id);
        }
        return false;
    }

    pub fn focused_instance_key(self^) -> zui_abi.InstanceKey {
        return self.focus.focused_instance_key;
    }

    fn save_return_focus_target(
        self~,
        prev_nid: u64,
        prev_inst: zui_abi.InstanceKey,
        prev_binding: zui_abi.BindingId,
    ) {
        if prev_inst.is_valid() {
            self.return_focus_is_dynamic = true;
            self.return_focus_instance_key = prev_inst;
            self.return_focus_node_id = 0u64;
            self.return_focus_binding = zui_abi.BindingId.invalid();
            return;
        }
        if prev_nid != 0u64 && prev_nid != self.search_el.node_id && prev_nid != self.swap_input_el.node_id {
            self.return_focus_is_dynamic = false;
            self.return_focus_node_id = prev_nid;
            self.return_focus_binding = prev_binding;
            self.return_focus_instance_key = zui_abi.InstanceKey.invalid();
        } else if self.return_focus_node_id == 0u64 && !self.return_focus_instance_key.is_valid() {
            self.return_focus_is_dynamic = true;
            self.return_focus_instance_key = self.selected_instance_key;
            self.return_focus_node_id = 0u64;
            self.return_focus_binding = zui_abi.BindingId.invalid();
        }
    }

    // Checked return-focus restoration (P0 #3):
    // - Syncs pending virtual list layout first so newly filtered visible rows are mounted!
    // - For dynamic rows: NEVER reuses an old `node_id`; falls back target_instance -> selected_instance -> first visible row -> stable control!
    // - For static controls: requires exact `BindingId` match!
    fn restore_focus_to_return_target(self~, driver: zui_host.HostDriver~) -> u64 {
        if self.dirty_layout {
            self.sync_ui_if_needed(driver);
        }
        let _ = self.focus.restore_focus_checked(
            self.tree~,
            self.return_focus_is_dynamic,
            self.return_focus_instance_key,
            self.selected_instance_key,
            self.return_focus_node_id,
            self.return_focus_binding,
            self.locate_diff_el.node_id,
        );
        return self.focus.focused_node_id;
    }

    pub fn focus_search_box(self~, driver: zui_host.HostDriver~) -> bool {
        let prev = self.focus.focused_node_id;
        let prev_inst = self.focus.focused_instance_key;
        let prev_b = self.focus.focused_binding;
        self.save_return_focus_target(prev, prev_inst, prev_b);
        let ok = self.focus_control_id(self.search_el.node_id);
        if ok {
            // Focus-only change: updates live semantics independently WITHOUT full layout!
            self.mark_semantics_dirty(driver);
        }
        return ok;
    }

    pub fn open_swap_b_bar(self~, driver: zui_host.HostDriver~) {
        let prev = self.focus.focused_node_id;
        let prev_inst = self.focus.focused_instance_key;
        let prev_b = self.focus.focused_binding;
        self.save_return_focus_target(prev, prev_inst, prev_b);
        self.swap_bar_open = true;
        let _ = self.swap_editor.set_text("", self.last_output_seq * 16667u64);
        // Unhide swap bar immediately so focus_control_id succeeds without running an extra layout pass!
        let _ = self.tree.set_node_hidden(self.swap_bar_el.node_id, false);
        let _ = self.focus_control_id(self.swap_input_el.node_id);
        self.mark_layout_dirty(driver);
    }

    pub fn close_swap_b_bar(self~, driver: zui_host.HostDriver~) {
        self.swap_bar_open = false;
        let _ = self.tree.set_node_hidden(self.swap_bar_el.node_id, true);
        let _ = self.restore_focus_to_return_target(driver);
        self.mark_layout_dirty(driver);
    }

    // Unified command handler shared by Mouse, Keyboard, Shortcuts, Touch, and Accessibility!
    pub fn apply_dispatched_action(
        self~,
        driver: zui_host.HostDriver~,
        act: zui_controls.DispatchedAction,
        timestamp_ns: u64,
    ) -> InputResult {
        var res = InputResult.none();
        if !zui_controls.action_status_is_ok(act.status) {
            return res;
        }
        res.handled = true;
        res.activated_action_id = act.action_id;

        if act.action_id == act_focus_search() {
            let _ = self.focus_search_box(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_filter_bar() {
            self.filter_panel_open = !self.filter_panel_open;
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_only_diff() {
            // Single-owner signal authority: mutate ONLY `sig_only_diff`, run lightweight post-action sync
            // so a second click in the same input batch reads the live confirmed `checked` state, and route
            // filter execution through `request_filter_update` (sync below threshold / BgSearchBus in async mode)!
            self.set_only_diff(!self.is_only_diff());
            self.sync_bindings_after_action(driver);
            self.request_filter_update(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_recorded_flag() {
            self.only_recorded_flag = !self.only_recorded_flag;
            self.request_filter_update(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_only_failed() {
            self.only_failed = !self.only_failed;
            self.request_filter_update(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_locate_first_diff() {
            let _ = self.locate_first_diff(driver);
            // Move focus to selected event instance if visible (without triggering a redundant extra layout!)
            if self.selected_instance_key.is_valid() {
                if !self.focus.focus_by_instance_key(self.tree~, self.selected_instance_key) {
                    let _ = self.focus_control_id(self.preferred_list_focus_node_id());
                }
            }
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_open_swap_b() {
            self.open_swap_b_bar(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_submit_swap_b() {
            let path_copy = zui_data.string_from_bytes_lossless(self.swap_editor.committed_bytes());
            let _ = self.swap_recording_b(driver, string.as_bytes(path_copy^));
            self.swap_bar_open = false;
            let _ = self.tree.set_node_hidden(self.swap_bar_el.node_id, true);
            let _ = self.restore_focus_to_return_target(driver);
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_cancel_swap_b() {
            self.close_swap_b_bar(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_copy_location() {
            let loc = self.format_selected_location();
            self.last_copied_location = zui_data.clone_string_safe(loc^);
            res.wants_clipboard_copy = true;
            res.needs_redraw = false;
            return res;
        }
        if act.action_id == act_toggle_theme() {
            // Single-owner signal authority: ONLY flip `sig_dark_theme`, then immediately run
            // lightweight post-action binding sync (ZERO full layout, ZERO paint, ZERO tree rebuild!).
            self.set_dark_theme(!self.is_dark_theme());
            self.sync_bindings_after_action(driver);
            self.mark_paint_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_detail_popup() {
            if !self.popup_open {
                let prev = self.focus.focused_node_id;
                let prev_inst = self.focus.focused_instance_key;
                let prev_b = self.focus.focused_binding;
                if prev != 0u64 {
                    self.save_return_focus_target(prev, prev_inst, prev_b);
                } else {
                    self.return_focus_is_dynamic = false;
                    self.return_focus_node_id = self.popup_btn_el.node_id;
                    self.return_focus_binding = self.popup_btn_el.binding;
                    self.return_focus_instance_key = zui_abi.InstanceKey.invalid();
                }
                self.popup_open = true;
                res.wants_popup_open = true;
            } else {
                self.popup_open = false;
                let _ = self.restore_focus_to_return_target(driver);
            }
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_close_popup() {
            self.popup_open = false;
            let _ = self.restore_focus_to_return_target(driver);
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_tab_overview() {
            self.active_tab = tab_key_overview();
            let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_tab_diff() {
            self.active_tab = tab_key_diff();
            let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_search_submit() {
            self.form_submit_count += 1u64;
            self.request_filter_update(driver);
            let _ = self.restore_focus_to_return_target(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_select_event() {
            let step = if act.instance_key.is_valid() {
                self.find_step_by_instance_key(act.instance_key)
            } else {
                self.find_step_by_item_key(act.item_key)
            };
            if step >= 0 && self.select_step(driver, step) {
                res.needs_redraw = true;
                return res;
            }
        }
        let _ = timestamp_ns;
        res.handled = false;
        return res;
    }

    // Unified pointer handler: syncs geometry ONLY if dirty_layout (hit-testing needs live rects!).
    pub fn handle_pointer_event(self~, driver: zui_host.HostDriver~, pe: zui_abi.PointerEvent) -> InputResult {
        if !self.tree_built || self.dirty_tree || self.dirty_layout {
            self.sync_ui_if_needed(driver);
        }
        let prev_focus = self.focus.focused_node_id;
        let prev_inst = self.focus.focused_instance_key;
        let prev_b = self.focus.focused_binding;
        let prev_hover = self.arena.hovered_node_id;

        let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);

        if self.focus.focused_node_id == self.search_el.node_id && prev_focus != self.search_el.node_id {
            self.save_return_focus_target(prev_focus, prev_inst, prev_b);
        }

        if pout.activated {
            return self.apply_dispatched_action(driver, pout.action, pe.timestamp_ns);
        }

        if self.timeline.viewport.contains(pe.pos) {
            let is_down = pe.phase match { zui_abi.PointerPhase.Down => true, _ => false };
            if is_down {
                let idx = self.timeline.pick_index_at(pe.pos.x, pe.pos.y);
                if idx >= 0 && self.select_step(driver, idx) {
                    var r = InputResult.none();
                    r.handled = true;
                    r.needs_redraw = true;
                    return r;
                }
            }
        }

        if self.focus.focused_node_id != prev_focus {
            self.mark_semantics_dirty(driver);
            var r = InputResult.none();
            r.handled = true;
            r.needs_redraw = true;
            return r;
        }
        if self.arena.hovered_node_id != prev_hover {
            self.mark_paint_dirty(driver);
            var r = InputResult.none();
            r.handled = true;
            r.needs_redraw = true;
            return r;
        }
        return InputResult.none();
    }

    // Unified keyboard + UTF-8 text handler: NEVER forces redundant per-keystroke full layout!
    // Batched keystrokes coalesce cleanly into ONE layout+paint at the frame boundary!
    pub fn handle_key_and_text(
        self~,
        driver: zui_host.HostDriver~,
        ke: zui_abi.KeyEvent,
        keysym: u64,
        text_utf8: [u8]^,
    ) -> InputResult {
        if !self.tree_built {
            self.sync_ui_if_needed(driver);
        }
        var res = InputResult.none();
        if !ke.pressed {
            return res;
        }

        // Ctrl+B opens Swap-B bar
        if (ke.modifiers.ctrl || ke.modifiers.meta) && (keysym == 98u64 || keysym == 66u64) {
            let act = zui_controls.DispatchedAction {
                status: zui_controls.ActionStatus.Dispatched,
                source: zui_controls.ActionSource.Shortcut,
                action_id: act_open_swap_b(),
                node_id: self.swap_btn_el.node_id,
                binding: self.swap_btn_el.binding,
                item_key: zui_abi.ItemKey.invalid(),
                instance_key: zui_abi.InstanceKey.invalid(),
                seen_bool: false,
                desired_bool: false,
                optimistic_op_seq: 0u64,
                payload_tag: 100u32,
            };
            return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
        }

        // 1. Focused Swap-B input
        if self.is_swap_input_focused() {
            let is_cancel = ke.intent match { zui_abi.KeyIntent.Cancel => true, _ => false };
            if is_cancel {
                let act = zui_controls.DispatchedAction {
                    status: zui_controls.ActionStatus.Dispatched,
                    source: zui_controls.ActionSource.Keyboard,
                    action_id: act_cancel_swap_b(),
                    node_id: self.swap_cancel_el.node_id,
                    binding: self.swap_cancel_el.binding,
                    item_key: zui_abi.ItemKey.invalid(),
                    instance_key: zui_abi.InstanceKey.invalid(),
                    seen_bool: false,
                    desired_bool: false,
                    optimistic_op_seq: 0u64,
                    payload_tag: 0u32,
                };
                return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
            }
            if text_utf8.len() > 0 && !ke.modifiers.ctrl && !ke.modifiers.alt && !ke.modifiers.meta {
                let _ = self.swap_editor.insert_text(text_utf8, ke.timestamp_ns);
                self.mark_layout_dirty(driver);
                res.handled = true;
                res.needs_redraw = true;
                return res;
            }
            let gesture = driver.mint_gesture_token(ke.timestamp_ns);
            let eout = self.swap_editor.handle_key_event(ke, gesture, driver.services~, self.unicode^);
            eout match {
                zui_controls.EditorKeyOutcome.SubmitRequested => {
                    let act = zui_controls.DispatchedAction {
                        status: zui_controls.ActionStatus.Dispatched,
                        source: zui_controls.ActionSource.Keyboard,
                        action_id: act_submit_swap_b(),
                        node_id: self.swap_submit_el.node_id,
                        binding: self.swap_submit_el.binding,
                        item_key: zui_abi.ItemKey.invalid(),
                        instance_key: zui_abi.InstanceKey.invalid(),
                        seen_bool: false,
                        desired_bool: false,
                        optimistic_op_seq: 0u64,
                        payload_tag: 0u32,
                    };
                    return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
                },
                zui_controls.EditorKeyOutcome.Handled => {
                    self.mark_layout_dirty(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    return res;
                },
                zui_controls.EditorKeyOutcome.ImePreeditCommitted => {
                    self.mark_layout_dirty(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    return res;
                },
                zui_controls.EditorKeyOutcome.CancelHandled => {
                    self.mark_layout_dirty(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    return res;
                },
                _ => {},
            };
        }

        // 2. Focused Search Box
        if self.is_search_focused() {
            if text_utf8.len() > 0 && !ke.modifiers.ctrl && !ke.modifiers.alt && !ke.modifiers.meta {
                let _ = self.search_editor.insert_text(text_utf8, ke.timestamp_ns);
                let _ = self.diag.record_text_session_edit(ke.timestamp_ns, self.search_editor.session^, self.search_editor.committed_bytes());
                self.request_filter_update(driver);
                res.handled = true;
                res.needs_redraw = true;
                return res;
            }
            let gesture = driver.mint_gesture_token(ke.timestamp_ns);
            let eout = self.search_editor.handle_key_event(ke, gesture, driver.services~, self.unicode^);
            let handled_by_ed = eout match {
                zui_controls.EditorKeyOutcome.Handled => {
                    self.request_filter_update(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    true
                },
                zui_controls.EditorKeyOutcome.ImePreeditCommitted => {
                    self.request_filter_update(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    true
                },
                zui_controls.EditorKeyOutcome.CancelHandled => {
                    self.mark_layout_dirty(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    true
                },
                zui_controls.EditorKeyOutcome.SubmitRequested => {
                    let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, false);
                    res = self.apply_dispatched_action(driver, act, ke.timestamp_ns);
                    true
                },
                _ => false,
            };
            if handled_by_ed {
                return res;
            }
            let is_esc = ke.intent match { zui_abi.KeyIntent.Cancel => true, _ => false };
            if is_esc {
                let _ = self.restore_focus_to_return_target(driver);
                self.mark_semantics_dirty(driver);
                res.handled = true;
                res.needs_redraw = true;
                return res;
            }
        }

        // 3. Filtered-list keyboard navigation & layered Escape
        let handled_nav = ke.intent match {
            zui_abi.KeyIntent.ArrowDown => {
                if self.move_selection_in_filtered(driver, 1) {
                    res.handled = true;
                    res.needs_redraw = true;
                }
                true
            },
            zui_abi.KeyIntent.ArrowUp => {
                if self.move_selection_in_filtered(driver, -1) {
                    res.handled = true;
                    res.needs_redraw = true;
                }
                true
            },
            zui_abi.KeyIntent.PageDown => {
                if self.move_selection_in_filtered(driver, 5) {
                    res.handled = true;
                    res.needs_redraw = true;
                }
                true
            },
            zui_abi.KeyIntent.PageUp => {
                if self.move_selection_in_filtered(driver, -5) {
                    res.handled = true;
                    res.needs_redraw = true;
                }
                true
            },
            zui_abi.KeyIntent.Cancel => {
                if self.popup_open {
                    self.popup_open = false;
                    let _ = self.restore_focus_to_return_target(driver);
                    self.mark_layout_dirty(driver);
                } else if self.swap_bar_open {
                    self.close_swap_b_bar(driver);
                } else if self.active_tab == tab_key_diff() {
                    self.active_tab = tab_key_overview();
                    let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
                    if self.dirty_layout {
                        self.sync_ui_if_needed(driver);
                    }
                    if self.selected_instance_key.is_valid() {
                        if !self.focus.focus_by_instance_key(self.tree~, self.selected_instance_key) {
                            let _ = self.focus_control_id(self.preferred_list_focus_node_id());
                        }
                    } else {
                        let _ = self.focus_control_id(self.preferred_list_focus_node_id());
                    }
                    self.mark_layout_dirty(driver);
                } else {
                    let _ = self.restore_focus_to_return_target(driver);
                    self.mark_semantics_dirty(driver);
                }
                res.handled = true;
                res.needs_redraw = true;
                true
            },
            _ => false,
        };
        if handled_nav {
            return res;
        }

        // 4. Unified ActionRouter (Ctrl+F, Tab/Shift+Tab, Space/Enter on focused node!)
        let prev_focus = self.focus.focused_node_id;
        let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, self.search_editor.has_preedit());
        if zui_controls.action_status_is_ok(act.status) {
            return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
        }
        if self.focus.focused_node_id != prev_focus {
            self.mark_semantics_dirty(driver);
            res.handled = true;
            res.needs_redraw = true;
            return res;
        }
        return res;
    }

    pub fn handle_semantics_action(
        self~,
        driver: zui_host.HostDriver~,
        req: zui_host.SemanticsActionRequest,
        timestamp_ns: u64,
    ) -> InputResult {
        if !self.tree_built || self.dirty_layout {
            self.sync_ui_if_needed(driver);
        }
        let act = self.router.dispatch_semantics_action(self.tree~, self.focus~, self.a11y_tree^, req);
        return self.apply_dispatched_action(driver, act, timestamp_ns);
    }

    // ========================================================================
    // Persistent ControlTree Construction & Key-Stable In-Place Reconciliation
    // ========================================================================

    fn build_persistent_tree(self~, driver: zui_host.HostDriver~, lm: LayoutMetrics) {
        self.build_round += 1u64;
        self.tree_rebuilds += 1u64;
        let root = driver.root;
        var u = zui_controls.UiBuilder.begin(root, self.build_round);

        // 1. Toolbar controls
        let sw: i64 = if lm.compact { 120 } else { 200 };
        let bw_sm: i64 = if lm.compact { 46 } else { 64 };
        let bw_md: i64 = if lm.compact { 70 } else { 84 };
        let bw_c: i64 = if lm.compact { 52 } else { 84 };
        let th = i64(zui_abi.f64_floor(lm.toolbar_h));
        let sec_pre = if lm.compact { "Sec px-4" } else { "Sec" };
        let act_pre = if lm.compact { "Act px-4" } else { "Act" };

        let search_tok = make_size_tokens("Ctl", sw, th);
        let search_raw = u.inp(search_tok.as_slice(), "", "搜索事件（中文/编号）", act_search_submit());
        let search_el = u.name(search_raw, "搜索事件");

        let filter_tok = make_size_tokens(sec_pre, bw_sm, th);
        let filter_raw = u.btn(filter_tok.as_slice(), "筛选", act_toggle_filter_bar());
        let filter_exp = u.expanded(filter_raw, self.filter_panel_open);
        let filter_el = u.name(filter_exp, "筛选开关");

        let locate_tok = make_size_tokens(act_pre, bw_md, th);
        let locate_raw = u.btn(locate_tok.as_slice(), "定位首差", act_locate_first_diff());
        let locate_el = u.name(locate_raw, "定位首差");

        let swap_tok = make_size_tokens(sec_pre, bw_sm + 10, th);
        let swap_raw = u.btn(swap_tok.as_slice(), "切换B", act_open_swap_b());
        let swap_btn_el = u.name(swap_raw, "切换录制B");

        let copy_tok = make_size_tokens(sec_pre, bw_c, th);
        let copy_lbl = if lm.compact { "复制" } else { "复制位置" };
        let copy_raw = u.btn(copy_tok.as_slice(), copy_lbl, act_copy_location());
        let copy_el = u.name(copy_raw, "复制位置");

        let tm_build = zui_style.compute_toolbar_metrics(driver.env.viewport.w);
        let _ = self.graph.begin_batch();
        let _ = self.graph.set_bool(self.sig_compact_width, tm_build.is_compact());
        let _ = self.graph.set_bool(self.sig_single_file_mode, self.mode.is_single_file());
        let _ = self.graph.set_f64(self.sig_theme_btn_w, tm_build.btn_theme_w);
        let _ = self.graph.set_f64(self.sig_theme_btn_h, tm_build.toolbar_h);
        let _ = self.graph.set_f64(self.sig_only_diff_w, tm_build.checkbox_diff_w);
        let _ = self.graph.end_batch();

        // W1 Single-Declaration Theme Button: label, a11y name, disabled state, cached ZSS rule,
        // typed continuous width/height, and action declared ONCE!
        let theme_el = u.bound_btn(
            self.graph^,
            self.ui_scope,
            zui_controls.TextSource.derived2(self.sig_dark_theme, self.sig_compact_width, resolve_theme_btn_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.signal(self.sig_theme_disabled),
            "Sec px-6 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis",
            zui_controls.ZssBinding.with_size_sigs(
                zui_style.DynamicStyleParams.with_size(tm_build.btn_theme_w, tm_build.toolbar_h),
                self.sig_theme_btn_w,
                self.sig_theme_btn_h,
            ),
            act_toggle_theme(),
        );

        let pop_tok = make_size_tokens(sec_pre, bw_c, th);
        let pop_lbl = if lm.compact { "弹窗" } else { "详情弹窗" };
        let pop_raw = u.btn(pop_tok.as_slice(), pop_lbl, act_toggle_detail_popup());
        let pop_btn_el = u.name(pop_raw, "详情弹窗");

        let badge_tok = make_size_tokens("", if lm.compact { 84 } else { 110 }, th - 4);
        let badge_el = u.txt(badge_tok.as_slice(), "共 0/0 条");

        let tb_items: [zui_controls.El; 8] = [search_el, filter_el, locate_el, swap_btn_el, copy_el, theme_el, pop_btn_el, badge_el];
        let tb_gap = if lm.compact { "p-4 gap-4 items-center" } else { "p-4 gap-6 items-center" };
        let toolbar = u.row(tb_gap, tb_items[0..8]^);

        // 2. Error Banner
        let err_tok = make_size_tokens("Ctl px-8 py-4", lm.split_w, 30);
        let error_banner_el = u.txt(err_tok.as_slice(), "");

        // 3. Inline Swap-B Path Bar
        let swap_in_w = zui_abi.i64_max(180, lm.split_w - 190);
        let swap_in_tok = make_size_tokens("Ctl", swap_in_w, 30);
        let swap_in_raw = u.inp(swap_in_tok.as_slice(), "", "输入候选录制 B 路径 (.zrec) 后回车", act_submit_swap_b());
        let swap_input_el = u.name(swap_in_raw, "录制B路径输入框");
        let swap_sub_raw = u.btn("Act w-76 h-30", "加载 B", act_submit_swap_b());
        let swap_sub_el = u.name(swap_sub_raw, "确认加载B");
        let swap_can_raw = u.btn("Sec w-64 h-30", "取消", act_cancel_swap_b());
        let swap_can_el = u.name(swap_can_raw, "取消切换B");
        let swap_bar_el = u.row3("Panel px-6 py-2 gap-6 items-center", swap_input_el, swap_sub_el, swap_can_el);

        // 4. Filter Bar — W1 Single-Declaration Controlled `only_diff` Switch!
        let chk_diff_el = u.controlled_switch(
            self.graph^,
            self.ui_scope,
            zui_controls.TextSource.derived2(self.sig_compact_width, self.sig_single_file_mode, resolve_only_diff_label),
            zui_controls.TextSource.same_as_label(),
            zui_controls.ControlledValue.controlled(self.sig_only_diff, act_toggle_only_diff()),
            zui_controls.BoolSource.constant(false),
            "px-4 py-2 fs-13 lh-18",
            zui_controls.ZssBinding.with_size_sigs(
                zui_style.DynamicStyleParams.with_size(tm_build.checkbox_diff_w, 24.0),
                self.sig_only_diff_w,
                zui_core.SigHandle.invalid(),
            ),
        );
        let chk_fail_raw = u.check("w-108 h-24", "仅看失败", self.only_failed, act_toggle_only_failed());
        let chk_fail_el = u.name(chk_fail_raw, "仅看失败");
        let hint_w = zui_abi.i64_max(140, lm.split_w - 252);
        let hint_tok = make_size_tokens("tx-mut", hint_w, 22);
        let hint_text = if lm.compact {
            "比对: 键/类/级/哈希/标题/目标/详情"
        } else {
            zui_data.comparison_scope_description_cn()
        };
        let filter_hint_el = u.txt(hint_tok.as_slice(), hint_text);
        let filter_bar_el = u.row3("px-6 py-2 gap-8 items-center", chk_diff_el, chk_fail_el, filter_hint_el);

        // 5. Left Pane: Stable Key-Reconciled Virtual List Row Pool
        self.row_slot_els.truncate(0);
        self.row_slot_node_ids.truncate(0);
        var left_children: Vec<zui_controls.El> = Vec.new();
        let row_tok = make_size_tokens("Event py-2", lm.left_inner_w, 28);
        var r: i64 = 0;
        while r < lm.visible_row_capacity {
            let row_el = u.list_item(row_tok.as_slice(), zui_abi.ItemKey.invalid(), false, "", act_select_event());
            self.row_slot_els.push(row_el);
            self.row_slot_node_ids.push(row_el.node_id);
            left_children.push(row_el);
            r += 1;
        }
        let empty_tok = make_size_tokens("tx-mut", lm.left_inner_w, 26);
        let empty_list_el = u.txt(empty_tok.as_slice(), "无匹配回放事件（请调整中文搜索词或过滤条件）");
        left_children.push(empty_list_el);
        let left_pane = u.col("Panel p-6 gap-2", left_children.as_slice());

        // 6. Right Pane: Distinct Tabs & Detail Lines
        let tab_ov_raw = u.tab_btn("w-96 h-28", "概览页签", self.active_tab == tab_key_overview(), act_tab_overview());
        let tab_ov_btn = u.name(tab_ov_raw, "概览页签");
        let tab_df_raw = u.tab_btn("w-96 h-28", "差异页签", self.active_tab == tab_key_diff(), act_tab_diff());
        let tab_df_btn = u.name(tab_df_raw, "差异页签");
        let tab_bar = u.row2("gap-8", tab_ov_btn, tab_df_btn);

        let d_tok = make_size_tokens("", lm.right_inner_w, 24);
        let dm_tok = make_size_tokens("tx-mut", lm.right_inner_w, 22);
        let ov_t1 = u.txt(d_tok.as_slice(), "");
        let ov_t2 = u.txt(d_tok.as_slice(), "");
        let ov_t3 = u.txt(dm_tok.as_slice(), "");
        let ov_t4 = u.txt(dm_tok.as_slice(), "");
        let ov_content = u.col4("p-6 gap-4", ov_t1, ov_t2, ov_t3, ov_t4);

        let df_t1 = u.txt(d_tok.as_slice(), "");
        let df_t2 = u.txt(d_tok.as_slice(), "");
        let df_t3 = u.txt(dm_tok.as_slice(), "");
        let df_t4 = u.txt(dm_tok.as_slice(), "");
        let df_content = u.col4("p-6 gap-4", df_t1, df_t2, df_t3, df_t4);

        var tdefs: Vec<zui_controls.TabDef> = Vec.new();
        tdefs.push(zui_controls.TabDef.new(tab_key_overview(), "概览", ov_content));
        tdefs.push(zui_controls.TabDef.new(tab_key_diff(), "差异", df_content));
        let tabs_el = u.tabs("gap-4", self.active_tab, tdefs.as_slice());
        let right_pane = u.col2("Panel p-6 gap-6", tab_bar, tabs_el);

        let split_tok = make_size_tokens("", lm.split_w, lm.split_h);
        let split_el = u.split(split_tok.as_slice(), self.split_ratio, 150.0, 160.0, left_pane, right_pane);

        let main_children: [zui_controls.El; 5] = [toolbar, error_banner_el, swap_bar_el, filter_bar_el, split_el];
        let main_col = u.col("p-8 gap-6", main_children[0..5]^);

        // 7. GM #1 Parent-Relative Detail Popup
        let pop_txt = u.txt("w-210 h-24", "事件详情弹窗（父表面相对锚点）");
        let pop_close_raw = u.btn("Act w-88 h-28", "关闭弹窗", act_close_popup());
        let pop_close = u.name(pop_close_raw, "关闭弹窗");
        let pop_body = u.col2("Panel p-8 gap-6", pop_txt, pop_close);
        let pop_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(zui_abi.f64_max(120.0, f64(lm.split_w) - 240.0), 44.0, 96.0, 32.0));
        let pop_el = u.popup("w-240 h-90", pop_btn_el.node_id, pop_anchor, false, pop_body);

        let root_el = u.stack2("", main_col, pop_el);
        var built = u.finish_build(root_el) match {
            .ok(t) => t,
            .err(_) => empty_control_tree(root),
        };

        self.tree = built;
        self.tree_built = true;
        self.allocated_row_slots = lm.visible_row_capacity;
        self.dirty_tree = false;

        self.toolbar_el = toolbar;
        self.search_el = search_el;
        self.filter_toggle_el = filter_el;
        self.locate_diff_el = locate_el;
        self.swap_btn_el = swap_btn_el;
        self.copy_loc_el = copy_el;
        self.theme_btn_el = theme_el;
        self.popup_btn_el = pop_btn_el;
        self.badge_el = badge_el;
        self.error_banner_el = error_banner_el;
        self.swap_bar_el = swap_bar_el;
        self.swap_input_el = swap_input_el;
        self.swap_submit_el = swap_sub_el;
        self.swap_cancel_el = swap_can_el;
        self.filter_bar_el = filter_bar_el;
        self.only_diff_el = chk_diff_el;
        self.only_failed_el = chk_fail_el;
        self.filter_hint_el = filter_hint_el;
        self.split_el = split_el;
        self.left_pane_el = left_pane;
        self.empty_list_el = empty_list_el;
        self.tab_overview_btn_el = tab_ov_btn;
        self.tab_diff_btn_el = tab_df_btn;
        self.tabs_el = tabs_el;
        self.ov_t1_el = ov_t1;
        self.ov_t2_el = ov_t2;
        self.ov_t3_el = ov_t3;
        self.ov_t4_el = ov_t4;
        self.df_t1_el = df_t1;
        self.df_t2_el = df_t2;
        self.df_t3_el = df_t3;
        self.df_t4_el = df_t4;
        self.popup_el = pop_el;
        self.popup_close_el = pop_close;

        // Align toolbar & filter bar with single shared construction/resize compact chrome rule!
        self.sync_responsive_chrome_in_place(driver.env.viewport.w, lm);

        // Force detail & theme reactive sync on newly built tree
        self.applied_detail_identity = DetailContentIdentity.empty();
        self.last_detail_width = -1;
    }

    // Single unified construction & resize rule for toolbar and filter bar (Workstream B + A):
    // Updates widths, padding, placeholders, and compact/regular Chinese labels IN-PLACE while
    // strictly preserving every mounted control's `node_id` and `BindingId` (zero tree rebuild!).
    fn sync_responsive_chrome_in_place(self~, viewport_w: f64, lm: LayoutMetrics) {
        let tm = zui_style.compute_toolbar_metrics(viewport_w);
        let is_cmp = tm.density.is_compact();
        let th = tm.toolbar_h;
        let sec_pre = tm.button_style_prefix(false);
        let act_pre = tm.button_style_prefix(true);

        let _ = self.tree.set_node_style_tokens(self.toolbar_el.node_id, tm.toolbar_row_tokens());

        let search_tok = zui_style.format_sized_tokens("Ctl", tm.search_w, th);
        let _ = self.tree.set_node_style_tokens(self.search_el.node_id, search_tok.as_slice());
        let search_ph = if is_cmp { "搜索事件/编号" } else { "搜索事件（中文/编号）" };
        let _ = self.tree.set_node_placeholder(self.search_el.node_id, search_ph);

        let filter_tok = zui_style.format_sized_tokens(sec_pre, tm.btn_filter_w, th);
        let _ = self.tree.sync_node_style_and_text_in_place(self.filter_toggle_el.node_id, filter_tok.as_slice(), "筛选");

        let locate_tok = zui_style.format_sized_tokens(act_pre, tm.btn_locate_w, th);
        let locate_lbl = if is_cmp { "首差" } else { "定位首差" };
        let _ = self.tree.sync_node_style_and_text_in_place(self.locate_diff_el.node_id, locate_tok.as_slice(), locate_lbl);

        let swap_tok = zui_style.format_sized_tokens(sec_pre, tm.btn_swap_w, th);
        let swap_lbl = if is_cmp { "换B" } else { "切换B" };
        let _ = self.tree.sync_node_style_and_text_in_place(self.swap_btn_el.node_id, swap_tok.as_slice(), swap_lbl);

        let copy_tok = zui_style.format_sized_tokens(sec_pre, tm.btn_copy_w, th);
        let copy_lbl = if is_cmp { "复制" } else { "复制位置" };
        let _ = self.tree.sync_node_style_and_text_in_place(self.copy_loc_el.node_id, copy_tok.as_slice(), copy_lbl);

        // Theme button & controlled `only_diff` switch are declaratively bound (W1):
        // update ONLY authoritative signals in a single coalesced batch (ZERO duplicate label branches!).
        let _ = self.graph.begin_batch();
        let _ = self.graph.set_bool(self.sig_compact_width, is_cmp);
        let _ = self.graph.set_bool(self.sig_single_file_mode, self.mode.is_single_file());
        let _ = self.graph.set_f64(self.sig_theme_btn_w, tm.btn_theme_w);
        let _ = self.graph.set_f64(self.sig_theme_btn_h, th);
        let _ = self.graph.set_f64(self.sig_only_diff_w, tm.checkbox_diff_w);
        let _ = self.graph.end_batch();

        let pop_tok = zui_style.format_sized_tokens(sec_pre, tm.btn_popup_w, th);
        let pop_lbl = if is_cmp { "弹窗" } else { "详情弹窗" };
        let _ = self.tree.sync_node_style_and_text_in_place(self.popup_btn_el.node_id, pop_tok.as_slice(), pop_lbl);

        let badge_w = zui_abi.f64_max(110.0, tm.badge_avail_width(viewport_w));
        let badge_tok = zui_style.format_sized_tokens("", badge_w, th - 4.0);
        let _ = self.tree.set_node_style_tokens(self.badge_el.node_id, badge_tok.as_slice());

        // Filter bar: identical compact/regular widths and non-truncated labels at launch and on resize!
        let _ = self.tree.set_node_style_tokens(self.filter_bar_el.node_id, tm.filter_bar_row_tokens());

        let fail_chk_lbl = if is_cmp { "仅失败" } else { "仅看失败" };
        let fail_chk_tok = zui_style.format_sized_tokens("", tm.checkbox_fail_w, 24.0);
        let _ = self.tree.sync_node_style_and_text_in_place(self.only_failed_el.node_id, fail_chk_tok.as_slice(), fail_chk_lbl);

        let hint_w = zui_abi.f64_max(140.0, f64(lm.split_w) - tm.checkbox_diff_w - tm.checkbox_fail_w - 32.0);
        let hint_tok = zui_style.format_sized_tokens("tx-mut", hint_w, 22.0);
        let hint_text = if is_cmp {
            "比对: 键/类/级/哈希/标题/目标/详情"
        } else {
            zui_data.comparison_scope_description_cn()
        };
        let _ = self.tree.sync_node_style_and_text_in_place(self.filter_hint_el.node_id, hint_tok.as_slice(), hint_text);
    }

    pub fn current_detail_identity(self^) -> DetailContentIdentity {
        return DetailContentIdentity {
            valid: true,
            source_a_gen: self.doc_a.source_gen,
            source_b_gen: self.doc_b.source_gen,
            source_rev: self.source_rev,
            selected_step: self.selected_step,
            selected_instance: self.selected_instance_key,
            active_tab: self.active_tab,
            mode_tag: self.mode.tag(),
            total_diff_steps: self.diff_report.total_diff_steps,
            first_diff_step: self.diff_report.first_diff_step(),
            has_error: self.has_error,
        };
    }

    // Consume `calc_theme_id` to sync ThemeRegistry ONLY (zero manual button label patching!).
    fn sync_active_theme_from_signal(self~) -> bool {
        let tid = self.graph.eval_calc_i64(self.calc_theme_id) match {
            .ok(v) => v,
            .err(_) => if self.is_dark_theme() { 1 } else { 2 },
        };
        if tid != self.applied_theme_id {
            self.applied_theme_id = tid;
            let _ = self.themes.set_active_by_id(u64(tid));
            return true;
        }
        return false;
    }

    fn sync_detail_texts(self~, lm: LayoutMetrics) {
        let d_tok = make_size_tokens("", lm.right_inner_w, 24);
        let dm_tok = make_size_tokens("tx-mut", lm.right_inner_w, 22);
        let _ = self.tree.set_node_style_tokens(self.ov_t1_el.node_id, d_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.ov_t2_el.node_id, d_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.ov_t3_el.node_id, dm_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.ov_t4_el.node_id, dm_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.df_t1_el.node_id, d_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.df_t2_el.node_id, d_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.df_t3_el.node_id, dm_tok.as_slice());
        let _ = self.tree.set_node_style_tokens(self.df_t4_el.node_id, dm_tok.as_slice());

        let has_sel_a = self.selected_step >= 0 && self.selected_step < self.doc_a.len();
        let has_sel_b = self.selected_step >= 0 && self.mode.is_dual() && self.doc_b.is_present() && self.selected_step < self.doc_b.len();
        if has_sel_a || has_sel_b {
            let sel_ev = if has_sel_a {
                self.doc_a.events.at(self.selected_step)
            } else {
                self.doc_b.events.at(self.selected_step)
            };
            var title_buf: Vec<u8> = Vec.new();
            if self.mode.is_dual() && !has_sel_a {
                push_bytes(title_buf~, "[仅 B 侧] ");
            } else if self.mode.is_dual() && !has_sel_b {
                push_bytes(title_buf~, "[仅 A 侧] ");
            }
            push_bytes(title_buf~, string.as_bytes(sel_ev.title^));

            var ov_tgt_buf: Vec<u8> = Vec.new();
            push_bytes(ov_tgt_buf~, "命中目标: ");
            push_bytes(ov_tgt_buf~, string.as_bytes(sel_ev.hit_target^));

            var ov_hash_buf: Vec<u8> = Vec.new();
            push_bytes(ov_hash_buf~, "步骤 #");
            push_i64(ov_hash_buf~, self.selected_step);
            push_bytes(ov_hash_buf~, " | 键=");
            push_u64(ov_hash_buf~, sel_ev.item_key.item_id);
            push_bytes(ov_hash_buf~, " | 哈希: ");
            push_u64(ov_hash_buf~, sel_ev.state_hash);

            let _ = self.tree.set_node_text(self.ov_t1_el.node_id, title_buf.as_slice());
            let _ = self.tree.set_node_text(self.ov_t2_el.node_id, string.as_bytes(sel_ev.detail^));
            let _ = self.tree.set_node_text(self.ov_t3_el.node_id, ov_tgt_buf.as_slice());
            let _ = self.tree.set_node_text(self.ov_t4_el.node_id, ov_hash_buf.as_slice());
        } else {
            let empty_hdr = if self.bilateral_total_steps() == 0 {
                if self.has_error { "录制读取失败（请查看顶部错误提示）" } else { "当前录制为空（0 条事件）" }
            } else {
                "当前筛选无匹配项"
            };
            let _ = self.tree.set_node_text(self.ov_t1_el.node_id, empty_hdr);
            let _ = self.tree.set_node_text(self.ov_t2_el.node_id, "列表选中与键盘导航严格服从当前可见筛选结果。");
            let _ = self.tree.set_node_text(self.ov_t3_el.node_id, "");
            let _ = self.tree.set_node_text(self.ov_t4_el.node_id, "");
        }

        // Diff tab lines (using bilateral FirstDiffInfo.present_key — NEVER invalid key 0!)
        var diff_l1: Vec<u8> = Vec.new();
        var diff_l2: Vec<u8> = Vec.new();
        var diff_l3: Vec<u8> = Vec.new();
        var diff_l4: Vec<u8> = Vec.new();
        if self.mode.is_single_file() {
            push_bytes(diff_l1~, "单录制查看模式（未加载对照录制 B）");
            push_bytes(diff_l2~, "已加载事件数: ");
            push_i64(diff_l2~, self.doc_a.len());
            push_bytes(diff_l3~, "按 Ctrl+B 或点击“切换B”可加载对照录制进行离线比对。");
        } else {
            self.diff_report.status match {
                zui_data.DiffStatus.NoDiff() => {
                    push_bytes(diff_l1~, "双录制比对结论: 比较字段一致 (NoDiff)");
                    push_bytes(diff_l2~, "已比对步数: ");
                    push_i64(diff_l2~, self.diff_report.compared_steps);
                    push_bytes(diff_l2~, "（只读离线比对，未执行录制动作）");
                },
                zui_data.DiffStatus.FirstDiffAt(info) => {
                    push_bytes(diff_l1~, "首次差异步骤: #");
                    push_i64(diff_l1~, info.step_index);
                    push_bytes(diff_l1~, " (业务键 item_id=");
                    push_u64(diff_l1~, info.present_key.item_id);
                    if !info.has_a {
                        push_bytes(diff_l1~, ", 仅B侧");
                    } else if !info.has_b {
                        push_bytes(diff_l1~, ", 仅A侧");
                    }
                    push_bytes(diff_l1~, ")");
                    push_bytes(diff_l2~, "差异原因: ");
                    push_bytes(diff_l2~, diff_reason_cn(info.reason));
                    push_bytes(diff_l3~, "总差异步数: ");
                    push_i64(diff_l3~, self.diff_report.total_diff_steps);
                    push_bytes(diff_l3~, " / ");
                    push_i64(diff_l3~, self.diff_report.compared_steps);
                    push_bytes(diff_l3~, "（只读离线比对）");
                },
                zui_data.DiffStatus.MissingRecording() => {
                    push_bytes(diff_l1~, "无法比对: 缺少有效录制文件 (MissingRecording)");
                    push_bytes(diff_l2~, string.as_bytes(self.error_banner^));
                },
                zui_data.DiffStatus.IncompatibleFormat(fm) => {
                    push_bytes(diff_l1~, "无法比对: 录制格式不兼容 v");
                    push_u64(diff_l1~, u64(fm.ver_a));
                    push_bytes(diff_l1~, " vs v");
                    push_u64(diff_l1~, u64(fm.ver_b));
                    push_bytes(diff_l2~, string.as_bytes(self.error_banner^));
                },
            };
            let scope_txt = if lm.compact {
                "比对: 键/类/级/哈希/标题/目标/详情"
            } else {
                "比较字段: 键/类别/级别/哈希/标题/目标/详情（只读）"
            };
            push_bytes(diff_l4~, scope_txt);
        }
        let _ = self.tree.set_node_text(self.df_t1_el.node_id, diff_l1.as_slice());
        let _ = self.tree.set_node_text(self.df_t2_el.node_id, diff_l2.as_slice());
        let _ = self.tree.set_node_text(self.df_t3_el.node_id, diff_l3.as_slice());
        let _ = self.tree.set_node_text(self.df_t4_el.node_id, diff_l4.as_slice());
    }

    // Mutate persistent ControlTree nodes in-place with KEY-STABLE virtual list reconciliation!
    fn sync_nodes_in_place(self~, driver: zui_host.HostDriver~, lm: LayoutMetrics) {
        let _ = self.sync_active_theme_from_signal();
        self.sync_responsive_chrome_in_place(driver.env.viewport.w, lm);

        // 1. Search editor text & selection
        let disp_search = self.search_editor.display_text_bytes();
        let _ = self.tree.set_node_text(self.search_el.node_id, disp_search.as_slice());
        self.tree.set_node_selection(self.search_el.node_id, self.search_editor.sel_anchor(), self.search_editor.caret_byte());

        // 2. Toolbar state & badge
        let _ = self.tree.set_node_expanded(self.filter_toggle_el.node_id, self.filter_panel_open);
        var badge_buf: Vec<u8> = Vec.new();
        push_bytes(badge_buf~, "共 ");
        push_i64(badge_buf~, self.filtered_indices.len());
        push_bytes(badge_buf~, "/");
        push_i64(badge_buf~, self.bilateral_total_steps());
        push_bytes(badge_buf~, " 条");
        let _ = self.tree.set_node_text(self.badge_el.node_id, badge_buf.as_slice());

        // 3. Error banner
        let _ = self.tree.set_node_hidden(self.error_banner_el.node_id, !self.has_error);
        if self.has_error {
            let err_tok = make_size_tokens("Ctl px-8 py-4", lm.split_w, 30);
            let _ = self.tree.set_node_style_tokens(self.error_banner_el.node_id, err_tok.as_slice());
            let _ = self.tree.set_node_text(self.error_banner_el.node_id, string.as_bytes(self.error_banner^));
        }

        // 4. Swap-B bar
        let _ = self.tree.set_node_hidden(self.swap_bar_el.node_id, !self.swap_bar_open);
        if self.swap_bar_open {
            let disp_swap = self.swap_editor.display_text_bytes();
            let _ = self.tree.set_node_text(self.swap_input_el.node_id, disp_swap.as_slice());
            self.tree.set_node_selection(self.swap_input_el.node_id, self.swap_editor.sel_anchor(), self.swap_editor.caret_byte());
        }

        // 5. Filter bar visibility & uncontrolled `only_failed` (`only_diff` is W1 declaratively bound!)
        let _ = self.tree.set_node_hidden(self.filter_bar_el.node_id, !self.filter_panel_open);
        let _ = self.tree.set_node_checked(self.only_failed_el.node_id, self.only_failed);

        // 6. Responsive split geometry
        let split_tok = make_size_tokens("", lm.split_w, lm.split_h);
        let _ = self.tree.set_node_style_tokens(self.split_el.node_id, split_tok.as_slice());
        let _ = self.tree.set_node_split_ratio(self.split_el.node_id, self.split_ratio);

        // 7. P0 KEY-STABLE VIRTUAL LIST MOUNTING (uses non-overscan `screen_start..screen_end`!)
        //    Overlapping ItemKeys KEEP their exact node_id & BindingId across scroll;
        //    evicted keys revoke old BindingId -> GestureArena cancels captures -> ZERO focus hijack!
        let max_rows = zui_abi.i64_min(lm.visible_row_capacity, self.allocated_row_slots);
        let screen_h = f64(max_rows) * 30.0;
        let _ = self.vlist.sync_viewport(self.list_scroll_y, screen_h, self.list_order_rev, self.filtered_keys.as_slice());
        var scr_end = zui_abi.i64_min(self.visible_entries.len(), self.vlist.screen_end);
        var scr_start = zui_abi.i64_clamp(self.vlist.screen_start, 0, scr_end);
        if scr_end - scr_start > max_rows {
            if scr_end == self.visible_entries.len() {
                scr_start = zui_abi.i64_max(0, scr_end - max_rows);
            } else {
                scr_end = scr_start + max_rows;
            }
        }

        var desired_instances: Vec<zui_abi.InstanceKey> = Vec.new();
        var k = scr_start;
        while k < scr_end {
            desired_instances.push(self.visible_entries.as_slice()[k].instance_key);
            k += 1;
        }
        let trailing: [u64; 1] = [self.empty_list_el.node_id];
        let rec = self.tree.reconcile_virtual_list_instances(
            self.left_pane_el.node_id,
            self.row_slot_node_ids.as_slice(),
            trailing[0..1]^,
            desired_instances.as_slice(),
        );
        if rec.revoked_bindings.len() > 0 {
            self.arena.cancel_revoked_bindings(self.tree~, rec.revoked_bindings.as_slice());
        }

        let row_tok = make_size_tokens("Event py-2", lm.left_inner_w, 28);
        self.visible_row_els.truncate(0);
        self.visible_row_steps.truncate(0);
        self.visible_row_instances.truncate(0);

        var m: i64 = 0;
        while m < rec.mounted_node_ids.len() && scr_start + m < scr_end {
            let nid = rec.mounted_node_ids.as_slice()[m];
            let entry = self.visible_entries.as_slice()[scr_start + m];
            let is_sel = self.selected_instance_key.is_valid()
                && entry.instance_key.eq(self.selected_instance_key);
            let title_bytes = self.format_row_title(entry);
            let _ = self.tree.set_node_style_tokens(nid, row_tok.as_slice());
            let _ = self.tree.set_node_selected(nid, is_sel);
            let _ = self.tree.set_node_text(nid, title_bytes.as_slice());

            let live_idx = self.tree.find_index_by_node_id(nid);
            if live_idx >= 0 {
                let nd = self.tree.nodes.as_slice()[live_idx]^;
                self.visible_row_els.push(zui_controls.El {
                    root: self.tree.root,
                    node_id: nd.node_id,
                    slot: nd.slot,
                    binding: nd.binding,
                    round: self.tree.round,
                });
                self.visible_row_steps.push(entry.step_index);
                self.visible_row_instances.push(entry.instance_key);
            }
            m += 1;
        }

        let shown_rows = self.visible_row_els.len();
        let _ = self.tree.set_node_hidden(self.empty_list_el.node_id, shown_rows > 0);
        if shown_rows == 0 {
            let emp_msg = if self.bilateral_total_steps() == 0 {
                if self.has_error { "录制加载失败（请查看顶部错误提示并重新加载）" } else { "当前录制为空（0 条事件）" }
            } else {
                "无匹配回放事件（请调整中文搜索词或过滤条件）"
            };
            let _ = self.tree.set_node_text(self.empty_list_el.node_id, emp_msg);
        }

        // 8. Right Pane Tabs & Detail Lines (ZERO-COLLISION exact `DetailContentIdentity` + separate layout width/compact!)
        let _ = self.tree.set_node_active_tab(self.tab_overview_btn_el.node_id, self.active_tab == tab_key_overview());
        let _ = self.tree.set_node_active_tab(self.tab_diff_btn_el.node_id, self.active_tab == tab_key_diff());
        let _ = self.tree.set_tabs_active_key(self.tabs_el.node_id, self.active_tab);

        let _ = self.graph.eval_calc_i64(self.calc_detail_key);
        let cur_detail_id = self.current_detail_identity();
        let detail_content_changed = !cur_detail_id.eq(self.applied_detail_identity);
        let detail_layout_changed = lm.right_inner_w != self.last_detail_width || lm.compact != self.last_detail_compact;
        if detail_content_changed || detail_layout_changed {
            self.applied_detail_identity = cur_detail_id;
            self.last_detail_width = lm.right_inner_w;
            self.last_detail_compact = lm.compact;
            self.sync_detail_texts(lm);
            self.detail_text_updates += 1u64;
        } else {
            self.detail_text_skips += 1u64;
        }

        // 9. Popup visibility
        let pidx = self.tree.find_index_by_node_id(self.popup_el.node_id);
        if pidx >= 0 {
            self.tree.nodes.as_mut_slice()[pidx].hidden = !self.popup_open;
            self.tree.active_popup_idx = if self.popup_open { pidx } else { -1 };
        }

        // 10. Timeline dock viewport
        self.timeline.viewport = lm.timeline_rect;
        let _ = driver;
    }

    fn record_sync_report(self~, rep: zui_controls.BindingSyncReport^) {
        self.last_sync_bindings_scanned = rep.bindings_scanned;
        self.last_sync_dirty_signals = rep.dirty_signals_count;
        self.last_sync_total_bindings = rep.total_registered_bindings;
        self.last_sync_buckets_scanned = rep.buckets_scanned;
        self.last_sync_used_incremental = rep.used_incremental_dirty_path;
    }

    // Lightweight post-action sync: immediately propagates dirty `checked`, `disabled`, `text`,
    // `a11y_name`, and live semantics BEFORE the next input event in the same batch —
    // with ZERO full layout, ZERO paint, and ZERO tree rebuild!
    fn sync_bindings_after_action(self~, driver: zui_host.HostDriver~) {
        self.mirror_compat_fields_from_signals();
        if !self.tree_built { return; }
        let _ = self.sync_active_theme_from_signal();
        let active_theme = self.themes.effective_theme(driver.env.high_contrast);
        let rep = zui_controls.sync_bindings_post_action(
            self.tree~,
            self.focus~,
            self.graph^,
            self.sig_dark_theme,
            active_theme^,
            self.a11y_tree~,
        );
        self.record_sync_report(rep^);
        self.binding_paint_only_updates += u64(rep.paint_only_updates);
        self.binding_layout_updates += u64(rep.layout_updates);
        let tc = rep.text_changed_node_ids.as_slice();
        var ti: i64 = 0;
        while ti < tc.len() {
            self.pending_text_relayout_ids.push(tc[ti]);
            ti += 1;
        }
        if rep.needs_layout {
            self.dirty_layout = true;
        }
        if rep.needs_paint {
            self.dirty_paint = true;
        }
        if rep.semantics_updates > 0 {
            self.semantics_updates += 1u64;
        }
    }

    // Fine-grained incremental sync powered by W1 automatic dirty-signal `sync_declarative_bindings`:
    //   - Tree rebuild ONLY when initial or row capacity grows beyond allocated pool (NEVER on shrink / swap bar!)
    //   - Single canonical `sync_declarative_bindings` pass using `ReactiveGraph`'s dirty-log cursor
    //   - Full layout ONLY when `dirty_layout` or a width-changing declarative binding requires it
    //   - Paint-only / theme-toggle: updates bound label + a11y name + theme with ZERO full layout,
    //     ZERO tree rebuild, ZERO ZSS re-parse, and targeted `relayout_node_paragraph`!
    pub fn sync_ui_if_needed(self~, driver: zui_host.HostDriver~) {
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if !self.tree_built || self.dirty_tree || lm.visible_row_capacity > self.allocated_row_slots {
            self.build_persistent_tree(driver, lm);
            self.dirty_layout = true;
            self.dirty_paint = true;
            self.dirty_semantics = true;
        }

        let _ = self.sync_active_theme_from_signal();
        let active_theme = self.themes.effective_theme(driver.env.high_contrast);

        if self.dirty_layout {
            self.sync_nodes_in_place(driver, lm);
        }

        let bind_rep = zui_controls.sync_declarative_bindings(
            self.tree~,
            self.graph^,
            self.sig_dark_theme,
            active_theme^,
        );
        self.record_sync_report(bind_rep^);
        self.binding_paint_only_updates += u64(bind_rep.paint_only_updates);
        self.binding_layout_updates += u64(bind_rep.layout_updates);

        if self.dirty_layout || bind_rep.needs_layout {
            self.focus.reconcile_after_rebuild(self.tree~);
            zui_controls.layout_controls(self.tree~, driver.env^, self.styles~, active_theme^, self.fonts~, self.unicode^);
            let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
            self.pending_text_relayout_ids.clear();
            self.layout_runs += 1u64;
            self.semantics_updates += 1u64;
            self.dirty_layout = false;
            self.dirty_semantics = false;
            self.dirty_paint = true;
        } else if self.dirty_paint
            || self.dirty_semantics
            || bind_rep.needs_paint
            || bind_rep.semantics_updates > 0
            || self.pending_text_relayout_ids.len() > 0
        {
            self.focus.reconcile_after_rebuild(self.tree~);
            let parses_before = self.styles.zss_parse_count();
            zui_controls.update_styles_for_paint(self.tree~, driver.env^, self.styles~, active_theme^);
            self.binding_zss_reparses += (self.styles.zss_parse_count() - parses_before);

            let ptc = self.pending_text_relayout_ids.as_slice();
            var pti: i64 = 0;
            while pti < ptc.len() {
                let _ = zui_controls.relayout_node_paragraph(
                    self.tree~,
                    ptc[pti],
                    driver.env^,
                    self.fonts~,
                    self.unicode^,
                );
                self.partial_text_updates += 1u64;
                pti += 1;
            }
            self.pending_text_relayout_ids.clear();

            let tc = bind_rep.text_changed_node_ids.as_slice();
            var ti: i64 = 0;
            while ti < tc.len() {
                let _ = zui_controls.relayout_node_paragraph(
                    self.tree~,
                    tc[ti],
                    driver.env^,
                    self.fonts~,
                    self.unicode^,
                );
                self.partial_text_updates += 1u64;
                ti += 1;
            }
            if self.dirty_semantics || bind_rep.semantics_updates > 0 {
                let _ = zui_controls.sync_semantics_live(self.tree^, self.a11y_tree~);
                self.semantics_updates += 1u64;
                self.dirty_semantics = false;
            }
        }
        self.mirror_compat_fields_from_signals();
    }

    // ========================================================================
    // UI-3: Single Canonical Render Path with Real `env_rev` & Light Contrast!
    // ========================================================================

    pub fn render_frame_bundle(
        self~,
        driver: zui_host.HostDriver~,
        write_ppm_path: [u8]^,
    ) -> RenderedFrameBundle {
        return self.render_frame_bundle_with_writer(driver, write_ppm_path, default_exclusive_create_file);
    }

    pub fn render_frame_bundle_with_writer(
        self~,
        driver: zui_host.HostDriver~,
        write_ppm_path: [u8]^,
        create_excl_fn: fn([u8]^, [u8]^) -> i32,
    ) -> RenderedFrameBundle {
        self.sync_ui_if_needed(driver);
        self.last_output_seq += 1u64;
        self.paint_runs += 1u64;
        let frame_cred = driver.capture_frame_credential(self.last_output_seq);

        let vp = driver.env.viewport;
        let scale = driver.env.scale;
        let active_theme = self.themes.effective_theme(driver.env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(vp, zui_abi.CornerRadiiF.zero(), bg_col);
        zui_controls.paint_controls(self.tree^, self.styles^, active_theme^, self.fonts~, self.raster_cache~, dl~);

        // Paint synchronized bottom TimelineView directly into the SAME DrawList!
        let tl_stats = self.timeline.record_draw_list(dl~);

        // TimelineView renders on a dark slate surface regardless of app theme -> use high-contrast
        // light-slate text color (WCAG AAA >= 9:1) so ruler ticks & Chinese labels are crisp in BOTH dark & light themes!
        let tl_label_col = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(214u8, 222u8, 234u8));
        var lbl_style = zui_abi.TextStyle.default_body();
        lbl_style.font_size = 11.0;
        lbl_style.line_height = 14.0;
        lbl_style.color = tl_label_col;

        dl.push_clip(self.timeline.viewport, zui_abi.CornerRadiiF.zero());
        let ticks = self.timeline.compute_ruler_ticks(8);
        var ti: i64 = 0;
        while ti < ticks.len() {
            let tk = ticks.as_slice()[ti];
            var tbuf: Vec<u8> = Vec.new();
            let ms = tk.time_us / 1000;
            push_i64(tbuf~, ms);
            push_bytes(tbuf~, "ms");
            let t_lay = zui_text.layout_paragraph(
                tbuf.as_slice(), 1u64, lbl_style, 64.0,
                zui_abi.TextDirection.Ltr, self.fonts~, self.unicode^,
            );
            let t_start = dl.glyph_count();
            var gi: i64 = 0;
            let gs = t_lay.glyphs.as_slice();
            while gi < gs.len() {
                let g = gs[gi];
                let mask = self.raster_cache.get_or_rasterize(self.fonts~, g.font, g.glyph_id, g.codepoint, f64(g.font_size_px));
                dl.push_mask(mask);
                dl.push_glyph(g);
                gi += 1;
            }
            if gs.len() > 0 && tk.x + 36.0 <= self.timeline.content_right() {
                dl.glyph_run(
                    zui_abi.PointF.new(tk.x + 3.0, self.timeline.viewport.y + 4.0),
                    t_start, gs.len(), tl_label_col,
                );
            }
            ti += 1;
        }
        let trk_h = self.timeline.effective_track_h();
        var trk_style = lbl_style;
        trk_style.font_size = zui_abi.f64_clamp(trk_h - 2.0, 8.5, 11.0);
        trk_style.line_height = trk_style.font_size + 1.5;
        var last_label_bottom: f64 = -1000.0;
        var timeline_labels_drawn: i64 = 0;
        var trk: i64 = 0;
        let tc = i64(self.timeline.track_count);
        while trk < tc && trk < 6 {
            let tname = if trk == 0 {
                "输入"
            } else if trk == 1 {
                "布局"
            } else if trk == 2 {
                "渲染"
            } else if trk == 3 {
                "网络"
            } else if trk == 4 {
                "音频"
            } else {
                "状态"
            };
            let lp = self.timeline.track_label_pos(trk);
            let l_lay = zui_text.layout_paragraph(
                tname, 1u64, trk_style, 48.0,
                zui_abi.TextDirection.Ltr, self.fonts~, self.unicode^,
            );
            let actual_lbl_h = zui_abi.f64_max(trk_style.line_height, l_lay.metrics.height);
            if lp.y >= last_label_bottom + 1.0 && lp.y + actual_lbl_h <= self.timeline.viewport.bottom() - 1.0 {
                let l_start = dl.glyph_count();
                var lgi: i64 = 0;
                let lgs = l_lay.glyphs.as_slice();
                while lgi < lgs.len() {
                    let g = lgs[lgi];
                    let mask = self.raster_cache.get_or_rasterize(self.fonts~, g.font, g.glyph_id, g.codepoint, f64(g.font_size_px));
                    dl.push_mask(mask);
                    dl.push_glyph(g);
                    lgi += 1;
                }
                if lgs.len() > 0 {
                    dl.glyph_run(lp, l_start, lgs.len(), tl_label_col);
                    last_label_bottom = lp.y + actual_lbl_h;
                    timeline_labels_drawn += 1;
                }
            }
            trk += 1;
        }
        dl.pop_clip();

        // Prepare GPU frame passing REAL `driver.env.rev` (NEVER hardcoded env_rev = 1!)
        var opts = zui_gfx.PrepareOptions.standalone_window_with_env(
            driver.root,
            driver.surface,
            driver.device,
            driver.env.rev,
            vp,
            scale,
        );
        opts.output_seq = zui_abi.OutputSeq { seq: self.last_output_seq };
        opts.clear_color = bg_col;
        let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        let prepared = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        let pass_count = prepared.passes.passes.len();

        let _ = self.diag.record_prepared_frame(self.last_output_seq * 16667u64, prepared^);
        self.inspect_index = zui_devtools.InspectIndex.new(driver.root, opts.output_seq);
        let nodes = self.tree.nodes.as_slice();
        var ni: i64 = 0;
        while ni < nodes.len() {
            let nd = nodes[ni]^;
            if !nd.rect.is_empty() && !nd.hidden {
                self.inspect_index.register_node(
                    nd.node_id,
                    nd.item_key,
                    nd.rect,
                    1u32,
                    u32(ni + 1),
                    "inspector.control",
                    1,
                    zui_style.InvalidationScope.PaintOnly,
                    false,
                    opts.output_seq,
                    0,
                    "none",
                    nd.hidden,
                );
            }
            ni += 1;
        }

        let phys_w = zui_abi.snap_edge(vp.w, scale);
        let phys_h = zui_abi.snap_edge(vp.h, scale);
        var surf = zui_2d.SoftwareSurface.new_with_credential(phys_w, phys_h, scale, frame_cred);
        surf.clear(bg_col);
        surf.rasterize(dl^);

        let checksum = surf.checksum_u64();
        self.dirty_paint = false;

        var ppm_ok = false;
        var ppm_len: i64 = 0;
        var ppm_err = string.empty();
        if write_ppm_path.len() > 0 {
            let encoded = surf.encode_ppm();
            ppm_len = encoded.len();
            let wr = write_file_atomic_exclusive_with_nonce(
                write_ppm_path,
                encoded.as_slice(),
                "ppm",
                self.last_output_seq,
                create_excl_fn,
            );
            ppm_ok = wr.is_ok();
            if !ppm_ok {
                ppm_err = wr.message;
            }
        }

        let metrics = FrameMetrics {
            width_px: phys_w,
            height_px: phys_h,
            scale: scale,
            draw_ops: dl.op_count(),
            glyph_count: dl.glyph_count(),
            mask_count: dl.mask_count(),
            timeline_drawn_items: tl_stats.drawn_items,
            timeline_culled_items: tl_stats.culled_items,
            timeline_labels_drawn: timeline_labels_drawn,
            render_passes: pass_count,
            a11y_nodes: self.a11y_tree.nodes.len(),
            checksum_u64: checksum,
            ppm_written: ppm_ok,
            ppm_bytes: ppm_len,
            tree_rebuilds: self.tree_rebuilds,
            layout_runs: self.layout_runs,
            paint_runs: self.paint_runs,
            partial_text_updates: self.partial_text_updates,
            semantics_updates: self.semantics_updates,
            detail_text_updates: self.detail_text_updates,
            detail_text_skips: self.detail_text_skips,
        };

        return RenderedFrameBundle {
            surface: surf,
            prepared: prepared,
            metrics: metrics,
            ppm_error: ppm_err,
        };
    }
}

// ============================================================================
// 6. Background Search Bus Host Helpers (UI Thread <-> Worker Thread Bridge)
// ============================================================================

// Synchronizes recording snapshot updates (ONCE per load/swap) and latest pending search
// request into ONE single FIFO `cmd_chan` (zero per-keystroke recording copy, InstallSnapshot
// ALWAYS enqueued strictly before any matching RunQuery; retries cleanly if channel is ever full).
pub fn sync_bg_search_bus<@a>(bus: BgSearchBus@a, core: InspectorCore~) {
    if core.closing {
        atomic_store_ordered(bus.stop_flag^, 1, MemoryOrder.Release);
        atomic_store_ordered(bus.latest_job_seq^, 0i64, MemoryOrder.Release);
        return;
    }

    // Immediately propagate source_rev changes so any in-flight scan on an old recording aborts!
    let prev_rev = atomic_load_ordered(bus.latest_source_rev^, MemoryOrder.Acquire);
    if prev_rev != core.source_rev {
        atomic_store_ordered(bus.latest_source_rev^, core.source_rev, MemoryOrder.Release);
    }

    if core.should_use_bg_snapshot() {
        let has_staged_snap = core.pending_bg_snapshot match {
            Option.Some(_) => true,
            Option.None() => false,
        };
        if !has_staged_snap && (core.search_snapshot_dirty || core.last_sent_snapshot_rev != core.source_rev) {
            let snap = zui_data.build_bilateral_search_snapshot(
                core.doc_a^,
                core.doc_b^,
                core.diff_report^,
                core.source_rev,
            );
            core.last_snapshot_copy_bytes = snap.estimated_bytes();
            core.search_snapshot_dirty = false;
            core.pending_bg_snapshot = Option.Some(snap);
        }

        let staged = replace(core.pending_bg_snapshot, Option.None());
        staged match {
            Option.Some(snap) => {
                let snap_rev = snap.source_rev;
                bus.cmd_chan.try_send(BgSearchCommand.InstallSnapshot(snap)) match {
                    Option.None() => {
                        core.last_sent_snapshot_rev = snap_rev;
                    }
                    Option.Some(returned_cmd) => {
                        returned_cmd match {
                            BgSearchCommand.InstallSnapshot(returned_snap) => {
                                core.pending_bg_snapshot = Option.Some(returned_snap);
                            }
                            _ => {}
                        };
                    }
                };
            }
            Option.None() => {}
        };
    }

    // Only enqueue RunQuery once the matching InstallSnapshot has already entered cmd_chan
    // so FIFO order guarantees InstallSnapshot(rev) ALWAYS precedes RunQuery(rev).
    let snap_in_fifo = core.pending_bg_snapshot match {
        Option.None() => !core.search_snapshot_dirty,
        Option.Some(_) => false,
    };
    if snap_in_fifo {
        core.take_pending_bg_job() match {
            Option.Some(job) => {
                // Bump latest_job_seq BEFORE enqueuing so any in-flight scan aborts immediately!
                atomic_store_ordered(bus.latest_job_seq^, job.job_seq, MemoryOrder.Release);
                bus.cmd_chan.try_send(BgSearchCommand.RunQuery(job)) match {
                    Option.None() => {}
                    Option.Some(returned_cmd) => {
                        // Extreme burst backpressure: keep latest job staged to retry on next sync
                        // without ever dropping the latest query or blocking the UI thread.
                        returned_cmd match {
                            BgSearchCommand.RunQuery(returned_job) => {
                                core.pending_bg_job = Option.Some(returned_job);
                            }
                            _ => {}
                        };
                    }
                };
            }
            Option.None() => {}
        };
    }
}

// Non-blocking drain of completed background search results on the UI thread.
// Enforces close-gating, source_rev/doc_gen gating, and AsyncQueryCoordinator ticket gating.
// Returns the number of newly accepted results (> 0 means UI needs redraw).
pub fn poll_bg_search_bus<@a>(
    bus: BgSearchBus@a,
    core: InspectorCore~,
    driver: zui_host.HostDriver~,
) -> i64 {
    var accepted: i64 = 0;
    var draining = true;
    while draining {
        bus.try_recv_result() match {
            Option.Some(res) => {
                let outcome = core.apply_bg_search_result(driver, res);
                if outcome.eq(zui_data.CompleteOutcome.Accepted) {
                    accepted += 1;
                }
            }
            Option.None() => {
                draining = false;
            }
        };
    }
    return accepted;
}

// Blocking receive of the next background search result (sub-millisecond wakeup via channel condvar),
// followed by non-blocking drain of any newer coalesced result. Returns number of accepted results.
pub fn wait_bg_search_result_blocking<@a>(
    bus: BgSearchBus@a,
    core: InspectorCore~,
    driver: zui_host.HostDriver~,
) -> i64 {
    var accepted: i64 = 0;
    bus.recv_result_blocking() match {
        Option.Some(res) => {
            let outcome = core.apply_bg_search_result(driver, res);
            if outcome.eq(zui_data.CompleteOutcome.Accepted) {
                accepted += 1;
            }
            accepted += poll_bg_search_bus(bus, core, driver);
        }
        Option.None() => {}
    };
    return accepted;
}

// Bounded monotonic wait until `core.search_in_flight` becomes false (1ms sleep, zero busy spin,
// zero infinite hang). Returns true when idle, false on deadline expiration.
pub fn wait_bg_search_idle_bounded<@a>(
    bus: BgSearchBus@a,
    core: InspectorCore~,
    driver: zui_host.HostDriver~,
    timeout_ms: u64,
) -> bool {
    let deadline = time.monotonic_ns() +% timeout_ms * 1000000u64;
    while core.search_in_flight {
        sync_bg_search_bus(bus, core);
        let _ = poll_bg_search_bus(bus, core, driver);
        if !core.search_in_flight {
            return true;
        }
        if time.monotonic_ns() >= deadline {
            return false;
        }
        task.sleep_ms(1u64);
    }
    return true;
}

// Signals window close and wakes/closes the worker channel so `worker_task.wait()` joins cleanly.
pub fn shutdown_bg_search_bus<@a>(bus: BgSearchBus@a, core: InspectorCore~) {
    core.begin_close();
    atomic_store_ordered(bus.stop_flag^, 1, MemoryOrder.Release);
    atomic_store_ordered(bus.latest_job_seq^, 0i64, MemoryOrder.Release);
    let _ = bus.cmd_chan.try_send(BgSearchCommand.Shutdown);
    bus.cmd_chan.close();
}
