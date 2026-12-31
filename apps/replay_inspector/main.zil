// ZUI Formal Chinese Replay Inspector & Offline Two-Recording First-Diff Viewer
// (v0.6.2 Stages 1–4 Flagship Application — ZERO Win32 dependency!).
//
// Integrates all 12 shared & Linux ZUI packages end-to-end:
//   zui_abi, zui_core, zui_style, zui_text, zui_2d, zui_gfx, zui_host,
//   zui_data, zui_controls, zui_timeline, zui_devtools, zui_platform_linux.

import std.env;
import std.io;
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
import zui_platform_linux;

// ============================================================================
// Action IDs (shared identically across Mouse, Keyboard, Touch, and AT-SPI)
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

pub fn tab_key_overview() -> u32 { return 1u32; }
pub fn tab_key_diff() -> u32 { return 2u32; }

// ============================================================================
// Explicit User Preferences Snapshot (Save / Restore)
// ============================================================================

pub struct InspectorPrefs {
    pub split_ratio: f64,
    pub dark_theme: bool,
    pub only_diff: bool,
    pub only_failed: bool,
    pub filter_panel_open: bool,
    pub active_tab: u32,
}

impl InspectorPrefs {
    pub fn defaults() -> InspectorPrefs {
        return InspectorPrefs {
            split_ratio: 0.50,
            dark_theme: true,
            only_diff: false,
            only_failed: false,
            filter_panel_open: true,
            active_tab: tab_key_overview(),
        };
    }
}

// ============================================================================
// Frame Render & Verification Outcome
// ============================================================================

pub struct RenderFrameOutcome {
    pub width_px: i64,
    pub height_px: i64,
    pub scale: f64,
    pub draw_ops: i64,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub timeline_drawn_items: i64,
    pub timeline_culled_items: i64,
    pub vulkan_passes: i64,
    pub a11y_nodes: i64,
    pub atspi_nodes: i64,
    pub checksum_u64: u64,
    pub ppm_written: bool,
    pub ppm_bytes: i64,
}

// ============================================================================
// Internal UTF-8 Formatting Helpers
// ============================================================================

fn push_bytes(buf: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        buf.push(src[i]);
        i += 1;
    }
}

fn push_i64(buf: Vec<u8>~, val: i64) {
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

fn push_u64(buf: Vec<u8>~, val: u64) {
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

fn diff_reason_cn(reason: zui_data.DiffReason) -> [u8]^ {
    return reason match {
        zui_data.DiffReason.None => "无差异",
        zui_data.DiffReason.StateHashMismatch => "状态哈希不一致 (StateHashMismatch)",
        zui_data.DiffReason.SeverityMismatch => "事件严重级别不一致 (SeverityMismatch)",
        zui_data.DiffReason.CategoryMismatch => "事件分类不一致 (CategoryMismatch)",
        zui_data.DiffReason.TitleMismatch => "事件标题不一致 (TitleMismatch)",
        zui_data.DiffReason.HitTargetMismatch => "命中目标不一致 (HitTargetMismatch)",
        zui_data.DiffReason.KeyMismatch => "业务键不一致 (KeyMismatch)",
        zui_data.DiffReason.LengthMismatch => "录制长度不一致 (LengthMismatch)",
    };
}

fn build_candidate_recording_b() -> zui_data.ReplayDocument {
    var doc_b = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 520);
    // Inject deterministic first divergence at step 42 (StateHashMismatch) and secondary divergence at step 198!
    let old_h42 = doc_b.events.at(42).state_hash;
    doc_b.events.at_mut(42).state_hash = old_h42 |^ 274877906944u64;
    doc_b.events.at_mut(198).severity = zui_data.EventSeverity.Error;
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

// ============================================================================
// InspectorApp: Full v0.6.2 Chinese Replay Inspector State & Pipeline
// ============================================================================

pub struct InspectorApp {
    // Recordings & Offline First-Diff Engine
    pub doc_a: zui_data.ReplayDocument,
    pub doc_b: zui_data.ReplayDocument,
    pub diff_report: zui_data.DiffReport,
    pub query_coord: zui_data.AsyncQueryCoordinator,
    pub vlist: zui_data.VirtualList,
    pub filtered_indices: Vec<i64>,
    pub filtered_keys: Vec<zui_abi.InstanceKey>,
    pub list_order_rev: u64,
    pub list_scroll_y: f64,

    // Core Reactive State & Selection
    pub graph: zui_core.ReactiveGraph,
    pub selection: zui_core.KeySel,
    pub selected_key: zui_abi.ItemKey,
    pub selected_step: i64,

    // Controls, Focus, Actions, Gestures & Chinese Search Editor
    pub search_editor: zui_controls.SharedTextEditor,
    pub focus: zui_controls.FocusManager,
    pub router: zui_controls.ActionRouter,
    pub arena: zui_controls.GestureArena,
    pub tree: zui_controls.ControlTree,
    pub build_round: u64,

    // Style, Theme, Fonts, Text & Timeline
    pub styles: zui_style.StyleRegistry,
    pub themes: zui_style.ThemeRegistry,
    pub fonts: zui_text.FontRegistry,
    pub unicode: zui_text.UnicodeProvider,
    pub raster_cache: zui_text.GlyphRasterCache,
    pub timeline: zui_timeline.TimelineView,

    // DevTools & Linux Platform Host / AT-SPI / Vulkan
    pub diag: zui_devtools.DiagRecorder,
    pub inspect_index: zui_devtools.InspectIndex,
    pub host: zui_platform_linux.WaylandHost,
    pub a11y_tree: zui_host.SemanticsTree,
    pub atspi: zui_platform_linux.AtSpiBridge,
    pub vulkan: zui_platform_linux.VulkanBackend,

    // User Preferences & Transient UI State
    pub split_ratio: f64,
    pub dark_theme: bool,
    pub filter_panel_open: bool,
    pub only_diff: bool,
    pub only_failed: bool,
    pub active_tab: u32,
    pub popup_open: bool,
    pub form_submit_count: u64,
    pub last_copied_location: string.String,
    pub last_clipboard_offer_id: u64,
    pub last_clipboard_ticket: zui_abi.AsyncReqTicket,
    pub last_popup_spec: zui_platform_linux.XdgPositionerSpec,
    pub last_output_seq: u64,

    // Mounted Control Handles (updated on every rebuild for deterministic routing/testing)
    pub search_el: zui_controls.El,
    pub filter_toggle_el: zui_controls.El,
    pub only_diff_el: zui_controls.El,
    pub only_failed_el: zui_controls.El,
    pub locate_diff_el: zui_controls.El,
    pub copy_loc_el: zui_controls.El,
    pub theme_btn_el: zui_controls.El,
    pub popup_btn_el: zui_controls.El,
    pub tab_overview_btn_el: zui_controls.El,
    pub tab_diff_btn_el: zui_controls.El,
    pub popup_el: zui_controls.El,
    pub visible_row_els: Vec<zui_controls.El>,
    pub visible_row_steps: Vec<i64>,
}

impl InspectorApp {
    pub fn new(width: f64, height: f64, scale: f64) -> InspectorApp {
        let probe = zui_platform_linux.probe_linux_runtime();
        var host = zui_platform_linux.WaylandHost.new_desktop_wayland(1u64, width, height, scale, probe);
        let root = host.driver.root;
        let dev = host.driver.device;

        var vk = zui_platform_linux.VulkanBackend.new(dev, host.probe^);
        vk.device_state.attach_surface(host.driver.surface);

        // Two formal 520-event Chinese recordings (Baseline A vs Candidate B with divergence at step 42).
        let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
        let doc_b = build_candidate_recording_b();
        let diff_report = zui_data.compare_recordings(doc_a^, doc_b^);

        // Open Chinese search editor bound to host TextSession.
        let search_sid = host.driver.mint_text_session_id(1u32);
        let search_binding = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
        let editor = zui_controls.SharedTextEditor.open(search_sid, search_binding, "", false);
        host.text_input.enter(search_sid);

        // Initialize timeline docked in bottom pane.
        let tl_rect = zui_abi.RectF.new(8.0, zui_abi.f64_max(200.0, height - 150.0), zui_abi.f64_max(200.0, width - 16.0), 142.0);
        let timeline = zui_timeline.TimelineView.from_replay_document(doc_a^, tl_rect);

        let first_key = doc_a.events.at(0).item_key;
        var sel = zui_core.KeySel.new();
        let _ = sel.select_single(first_key);

        let inv_el = zui_controls.El.invalid();
        let empty_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.zero());
        let empty_spec = zui_platform_linux.lower_popup_anchor_to_xdg_positioner(0u64, empty_anchor, zui_abi.SizeF.zero());

        var app = InspectorApp {
            doc_a: doc_a,
            doc_b: doc_b,
            diff_report: diff_report,
            query_coord: zui_data.AsyncQueryCoordinator.new(root, 1u64),
            vlist: zui_data.VirtualList.new_fixed(28.0, 2, 4),
            filtered_indices: Vec.new(),
            filtered_keys: Vec.new(),
            list_order_rev: 0u64,
            list_scroll_y: 0.0,
            graph: zui_core.ReactiveGraph.new(1u64),
            selection: sel,
            selected_key: first_key,
            selected_step: 0,
            search_editor: editor,
            focus: zui_controls.FocusManager.new(),
            router: zui_controls.ActionRouter.new(),
            arena: zui_controls.GestureArena.new(),
            tree: empty_control_tree(root),
            build_round: 0u64,
            styles: zui_style.StyleRegistry.new(),
            themes: zui_style.ThemeRegistry.new(),
            fonts: zui_text.FontRegistry.with_default_linux_fonts(),
            unicode: zui_text.UnicodeProvider.builtin(),
            raster_cache: zui_text.GlyphRasterCache.new(2097152),
            timeline: timeline,
            diag: zui_devtools.DiagRecorder.new(128, true),
            inspect_index: zui_devtools.InspectIndex.new(root, zui_abi.OutputSeq { seq: 0u64 }),
            host: host,
            a11y_tree: zui_host.SemanticsTree.new(root),
            atspi: zui_platform_linux.AtSpiBridge.new(root),
            vulkan: vk,
            split_ratio: 0.50,
            dark_theme: true,
            filter_panel_open: true,
            only_diff: false,
            only_failed: false,
            active_tab: tab_key_overview(),
            popup_open: false,
            form_submit_count: 0u64,
            last_copied_location: string.empty(),
            last_clipboard_offer_id: 0u64,
            last_clipboard_ticket: zui_abi.AsyncReqTicket.invalid(),
            last_popup_spec: empty_spec,
            last_output_seq: 0u64,
            search_el: inv_el,
            filter_toggle_el: inv_el,
            only_diff_el: inv_el,
            only_failed_el: inv_el,
            locate_diff_el: inv_el,
            copy_loc_el: inv_el,
            theme_btn_el: inv_el,
            popup_btn_el: inv_el,
            tab_overview_btn_el: inv_el,
            tab_diff_btn_el: inv_el,
            popup_el: inv_el,
            visible_row_els: Vec.new(),
            visible_row_steps: Vec.new(),
        };

        app.run_filter_sync();
        app.rebuild_and_layout();
        return app;
    }

    // Load two external UTF-8 `.zrec` files from disk and recompute offline read-only diff + timeline.
    pub fn load_external_recordings(self~, path_a: [u8]^, path_b: [u8]^) -> bool {
        let a = zui_data.load_recording_file(path_a, 1u64, self.doc_a.source_gen + 1u64);
        let b = zui_data.load_recording_file(path_b, 2u64, self.doc_b.source_gen + 1u64);
        let a_ok = a.is_present();
        let b_ok = b.is_present();
        self.doc_a = a;
        self.doc_b = b;
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);
        let tl_rect = self.timeline.viewport;
        if self.doc_a.len() > 0 {
            self.timeline = zui_timeline.TimelineView.from_replay_document(self.doc_a^, tl_rect);
            self.selected_step = 0;
            self.selected_key = self.doc_a.events.at(0).item_key;
            let _ = self.selection.select_single(self.selected_key);
        }
        self.run_filter_sync();
        self.rebuild_and_layout();
        return a_ok && b_ok;
    }

    // Replace only Candidate Recording B from disk and recompute offline FirstDiff immediately.
    pub fn replace_candidate_file(self~, path_b: [u8]^) -> bool {
        let b = zui_data.load_recording_file(path_b, 2u64, self.doc_b.source_gen + 1u64);
        let ok = b.is_present();
        self.doc_b = b;
        self.diff_report = zui_data.compare_recordings(self.doc_a^, self.doc_b^);
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
        self.rebuild_and_layout();
        return ok;
    }

    // Apply a direct UTF-8 query string to the shared search editor and re-filter.
    pub fn set_search_query(self~, query_utf8: [u8]^) {
        let cur_len = self.search_editor.committed_bytes().len();
        let _ = self.search_editor.session.replace_range(
            self.search_editor.session.session,
            self.search_editor.session.doc_rev,
            0u64,
            zui_host.TextIndexUnit.Utf8Byte,
            0,
            cur_len,
            query_utf8,
        );
        self.run_filter_sync();
    }

    pub fn save_prefs(self^) -> InspectorPrefs {
        return InspectorPrefs {
            split_ratio: self.split_ratio,
            dark_theme: self.dark_theme,
            only_diff: self.only_diff,
            only_failed: self.only_failed,
            filter_panel_open: self.filter_panel_open,
            active_tab: self.active_tab,
        };
    }

    pub fn restore_prefs(self~, prefs: InspectorPrefs) {
        self.split_ratio = zui_abi.f64_clamp(prefs.split_ratio, 0.25, 0.75);
        self.dark_theme = prefs.dark_theme;
        let theme_id = if self.dark_theme { 1u64 } else { 2u64 };
        let _ = self.themes.set_active_by_id(theme_id);
        self.only_diff = prefs.only_diff;
        self.only_failed = prefs.only_failed;
        self.filter_panel_open = prefs.filter_panel_open;
        self.active_tab = prefs.active_tab;
        self.run_filter_sync();
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
    }

    pub fn current_filter(self^) -> zui_data.QueryFilter {
        return zui_data.QueryFilter.from_bytes(
            self.search_editor.committed_bytes(),
            self.only_diff,
            self.only_failed,
            zui_data.category_mask_all(),
        );
    }

    // Submit an async query receipt (used directly in Stage 3 stale-query discard verification).
    pub fn submit_async_query(self~, filter: zui_data.QueryFilter) -> zui_data.QueryReceipt {
        return self.query_coord.submit(filter);
    }

    // Complete a specific query receipt against `doc_a` and sync VirtualList if accepted.
    pub fn complete_async_query(self~, receipt: zui_data.QueryReceipt, filter: zui_data.QueryFilter^) -> zui_data.CompleteOutcome {
        let fres = zui_data.filter_replay_document(self.doc_a^, filter, self.list_order_rev + 1u64);
        let outcome = self.query_coord.complete(receipt, fres.matched_indices, self.doc_a.source_gen);
        if outcome.eq(zui_data.CompleteOutcome.Accepted) {
            self.apply_committed_query_to_vlist();
        }
        return outcome;
    }

    // Synchronous filter roundtrip via AsyncQueryCoordinator (snapshot -> filter -> complete -> VirtualList sync).
    pub fn run_filter_sync(self~) {
        let filter = self.current_filter();
        let receipt = self.query_coord.submit(filter.clone());
        let fres = zui_data.filter_replay_document(self.doc_a^, filter^, self.list_order_rev + 1u64);
        let _ = self.query_coord.complete(receipt, fres.matched_indices, self.doc_a.source_gen);
        self.apply_committed_query_to_vlist();
    }

    fn apply_committed_query_to_vlist(self~) {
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
            self.filtered_indices.push(step);
            let k = self.doc_a.events.at(step).item_key;
            self.filtered_keys.push(zui_abi.InstanceKey.new(1u32, 1u64, k, 0u32));
            i += 1;
        }
        self.list_order_rev += 1u64;

        let list_vp_h = 250.0;
        if anchor.valid && self.filtered_keys.len() > 0 {
            let res = self.vlist.resolve_anchor(anchor, self.filtered_keys.as_slice(), list_vp_h);
            self.list_scroll_y = res.new_scroll_y;
        } else {
            self.list_scroll_y = 0.0;
        }
        let _ = self.vlist.sync_viewport(self.list_scroll_y, list_vp_h, self.list_order_rev, self.filtered_keys.as_slice());
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
    }

    // Reverse currently filtered items to exercise Stage 3 selection survival across arbitrary reorder!
    pub fn reverse_filtered_order(self~) {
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
        let _ = self.vlist.sync_viewport(self.list_scroll_y, 250.0, self.list_order_rev, self.filtered_keys.as_slice());
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
    }

    pub fn select_step(self~, step: i64) -> bool {
        if step < 0 || step >= self.doc_a.len() {
            return false;
        }
        let key = self.doc_a.events.at(step).item_key;
        self.selected_step = step;
        self.selected_key = key;
        let _ = self.selection.select_single(key);

        // Synchronize bottom TimelineView playhead & focus with the selected event!
        self.timeline.focused_index = step;
        self.timeline.selected_index = step;
        let ts = f64(self.doc_a.events.at(step).timestamp_us);
        self.timeline.set_playhead(ts);
        self.timeline.center_on_time(ts);

        // Scroll VirtualList to bring selected event into view if present in filtered results.
        let fi = self.filtered_indices.as_slice();
        var pos: i64 = -1;
        var i: i64 = 0;
        while i < fi.len() {
            if fi[i] == step {
                pos = i;
                break;
            }
            i += 1;
        }
        if pos >= 0 {
            let row_y = self.vlist.row_offset_for(pos, self.filtered_keys.len());
            self.list_scroll_y = zui_abi.f64_max(0.0, row_y - 56.0);
            let _ = self.vlist.sync_viewport(self.list_scroll_y, 250.0, self.list_order_rev, self.filtered_keys.as_slice());
        }
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
        return true;
    }

    // Locate first divergence from offline read-only two-recording comparator (NEVER executes recorded actions!).
    pub fn locate_first_diff(self~) -> i64 {
        let step = self.diff_report.first_diff_step();
        if step < 0 {
            return -1;
        }
        self.active_tab = tab_key_diff();
        let _ = self.select_step(step);
        let _ = self.diag.record_action(
            self.last_output_seq * 16667u64,
            self.host.driver.root,
            self.locate_diff_el.node_id,
            self.selected_key,
            "locate_first_diff",
            zui_devtools.SensitivityLevel.Public,
        );
        return step;
    }

    // Drag split pane divider using v0.6.2 §4.3 `zui_style.compute_split_panes`!
    pub fn drag_split_pane(self~, total_width: f64, delta_px: f64) -> zui_style.SplitPanes {
        var cfg = zui_style.SplitConfig.horizontal(self.split_ratio);
        cfg.drag_delta = delta_px;
        cfg.first_min = 120.0;
        cfg.second_min = 120.0;
        let panes = zui_style.compute_split_panes(total_width, cfg);
        self.split_ratio = panes.effective_ratio;
        self.host.driver.dirty_layout = true;
        self.host.driver.dirty_paint = true;
        return panes;
    }

    // Format current selected event location string for GM #2 async clipboard copy.
    pub fn format_selected_location(self^) -> string.String {
        var buf: Vec<u8> = Vec.new();
        push_bytes(buf~, "replay://step/");
        push_i64(buf~, self.selected_step);
        push_bytes(buf~, "?item_id=");
        push_u64(buf~, self.selected_key.item_id);
        if self.diff_report.first_diff_step() == self.selected_step {
            push_bytes(buf~, "&first_diff=1");
        }
        return zui_data.string_from_bytes_lossless(buf.as_slice());
    }

    // GM Rule #2: Initiate async clipboard write via WaylandClipboardBridge with GestureToken!
    pub fn copy_selected_location_async(self~, timestamp_ns: u64) -> (zui_host.ServiceReceipt, u64) {
        let loc = self.format_selected_location();
        self.last_copied_location = zui_data.clone_string_safe(loc^);
        let gesture = self.host.driver.mint_gesture_token(timestamp_ns);
        let (rec, oid) = self.host.clipboard.request_clipboard_write(
            self.host.driver~,
            gesture,
            1u64,
            self.copy_loc_el.binding.node_slot,
            self.copy_loc_el.binding.node_gen,
            string.as_bytes(loc^),
        );
        self.last_clipboard_offer_id = oid;
        self.last_clipboard_ticket = rec.ticket;
        return (rec, oid);
    }

    // Execute a dispatched action from Mouse, Keyboard, Touch, OR AT-SPI through one unified handler!
    pub fn apply_dispatched_action(self~, act: zui_controls.DispatchedAction, timestamp_ns: u64) -> bool {
        if !zui_controls.action_status_is_ok(act.status) {
            return false;
        }
        if act.action_id == act_toggle_filter_bar() {
            self.filter_panel_open = !self.filter_panel_open;
            self.host.driver.dirty_layout = true;
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_toggle_only_diff() {
            self.only_diff = !self.only_diff;
            self.run_filter_sync();
            return true;
        }
        if act.action_id == act_toggle_only_failed() {
            self.only_failed = !self.only_failed;
            self.run_filter_sync();
            return true;
        }
        if act.action_id == act_locate_first_diff() {
            let _ = self.locate_first_diff();
            return true;
        }
        if act.action_id == act_copy_location() {
            let _ = self.copy_selected_location_async(timestamp_ns);
            return true;
        }
        if act.action_id == act_toggle_theme() {
            self.dark_theme = !self.dark_theme;
            let tid = if self.dark_theme { 1u64 } else { 2u64 };
            let _ = self.themes.set_active_by_id(tid);
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_toggle_detail_popup() {
            self.popup_open = !self.popup_open;
            if self.popup_open {
                let p_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(690.0, 44.0, 96.0, 32.0));
                self.last_popup_spec = self.host.open_xdg_popup(
                    77u64,
                    self.popup_btn_el.binding,
                    p_anchor,
                    zui_abi.SizeF.new(240.0, 110.0),
                );
            }
            self.host.driver.dirty_layout = true;
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_close_popup() {
            self.popup_open = false;
            self.host.driver.dirty_layout = true;
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_tab_overview() {
            self.active_tab = tab_key_overview();
            self.host.driver.dirty_layout = true;
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_tab_diff() {
            self.active_tab = tab_key_diff();
            self.host.driver.dirty_layout = true;
            self.host.driver.dirty_paint = true;
            return true;
        }
        if act.action_id == act_search_submit() {
            self.form_submit_count += 1u64;
            self.run_filter_sync();
            return true;
        }
        if act.action_id == act_select_event() {
            let step = self.doc_a.find_step_by_key(act.item_key);
            if step >= 0 {
                let _ = self.select_step(step);
                return true;
            }
        }
        return false;
    }

    // Handle Linux zwp_text_input_v3 Chinese IME preedit + commit without triggering form submit!
    pub fn ime_preedit_and_commit(self~, preedit_utf8: [u8]^, commit_utf8: [u8]^, serial: u32, timestamp_ns: u64) -> zui_controls.EditorKeyOutcome {
        // 1. Preedit via zwp_text_input_v3 -> done(serial)
        self.host.text_input.on_preedit_string(preedit_utf8, preedit_utf8.len());
        let _ = self.host.text_input.on_done(serial, self.search_editor.session~);

        // 2. Pressing Enter/Confirm while preedit_active MUST commit composition and NEVER submit form!
        let enter_ev = zui_abi.KeyEvent {
            intent: zui_abi.KeyIntent.Confirm,
            physical_key: 13u32,
            pressed: true,
            repeat: false,
            modifiers: zui_abi.Modifiers.none(),
            timestamp_ns: timestamp_ns,
        };
        let gesture = self.host.driver.mint_gesture_token(timestamp_ns);
        let key_out = self.search_editor.handle_key_event(enter_ev, gesture, self.host.driver.services~, self.unicode^);

        // 3. Finalize zwp_text_input_v3 commit if caller supplied different committed Chinese characters
        if !zui_data.utf8_contains_fold(self.search_editor.committed_bytes(), commit_utf8) {
            self.host.text_input.on_commit_string(commit_utf8);
            self.host.text_input.on_preedit_string("", 0);
            let _ = self.host.text_input.on_done(serial + 1u32, self.search_editor.session~);
        }

        // Record edit in DevTools (public search query) and update filtered list!
        let _ = self.diag.record_text_session_edit(timestamp_ns, self.search_editor.session^, self.search_editor.committed_bytes());
        self.run_filter_sync();
        return key_out;
    }

    // Build Plain ZIL Author UI using `zui_controls.UiBuilder` and lay out against current `host.driver.env`.
    pub fn rebuild_and_layout(self~) {
        self.build_round += 1u64;
        let root = self.host.driver.root;
        var u = zui_controls.UiBuilder.begin(root, self.build_round);

        let vp = self.host.driver.env.viewport;
        let disp_search = self.search_editor.display_text_bytes();

        // 1. Top Toolbar (Visual hierarchy: only primary CTA "定位首差" uses bright `Act`; secondary actions use `Sec`)
        let search_raw = u.inp("Ctl w-220 h-32", disp_search.as_slice(), "搜索事件（中文/编号）", act_search_submit());
        let search_el = u.name(search_raw, "搜索事件");
        let filter_raw = u.btn("Sec w-72 h-32", "筛选", act_toggle_filter_bar());
        let filter_exp = u.expanded(filter_raw, self.filter_panel_open);
        let filter_el = u.name(filter_exp, "筛选开关");
        let locate_el = u.btn("Act w-92 h-32", "定位首差", act_locate_first_diff());
        let copy_el = u.btn("Sec w-92 h-32", "复制位置", act_copy_location());
        let theme_label = if self.dark_theme { "切换浅色" } else { "切换深色" };
        let theme_el = u.btn("Sec w-92 h-32", theme_label, act_toggle_theme());
        let pop_btn_el = u.btn("Sec w-92 h-32", "详情弹窗", act_toggle_detail_popup());

        // Summary badge text
        var badge_buf: Vec<u8> = Vec.new();
        push_bytes(badge_buf~, "共 ");
        push_i64(badge_buf~, self.filtered_indices.len());
        push_bytes(badge_buf~, "/");
        push_i64(badge_buf~, self.doc_a.len());
        push_bytes(badge_buf~, " 条");
        let badge_el = u.txt("w-120 h-28", badge_buf.as_slice());

        let tb_items: [zui_controls.El; 7] = [search_el, filter_el, locate_el, copy_el, theme_el, pop_btn_el, badge_el];
        let toolbar = u.row("p-6 gap-8 items-center", tb_items[0..7]^);

        // 2. Conditional Filter Bar via `u.when(self.filter_panel_open, ...)`
        let chk_diff_el = u.check("w-116 h-26", "仅看差异", self.only_diff, act_toggle_only_diff());
        let chk_fail_el = u.check("w-116 h-26", "仅看失败", self.only_failed, act_toggle_only_failed());
        let filter_hint = u.txt("tx-mut w-440 h-24", "Linux 实窗/无窗共享动作路径 · 鼠键 / 触控 / AT-SPI 协议");
        let filter_bar_inner = u.row3("px-6 py-4 gap-12 items-center", chk_diff_el, chk_fail_el, filter_hint);
        let filter_slot = u.when(self.filter_panel_open, filter_bar_inner);

        // 3. Left Pane: Virtualized visible Chinese event list synced from `self.vlist`!
        self.visible_row_els.truncate(0);
        self.visible_row_steps.truncate(0);
        let vis_start = self.vlist.visible_start;
        let vis_end = zui_abi.i64_min(self.filtered_indices.len(), vis_start + 8);
        var row_els: Vec<zui_controls.El> = Vec.new();
        var r = vis_start;
        while r < vis_end {
            let step = self.filtered_indices.as_slice()[r];
            let ev = self.doc_a.events.at(step);
            let is_sel = self.selection.is_selected(ev.item_key);
            let row_el = u.list_item("Event w-430 h-26", ev.item_key, is_sel, string.as_bytes(ev.title^), act_select_event());
            row_els.push(row_el);
            self.visible_row_els.push(row_el);
            self.visible_row_steps.push(step);
            r += 1;
        }
        if row_els.len() == 0 {
            let empty_lbl = u.txt("tx-mut w-360 h-28", "无匹配回放事件（请调整中文搜索词或过滤条件）");
            row_els.push(empty_lbl);
        }
        let left_pane = u.col("Panel p-8 gap-4", row_els.as_slice());

        // 4. Right Pane: Distinct Tab controls (`TabAct` with 3px accent underline vs `TabIdle`)
        let tab_ov_btn = u.tab_btn("w-96 h-30", "概览页签", self.active_tab == tab_key_overview(), act_tab_overview());
        let tab_df_btn = u.tab_btn("w-96 h-30", "差异页签", self.active_tab == tab_key_diff(), act_tab_diff());
        let tab_bar = u.row2("gap-8", tab_ov_btn, tab_df_btn);

        // Overview tab content
        let sel_ev = self.doc_a.events.at(zui_abi.i64_clamp(self.selected_step, 0, self.doc_a.len() - 1));
        var ov_hash_buf: Vec<u8> = Vec.new();
        push_bytes(ov_hash_buf~, "状态哈希: ");
        push_u64(ov_hash_buf~, sel_ev.state_hash);
        push_bytes(ov_hash_buf~, " | 时间戳: ");
        push_i64(ov_hash_buf~, sel_ev.timestamp_us);
        push_bytes(ov_hash_buf~, "us");

        var ov_tgt_buf: Vec<u8> = Vec.new();
        push_bytes(ov_tgt_buf~, "命中目标: ");
        push_bytes(ov_tgt_buf~, string.as_bytes(sel_ev.hit_target^));

        let ov_t1 = u.txt("w-420 h-26", string.as_bytes(sel_ev.title^));
        let ov_t2 = u.txt("w-420 h-26", string.as_bytes(sel_ev.detail^));
        let ov_t3 = u.txt("tx-mut w-420 h-24", ov_tgt_buf.as_slice());
        let ov_t4 = u.txt("tx-mut w-420 h-24", ov_hash_buf.as_slice());
        let ov_content = u.col4("p-8 gap-6", ov_t1, ov_t2, ov_t3, ov_t4);

        // Diff tab content (strictly read-only offline comparison of Baseline A vs Candidate B!)
        var diff_line1: Vec<u8> = Vec.new();
        var diff_line2: Vec<u8> = Vec.new();
        var diff_line3: Vec<u8> = Vec.new();
        self.diff_report.status match {
            zui_data.DiffStatus.NoDiff() => {
                push_bytes(diff_line1~, "双录制比对结论: 完全一致 (NoDiff)");
                push_bytes(diff_line2~, "只读离线比对已完成，未重放任何历史动作。");
            },
            zui_data.DiffStatus.FirstDiffAt(info) => {
                push_bytes(diff_line1~, "首次差异步骤: #");
                push_i64(diff_line1~, info.step_index);
                push_bytes(diff_line1~, " (业务键 item_id=");
                push_u64(diff_line1~, info.key_a.item_id);
                push_bytes(diff_line1~, ")");
                push_bytes(diff_line2~, "差异原因: ");
                push_bytes(diff_line2~, diff_reason_cn(info.reason));
                push_bytes(diff_line3~, "总差异步数: ");
                push_i64(diff_line3~, self.diff_report.total_diff_steps);
                push_bytes(diff_line3~, " / ");
                push_i64(diff_line3~, self.diff_report.compared_steps);
                push_bytes(diff_line3~, "（只读离线比对，绝不执行录制动作）");
            },
            zui_data.DiffStatus.MissingRecording() => {
                push_bytes(diff_line1~, "缺少录制文件 (MissingRecording)");
            },
            zui_data.DiffStatus.IncompatibleFormat(fm) => {
                push_bytes(diff_line1~, "录制格式不兼容: v");
                push_u64(diff_line1~, u64(fm.ver_a));
                push_bytes(diff_line1~, " vs v");
                push_u64(diff_line1~, u64(fm.ver_b));
            },
        };
        let df_t1 = u.txt("w-420 h-26", diff_line1.as_slice());
        let df_t2 = u.txt("w-420 h-26", diff_line2.as_slice());
        let df_t3 = u.txt("tx-mut w-420 h-24", diff_line3.as_slice());
        let df_content = u.col3("p-8 gap-6", df_t1, df_t2, df_t3);

        var tdefs: Vec<zui_controls.TabDef> = Vec.new();
        tdefs.push(zui_controls.TabDef.new(tab_key_overview(), "概览", ov_content));
        tdefs.push(zui_controls.TabDef.new(tab_key_diff(), "差异", df_content));
        let tabs_el = u.tabs("gap-4", self.active_tab, tdefs.as_slice());
        let right_pane = u.col2("Panel p-8 gap-8", tab_bar, tabs_el);

        let split_body = u.split("w-944 h-284", self.split_ratio, 220.0, 220.0, left_pane, right_pane);
        let main_col = u.col3("p-8 gap-6", toolbar, filter_slot, split_body);

        // 5. GM #1 Parent-Relative PopupAnchor (zero global screen coordinates!)
        let pop_txt = u.txt("w-210 h-24", "事件详情弹窗（父表面相对锚点）");
        let pop_close = u.btn("Act w-88 h-28", "关闭弹窗", act_close_popup());
        let pop_body = u.col2("Panel p-8 gap-6", pop_txt, pop_close);
        let pop_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(690.0, 44.0, 96.0, 32.0));
        let pop_el = u.popup("w-240 h-90", pop_btn_el.node_id, pop_anchor, false, pop_body);

        let root_el = u.stack2("", main_col, pop_el);
        var built = u.finish_build(root_el) match {
            .ok(t) => t,
            .err(_) => empty_control_tree(root),
        };

        // Respect popup_open visibility cleanly.
        let pidx = built.find_index_by_node_id(pop_el.node_id);
        if pidx >= 0 && !self.popup_open {
            built.nodes.as_mut_slice()[pidx].hidden = true;
            built.active_popup_idx = -1;
        }

        // Update timeline bottom dock geometry based on current viewport.
        let tl_h = zui_abi.f64_min(148.0, zui_abi.f64_max(90.0, vp.h * 0.27));
        self.timeline.viewport = zui_abi.RectF.new(8.0, zui_abi.f64_max(0.0, vp.h - tl_h - 8.0), zui_abi.f64_max(120.0, vp.w - 16.0), tl_h);

        // Run layout + semantics + AT-SPI bridge projection!
        let active_theme = self.themes.effective_theme(self.host.driver.env.high_contrast);
        zui_controls.layout_controls(built~, self.host.driver.env^, self.styles~, active_theme^, self.fonts~, self.unicode^);

        let a11y_sum = zui_controls.sync_semantics(built^, self.a11y_tree~);
        self.atspi.sync_from_tree(self.a11y_tree^, a11y_sum);

        self.tree = built;
        self.search_el = search_el;
        self.filter_toggle_el = filter_el;
        self.only_diff_el = chk_diff_el;
        self.only_failed_el = chk_fail_el;
        self.locate_diff_el = locate_el;
        self.copy_loc_el = copy_el;
        self.theme_btn_el = theme_el;
        self.popup_btn_el = pop_btn_el;
        self.tab_overview_btn_el = tab_ov_btn;
        self.tab_diff_btn_el = tab_df_btn;
        self.popup_el = pop_el;
    }

    // Paint ControlTree + direct 2D TimelineView -> prepare GPU frame -> compile Vulkan RenderPlan
    // -> rasterize onto real SoftwareSurface (with FreeType/HarfBuzz Chinese glyphs!) -> present via wl_shm!
    pub fn render_frame(self~, write_ppm_path: [u8]^) -> RenderFrameOutcome {
        self.rebuild_and_layout();
        self.last_output_seq += 1u64;

        let vp = self.host.driver.env.viewport;
        let scale = self.host.driver.env.scale;
        let active_theme = self.themes.effective_theme(self.host.driver.env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        // Paint full background + controls + real FreeType/HarfBuzz Chinese glyph runs!
        dl.fill_rect(vp, zui_abi.CornerRadiiF.zero(), bg_col);
        zui_controls.paint_controls(self.tree^, self.styles^, active_theme^, self.fonts~, self.raster_cache~, dl~);

        // Paint synchronized bottom TimelineView directly into the same DrawList (ZERO widget nodes!).
        let tl_stats = self.timeline.record_draw_list(dl~);

        // Paint crisp FreeType/HarfBuzz time-ruler ticks (`0ms`, `2ms`, ...) and Chinese track lane labels!
        let mut_col = active_theme.muted.default_shade();
        var lbl_style = zui_abi.TextStyle.default_body();
        lbl_style.font_size = 11.0;
        lbl_style.line_height = 14.0;
        lbl_style.color = mut_col;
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
            if gs.len() > 0 && tk.x + 38.0 <= self.timeline.content_right() {
                dl.glyph_run(
                    zui_abi.PointF.new(tk.x + 3.0, self.timeline.viewport.y + 4.0),
                    t_start, gs.len(), mut_col,
                );
            }
            ti += 1;
        }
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
                tname, 1u64, lbl_style, 48.0,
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

        // Prepare GPU frame & lower to Vulkan RenderPass plan!
        var opts = zui_gfx.PrepareOptions.standalone_window(
            self.host.driver.root,
            self.host.driver.surface,
            self.host.driver.device,
            vp,
            scale,
        );
        opts.output_seq = zui_abi.OutputSeq { seq: self.last_output_seq };
        opts.clear_color = bg_col;
        let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        let prepared = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        let vk_passes: i64 = self.vulkan.compile_render_plan(prepared.passes^) match {
            .ok(plan) => plan.passes.len(),
            .err(_) => 0,
        };

        // Record frame diagnostics & populate InspectIndex!
        let _ = self.diag.record_prepared_frame(self.last_output_seq * 16667u64, prepared^);
        self.inspect_index = zui_devtools.InspectIndex.new(self.host.driver.root, opts.output_seq);
        let nodes = self.tree.nodes.as_slice();
        var ni: i64 = 0;
        while ni < nodes.len() {
            let nd = nodes[ni]^;
            if !nd.rect.is_empty() {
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

        // Rasterize onto real linear-light SoftwareSurface at physical DPI resolution!
        let phys_w = zui_abi.snap_edge(vp.w, scale);
        let phys_h = zui_abi.snap_edge(vp.h, scale);
        var surf = zui_2d.SoftwareSurface.new(phys_w, phys_h, scale, self.host.driver.surface);
        surf.clear(bg_col);
        surf.rasterize(dl^);

        let checksum = surf.checksum_u64();
        let _ = self.host.present_software(surf^, zui_abi.RectI.new(0, 0, phys_w, phys_h));
        self.host.driver.mark_frame_presented();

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

        return RenderFrameOutcome {
            width_px: phys_w,
            height_px: phys_h,
            scale: scale,
            draw_ops: dl.op_count(),
            glyph_count: dl.glyph_count(),
            mask_count: dl.mask_count(),
            timeline_drawn_items: tl_stats.drawn_items,
            timeline_culled_items: tl_stats.culled_items,
            vulkan_passes: vk_passes,
            a11y_nodes: self.a11y_tree.nodes.len(),
            atspi_nodes: self.atspi.node_count(),
            checksum_u64: checksum,
            ppm_written: ppm_ok,
            ppm_bytes: ppm_len,
        };
    }

    // Render and return the live SoftwareSurface directly (for X11LiveWindow XPutImage presentation).
    pub fn render_to_surface(self~, write_ppm_path: [u8]^) -> (zui_2d.SoftwareSurface, RenderFrameOutcome) {
        self.rebuild_and_layout();
        self.last_output_seq += 1u64;
        let vp = self.host.driver.env.viewport;
        let scale = self.host.driver.env.scale;
        let active_theme = self.themes.effective_theme(self.host.driver.env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(vp, zui_abi.CornerRadiiF.zero(), bg_col);
        zui_controls.paint_controls(self.tree^, self.styles^, active_theme^, self.fonts~, self.raster_cache~, dl~);
        let tl_stats = self.timeline.record_draw_list(dl~);

        let phys_w = zui_abi.snap_edge(vp.w, scale);
        let phys_h = zui_abi.snap_edge(vp.h, scale);
        var surf = zui_2d.SoftwareSurface.new(phys_w, phys_h, scale, self.host.driver.surface);
        surf.clear(bg_col);
        surf.rasterize(dl^);

        let checksum = surf.checksum_u64();
        let _ = self.host.present_software(surf^, zui_abi.RectI.new(0, 0, phys_w, phys_h));
        self.host.driver.mark_frame_presented();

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
        let outcome = RenderFrameOutcome {
            width_px: phys_w,
            height_px: phys_h,
            scale: scale,
            draw_ops: dl.op_count(),
            glyph_count: dl.glyph_count(),
            mask_count: dl.mask_count(),
            timeline_drawn_items: tl_stats.drawn_items,
            timeline_culled_items: tl_stats.culled_items,
            vulkan_passes: 1,
            a11y_nodes: self.a11y_tree.nodes.len(),
            atspi_nodes: self.atspi.node_count(),
            checksum_u64: checksum,
            ppm_written: ppm_ok,
            ppm_bytes: ppm_len,
        };
        return (surf, outcome);
    }

    // Real interactive Linux X11 desktop window loop (presents via XPutImage, processes real OS mouse/key/resize).
    pub fn run_live_x11_window(self~, max_events: i64, write_ppm_path: [u8]^) -> i32 {
        let vp = self.host.driver.env.viewport;
        let w_px = zui_abi.snap_edge(vp.w, 1.0);
        let h_px = zui_abi.snap_edge(vp.h, 1.0);
        var win = zui_platform_linux.X11LiveWindow.open("ZUI 中文回放检查器 v0.6.2", w_px, h_px) match {
            Option.Some(w) => w,
            Option.None() => {
                let _ = io.println("提示: 未检测到可用 X11 DISPLAY，跳过实窗并退回无窗渲染。");
                let _ = self.render_frame(write_ppm_path);
                return 0;
            },
        };

        let (surf0, _) = self.render_to_surface(write_ppm_path);
        let _ = win.present_surface(surf0^);
        let _ = io.println("X11_LIVE_WINDOW_READY");

        var running = true;
        var handled: i64 = 0;
        var seq: u64 = 1u64;
        var idle_polls: i64 = 0;
        while running {
            let ev = win.poll_event(self.host.driver.env.rev, seq);
            seq += 1u64;
            var need_redraw = false;
            ev match {
                zui_platform_linux.X11OsEvent.None => {
                    idle_polls += 1;
                    if max_events > 0 && idle_polls > 250000 {
                        running = false;
                    }
                },
                zui_platform_linux.X11OsEvent.Expose => {
                    handled += 1;
                    idle_polls = 0;
                    need_redraw = true;
                },
                zui_platform_linux.X11OsEvent.Resized(nw, nh) => {
                    handled += 1;
                    idle_polls = 0;
                    if nw >= 320 && nh >= 240 {
                        self.host.driver.env.viewport = zui_abi.RectF.new(0.0, 0.0, f64(nw), f64(nh));
                        self.host.driver.env.rev += 1u64;
                        need_redraw = true;
                    }
                },
                zui_platform_linux.X11OsEvent.Pointer(pe) => {
                    handled += 1;
                    idle_polls = 0;
                    let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
                    if pout.activated {
                        if self.apply_dispatched_action(pout.action, pe.timestamp_ns) {
                            need_redraw = true;
                        }
                    } else if self.timeline.viewport.contains(pe.pos) {
                        let is_down = pe.phase match { zui_abi.PointerPhase.Down => true, _ => false };
                        if is_down {
                            let idx = self.timeline.pick_index_at(pe.pos.x, pe.pos.y);
                            if idx >= 0 && idx < self.doc_a.len() {
                                let _ = self.select_step(idx);
                                need_redraw = true;
                            }
                        }
                    }
                },
                zui_platform_linux.X11OsEvent.Key(ke) => {
                    handled += 1;
                    idle_polls = 0;
                    if ke.pressed {
                        ke.intent match {
                            zui_abi.KeyIntent.ArrowDown => {
                                if self.selected_step + 1 < self.doc_a.len() {
                                    let _ = self.select_step(self.selected_step + 1);
                                    need_redraw = true;
                                }
                            },
                            zui_abi.KeyIntent.ArrowUp => {
                                if self.selected_step > 0 {
                                    let _ = self.select_step(self.selected_step - 1);
                                    need_redraw = true;
                                }
                            },
                            zui_abi.KeyIntent.Confirm => {
                                let _ = self.locate_first_diff();
                                need_redraw = true;
                            },
                            zui_abi.KeyIntent.TabNext => {
                                let _ = self.focus.move_focus(self.tree~, true);
                                need_redraw = true;
                            },
                            zui_abi.KeyIntent.Cancel => {
                                let _ = self.router.handle_esc_one_layer(self.tree~, self.focus~, self.search_editor.has_preedit());
                                if self.popup_open {
                                    self.popup_open = false;
                                } else if self.active_tab == tab_key_diff() {
                                    self.active_tab = tab_key_overview();
                                }
                                need_redraw = true;
                            },
                            _ => {
                                let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, self.search_editor.has_preedit());
                                if self.apply_dispatched_action(act, ke.timestamp_ns) {
                                    need_redraw = true;
                                }
                            },
                        };
                    }
                },
                zui_platform_linux.X11OsEvent.CloseRequested => {
                    handled += 1;
                    running = false;
                },
            };

            if need_redraw {
                let (s_next, _) = self.render_to_surface(write_ppm_path);
                let _ = win.present_surface(s_next^);
            }
            if max_events > 0 && handled >= max_events {
                running = false;
            }
        }

        win.close();
        print_kv_i64("X11 实窗处理 OS 事件数: ", handled);
        print_kv_i64("X11 实窗结束时选中步骤: #", self.selected_step);
        return 0;
    }
}

// ============================================================================
// Standalone Flagship Binary Entrypoint (`main`) with External `.zrec` CLI
// ============================================================================

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn parse_i64_ascii(s: [u8]^) -> i64 {
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        let ch = s[i];
        if ch >= 48u8 && ch <= 57u8 {
            acc = acc * 10 + i64(ch - 48u8);
        }
        i += 1;
    }
    return acc;
}

fn print_kv_i64(label: [u8]^, value: i64) {
    var line: Vec<u8> = Vec.new();
    push_bytes(line~, label);
    push_i64(line~, value);
    let _ = io.println(line.as_slice());
}

fn print_kv_u64(label: [u8]^, value: u64) {
    var line: Vec<u8> = Vec.new();
    push_bytes(line~, label);
    push_u64(line~, value);
    let _ = io.println(line.as_slice());
}

fn generate_sample_recordings() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    if !zui_data.save_recording_file("examples/recordings/baseline_a.zrec", a^) { return 1; }
    if !zui_data.save_recording_file("examples/recordings/candidate_b_diff42.zrec", b42^) { return 2; }
    if !zui_data.save_recording_file("examples/recordings/candidate_c_diff108.zrec", c108^) { return 3; }
    let _ = io.println("已生成 3 份外部中文录制样例到 examples/recordings/");
    return 0;
}

pub fn main() -> i32 {
    let argc = env.arg_count();
    var path_a: Vec<u8> = Vec.new();
    var path_b: Vec<u8> = Vec.new();
    var query_arg: Vec<u8> = Vec.new();
    var ppm_arg: Vec<u8> = Vec.new();
    push_bytes(ppm_arg~, "/tmp/zui_replay_inspector.ppm");
    var do_locate_diff = true;
    var live_window = false;
    var max_events: i64 = 0;

    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--generate-samples") {
                    return generate_sample_recordings();
                } else if bytes_eq(s, "--a") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { path_a = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--b") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { path_b = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--query") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { query_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { ppm_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--locate-first-diff") {
                    do_locate_diff = true;
                } else if bytes_eq(s, "--live-window") {
                    live_window = true;
                } else if bytes_eq(s, "--max-events") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { max_events = parse_i64_ascii(v.as_slice()); }, Option.None() => {} };
                }
            },
            Option.None() => {},
        };
        i += 1;
    }

    var app = InspectorApp.new(960.0, 540.0, 1.0);
    if path_a.len() > 0 && path_b.len() > 0 {
        let _ = app.load_external_recordings(path_a.as_slice(), path_b.as_slice());
    } else if path_b.len() > 0 {
        let _ = app.replace_candidate_file(path_b.as_slice());
    }
    if query_arg.len() > 0 {
        app.set_search_query(query_arg.as_slice());
    }
    var first_diff: i64 = app.diff_report.first_diff_step();
    if do_locate_diff {
        first_diff = app.locate_first_diff();
    }

    if live_window {
        return app.run_live_x11_window(max_events, ppm_arg.as_slice());
    }

    let out = app.render_frame(ppm_arg.as_slice());
    let _ = io.println("=== ZUI v0.6.2 中文回放检查器与离线首差分析器 ===");
    print_kv_i64("基准录制 A 事件数: ", app.doc_a.len());
    print_kv_i64("候选录制 B 事件数: ", app.doc_b.len());
    print_kv_i64("过滤后匹配事件数: ", app.filtered_indices.len());
    print_kv_i64("离线首差定位步骤: #", first_diff);
    print_kv_i64("当前选中步骤: #", app.selected_step);
    print_kv_i64("差异总步数: ", app.diff_report.total_diff_steps);
    print_kv_i64("渲染分辨率宽(px): ", out.width_px);
    print_kv_i64("渲染分辨率高(px): ", out.height_px);
    print_kv_i64("绘制指令数(DrawOps): ", out.draw_ops);
    print_kv_i64("中文排版字形数(Glyphs): ", out.glyph_count);
    print_kv_i64("光栅化字形掩码数(Masks): ", out.mask_count);
    print_kv_i64("时间轴绘制片段数: ", out.timeline_drawn_items);
    print_kv_i64("时间轴粗裁剪片段数: ", out.timeline_culled_items);
    print_kv_i64("Vulkan 编译通道数: ", out.vulkan_passes);
    print_kv_i64("AT-SPI 无障碍节点数: ", out.atspi_nodes);
    print_kv_u64("线性光栅化校验和: ", out.checksum_u64);
    print_kv_i64("PPM 截图字节数: ", out.ppm_bytes);
    if out.ppm_written {
        var pline: Vec<u8> = Vec.new();
        push_bytes(pline~, "PPM 截图输出路径: ");
        push_bytes(pline~, ppm_arg.as_slice());
        let _ = io.println(pline.as_slice());
        return 0;
    }
    let _ = io.println("错误: 无法写出 PPM 截图");
    return 1;
}
