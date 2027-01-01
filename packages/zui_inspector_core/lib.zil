// ZUI Shared Cross-Platform Replay Inspector Core (`zui_inspector_core`, v0.6.2).
//
// Platform-agnostic application state, canonical Action IDs, unified input/command
// pipeline, persistent in-place ControlTree with KeySel business-key identity,
// responsive layout (640x400 to 4K+), and single-path DrawList + SoftwareSurface +
// PreparedFrame rendering consumed identically by BOTH:
//   - `apps/replay_inspector` (Linux X11 live window + headless CLI + Vulkan + AT-SPI)
//   - `apps/inspector_win32` (Win32 DPI/DIB + TSF + UIA + D3D12)
//
// Strictly ZERO dependency on `zui_platform_linux` or `zui_platform_win32`!

import std.string;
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
// 2. Compare Mode, Trusted Load Outcome, Preferences, and Render Bundle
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
}

pub struct LoadOutcome {
    pub ok: bool,
    pub error_code: i32,
    pub status_a: zui_data.LoadRecordingStatus,
    pub status_b: zui_data.LoadRecordingStatus,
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

pub struct FrameMetrics {
    pub width_px: i64,
    pub height_px: i64,
    pub scale: f64,
    pub draw_ops: i64,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub timeline_drawn_items: i64,
    pub timeline_culled_items: i64,
    pub render_passes: i64,
    pub a11y_nodes: i64,
    pub checksum_u64: u64,
    pub ppm_written: bool,
    pub ppm_bytes: i64,
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
}

pub struct RenderedFrameBundle {
    pub surface: zui_2d.SoftwareSurface,
    pub prepared: zui_gfx.PreparedFrame,
    pub metrics: FrameMetrics,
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
// 3. UTF-8 Formatting & Layout Geometry Helpers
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
    };
}

fn format_load_error(label: [u8]^, path: [u8]^, st: zui_data.LoadRecordingStatus, found_ver: u32, preserved: bool) -> string.String {
    var buf: Vec<u8> = Vec.new();
    push_bytes(buf~, label);
    push_bytes(buf~, ": ");
    push_bytes(buf~, load_status_cn(st));
    if st.eq(zui_data.LoadRecordingStatus.IncompatibleVersion) {
        push_bytes(buf~, " v");
        push_u64(buf~, u64(found_ver));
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
        .err(_) => zui_controls.ControlTree {
            root: root,
            round: 0u64,
            root_idx: 0,
            nodes: Vec.new(),
            paragraphs: Vec.new(),
            active_popup_idx: -1,
            active_modal_idx: -1,
            env_rev: 0u64,
        },
    };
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
    // Actual rendered box heights including row/panel vertical padding (p-4 = +8, py-2 = +4, checkbox min_h = 28).
    let toolbar_box_h = toolbar_h + 8.0;
    let banner_h = if has_error { 34.0 } else { 0.0 };
    let swap_h = if swap_open { 38.0 } else { 0.0 };
    let filter_h = if filter_open { 34.0 } else { 0.0 };

    // Timeline strictly occupies bottom dock with guaranteed breathing room above it.
    let tl_h = zui_abi.f64_clamp(h * 0.24, 88.0, 140.0);
    let tl_y = zui_abi.f64_max(pad + toolbar_box_h + 100.0, h - tl_h - pad);
    let tl_rect = zui_abi.RectF.new(pad, tl_y, zui_abi.f64_max(160.0, w - pad * 2.0), zui_abi.f64_max(64.0, h - tl_y - pad));

    var visible_blocks: f64 = 2.0; // toolbar + split_el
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

    let list_body_h = zui_abi.f64_max(28.0, avail_split_h - 16.0);
    // Row height 24px + 4px gap = 28px -> dynamically adapts to available height (NEVER hardcoded 8!)
    let cap = zui_abi.i64_clamp(i64(zui_abi.f64_floor(list_body_h / 28.0)), 1, 24);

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
// 4. Shared Cross-Platform InspectorCore
// ============================================================================

pub struct InspectorCore {
    // Recordings, Mode, Error State & Offline First-Diff Engine
    pub mode: CompareMode,
    pub doc_a: zui_data.ReplayDocument,
    pub doc_b: zui_data.ReplayDocument,
    pub path_a: string.String,
    pub path_b: string.String,
    pub diff_report: zui_data.DiffReport,
    pub has_error: bool,
    pub error_banner: string.String,
    pub query_coord: zui_data.AsyncQueryCoordinator,
    pub vlist: zui_data.VirtualList,
    pub filtered_indices: Vec<i64>,
    pub filtered_keys: Vec<zui_abi.InstanceKey>,
    pub list_order_rev: u64,
    pub list_scroll_y: f64,

    // Core Reactive State (`zui_core`) & Stable Business-Key Selection (`KeySel`)
    pub graph: zui_core.ReactiveGraph,
    pub sig_only_diff: zui_core.SigHandle,
    pub sig_only_failed: zui_core.SigHandle,
    pub sig_active_tab: zui_core.SigHandle,
    pub sig_selected_step: zui_core.SigHandle,
    pub sig_dark_theme: zui_core.SigHandle,
    pub selection: zui_core.KeySel,
    pub selected_key: zui_abi.ItemKey,
    pub selected_step: i64,

    // Persistent Controls, Focus, Actions, Gestures & Shared Text Editors
    pub search_editor: zui_controls.SharedTextEditor,
    pub swap_editor: zui_controls.SharedTextEditor,
    pub focus: zui_controls.FocusManager,
    pub return_focus_node_id: u64,
    pub router: zui_controls.ActionRouter,
    pub arena: zui_controls.GestureArena,
    pub tree: zui_controls.ControlTree,
    pub tree_built: bool,
    pub allocated_row_slots: i64,
    pub build_round: u64,

    // Dirty Flags & Incremental Instrumentation Counters (UI-3)
    pub dirty_tree: bool,
    pub dirty_layout: bool,
    pub dirty_paint: bool,
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,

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

    // User Preferences & Transient UI State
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

    // Stable Persistent Control Handles (preserved across frames!)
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
    pub visible_row_els: Vec<zui_controls.El>,
    pub visible_row_steps: Vec<i64>,
}

impl InspectorCore {
    pub fn new(driver: zui_host.HostDriver~) -> InspectorCore {
        let root = driver.root;
        let vp = driver.env.viewport;

        // Default built-in demo pair (ONLY used when caller does not specify --a / --b).
        let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
        let doc_b = build_demo_candidate_b();
        let diff_report = zui_data.compare_recordings(doc_a^, doc_b^);

        // Persistent Chinese Search Editor & Swap-B Path Editor
        let search_sid = driver.mint_text_session_id(1u32);
        let search_binding = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
        let search_editor = zui_controls.SharedTextEditor.open(search_sid, search_binding, "", false);

        let swap_sid = driver.mint_text_session_id(2u32);
        let swap_binding = zui_abi.BindingId.new(root, 2u32, 1u64, 1u64);
        let swap_editor = zui_controls.SharedTextEditor.open(swap_sid, swap_binding, "", false);

        let lm = compute_responsive_layout(vp, 0.46, true, false, false);
        let timeline = zui_timeline.TimelineView.from_replay_document(doc_a^, lm.timeline_rect);

        var first_key = zui_abi.ItemKey.invalid();
        var first_step: i64 = -1;
        var sel = zui_core.KeySel.new();
        if doc_a.len() > 0 {
            first_step = 0;
            first_key = doc_a.events.at(0).item_key;
            let _ = sel.select_single(first_key);
        }

        // Reactive signals in zui_core.ReactiveGraph
        var graph = zui_core.ReactiveGraph.new(1u64);
        let sig_only_diff = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_only_failed = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_active_tab = graph.create_sig_i64(i64(tab_key_overview())) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_selected_step = graph.create_sig_i64(first_step) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };
        let sig_dark_theme = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => zui_core.SigHandle.invalid() };

        var router = zui_controls.ActionRouter.new();
        router.find_action_id = act_focus_search();

        let inv_el = zui_controls.El.invalid();

        var core = InspectorCore {
            mode: CompareMode.BuiltinDemo,
            doc_a: doc_a,
            doc_b: doc_b,
            path_a: string.empty(),
            path_b: string.empty(),
            diff_report: diff_report,
            has_error: false,
            error_banner: string.empty(),
            query_coord: zui_data.AsyncQueryCoordinator.new(root, 1u64),
            vlist: zui_data.VirtualList.new_fixed(28.0, 2, 4),
            filtered_indices: Vec.new(),
            filtered_keys: Vec.new(),
            list_order_rev: 0u64,
            list_scroll_y: 0.0,
            graph: graph,
            sig_only_diff: sig_only_diff,
            sig_only_failed: sig_only_failed,
            sig_active_tab: sig_active_tab,
            sig_selected_step: sig_selected_step,
            sig_dark_theme: sig_dark_theme,
            selection: sel,
            selected_key: first_key,
            selected_step: first_step,
            search_editor: search_editor,
            swap_editor: swap_editor,
            focus: zui_controls.FocusManager.new(),
            return_focus_node_id: 0u64,
            router: router,
            arena: zui_controls.GestureArena.new(),
            tree: empty_control_tree(root),
            tree_built: false,
            allocated_row_slots: 0,
            build_round: 0u64,
            dirty_tree: true,
            dirty_layout: true,
            dirty_paint: true,
            tree_rebuilds: 0u64,
            layout_runs: 0u64,
            paint_runs: 0u64,
            styles: zui_style.StyleRegistry.new(),
            themes: zui_style.ThemeRegistry.new(),
            fonts: zui_text.FontRegistry.with_default_linux_fonts(),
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
            visible_row_els: Vec.new(),
            visible_row_steps: Vec.new(),
        };

        core.sync_timeline_diff_markers();
        core.run_filter_sync(driver);
        core.sync_ui_if_needed(driver);
        return core;
    }

    // ========================================================================
    // UI-1: Trusted External Recording Loading, Single-File Mode & Safe Swap-B
    // ========================================================================

    fn sync_timeline_diff_markers(self~) {
        let items = self.timeline.items.as_mut_slice();
        let is_dual = self.mode.is_dual();
        var i: i64 = 0;
        while i < items.len() {
            let is_d = if is_dual {
                zui_data.diff_report_has_step(self.diff_report^, items[i].step_index)
            } else {
                items[i].is_diff
            };
            items[i].is_diff = is_d;
            if items[i].is_error {
                items[i].color = zui_abi.LinearRgba.from_straight(0.90f32, 0.22f32, 0.24f32, 0.96f32);
            } else if is_d {
                items[i].color = zui_abi.LinearRgba.from_straight(0.95f32, 0.65f32, 0.12f32, 0.96f32);
            } else {
                let trk = items[i].track;
                items[i].color = if trk == 0 {
                    zui_abi.LinearRgba.from_straight(0.24f32, 0.64f32, 0.95f32, 0.92f32)
                } else if trk == 1 {
                    zui_abi.LinearRgba.from_straight(0.32f32, 0.78f32, 0.56f32, 0.92f32)
                } else if trk == 2 {
                    zui_abi.LinearRgba.from_straight(0.62f32, 0.44f32, 0.94f32, 0.92f32)
                } else if trk == 3 {
                    zui_abi.LinearRgba.from_straight(0.20f32, 0.76f32, 0.80f32, 0.92f32)
                } else if trk == 4 {
                    zui_abi.LinearRgba.from_straight(0.86f32, 0.46f32, 0.72f32, 0.92f32)
                } else {
                    zui_abi.LinearRgba.from_straight(0.54f32, 0.64f32, 0.76f32, 0.92f32)
                };
            }
            i += 1;
        }
    }

    fn clear_selection_state(self~) {
        self.selected_step = -1;
        self.selected_key = zui_abi.ItemKey.invalid();
        self.selection = zui_core.KeySel.new();
        let _ = self.graph.set_i64(self.sig_selected_step, -1);
    }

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
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);

        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, !st_a.is_ok() || !st_b.is_ok(), self.swap_bar_open);
        self.timeline = zui_timeline.TimelineView.from_replay_document(self.doc_a^, lm.timeline_rect);
        self.sync_timeline_diff_markers();

        if !st_a.is_ok() {
            let msg = format_load_error("读取录制 A 失败", path_a, st_a, res_a.found_version, false);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.clear_selection_state();
            self.run_filter_sync(driver);
            self.mark_layout_dirty(driver);
            let code = if st_a.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome { ok: false, error_code: code, status_a: st_a, status_b: st_b, preserved_previous: false, message: msg };
        }

        if !st_b.is_ok() {
            let msg = format_load_error("读取录制 B 失败", path_b, st_b, res_b.found_version, false);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            if self.doc_a.len() > 0 {
                let _ = self.select_step(driver, 0);
            } else {
                self.clear_selection_state();
            }
            self.run_filter_sync(driver);
            self.mark_layout_dirty(driver);
            let code = if st_b.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome { ok: false, error_code: code, status_a: st_a, status_b: st_b, preserved_previous: false, message: msg };
        }

        self.has_error = false;
        self.error_banner = string.empty();
        if self.doc_a.len() > 0 {
            let _ = self.select_step(driver, 0);
        } else {
            self.clear_selection_state();
        }
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: st_a,
            status_b: st_b,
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
        self.diff_report = zui_data.DiffReport {
            status: zui_data.DiffStatus.NoDiff(),
            compared_steps: 0,
            total_diff_steps: 0,
            diffs: Vec.new(),
        };

        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, !st_a.is_ok(), self.swap_bar_open);
        self.timeline = zui_timeline.TimelineView.from_replay_document(self.doc_a^, lm.timeline_rect);

        if !st_a.is_ok() {
            let msg = format_load_error("读取单录制 A 失败", path_a, st_a, res_a.found_version, false);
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
                preserved_previous: false,
                message: msg,
            };
        }

        self.has_error = false;
        self.error_banner = string.empty();
        if self.doc_a.len() > 0 {
            let _ = self.select_step(driver, 0);
        } else {
            self.clear_selection_state();
        }
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: st_a,
            status_b: zui_data.LoadRecordingStatus.Ok,
            preserved_previous: false,
            message: string.empty(),
        };
    }

    // Replace Candidate Recording B from disk.
    // CRITICAL (UI-1): If loading new B fails, PRESERVE the previous valid recording pair,
    // diff_report, filtered list, selection, and timeline intact while showing a clear error banner!
    pub fn swap_recording_b(self~, driver: zui_host.HostDriver~, path_b: [u8]^) -> LoadOutcome {
        let res_b = zui_data.load_recording_file_checked(path_b, 2u64, self.doc_b.source_gen + 1u64);
        let st_b = res_b.status;
        if !st_b.is_ok() {
            let msg = format_load_error("替换录制 B 失败", path_b, st_b, res_b.found_version, true);
            self.has_error = true;
            self.error_banner = zui_data.clone_string_safe(msg^);
            self.mark_layout_dirty(driver);
            let code = if st_b.eq(zui_data.LoadRecordingStatus.MissingFile) { 2 } else { 3 };
            return LoadOutcome {
                ok: false,
                error_code: code,
                status_a: zui_data.LoadRecordingStatus.Ok,
                status_b: st_b,
                preserved_previous: true,
                message: msg,
            };
        }

        // Valid new B -> commit swap, recompute diff, refresh timeline & diff-aware filter!
        self.mode = CompareMode.DualCompare;
        self.path_b = zui_data.string_from_bytes_lossless(path_b);
        self.doc_b = res_b.doc;
        self.has_error = false;
        self.error_banner = string.empty();
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);

        // Rebuild timeline colors from doc_a + new diff_report
        let tl_rect = self.timeline.viewport;
        self.timeline = zui_timeline.TimelineView.from_replay_document(self.doc_a^, tl_rect);
        self.sync_timeline_diff_markers();

        // Re-filter against new diff_report (e.g. only_diff=true switches from [#108] to [#42]!)
        self.run_filter_sync(driver);

        // Synchronize list, detail, and timeline to the new first diff automatically if present!
        let new_first = self.diff_report.first_diff_step();
        if new_first >= 0 && new_first < self.doc_a.len() {
            let _ = self.select_step(driver, new_first);
        }
        self.mark_layout_dirty(driver);
        return LoadOutcome {
            ok: true,
            error_code: 0,
            status_a: zui_data.LoadRecordingStatus.Ok,
            status_b: st_b,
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
        driver.dirty_layout = true;
        driver.dirty_paint = true;
    }

    pub fn mark_paint_dirty(self~, driver: zui_host.HostDriver~) {
        self.dirty_paint = true;
        driver.dirty_paint = true;
    }

    pub fn on_viewport_resized(self~, driver: zui_host.HostDriver~, width: f64, height: f64) {
        if width < 320.0 || height < 240.0 { return; }
        driver.env.viewport = zui_abi.RectF.new(0.0, 0.0, width, height);
        driver.env.rev += 1u64;
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if lm.visible_row_capacity != self.allocated_row_slots {
            self.dirty_tree = true;
        }
        self.mark_layout_dirty(driver);
    }

    pub fn save_prefs(self^) -> InspectorPrefs {
        return InspectorPrefs {
            split_ratio: self.split_ratio,
            dark_theme: self.dark_theme,
            only_diff: self.only_diff,
            only_recorded_flag: self.only_recorded_flag,
            only_failed: self.only_failed,
            filter_panel_open: self.filter_panel_open,
            active_tab: self.active_tab,
        };
    }

    pub fn restore_prefs(self~, driver: zui_host.HostDriver~, prefs: InspectorPrefs) {
        self.split_ratio = zui_abi.f64_clamp(prefs.split_ratio, 0.30, 0.70);
        self.dark_theme = prefs.dark_theme;
        let tid = if self.dark_theme { 1u64 } else { 2u64 };
        let _ = self.themes.set_active_by_id(tid);
        let _ = self.graph.set_bool(self.sig_dark_theme, self.dark_theme);
        self.only_diff = prefs.only_diff;
        let _ = self.graph.set_bool(self.sig_only_diff, self.only_diff);
        self.only_recorded_flag = prefs.only_recorded_flag;
        self.only_failed = prefs.only_failed;
        let _ = self.graph.set_bool(self.sig_only_failed, self.only_failed);
        self.filter_panel_open = prefs.filter_panel_open;
        self.active_tab = prefs.active_tab;
        let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
        self.run_filter_sync(driver);
        self.mark_layout_dirty(driver);
    }

    // ========================================================================
    // Filtering, VirtualList & Stable Business-Key Selection
    // ========================================================================

    pub fn current_pair_filter(self^) -> zui_data.PairFilterOptions {
        let use_compare_diff = self.mode.is_dual() && self.only_diff;
        let use_rec_flag = if self.mode.is_single_file() { self.only_diff || self.only_recorded_flag } else { self.only_recorded_flag };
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
            self.only_diff,
            self.only_failed,
            zui_data.category_mask_all(),
        );
    }

    pub fn set_search_query(self~, driver: zui_host.HostDriver~, query_utf8: [u8]^) {
        let _ = self.search_editor.set_text(query_utf8, self.last_output_seq * 16667u64);
        self.run_filter_sync(driver);
    }

    pub fn submit_async_query(self~, filter: zui_data.QueryFilter) -> zui_data.QueryReceipt {
        return self.query_coord.submit(filter);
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
        let fres = zui_data.filter_replay_against_diff(self.doc_a^, self.diff_report^, opts^, self.list_order_rev + 1u64);
        let outcome = self.query_coord.complete(receipt, fres.matched_indices, self.doc_a.source_gen);
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.apply_committed_query_to_vlist(driver);
        }
        return outcome;
    }

    pub fn run_filter_sync(self~, driver: zui_host.HostDriver~) {
        let qf = self.current_query_filter();
        let receipt = self.query_coord.submit(qf);
        let opts = self.current_pair_filter();
        let fres = zui_data.filter_replay_against_diff(self.doc_a^, self.diff_report^, opts^, self.list_order_rev + 1u64);
        let _ = self.query_coord.complete(receipt, fres.matched_indices, self.doc_a.source_gen);
        self.apply_committed_query_to_vlist(driver);
    }

    fn apply_committed_query_to_vlist(self~, driver: zui_host.HostDriver~) {
        let anchor = if self.filtered_keys.len() > 0 {
            self.vlist.capture_anchor(self.filtered_keys.as_slice())
        } else {
            zui_data.ViewportAnchor.empty()
        };

        self.filtered_indices.truncate(0);
        self.filtered_keys.truncate(0);
        let matched = self.query_coord.committed_result.matched_indices.as_slice();
        let _ = self.filtered_indices.reserve(matched.len());
        let _ = self.filtered_keys.reserve(matched.len());
        var i: i64 = 0;
        while i < matched.len() {
            let step = matched[i];
            if step >= 0 && step < self.doc_a.len() {
                self.filtered_indices.push(step);
                let k = self.doc_a.events.at(step).item_key;
                self.filtered_keys.push(zui_abi.InstanceKey.new(1u32, 1u64, k, 0u32));
            }
            i += 1;
        }
        self.list_order_rev += 1u64;

        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if anchor.valid && self.filtered_keys.len() > 0 {
            let res = self.vlist.resolve_anchor(anchor, self.filtered_keys.as_slice(), lm.list_body_h);
            self.list_scroll_y = res.new_scroll_y;
        } else {
            self.list_scroll_y = 0.0;
        }
        let _ = self.vlist.sync_viewport(self.list_scroll_y, lm.list_body_h, self.list_order_rev, self.filtered_keys.as_slice());

        // Selection obeys current visible results (UI-1):
        // - If zero matches, clear list selection cleanly (global first diff stays shown in diff panel).
        // - If current selected_step is not in filtered_indices, select first visible match.
        if self.filtered_indices.len() == 0 {
            self.clear_selection_state();
        } else if self.find_filtered_pos(self.selected_step) < 0 {
            let first_vis = self.filtered_indices.as_slice()[0];
            let _ = self.select_step(driver, first_vis);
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
        var l: i64 = 0;
        var r = n - 1;
        while l < r {
            let ti = idx_s[l];
            idx_s[l] = idx_s[r];
            idx_s[r] = ti;
            let tk = key_s[l];
            key_s[l] = key_s[r];
            key_s[r] = tk;
            l += 1;
            r -= 1;
        }
        self.list_order_rev += 1u64;
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        let _ = self.vlist.sync_viewport(self.list_scroll_y, lm.list_body_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
    }

    pub fn scroll_list_by(self~, driver: zui_host.HostDriver~, dy: f64) -> bool {
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        let total_h = f64(self.filtered_keys.len()) * 28.0;
        let max_scroll = zui_abi.f64_max(0.0, total_h - lm.list_body_h);
        let next_y = zui_abi.f64_clamp(self.list_scroll_y + dy, 0.0, max_scroll);
        if zui_abi.f64_abs(next_y - self.list_scroll_y) < 0.1 {
            return false;
        }
        self.list_scroll_y = next_y;
        let _ = self.vlist.sync_viewport(self.list_scroll_y, lm.list_body_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.mark_layout_dirty(driver);
        return true;
    }

    pub fn select_step(self~, driver: zui_host.HostDriver~, step: i64) -> bool {
        if step < 0 || step >= self.doc_a.len() {
            return false;
        }
        let key = self.doc_a.events.at(step).item_key;
        self.selected_step = step;
        self.selected_key = key;
        let _ = self.selection.select_single(key);
        let _ = self.graph.set_i64(self.sig_selected_step, step);

        // Synchronize bottom TimelineView playhead & focus with selected step!
        if step < self.timeline.items.len() {
            self.timeline.focused_index = step;
            self.timeline.selected_index = step;
            let ts = f64(self.doc_a.events.at(step).timestamp_us);
            self.timeline.set_playhead(ts);
            self.timeline.center_on_time(ts);
        }

        // Keep selected row scrolled into viewport if present in filtered results.
        let pos = self.find_filtered_pos(step);
        if pos >= 0 {
            let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
            let row_y = self.vlist.row_offset_for(pos, self.filtered_keys.len());
            if row_y < self.list_scroll_y || row_y + 28.0 > self.list_scroll_y + lm.list_body_h {
                self.list_scroll_y = zui_abi.f64_max(0.0, row_y - 28.0);
                let _ = self.vlist.sync_viewport(self.list_scroll_y, lm.list_body_h, self.list_order_rev, self.filtered_keys.as_slice());
            }
        }
        self.mark_layout_dirty(driver);
        return true;
    }

    // Navigate strictly within current filtered visible list (UI-1 zero-match & filter obedience!).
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

    pub fn locate_first_diff(self~, driver: zui_host.HostDriver~) -> i64 {
        let step = self.diff_report.first_diff_step();
        if step < 0 || step >= self.doc_a.len() {
            self.active_tab = tab_key_diff();
            let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
            self.mark_layout_dirty(driver);
            return -1;
        }
        self.active_tab = tab_key_diff();
        let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
        let _ = self.select_step(driver, step);
        let _ = self.diag.record_action(
            self.last_output_seq * 16667u64,
            driver.root,
            self.locate_diff_el.node_id,
            self.selected_key,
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
        if self.selected_step < 0 || self.doc_a.len() == 0 {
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
    // Focus Return & Unified Command Dispatcher (UI-2)
    // ========================================================================

    pub fn focused_node_id(self^) -> u64 {
        return self.focus.focused_node_id;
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

    fn restore_focus_to_return_target(self~) -> u64 {
        // 1. Try explicit return target if it is still visible, focusable, and not an editor/overlay.
        let ret = self.return_focus_node_id;
        if ret != 0u64 && ret != self.search_el.node_id && ret != self.swap_input_el.node_id {
            if self.focus_control_id(ret) {
                return ret;
            }
        }
        // 2. Fall back to the selected (or first) visible event row in the list!
        let list_nid = self.preferred_list_focus_node_id();
        if self.focus_control_id(list_nid) {
            return list_nid;
        }
        // 3. Final fallback: Overview tab button.
        let _ = self.focus_control_id(self.tab_overview_btn_el.node_id);
        return self.focus.focused_node_id;
    }

    pub fn focus_search_box(self~, driver: zui_host.HostDriver~) -> bool {
        let prev = self.focus.focused_node_id;
        if prev != 0u64 && prev != self.search_el.node_id && prev != self.swap_input_el.node_id {
            self.return_focus_node_id = prev;
        } else if self.return_focus_node_id == 0u64 {
            self.return_focus_node_id = self.preferred_list_focus_node_id();
        }
        let ok = self.focus_control_id(self.search_el.node_id);
        if ok {
            self.mark_paint_dirty(driver);
        }
        return ok;
    }

    pub fn open_swap_b_bar(self~, driver: zui_host.HostDriver~) {
        let prev = self.focus.focused_node_id;
        if prev != 0u64 && prev != self.swap_input_el.node_id {
            self.return_focus_node_id = prev;
        }
        self.swap_bar_open = true;
        let _ = self.swap_editor.set_text("", self.last_output_seq * 16667u64);
        self.mark_layout_dirty(driver);
        self.sync_ui_if_needed(driver);
        let _ = self.focus_control_id(self.swap_input_el.node_id);
        self.mark_paint_dirty(driver);
    }

    pub fn close_swap_b_bar(self~, driver: zui_host.HostDriver~) {
        self.swap_bar_open = false;
        self.mark_layout_dirty(driver);
        self.sync_ui_if_needed(driver);
        let _ = self.restore_focus_to_return_target();
        self.mark_paint_dirty(driver);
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
            self.only_diff = !self.only_diff;
            let _ = self.graph.set_bool(self.sig_only_diff, self.only_diff);
            self.run_filter_sync(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_recorded_flag() {
            self.only_recorded_flag = !self.only_recorded_flag;
            self.run_filter_sync(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_only_failed() {
            self.only_failed = !self.only_failed;
            let _ = self.graph.set_bool(self.sig_only_failed, self.only_failed);
            self.run_filter_sync(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_locate_first_diff() {
            let _ = self.locate_first_diff(driver);
            self.sync_ui_if_needed(driver);
            let _ = self.focus_control_id(self.preferred_list_focus_node_id());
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
            self.mark_layout_dirty(driver);
            self.sync_ui_if_needed(driver);
            let _ = self.restore_focus_to_return_target();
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
            self.dark_theme = !self.dark_theme;
            let tid = if self.dark_theme { 1u64 } else { 2u64 };
            let _ = self.themes.set_active_by_id(tid);
            let _ = self.graph.set_bool(self.sig_dark_theme, self.dark_theme);
            // Pure theme switch: ONLY paint dirty (NO tree rebuild, NO full layout)!
            self.mark_paint_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_toggle_detail_popup() {
            if !self.popup_open {
                let prev = self.focus.focused_node_id;
                if prev != 0u64 {
                    self.return_focus_node_id = prev;
                } else {
                    self.return_focus_node_id = self.popup_btn_el.node_id;
                }
                self.popup_open = true;
                res.wants_popup_open = true;
            } else {
                self.popup_open = false;
                let _ = self.restore_focus_to_return_target();
            }
            self.mark_layout_dirty(driver);
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_close_popup() {
            self.popup_open = false;
            self.mark_layout_dirty(driver);
            self.sync_ui_if_needed(driver);
            let _ = self.restore_focus_to_return_target();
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
            self.run_filter_sync(driver);
            self.sync_ui_if_needed(driver);
            let _ = self.restore_focus_to_return_target();
            res.needs_redraw = true;
            return res;
        }
        if act.action_id == act_select_event() {
            let step = self.doc_a.find_step_by_key(act.item_key);
            if step >= 0 {
                let _ = self.select_step(driver, step);
                res.needs_redraw = true;
                return res;
            }
        }
        let _ = timestamp_ns;
        res.handled = false;
        return res;
    }

    // Unified pointer event handler (Mouse + Touch, uses persistent ControlTree & GestureArena).
    pub fn handle_pointer_event(self~, driver: zui_host.HostDriver~, pe: zui_abi.PointerEvent) -> InputResult {
        self.sync_ui_if_needed(driver);
        let prev_focus = self.focus.focused_node_id;
        let prev_hover = self.arena.hovered_node_id;

        let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);

        // Remember prior focus if clicking into search box or swap input!
        if self.focus.focused_node_id == self.search_el.node_id && prev_focus != self.search_el.node_id {
            if prev_focus != 0u64 && prev_focus != self.swap_input_el.node_id {
                self.return_focus_node_id = prev_focus;
            } else {
                self.return_focus_node_id = self.preferred_list_focus_node_id();
            }
        }

        if pout.activated {
            let ares = self.apply_dispatched_action(driver, pout.action, pe.timestamp_ns);
            return ares;
        }

        // Direct timeline click picking (when click landed inside bottom timeline dock).
        if self.timeline.viewport.contains(pe.pos) {
            let is_down = pe.phase match { zui_abi.PointerPhase.Down => true, _ => false };
            if is_down {
                let idx = self.timeline.pick_index_at(pe.pos.x, pe.pos.y);
                if idx >= 0 && idx < self.doc_a.len() {
                    let _ = self.select_step(driver, idx);
                    var r = InputResult.none();
                    r.handled = true;
                    r.needs_redraw = true;
                    return r;
                }
            }
        }

        // Pure hover / focus change only marks paint dirty (ZERO tree rebuild, ZERO layout run!).
        if self.arena.hovered_node_id != prev_hover || self.focus.focused_node_id != prev_focus {
            self.mark_paint_dirty(driver);
            var r = InputResult.none();
            r.handled = true;
            r.needs_redraw = true;
            return r;
        }
        return InputResult.none();
    }

    // Unified keyboard + UTF-8 text input handler (real X11/Win32 KeyPress + text commit + IME!).
    pub fn handle_key_and_text(
        self~,
        driver: zui_host.HostDriver~,
        ke: zui_abi.KeyEvent,
        keysym: u64,
        text_utf8: [u8]^,
    ) -> InputResult {
        self.sync_ui_if_needed(driver);
        var res = InputResult.none();
        if !ke.pressed {
            return res;
        }

        // Global shortcuts: Ctrl+B (98 / 66) opens Swap-B bar; Ctrl+F handled via KeyIntent.Find!
        if (ke.modifiers.ctrl || ke.modifiers.meta) && (keysym == 98u64 || keysym == 66u64) {
            let act = zui_controls.DispatchedAction {
                status: zui_controls.ActionStatus.Dispatched,
                source: zui_controls.ActionSource.Shortcut,
                action_id: act_open_swap_b(),
                node_id: self.swap_btn_el.node_id,
                binding: self.swap_btn_el.binding,
                item_key: zui_abi.ItemKey.invalid(),
                seen_bool: false,
                desired_bool: false,
                optimistic_op_seq: 0u64,
                payload_tag: 100u32,
            };
            return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
        }

        // 1. If Swap-B path input is focused, route text & editing keys there!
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

        // 2. If Search Box is focused, route real UTF-8 text commit & editing keys directly to SharedTextEditor!
        if self.is_search_focused() {
            // Printable UTF-8 text (ASCII or Chinese/Unicode!)
            if text_utf8.len() > 0 && !ke.modifiers.ctrl && !ke.modifiers.alt && !ke.modifiers.meta {
                let _ = self.search_editor.insert_text(text_utf8, ke.timestamp_ns);
                let _ = self.diag.record_text_session_edit(ke.timestamp_ns, self.search_editor.session^, self.search_editor.committed_bytes());
                self.run_filter_sync(driver);
                res.handled = true;
                res.needs_redraw = true;
                return res;
            }
            let gesture = driver.mint_gesture_token(ke.timestamp_ns);
            let eout = self.search_editor.handle_key_event(ke, gesture, driver.services~, self.unicode^);
            let handled_by_ed = eout match {
                zui_controls.EditorKeyOutcome.Handled => {
                    self.run_filter_sync(driver);
                    res.handled = true;
                    res.needs_redraw = true;
                    true
                },
                zui_controls.EditorKeyOutcome.ImePreeditCommitted => {
                    self.run_filter_sync(driver);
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
                    // Dispatch through unified ActionRouter -> act_search_submit()!
                    let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, false);
                    res = self.apply_dispatched_action(driver, act, ke.timestamp_ns);
                    true
                },
                _ => false,
            };
            if handled_by_ed {
                return res;
            }
            // Esc with no preedit & no selection exits search box cleanly back to return_focus_node_id!
            let is_esc = ke.intent match { zui_abi.KeyIntent.Cancel => true, _ => false };
            if is_esc {
                let _ = self.restore_focus_to_return_target();
                self.mark_paint_dirty(driver);
                res.handled = true;
                res.needs_redraw = true;
                return res;
            }
        }

        // 3. Global & List Keyboard Navigation (obeys filtered_indices strictly!)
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
                // Layered Esc: 1) IME preedit -> 2) Popup/Swap bar -> 3) Diff tab back to Overview + restore focus!
                if self.popup_open {
                    self.popup_open = false;
                    self.mark_layout_dirty(driver);
                    self.sync_ui_if_needed(driver);
                    let _ = self.restore_focus_to_return_target();
                } else if self.swap_bar_open {
                    self.close_swap_b_bar(driver);
                } else if self.active_tab == tab_key_diff() {
                    self.active_tab = tab_key_overview();
                    let _ = self.graph.set_i64(self.sig_active_tab, i64(self.active_tab));
                    self.mark_layout_dirty(driver);
                    self.sync_ui_if_needed(driver);
                    let _ = self.focus_control_id(self.preferred_list_focus_node_id());
                } else {
                    let _ = self.restore_focus_to_return_target();
                    self.mark_paint_dirty(driver);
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

        // 4. Unified ActionRouter dispatch (Ctrl+F -> act_focus_search, Tab/Shift+Tab, Space/Enter on focused button/checkbox/tab/row!)
        let prev_focus = self.focus.focused_node_id;
        let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, self.search_editor.has_preedit());
        if zui_controls.action_status_is_ok(act.status) {
            return self.apply_dispatched_action(driver, act, ke.timestamp_ns);
        }
        if self.focus.focused_node_id != prev_focus {
            self.mark_paint_dirty(driver);
            res.handled = true;
            res.needs_redraw = true;
            return res;
        }
        return res;
    }

    // Unified Accessibility / Assistive Technology action handler (AT-SPI & UIA).
    pub fn handle_semantics_action(
        self~,
        driver: zui_host.HostDriver~,
        req: zui_host.SemanticsActionRequest,
        timestamp_ns: u64,
    ) -> InputResult {
        self.sync_ui_if_needed(driver);
        let act = self.router.dispatch_semantics_action(self.tree~, self.focus~, self.a11y_tree^, req);
        return self.apply_dispatched_action(driver, act, timestamp_ns);
    }

    // ========================================================================
    // Persistent ControlTree Construction (ONCE per row-slot capacity) +
    // In-Place State Synchronization (ZERO full tree replacement on redraw!)
    // ========================================================================

    fn build_persistent_tree(self~, driver: zui_host.HostDriver~, lm: LayoutMetrics) {
        self.build_round += 1u64;
        self.tree_rebuilds += 1u64;
        let root = driver.root;
        var u = zui_controls.UiBuilder.begin(root, self.build_round);

        // 1. Toolbar controls (responsive sizing with generous horizontal padding at 640x400 and 960x540)
        let sw: i64 = if lm.compact { 120 } else { 200 };
        let bw_sm: i64 = if lm.compact { 46 } else { 64 };
        let bw_md: i64 = if lm.compact { 70 } else { 84 };
        let bw_c: i64 = if lm.compact { 52 } else { 84 };
        let th = i64(lm.toolbar_h);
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

        let theme_tok = make_size_tokens(sec_pre, bw_c, th);
        let theme_lbl = if lm.compact { "浅色" } else { "切换浅色" };
        let theme_raw = u.btn(theme_tok.as_slice(), theme_lbl, act_toggle_theme());
        let theme_el = u.name(theme_raw, "切换主题");

        let pop_tok = make_size_tokens(sec_pre, bw_c, th);
        let pop_lbl = if lm.compact { "弹窗" } else { "详情弹窗" };
        let pop_raw = u.btn(pop_tok.as_slice(), pop_lbl, act_toggle_detail_popup());
        let pop_btn_el = u.name(pop_raw, "详情弹窗");

        let badge_tok = make_size_tokens("", if lm.compact { 84 } else { 110 }, th - 4);
        let badge_el = u.txt(badge_tok.as_slice(), "共 0/0 条");

        let tb_items: [zui_controls.El; 8] = [search_el, filter_el, locate_el, swap_btn_el, copy_el, theme_el, pop_btn_el, badge_el];
        let tb_gap = if lm.compact { "p-4 gap-4 items-center" } else { "p-4 gap-6 items-center" };
        let toolbar = u.row(tb_gap, tb_items[0..8]^);

        // 2. Visible Error Banner slot (crisp unclipped text with compact py-4 padding!)
        let err_tok = make_size_tokens("Ctl px-8 py-4", lm.split_w, 30);
        let error_banner_el = u.txt(err_tok.as_slice(), "");

        // 3. Inline Swap-B Path Bar (hidden when !swap_bar_open)
        let swap_in_w = zui_abi.i64_max(180, lm.split_w - 190);
        let swap_in_tok = make_size_tokens("Ctl", swap_in_w, 30);
        let swap_in_raw = u.inp(swap_in_tok.as_slice(), "", "输入候选录制 B 路径 (.zrec) 后回车", act_submit_swap_b());
        let swap_input_el = u.name(swap_in_raw, "录制B路径输入框");
        let swap_sub_raw = u.btn("Act w-76 h-30", "加载 B", act_submit_swap_b());
        let swap_sub_el = u.name(swap_sub_raw, "确认加载B");
        let swap_can_raw = u.btn("Sec w-64 h-30", "取消", act_cancel_swap_b());
        let swap_can_el = u.name(swap_can_raw, "取消切换B");
        let swap_bar_el = u.row3("Panel px-6 py-2 gap-6 items-center", swap_input_el, swap_sub_el, swap_can_el);

        // 4. Filter Bar (hidden when !filter_panel_open)
        let chk_diff_raw = u.check("w-116 h-24", "仅看差异", self.only_diff, act_toggle_only_diff());
        let chk_diff_el = u.name(chk_diff_raw, "仅看差异");
        let chk_fail_raw = u.check("w-108 h-24", "仅看失败", self.only_failed, act_toggle_only_failed());
        let chk_fail_el = u.name(chk_fail_raw, "仅看失败");
        let hint_w = zui_abi.i64_max(140, lm.split_w - 260);
        let hint_tok = make_size_tokens("tx-mut", hint_w, 22);
        let filter_hint_el = u.txt(hint_tok.as_slice(), zui_data.comparison_scope_description_cn());
        let filter_bar_el = u.row3("px-6 py-2 gap-8 items-center", chk_diff_el, chk_fail_el, filter_hint_el);

        // 5. Left Pane: Recycled visible row slots (exact capacity for current viewport height!)
        self.row_slot_els.truncate(0);
        var left_children: Vec<zui_controls.El> = Vec.new();
        let row_tok = make_size_tokens("Event", lm.left_inner_w, 24);
        var r: i64 = 0;
        while r < lm.visible_row_capacity {
            let row_el = u.list_item(row_tok.as_slice(), zui_abi.ItemKey.invalid(), false, "", act_select_event());
            self.row_slot_els.push(row_el);
            left_children.push(row_el);
            r += 1;
        }
        let empty_tok = make_size_tokens("tx-mut", lm.left_inner_w, 26);
        let empty_list_el = u.txt(empty_tok.as_slice(), "无匹配回放事件（请调整中文搜索词或过滤条件）");
        left_children.push(empty_list_el);
        let left_pane = u.col("Panel p-6 gap-4", left_children.as_slice());

        // 6. Right Pane: Distinct Tabs (`TabAct` 3px accent underline vs `TabIdle`) + Clipped Details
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

        // 7. GM #1 Parent-Relative Detail Popup (zero global screen coordinates!)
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

        // Reconcile FocusManager against rebuilt tree safely.
        self.focus.reconcile_after_rebuild(self.tree~);
    }

    // Mutate existing ControlTree nodes in-place (preserving node_id, focus, and editor state!).
    fn sync_nodes_in_place(self~, driver: zui_host.HostDriver~, lm: LayoutMetrics) {
        // 1. Search editor text & selection
        let disp_search = self.search_editor.display_text_bytes();
        let _ = self.tree.set_node_text(self.search_el.node_id, disp_search.as_slice());
        self.tree.set_node_selection(self.search_el.node_id, self.search_editor.sel_anchor(), self.search_editor.caret_byte());

        // 2. Toolbar labels & badge
        let _ = self.tree.set_node_expanded(self.filter_toggle_el.node_id, self.filter_panel_open);
        let theme_label = if lm.compact {
            if self.dark_theme { "浅色" } else { "深色" }
        } else {
            if self.dark_theme { "切换浅色" } else { "切换深色" }
        };
        let _ = self.tree.set_node_text(self.theme_btn_el.node_id, theme_label);

        var badge_buf: Vec<u8> = Vec.new();
        push_bytes(badge_buf~, "共 ");
        push_i64(badge_buf~, self.filtered_indices.len());
        push_bytes(badge_buf~, "/");
        push_i64(badge_buf~, self.doc_a.len());
        push_bytes(badge_buf~, " 条");
        let _ = self.tree.set_node_text(self.badge_el.node_id, badge_buf.as_slice());

        // 3. Error banner visibility & text
        let _ = self.tree.set_node_hidden(self.error_banner_el.node_id, !self.has_error);
        if self.has_error {
            let err_tok = make_size_tokens("Ctl px-8 py-4", lm.split_w, 30);
            let _ = self.tree.set_node_style_tokens(self.error_banner_el.node_id, err_tok.as_slice());
            let _ = self.tree.set_node_text(self.error_banner_el.node_id, string.as_bytes(self.error_banner^));
        }

        // 4. Swap-B bar visibility & editor text
        let _ = self.tree.set_node_hidden(self.swap_bar_el.node_id, !self.swap_bar_open);
        if self.swap_bar_open {
            let disp_swap = self.swap_editor.display_text_bytes();
            let _ = self.tree.set_node_text(self.swap_input_el.node_id, disp_swap.as_slice());
            self.tree.set_node_selection(self.swap_input_el.node_id, self.swap_editor.sel_anchor(), self.swap_editor.caret_byte());
        }

        // 5. Filter bar visibility, checkbox labels & states
        let _ = self.tree.set_node_hidden(self.filter_bar_el.node_id, !self.filter_panel_open);
        let diff_chk_lbl = if self.mode.is_single_file() { "仅看录制标记" } else { "仅看差异" };
        let _ = self.tree.set_node_text(self.only_diff_el.node_id, diff_chk_lbl);
        let _ = self.tree.set_node_checked(self.only_diff_el.node_id, self.only_diff);
        let _ = self.tree.set_node_checked(self.only_failed_el.node_id, self.only_failed);

        // 6. Responsive split geometry
        let split_tok = make_size_tokens("", lm.split_w, lm.split_h);
        let _ = self.tree.set_node_style_tokens(self.split_el.node_id, split_tok.as_slice());
        let _ = self.tree.set_node_split_ratio(self.split_el.node_id, self.split_ratio);

        // 7. Left Pane visible rows (recycled persistent slots with ItemKey rebind safety!)
        let _ = self.vlist.sync_viewport(self.list_scroll_y, lm.list_body_h, self.list_order_rev, self.filtered_keys.as_slice());
        let vis_start = zui_abi.i64_clamp(self.vlist.visible_start, 0, zui_abi.i64_max(0, self.filtered_indices.len()));
        let row_tok = make_size_tokens("Event", lm.left_inner_w, 24);
        self.visible_row_els.truncate(0);
        self.visible_row_steps.truncate(0);

        let slot_count = self.row_slot_els.len();
        var s: i64 = 0;
        var shown_rows: i64 = 0;
        while s < slot_count {
            let slot_el = self.row_slot_els.as_slice()[s];
            let filt_idx = vis_start + s;
            if filt_idx < self.filtered_indices.len() {
                let step = self.filtered_indices.as_slice()[filt_idx];
                let ev = self.doc_a.events.at(step);
                let is_sel = self.selection.is_selected(ev.item_key);
                let _ = self.tree.set_node_hidden(slot_el.node_id, false);
                let _ = self.tree.set_node_style_tokens(slot_el.node_id, row_tok.as_slice());
                let _ = self.tree.set_node_item_key(slot_el.node_id, ev.item_key);
                let _ = self.tree.set_node_selected(slot_el.node_id, is_sel);
                let _ = self.tree.set_node_text(slot_el.node_id, string.as_bytes(ev.title^));

                // Fetch live updated binding from tree so handles stay exact!
                let live_idx = self.tree.find_index_by_node_id(slot_el.node_id);
                var live_el = slot_el;
                if live_idx >= 0 {
                    live_el.binding = self.tree.nodes.as_slice()[live_idx].binding;
                }
                self.visible_row_els.push(live_el);
                self.visible_row_steps.push(step);
                shown_rows += 1;
            } else {
                let _ = self.tree.set_node_hidden(slot_el.node_id, true);
                let _ = self.tree.set_node_selected(slot_el.node_id, false);
            }
            s += 1;
        }
        let _ = self.tree.set_node_hidden(self.empty_list_el.node_id, shown_rows > 0);
        if shown_rows == 0 {
            let emp_msg = if self.doc_a.len() == 0 {
                if self.has_error { "录制 A 加载失败（请查看顶部错误提示并重新加载）" } else { "当前录制为空（0 条事件）" }
            } else {
                "无匹配回放事件（请调整中文搜索词或过滤条件）"
            };
            let _ = self.tree.set_node_text(self.empty_list_el.node_id, emp_msg);
        }

        // 8. Right Pane Tabs & Detail Lines (strictly guarded for empty doc_a / empty selection!)
        let _ = self.tree.set_node_active_tab(self.tab_overview_btn_el.node_id, self.active_tab == tab_key_overview());
        let _ = self.tree.set_node_active_tab(self.tab_diff_btn_el.node_id, self.active_tab == tab_key_diff());
        let _ = self.tree.set_tabs_active_key(self.tabs_el.node_id, self.active_tab);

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

        if self.selected_step >= 0 && self.selected_step < self.doc_a.len() {
            let sel_ev = self.doc_a.events.at(self.selected_step);
            var ov_tgt_buf: Vec<u8> = Vec.new();
            push_bytes(ov_tgt_buf~, "命中目标: ");
            push_bytes(ov_tgt_buf~, string.as_bytes(sel_ev.hit_target^));

            var ov_hash_buf: Vec<u8> = Vec.new();
            push_bytes(ov_hash_buf~, "步骤 #");
            push_i64(ov_hash_buf~, sel_ev.step_index);
            push_bytes(ov_hash_buf~, " | 哈希: ");
            push_u64(ov_hash_buf~, sel_ev.state_hash);
            push_bytes(ov_hash_buf~, " | ");
            push_i64(ov_hash_buf~, sel_ev.timestamp_us / 1000);
            push_bytes(ov_hash_buf~, "ms");

            let _ = self.tree.set_node_text(self.ov_t1_el.node_id, string.as_bytes(sel_ev.title^));
            let _ = self.tree.set_node_text(self.ov_t2_el.node_id, string.as_bytes(sel_ev.detail^));
            let _ = self.tree.set_node_text(self.ov_t3_el.node_id, ov_tgt_buf.as_slice());
            let _ = self.tree.set_node_text(self.ov_t4_el.node_id, ov_hash_buf.as_slice());
        } else {
            let empty_hdr = if self.doc_a.len() == 0 { "无可用事件详情（录制为空或读取失败）" } else { "当前筛选无匹配项" };
            let _ = self.tree.set_node_text(self.ov_t1_el.node_id, empty_hdr);
            let _ = self.tree.set_node_text(self.ov_t2_el.node_id, "列表选中与键盘导航严格服从当前可见筛选结果。");
            let _ = self.tree.set_node_text(self.ov_t3_el.node_id, "");
            let _ = self.tree.set_node_text(self.ov_t4_el.node_id, "");
        }

        // Diff tab lines (honest status + comparison scope!)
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
                    push_u64(diff_l1~, info.key_a.item_id);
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
            push_bytes(diff_l4~, zui_data.comparison_scope_description_cn());
        }
        let _ = self.tree.set_node_text(self.df_t1_el.node_id, diff_l1.as_slice());
        let _ = self.tree.set_node_text(self.df_t2_el.node_id, diff_l2.as_slice());
        let _ = self.tree.set_node_text(self.df_t3_el.node_id, diff_l3.as_slice());
        let _ = self.tree.set_node_text(self.df_t4_el.node_id, diff_l4.as_slice());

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

    // Incremental sync: ONLY rebuilds tree when capacity changed; ONLY re-runs layout when dirty_layout;
    // on paint-only changes (hover/theme/expose), updates styles in-place with ZERO tree rebuild & ZERO layout run!
    pub fn sync_ui_if_needed(self~, driver: zui_host.HostDriver~) {
        let lm = compute_responsive_layout(driver.env.viewport, self.split_ratio, self.filter_panel_open, self.has_error, self.swap_bar_open);
        if !self.tree_built || self.dirty_tree || lm.visible_row_capacity != self.allocated_row_slots {
            self.build_persistent_tree(driver, lm);
            self.dirty_layout = true;
            self.dirty_paint = true;
        }

        let active_theme = self.themes.effective_theme(driver.env.high_contrast);
        if self.dirty_layout {
            self.sync_nodes_in_place(driver, lm);
            self.focus.reconcile_after_rebuild(self.tree~);
            zui_controls.layout_controls(self.tree~, driver.env^, self.styles~, active_theme^, self.fonts~, self.unicode^);
            let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
            self.layout_runs += 1u64;
            self.dirty_layout = false;
            self.dirty_paint = true;
        } else if self.dirty_paint {
            // Paint-only path (e.g. theme color switch, hover, focus ring, expose):
            // Update label/theme text only if needed, re-resolve colors in-place, ZERO tree rebuild & ZERO layout run!
            let theme_label = if self.dark_theme { "切换浅色" } else { "切换深色" };
            let _ = self.tree.set_node_text(self.theme_btn_el.node_id, theme_label);
            self.focus.reconcile_after_rebuild(self.tree~);
            zui_controls.update_styles_for_paint(self.tree~, driver.env^, self.styles~, active_theme^);
        }
    }

    // ========================================================================
    // UI-3: Single Canonical Render Path (Identical for Live Window & PPM Export!)
    // ========================================================================

    pub fn render_frame_bundle(
        self~,
        driver: zui_host.HostDriver~,
        write_ppm_path: [u8]^,
    ) -> RenderedFrameBundle {
        self.sync_ui_if_needed(driver);
        self.last_output_seq += 1u64;
        self.paint_runs += 1u64;

        let vp = driver.env.viewport;
        let scale = driver.env.scale;
        let active_theme = self.themes.effective_theme(driver.env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(vp, zui_abi.CornerRadiiF.zero(), bg_col);
        zui_controls.paint_controls(self.tree^, self.styles^, active_theme^, self.fonts~, self.raster_cache~, dl~);

        // Paint synchronized bottom TimelineView directly into the SAME DrawList!
        let tl_stats = self.timeline.record_draw_list(dl~);

        // Paint crisp FreeType/HarfBuzz millisecond ruler ticks AND Chinese track lane labels
        // identically on BOTH live window AND exported PPM!
        let mut_col = active_theme.muted.default_shade();
        var lbl_style = zui_abi.TextStyle.default_body();
        lbl_style.font_size = 11.0;
        lbl_style.line_height = 14.0;
        lbl_style.color = mut_col;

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
                    t_start, gs.len(), mut_col,
                );
            }
            ti += 1;
        }
        let trk_h = self.timeline.effective_track_h();
        var trk_style = lbl_style;
        trk_style.font_size = zui_abi.f64_clamp(trk_h - 2.0, 8.5, 11.0);
        trk_style.line_height = trk_style.font_size + 1.5;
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
                dl.glyph_run(lp, l_start, lgs.len(), mut_col);
            }
            trk += 1;
        }
        dl.pop_clip();

        // Prepare GPU frame (real pass plan consumed by VulkanBackend on Linux and D3D12Backend on Win32!)
        var opts = zui_gfx.PrepareOptions.standalone_window(
            driver.root,
            driver.surface,
            driver.device,
            vp,
            scale,
        );
        opts.output_seq = zui_abi.OutputSeq { seq: self.last_output_seq };
        opts.clear_color = bg_col;
        let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        let prepared = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        let pass_count = prepared.passes.passes.len();

        // Record diagnostics & populate InspectIndex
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

        // Rasterize onto linear-light SoftwareSurface at exact physical DPI resolution!
        let phys_w = zui_abi.snap_edge(vp.w, scale);
        let phys_h = zui_abi.snap_edge(vp.h, scale);
        var surf = zui_2d.SoftwareSurface.new(phys_w, phys_h, scale, driver.surface);
        surf.clear(bg_col);
        surf.rasterize(dl^);

        let checksum = surf.checksum_u64();
        self.dirty_paint = false;

        // Strictly ONLY encode & write PPM when explicitly requested by caller (ZERO wasted encoding in live window)!
        var ppm_ok = false;
        var ppm_len: i64 = 0;
        if write_ppm_path.len() > 0 {
            let encoded = surf.encode_ppm();
            ppm_len = encoded.len();
            surf.write_ppm(write_ppm_path) match {
                .ok(_) => { ppm_ok = true; },
                .err(_) => { ppm_ok = false; },
            };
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
            render_passes: pass_count,
            a11y_nodes: self.a11y_tree.nodes.len(),
            checksum_u64: checksum,
            ppm_written: ppm_ok,
            ppm_bytes: ppm_len,
            tree_rebuilds: self.tree_rebuilds,
            layout_runs: self.layout_runs,
            paint_runs: self.paint_runs,
        };

        return RenderedFrameBundle {
            surface: surf,
            prepared: prepared,
            metrics: metrics,
        };
    }
}
