// Cross-platform business page tests for `apps/win_starter_app` (runs on Linux AND Windows!).
// Verifies rendering, live Chinese/English filtering, selection + keyboard navigation,
// detail form editing + switch + slider, in-memory save & undo, modal open/Esc/cancel/confirm
// with exact focus restoration, dark/light theme switch, HiDPI resize, and full smoke replay.

import app_page;
import std.env as env;
import std.fs as fs;
import std.int as std_int;
import std.time as time;
import std.utf8 as utf8;
import zui_abi;
import zui_win32_desktop as desktop;

fn bytes_contains(hay: [u8]^, needle: [u8]^) -> bool {
    if needle.len() == 0 { return true; }
    if hay.len() < needle.len() { return false; }
    var i: i64 = 0;
    while i + needle.len() <= hay.len() {
        var ok = true;
        var k: i64 = 0;
        while k < needle.len() {
            if hay[i + k] != needle[k] {
                ok = false;
                break;
            }
            k += 1;
        }
        if ok { return true; }
        i += 1;
    }
    return false;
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

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn click_node(page: app_page.StarterAppPage~, node_id: u64) -> bool {
    page.ensure_layout();
    let pt = page.node_center_logical(node_id) match {
        Option.Some(p) => p,
        Option.None() => { return false; }
    };
    let mods = zui_abi.Modifiers.none();
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.PointerMove(pt.x, pt.y, 0u32, mods));
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.PointerDown(pt.x, pt.y, 1u32, mods));
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.PointerUp(pt.x, pt.y, 1u32, mods));
    return true;
}

// Test 1: Initial render produces valid non-empty SoftwareSurface, BGRA32 DIB, and P6 PPM.
pub fn test_starter_initial_render_and_dib_packing() -> i32 {
    var page = app_page.StarterAppPage.new();
    if page.tasks.len() < 6 { return 1; }
    if page.filtered_count() != page.tasks.len() { return 2; }

    let out = page.render_frame(1024, 680, 1.0);
    if out.surface.width != 1024 || out.surface.height != 680 { return 3; }
    let dib = desktop.pack_surface_to_win32_bgra32(out.surface^);
    if !dib.is_valid_top_down() || dib.checksum == 0u64 { return 4; }
    if out.layout_runs < 1u64 || page.paint_runs != 1u64 { return 5; }

    let ppm = out.surface.encode_ppm();
    if ppm.len() < 1024 * 680 * 3 { return 6; }

    // Verify all primary interactive controls fit strictly inside the 1024x680 viewport!
    let check_ids: [u64; 10] = [
        page.search_input_node_id,
        page.theme_btn_node_id,
        page.new_task_btn_node_id,
        page.modal_trigger_btn_node_id,
        page.title_input_node_id,
        page.note_input_node_id,
        page.status_switch_node_id,
        page.slider_track_node_id,
        page.save_btn_node_id,
        page.status_banner_node_id,
    ];
    var ci: i64 = 0;
    while ci < 10 {
        let idx = page.tree.find_index_by_node_id(check_ids[ci]);
        if idx < 0 { return 7; }
        let r = page.tree.nodes.as_slice()[idx].rect;
        if r.is_empty() || r.x < 0.0 || r.y < 0.0 || r.right() > 1024.0 || r.bottom() > 680.0 {
            return 8;
        }
        ci += 1;
    }
    return 0;
}

// Test 2: Live Chinese & English search filtering + clear filter restoration.
pub fn test_starter_live_search_filter() -> i32 {
    var page = app_page.StarterAppPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    // Focus search box via click and type Chinese keyword "弹层"
    if !click_node(page~, page.search_input_node_id) { return 1; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("弹层")));
    if page.filtered_count() != 1 { return 2; }
    if page.selected_task_idx != 4 { return 3; } // T-105

    // Backspace removes "层", leaving "弹" (still matches T-105)
    let mods = zui_abi.Modifiers.none();
    let (ke_bs, ks_bs) = desktop.translate_vk_to_key_event(8, 1, true, mods, 100u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_bs, ks_bs));
    if !bytes_eq(page.search_query_bytes(), "弹") { return 4; }

    // Click "清空筛选" -> restores all 7 tasks
    if !click_node(page~, page.clear_filter_btn_node_id) { return 5; }
    if page.filtered_count() != 7 { return 6; }

    // Case-insensitive English filter "dpi" -> matches T-101
    if !click_node(page~, page.search_input_node_id) { return 7; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("dpi")));
    if page.filtered_count() != 1 || page.selected_task_idx != 0 { return 8; }
    return 0;
}

// Test 3: Click selection, Up/Down keyboard navigation, Wheel scrolling, and New Task creation.
pub fn test_starter_list_selection_keyboard_and_new_task() -> i32 {
    var page = app_page.StarterAppPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    // Click list slot #2 (index 2 -> T-103)
    let slot2 = page.list_slot_node_ids.as_slice()[2];
    if !click_node(page~, slot2) { return 1; }
    if page.selected_task_idx != 2 { return 2; }

    // Press ArrowDown -> index 3 (T-104)
    let mods = zui_abi.Modifiers.none();
    let (ke_dn, ks_dn) = desktop.translate_vk_to_key_event(40, 1, true, mods, 200u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_dn, ks_dn));
    if page.selected_task_idx != 3 { return 3; }

    // Press ArrowUp -> back to index 2 (T-103)
    let (ke_up, ks_up) = desktop.translate_vk_to_key_event(38, 1, true, mods, 300u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_up, ks_up));
    if page.selected_task_idx != 2 { return 4; }

    // Wheel down -> moves to index 3
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.Wheel(180.0, 260.0, 0.0, 48.0, mods));
    if page.selected_task_idx != 3 { return 5; }

    // Click "+ 新建任务" -> 8 tasks total, newly created task selected
    if !click_node(page~, page.new_task_btn_node_id) { return 6; }
    if page.tasks.len() != 8 || page.selected_task_idx != 7 { return 7; }
    return 0;
}

// Test 4: Detail form text edit, status switch toggle, slider click/drag, in-memory Save & Undo.
pub fn test_starter_detail_form_save_and_undo() -> i32 {
    var page = app_page.StarterAppPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    let orig_title = clone_bytes(page.tasks.as_slice()[0].title.as_slice());
    let orig_completed = page.tasks.as_slice()[0].completed;

    // Focus title input, type " [已更新]"
    if !click_node(page~, page.title_input_node_id) { return 1; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" [已更新]")));
    if !page.draft_dirty { return 2; }

    // Toggle status switch
    if !click_node(page~, page.status_switch_node_id) { return 3; }
    if page.draft_completed == orig_completed { return 4; }

    // Click slider at ~25% along track
    page.ensure_layout();
    let tidx = page.tree.find_index_by_node_id(page.slider_track_node_id);
    if tidx < 0 { return 5; }
    let tr = page.tree.nodes.as_slice()[tidx].rect;
    let mods = zui_abi.Modifiers.none();
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.PointerDown(tr.x + tr.w * 0.25, tr.y + tr.h * 0.5, 1u32, mods));
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.PointerUp(tr.x + tr.w * 0.25, tr.y + tr.h * 0.5, 1u32, mods));
    if page.draft_priority < 20 || page.draft_priority > 30 { return 6; }

    // Click "保存修改（内存）" -> updates task in memory and banner clearly notes in-memory save
    if !click_node(page~, page.save_btn_node_id) { return 7; }
    if page.save_count != 1u64 || page.draft_dirty { return 8; }
    if !bytes_contains(page.tasks.as_slice()[0].title.as_slice(), "[已更新]") { return 9; }
    if !bytes_contains(page.status_banner.as_slice(), "内存事务保存，未写磁盘") { return 10; }

    // Click "撤销" -> restores original title, completed status, and priority
    if !click_node(page~, page.undo_btn_node_id) { return 11; }
    if page.undo_count != 1u64 { return 12; }
    if !bytes_eq(page.tasks.as_slice()[0].title.as_slice(), orig_title.as_slice()) { return 13; }
    if page.tasks.as_slice()[0].completed != orig_completed { return 14; }
    return 0;
}

// Test 5: Modal overlay blocks background, Esc & Cancel close modal and restore focus to trigger button!
pub fn test_starter_modal_esc_and_focus_restoration() -> i32 {
    var page = app_page.StarterAppPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    // Open modal via trigger button
    if !click_node(page~, page.modal_trigger_btn_node_id) { return 1; }
    if !page.modal_open { return 2; }
    if page.focus.focused_node_id == page.modal_trigger_btn_node_id { return 3; }

    // Background click (theme button) MUST be blocked while modal is open!
    let dark_before = page.dark_theme;
    let _ = click_node(page~, page.theme_btn_node_id);
    if page.dark_theme != dark_before { return 4; }

    // Press Esc -> closes modal AND restores focus back to modal_trigger_btn_node_id!
    let mods = zui_abi.Modifiers.none();
    let (ke_esc, ks_esc) = desktop.translate_vk_to_key_event(27, 1, true, mods, 400u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_esc, ks_esc));
    if page.modal_open { return 5; }
    if !page.focus_restored_after_modal { return 6; }
    if page.focus.focused_node_id != page.modal_trigger_btn_node_id { return 7; }

    // Re-open modal and click Confirm button -> marks task reviewed & restores focus!
    if !click_node(page~, page.modal_trigger_btn_node_id) { return 8; }
    if !page.modal_open { return 9; }
    if !click_node(page~, page.modal_confirm_btn_node_id) { return 10; }
    if page.modal_open || !page.focus_restored_after_modal { return 11; }
    if page.modal_confirm_count != 1u64 || !page.tasks.as_slice()[0].reviewed { return 12; }
    return 0;
}

// Test 6: Dark/Light theme switch changes rendered pixels + HiDPI 125% resize renders cleanly.
pub fn test_starter_theme_and_hidpi_render() -> i32 {
    var page = app_page.StarterAppPage.new();
    let f_dark = page.render_frame(640, 420, 1.0);
    let c_dark = f_dark.surface.checksum_u64();

    // Toggle theme to Light -> rendered pixels MUST differ!
    if !click_node(page~, page.theme_btn_node_id) { return 1; }
    if page.dark_theme { return 2; }
    let f_light = page.render_frame(640, 420, 1.0);
    let c_light = f_light.surface.checksum_u64();
    if c_light == c_dark { return 3; }

    // Resize + 125% DPI change renders cleanly
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.DpiChanged(120u32, 1.25, 800, 525));
    let f_hidpi = page.render_frame(800, 525, 1.25);
    if f_hidpi.surface.width != 800 || f_hidpi.surface.height != 525 { return 4; }
    if f_hidpi.surface.checksum_u64() == 0u64 { return 5; }
    return 0;
}

// Test 7: Full end-to-end smoke script simulation (matches live Windows HWND --smoke-hwnd sequence!).
pub fn test_starter_full_smoke_script_replay() -> i32 {
    var smoke_page = app_page.StarterAppPage.new();
    var stats = desktop.DesktopFrameStats.new(1024, 680, 1.0);
    var closed = false;
    var step_guard: i32 = 0;
    var first_checksum: u64 = 0u64;
    while !closed && step_guard < 20 {
        if step_guard == 0 {
            let out = smoke_page.render_frame(1024, 680, 1.0);
            first_checksum = out.surface.checksum_u64();
            stats.record_present(out.surface.width, out.surface.height, 1.0, out.layout_runs, out.style_evals);
        } else {
            smoke_page.ensure_layout();
            stats.record_present(1024, 680, 1.0, smoke_page.layout_runs, 0u64);
        }
        smoke_page.next_smoke_action(stats^) match {
            Option.None() => { break; }
            Option.Some(act) => {
                act match {
                    desktop.SmokeAction.ClickLogical(x, y) => {
                        let m = zui_abi.Modifiers.none();
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.PointerMove(x, y, 0u32, m));
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.PointerDown(x, y, 1u32, m));
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.PointerUp(x, y, 1u32, m));
                    }
                    desktop.SmokeAction.TypeTextUtf8(b) => {
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(b));
                    }
                    desktop.SmokeAction.PressVirtualKey(vk) => {
                        let (ke, ks) = desktop.translate_vk_to_key_event(vk, 1, true, zui_abi.Modifiers.none(), 900u64);
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke, ks));
                    }
                    desktop.SmokeAction.WheelAt(x, y, d) => {
                        let dy = (0.0 - (f64(d) / 120.0)) * 48.0;
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.Wheel(x, y, 0.0, dy, zui_abi.Modifiers.none()));
                    }
                    desktop.SmokeAction.RequestClose => {
                        let _ = smoke_page.handle_desktop_event(desktop.DesktopInputEvent.CloseRequested);
                        closed = true;
                    }
                };
            }
        };
        step_guard += 1;
    }

    let final_out = smoke_page.render_frame(1024, 680, 1.0);
    if first_checksum == 0u64 || final_out.surface.checksum_u64() == first_checksum { return 5; }
    if !closed { return 6; }
    if !smoke_page.smoke_checks.all_passed() { return 7; }
    if smoke_page.save_count < 1u64 || smoke_page.dark_theme { return 8; }
    return 0;
}

// Test 8: GPT-6 exact draft-preservation repro:
// - Append "X01234" to row 0 (32B -> 38B, dirty == true) + custom caret/selection
// - Click ALREADY-SELECTED row 0 -> strict no-op (still 38B, dirty == true, selection intact)
// - Wheel over detail pane & toolbar -> ignored (selection stays 0, draft intact)
// - Wheel inside list pane at (180, 260) -> switches 0 -> 1 cleanly (row 1 clean, row 0 draft saved)
// - Switch back to row 0 -> exact 38B "X01234", selection, and dirty == true restored!
// - Filter away to T-105, edit T-105, clear filter, switch back to row 0, save -> filter syncs,
//   row 0 dirty clears, and T-105's pending draft remains preserved!
pub fn test_starter_draft_preservation_and_region_scoped_wheel() -> i32 {
    var page = app_page.StarterAppPage.new();
    page.ensure_layout();

    // Row 0 initial title ("渲染管线 DPI 自适应校验") is 32 UTF-8 bytes
    if page.selected_task_idx != 0 || page.selected_task_id != 101u64 { return 1; }
    if page.draft_title_bytes().len() != 32 || page.draft_dirty { return 2; }

    // Append "X01234" -> 38 bytes & dirty == true
    if !click_node(page~, page.title_input_node_id) { return 3; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("X01234")));
    if page.draft_title_bytes().len() != 38 || !page.draft_dirty { return 4; }
    if !bytes_contains(page.draft_title_bytes(), "X01234") { return 5; }

    // Create a non-trivial selection (Shift+Left twice: anchor=38, caret=36)
    let shift_mods = zui_abi.Modifiers.new(true, false, false, false);
    let (ke_l1, ks_l1) = desktop.translate_vk_to_key_event(37, 1, true, shift_mods, 100u64);
    let (ke_l2, ks_l2) = desktop.translate_vk_to_key_event(37, 1, true, shift_mods, 110u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_l1, ks_l1));
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_l2, ks_l2));
    let want_anchor = page.title_editor.sel_anchor();
    let want_caret = page.title_editor.caret_byte();
    if want_anchor != 38 || want_caret != 36 { return 6; }

    // 1. Click ALREADY-SELECTED row 0 -> MUST be a strict NO-OP on text, selection, and dirty!
    let slot0 = page.list_slot_node_ids.as_slice()[0];
    if !click_node(page~, slot0) { return 7; }
    if page.selected_task_idx != 0 || !page.draft_dirty { return 8; }
    if page.draft_title_bytes().len() != 38 || !bytes_contains(page.draft_title_bytes(), "X01234") { return 9; }
    if page.title_editor.sel_anchor() != want_anchor || page.title_editor.caret_byte() != want_caret { return 10; }

    // 2. Wheel over DETAIL pane -> MUST be ignored (no selection jump, draft intact)
    let mods = zui_abi.Modifiers.none();
    let rp_pt = page.node_center_logical(page.right_pane_node_id) match {
        Option.Some(p) => p,
        Option.None() => { return 11; }
    };
    let w_detail = page.handle_desktop_event(desktop.DesktopInputEvent.Wheel(rp_pt.x, rp_pt.y, 0.0, 48.0, mods));
    if w_detail.needs_redraw || page.selected_task_idx != 0 || !page.draft_dirty { return 12; }
    if page.draft_title_bytes().len() != 38 { return 13; }

    // 3. Wheel over TOOLBAR -> MUST also be ignored
    let tb_pt = page.node_center_logical(page.toolbar_row_node_id) match {
        Option.Some(p) => p,
        Option.None() => { return 14; }
    };
    let w_tb = page.handle_desktop_event(desktop.DesktopInputEvent.Wheel(tb_pt.x, tb_pt.y, 0.0, 48.0, mods));
    if w_tb.needs_redraw || page.selected_task_idx != 0 || !page.draft_dirty { return 15; }

    // 4. Wheel inside LIST pane at (180, 260) -> switches 0 -> 1, persists row 0 draft, loads clean row 1
    let w_list = page.handle_desktop_event(desktop.DesktopInputEvent.Wheel(180.0, 260.0, 0.0, 48.0, mods));
    if !w_list.needs_redraw || page.selected_task_idx != 1 || page.selected_task_id != 102u64 { return 16; }
    if page.draft_dirty { return 17; }
    if !page.has_pending_draft(101u64) { return 18; }

    // 5. Switch BACK to row 0 -> exact 38B "X01234", selection (38..36), and dirty == true restored!
    if !click_node(page~, slot0) { return 19; }
    if page.selected_task_idx != 0 || !page.draft_dirty { return 20; }
    if page.draft_title_bytes().len() != 38 || !bytes_contains(page.draft_title_bytes(), "X01234") { return 21; }
    if page.title_editor.sel_anchor() != want_anchor || page.title_editor.caret_byte() != want_caret { return 22; }

    // 6. Filter away to T-105 (task_id=105, idx=4) -> auto-switches without losing row 0 draft!
    if !click_node(page~, page.search_input_node_id) { return 23; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("T-105")));
    if page.filtered_count() != 1 || page.selected_task_idx != 4 || page.draft_dirty { return 24; }
    if !page.has_pending_draft(101u64) { return 25; }

    // Edit T-105 title as a second concurrent unsaved draft
    if !click_node(page~, page.title_input_node_id) { return 26; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" [D5]")));
    if !page.draft_dirty { return 27; }

    // Clear filter (keeps T-105 selected & dirty), then switch back to row 0 and save row 0
    if !click_node(page~, page.clear_filter_btn_node_id) { return 28; }
    if page.filtered_count() != 7 || page.selected_task_idx != 4 || !page.draft_dirty { return 29; }
    if !click_node(page~, slot0) { return 30; }
    if page.selected_task_idx != 0 || !page.draft_dirty || page.draft_title_bytes().len() != 38 { return 31; }
    if !page.has_pending_draft(105u64) { return 32; }

    // Save row 0 in memory -> commits "X01234", clears row 0 draft, preserves T-105 draft, keeps in-memory banner!
    if !click_node(page~, page.save_btn_node_id) { return 33; }
    if page.draft_dirty || page.has_pending_draft(101u64) { return 34; }
    if !bytes_contains(page.tasks.as_slice()[0].title.as_slice(), "X01234") { return 35; }
    if !bytes_contains(page.status_banner.as_slice(), "内存事务保存，未写磁盘") { return 36; }
    if !page.has_pending_draft(105u64) { return 37; }
    return 0;
}

fn check_child_inside_parent(
    page: app_page.StarterAppPage^,
    parent_id: u64,
    child_id: u64,
    min_h: f64,
) -> bool {
    let pidx = page.tree.find_index_by_node_id(parent_id);
    let cidx = page.tree.find_index_by_node_id(child_id);
    if pidx < 0 || cidx < 0 { return false; }
    let pr = page.tree.nodes.as_slice()[pidx].rect;
    let cn = page.tree.nodes.as_slice()[cidx]^;
    if cn.hidden || cn.rect.is_empty() { return false; }
    let cr = cn.rect;
    if cr.w < 16.0 || cr.h < min_h { return false; }
    let eps = 0.05;
    if cr.x < pr.x - eps || cr.y < pr.y - eps { return false; }
    if cr.right() > pr.right() + eps || cr.bottom() > pr.bottom() + eps { return false; }
    // Ensure node height strictly covers its vertical padding + border + line height (zero glyph clipping!)
    let rs = cn.resolved_style;
    let min_text_box_h = rs.padding.top + rs.padding.bottom + rs.border_width * 2.0 + rs.line_height;
    if cr.h + eps < min_text_box_h { return false; }
    return true;
}

fn verify_layout_at_dpi(page: app_page.StarterAppPage~, dpi: u32, scale: f64) -> i32 {
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.DpiChanged(dpi, scale, 1024, 680));
    page.ensure_layout();

    let env = page.current_layout_env();
    let lw = env.viewport.w;
    let lh = env.viewport.h;

    // 1. Toolbar fits strictly within viewport
    let tb_idx = page.tree.find_index_by_node_id(page.toolbar_row_node_id);
    if tb_idx < 0 { return 1; }
    let tb_r = page.tree.nodes.as_slice()[tb_idx].rect;
    if tb_r.is_empty() || tb_r.x < 0.0 || tb_r.y < 0.0 || tb_r.right() > lw + 0.05 || tb_r.bottom() > lh + 0.05 {
        return 2;
    }

    // 2. All 6 toolbar children fit strictly inside toolbar_row with zero clipping and zero horizontal overlap!
    let tb_kids: [u64; 6] = [
        page.toolbar_title_node_id,
        page.search_input_node_id,
        page.theme_btn_node_id,
        page.new_task_btn_node_id,
        page.modal_trigger_btn_node_id,
        page.count_badge_node_id,
    ];
    var prev_right: f64 = -1.0;
    var i: i64 = 0;
    while i < 6 {
        if !check_child_inside_parent(page, page.toolbar_row_node_id, tb_kids[i], 20.0) {
            return 10 + i32(i);
        }
        let cidx = page.tree.find_index_by_node_id(tb_kids[i]);
        let cr = page.tree.nodes.as_slice()[cidx].rect;
        if prev_right >= 0.0 && cr.x < prev_right - 0.05 {
            return 20 + i32(i);
        }
        prev_right = cr.right();
        i += 1;
    }

    // 3. Left & right panes sit below toolbar without overlapping toolbar or viewport edges
    let lp_idx = page.tree.find_index_by_node_id(page.left_pane_node_id);
    let rp_idx = page.tree.find_index_by_node_id(page.right_pane_node_id);
    if lp_idx < 0 || rp_idx < 0 { return 30; }
    let lp_r = page.tree.nodes.as_slice()[lp_idx].rect;
    let rp_r = page.tree.nodes.as_slice()[rp_idx].rect;
    if lp_r.y < tb_r.bottom() - 0.05 || rp_r.y < tb_r.bottom() - 0.05 { return 31; }
    if lp_r.right() > rp_r.x + 0.05 { return 32; }
    if lp_r.bottom() > lh + 0.05 || rp_r.bottom() > lh + 0.05 || rp_r.right() > lw + 0.05 { return 33; }

    // 4. List header, summary, and all visible task slots fit strictly inside left_pane
    if !check_child_inside_parent(page, page.left_pane_node_id, page.list_header_node_id, 16.0) { return 34; }
    if !check_child_inside_parent(page, page.left_pane_node_id, page.list_summary_node_id, 14.0) { return 35; }
    var si: i64 = 0;
    while si < page.filtered_count() && si < page.list_slot_node_ids.len() {
        let snid = page.list_slot_node_ids.as_slice()[si];
        if !check_child_inside_parent(page, page.left_pane_node_id, snid, 20.0) {
            return 40 + i32(si);
        }
        si += 1;
    }

    // 5. All detail form controls fit strictly inside right_pane (and action buttons inside form_actions_row)
    let rp_kids: [u64; 9] = [
        page.detail_header_node_id,
        page.title_label_node_id,
        page.title_input_node_id,
        page.note_label_node_id,
        page.note_input_node_id,
        page.status_switch_node_id,
        page.priority_label_node_id,
        page.slider_track_node_id,
        page.status_banner_node_id,
    ];
    var ri: i64 = 0;
    while ri < 9 {
        if !check_child_inside_parent(page, page.right_pane_node_id, rp_kids[ri], 14.0) {
            return 50 + i32(ri);
        }
        ri += 1;
    }
    if !check_child_inside_parent(page, page.slider_track_node_id, page.slider_bar_node_id, 18.0) { return 60; }
    let act_kids: [u64; 3] = [
        page.save_btn_node_id,
        page.undo_btn_node_id,
        page.clear_filter_btn_node_id,
    ];
    var ai: i64 = 0;
    while ai < 3 {
        if !check_child_inside_parent(page, page.form_actions_row_node_id, act_kids[ai], 24.0) {
            return 61 + i32(ai);
        }
        ai += 1;
    }
    return 0;
}

fn bytes_ends_with(hay: [u8]^, suffix: [u8]^) -> bool {
    if hay.len() < suffix.len() { return false; }
    let off = hay.len() - suffix.len();
    var i: i64 = 0;
    while i < suffix.len() {
        if hay[off + i] != suffix[i] { return false; }
        i += 1;
    }
    return true;
}

fn append_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn append_i64(dst: Vec<u8>~, v: i64) {
    let dec = std_int.format_i64(v);
    var i: i64 = 0;
    while i < dec.len {
        dst.push(dec.bytes[i]);
        i += 1;
    }
}

fn resolve_test_temp_dir() -> Vec<u8> {
    env.get("RUNNER_TEMP") match {
        Option.Some(v) => { if v.len() > 0 { return v; } }
        Option.None() => {}
    };
    env.get("TEMP") match {
        Option.Some(v) => { if v.len() > 0 { return v; } }
        Option.None() => {}
    };
    env.get("TMPDIR") match {
        Option.Some(v) => { if v.len() > 0 { return v; } }
        Option.None() => {}
    };
    return clone_bytes("/tmp");
}

// Test 9: Fixed physical 1024x680 layout at 100%, 125%, and 150% DPI has ZERO clipping,
// ZERO overlap, full titles at 100%/125%, and clean UTF-8 ellipsis truncation at 150% DPI!
pub fn test_starter_dpi_100_125_150_zero_clipping_layout() -> i32 {
    var page = app_page.StarterAppPage.new();

    let rc100 = verify_layout_at_dpi(page~, 96u32, 1.0);
    if rc100 != 0 { return 100 + rc100; }
    let slot0_100 = clone_bytes(page.list_slot_text_bytes(0));
    if !utf8.is_valid(slot0_100.as_slice()) { return 191; }
    if !bytes_contains(slot0_100.as_slice(), "渲染管线 DPI 自适应校验") { return 192; }
    if bytes_ends_with(slot0_100.as_slice(), "...") { return 193; }

    let rc125 = verify_layout_at_dpi(page~, 120u32, 1.25);
    if rc125 != 0 { return 200 + rc125; }
    let slot0_125 = clone_bytes(page.list_slot_text_bytes(0));
    if !utf8.is_valid(slot0_125.as_slice()) { return 291; }
    if !bytes_contains(slot0_125.as_slice(), "渲染管线 DPI 自适应校验") { return 292; }
    if bytes_ends_with(slot0_125.as_slice(), "...") { return 293; }

    let rc150 = verify_layout_at_dpi(page~, 144u32, 1.5);
    if rc150 != 0 { return 300 + rc150; }
    let slot0_150 = clone_bytes(page.list_slot_text_bytes(0));
    if !utf8.is_valid(slot0_150.as_slice()) { return 391; }
    if !bytes_ends_with(slot0_150.as_slice(), "...") { return 392; }
    if slot0_150.len() >= slot0_100.len() { return 393; }
    // Right detail panel ALWAYS preserves the full untruncated title even at 150% DPI!
    if !bytes_eq(page.draft_title_bytes(), "渲染管线 DPI 自适应校验") { return 394; }

    // Verify toolbar interactive hit-test works cleanly at 150% DPI (682.67x453.33 logical)
    if !click_node(page~, page.theme_btn_node_id) { return 401; }
    if page.dark_theme { return 402; }
    return 0;
}

// Test 10: Exact GPT-6 Cross-Row Undo Isolation + Draft-Protected Business Undo + IME Commit Undo.
pub fn test_starter_editor_undo_isolation_and_business_undo_draft_protection() -> i32 {
    var page = app_page.StarterAppPage.new();
    page.ensure_layout();

    let orig_t101 = clone_bytes(page.tasks.as_slice()[0].title.as_slice());
    let orig_t102 = clone_bytes(page.tasks.as_slice()[1].title.as_slice());
    let ctrl_mods = zui_abi.Modifiers.new(false, true, false, false);

    // 1. Row 0 (T-101): append "SAVED" and click Save
    if !click_node(page~, page.title_input_node_id) { return 1; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("SAVED")));
    if !page.draft_dirty || !bytes_contains(page.draft_title_bytes(), "SAVED") { return 2; }
    if !click_node(page~, page.save_btn_node_id) { return 3; }
    if page.save_count != 1u64 || page.draft_dirty || page.undo_stack.len() != 1 { return 4; }
    let saved_t101 = clone_bytes(page.tasks.as_slice()[0].title.as_slice());

    // 2. Row 0 (T-101): append "UNSAVED_A" (do NOT save -> dirty draft!)
    if !click_node(page~, page.title_input_node_id) { return 5; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("UNSAVED_A")));
    if !page.draft_dirty || !bytes_contains(page.draft_title_bytes(), "UNSAVED_A") { return 6; }
    let unsaved_a_title = clone_bytes(page.draft_title_bytes());

    // 3. Switch to Row 1 (T-102): confirm T-101's UNSAVED_A draft is preserved in `drafts`
    let slot1 = page.list_slot_node_ids.as_slice()[1];
    if !click_node(page~, slot1) { return 7; }
    if page.selected_task_idx != 1 || page.selected_task_id != 102u64 { return 8; }
    if page.draft_dirty || !page.has_pending_draft(101u64) { return 9; }

    // 4. Focus T-102 title input, type "B_TEST", then send Ctrl+Z (VK 90)!
    if !click_node(page~, page.title_input_node_id) { return 10; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("B_TEST")));
    if !page.draft_dirty || !bytes_contains(page.draft_title_bytes(), "B_TEST") { return 11; }

    let (ke_z1, ks_z1) = desktop.translate_vk_to_key_event(90, 1, true, ctrl_mods, 1000u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_z1, ks_z1));

    // MUST stay on T-102, undo "B_TEST" cleanly, NEVER touch global undo_stack or T-101 draft!
    if page.selected_task_idx != 1 || page.selected_task_id != 102u64 { return 12; }
    if !bytes_eq(page.draft_title_bytes(), orig_t102.as_slice()) { return 13; }
    if page.draft_dirty { return 14; }
    if page.undo_count != 0u64 || page.undo_stack.len() != 1 { return 15; }
    if !page.has_pending_draft(101u64) { return 16; }

    // 5. Pressing Ctrl+Z AGAIN while focused on T-102 (empty local edit history) MUST still stay isolated!
    let (ke_z2, ks_z2) = desktop.translate_vk_to_key_event(90, 1, true, ctrl_mods, 1100u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_z2, ks_z2));
    if page.selected_task_idx != 1 || page.undo_count != 0u64 || page.undo_stack.len() != 1 { return 17; }
    if !page.has_pending_draft(101u64) { return 18; }

    // 6. Click explicit business "撤销" button while on T-102 -> MUST NOT clobber T-101's UNSAVED_A draft!
    if !click_node(page~, page.undo_btn_node_id) { return 19; }
    if page.undo_count != 0u64 || page.undo_stack.len() != 1 { return 20; }
    if !page.has_pending_draft(101u64) { return 21; }
    if !bytes_contains(page.status_banner.as_slice(), "存在未保存草稿，已保护草稿未覆盖") { return 22; }

    // 7. Switch back to T-101 -> UNSAVED_A & dirty == true MUST be 100% PRESERVED!
    let slot0 = page.list_slot_node_ids.as_slice()[0];
    if !click_node(page~, slot0) { return 23; }
    if page.selected_task_idx != 0 || !page.draft_dirty { return 24; }
    if !bytes_eq(page.draft_title_bytes(), unsaved_a_title.as_slice()) { return 25; }

    // 8. Click explicit business "撤销" button while on dirty T-101 -> STILL protects UNSAVED_A!
    if !click_node(page~, page.undo_btn_node_id) { return 26; }
    if page.undo_count != 0u64 || page.undo_stack.len() != 1 || !page.draft_dirty { return 27; }
    if !bytes_eq(page.draft_title_bytes(), unsaved_a_title.as_slice()) { return 28; }
    if !bytes_contains(page.status_banner.as_slice(), "存在未保存草稿，已保护草稿未覆盖") { return 29; }

    // 9. IME preedit -> Chinese commit "中文输入" -> Ctrl+Z undoes "中文输入" cleanly!
    if !click_node(page~, page.title_input_node_id) { return 30; }
    let rout_caret = page.render_frame(1024, 680, 1.0);
    if !rout_caret.ime_caret_active || rout_caret.ime_caret_x <= 0.0 || rout_caret.ime_caret_y <= 0.0 { return 31; }

    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImePreedit(clone_bytes("zhongwen"), 8));
    if !page.title_editor.has_preedit() { return 32; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImeCommit(clone_bytes("中文输入")));
    if page.title_editor.has_preedit() { return 33; }
    if !bytes_contains(page.draft_title_bytes(), "中文输入") { return 34; }

    let (ke_z3, ks_z3) = desktop.translate_vk_to_key_event(90, 1, true, ctrl_mods, 1200u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_z3, ks_z3));
    if bytes_contains(page.draft_title_bytes(), "中文输入") { return 35; }
    if !bytes_eq(page.draft_title_bytes(), unsaved_a_title.as_slice()) { return 36; }
    if page.undo_count != 0u64 { return 37; }

    // 10. Undo "UNSAVED_A" locally on T-101 -> returns to clean saved_t101 -> explicit business Undo NOW succeeds!
    let (ke_z4, ks_z4) = desktop.translate_vk_to_key_event(90, 1, true, ctrl_mods, 1300u64);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke_z4, ks_z4));
    if !bytes_eq(page.draft_title_bytes(), saved_t101.as_slice()) || page.draft_dirty { return 38; }

    if !click_node(page~, page.undo_btn_node_id) { return 39; }
    if page.undo_count != 1u64 || page.undo_stack.len() != 0 { return 40; }
    if !bytes_eq(page.tasks.as_slice()[0].title.as_slice(), orig_t101.as_slice()) { return 41; }
    return 0;
}

// Test 11: Opt-In Atomic Disk Persistence (--data-file): Chinese edit -> Save -> Restart Recovery
// + Failure Safety (nonexistent parent dir & corrupt/truncated file preservation).
pub fn test_starter_disk_persistence_save_reopen_and_failure_safety() -> i32 {
    let tmp_dir = resolve_test_temp_dir();
    let stamp = i64(time.monotonic_ns());

    var data_path: Vec<u8> = Vec.new();
    append_bytes(data_path~, tmp_dir.as_slice());
    append_bytes(data_path~, "/zui_starter_persist_");
    append_i64(data_path~, stamp);
    append_bytes(data_path~, ".zdata");

    var corrupt_path: Vec<u8> = Vec.new();
    append_bytes(corrupt_path~, tmp_dir.as_slice());
    append_bytes(corrupt_path~, "/zui_starter_corrupt_");
    append_i64(corrupt_path~, stamp);
    append_bytes(corrupt_path~, ".zdata");

    var bad_path: Vec<u8> = Vec.new();
    append_bytes(bad_path~, tmp_dir.as_slice());
    append_bytes(bad_path~, "/zui_nonexistent_parent_");
    append_i64(bad_path~, stamp);
    append_bytes(bad_path~, "/tasks.zdata");

    let _ = fs.remove_file(data_path.as_slice());
    let _ = fs.remove_file(corrupt_path.as_slice());

    // 1. Fresh page with --data-file (file doesn't exist yet -> starts with defaults)
    var page1 = app_page.StarterAppPage.new_with_data_file(data_path.as_slice());
    page1.ensure_layout();
    if !page1.is_disk_persistence_enabled() || page1.loaded_from_disk || page1.persistence_load_error { return 1; }

    // Edit T-101 with Chinese + pipe + quotes + backslash, note with Chinese, completed=true, priority=42
    if !click_node(page1~, page1.title_input_node_id) { return 2; }
    let _ = page1.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" | \"中文落盘\\测试\"")));
    if !click_node(page1~, page1.note_input_node_id) { return 3; }
    let _ = page1.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" · 重开后恢复")));
    if !click_node(page1~, page1.status_switch_node_id) { return 4; }
    page1.set_draft_priority(42);
    let want_title = clone_bytes(page1.draft_title_bytes());
    let want_note = clone_bytes(page1.draft_note_bytes());

    if !click_node(page1~, page1.save_btn_node_id) { return 5; }
    if page1.save_count != 1u64 || page1.draft_dirty { return 6; }
    if !bytes_contains(page1.status_banner.as_slice(), "已原子保存到磁盘") { return 7; }
    if !fs.exists(data_path.as_slice()) { return 8; }

    let saved_bytes = fs.read_to_bytes(data_path.as_slice()) match {
        .ok(b) => b,
        .err(_) => { return 9; }
    };
    if !bytes_contains(saved_bytes.as_slice(), "ZUI_STARTER_DATA_V1") { return 10; }

    // 2. Construct brand-new StarterAppPage simulating full process restart -> verify exact restoration!
    var page2 = app_page.StarterAppPage.new_with_data_file(data_path.as_slice());
    if !page2.loaded_from_disk || page2.persistence_load_error { return 11; }
    if page2.tasks.len() != 7 { return 12; }
    if !bytes_eq(page2.tasks.as_slice()[0].title.as_slice(), want_title.as_slice()) { return 13; }
    if !bytes_eq(page2.tasks.as_slice()[0].note.as_slice(), want_note.as_slice()) { return 14; }
    if !page2.tasks.as_slice()[0].completed || page2.tasks.as_slice()[0].priority != 42 { return 15; }
    if !bytes_eq(page2.draft_title_bytes(), want_title.as_slice()) { return 16; }

    // 3. Failure safety A: saving to invalid nonexistent parent directory fails cleanly and preserves draft!
    var page_bad = app_page.StarterAppPage.new_with_data_file(bad_path.as_slice());
    page_bad.ensure_layout();
    if !click_node(page_bad~, page_bad.title_input_node_id) { return 17; }
    let _ = page_bad.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" [FAIL]")));
    if page_bad.save_draft_in_memory() { return 18; }
    if !page_bad.draft_dirty || page_bad.save_count != 0u64 { return 19; }
    if !bytes_contains(page_bad.status_banner.as_slice(), "原子保存失败") { return 20; }

    // Also verify existing `data_path` bytes are STILL untouched byte-for-byte!
    let after_bytes = fs.read_to_bytes(data_path.as_slice()) match {
        .ok(b) => b,
        .err(_) => { return 21; }
    };
    if !bytes_eq(saved_bytes.as_slice(), after_bytes.as_slice()) { return 22; }

    // 4. Failure safety B: corrupt/truncated file is rejected with explicit error banner & safe defaults!
    let trunc_len = if saved_bytes.len() > 24 { saved_bytes.len() - 12 } else { 10 };
    let wrote_corrupt = fs.write_bytes(corrupt_path.as_slice(), saved_bytes.as_slice()[0..trunc_len]^) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !wrote_corrupt { return 23; }
    var page_corrupt = app_page.StarterAppPage.new_with_data_file(corrupt_path.as_slice());
    if page_corrupt.loaded_from_disk || !page_corrupt.persistence_load_error { return 24; }
    if page_corrupt.tasks.len() != 7 { return 25; }
    if !bytes_contains(page_corrupt.status_banner.as_slice(), "数据文件损坏") { return 26; }

    let _ = fs.remove_file(data_path.as_slice());
    let _ = fs.remove_file(corrupt_path.as_slice());
    return 0;
}

// Test 12 (P0-1 Regression): Opening a truncated/corrupt data file MUST refuse BOTH normal Save
// and Modal Confirm writes, keeping the damaged original file byte-for-byte untouched & draft intact!
pub fn test_starter_corrupt_file_refuses_save_and_modal_confirm_overwrite() -> i32 {
    let tmp_dir = resolve_test_temp_dir();
    let stamp = i64(time.monotonic_ns());

    var corrupt_path: Vec<u8> = Vec.new();
    append_bytes(corrupt_path~, tmp_dir.as_slice());
    append_bytes(corrupt_path~, "/zui_starter_p01_corrupt_");
    append_i64(corrupt_path~, stamp);
    append_bytes(corrupt_path~, ".zdata");
    let _ = fs.remove_file(corrupt_path.as_slice());

    // Produce a valid serialized file, then truncate by 12 bytes (exact GPT-6 Round-25 repro!)
    var seed_page = app_page.StarterAppPage.new();
    let valid_bytes = app_page.serialize_starter_tasks_v1(seed_page.tasks.as_slice(), seed_page.next_task_id);
    let trunc_len = valid_bytes.len() - 12;
    let damaged_bytes = clone_bytes(valid_bytes.as_slice()[0..trunc_len]^);
    let wrote = fs.write_bytes(corrupt_path.as_slice(), damaged_bytes.as_slice()) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !wrote { return 1; }

    var page = app_page.StarterAppPage.new_with_data_file(corrupt_path.as_slice());
    page.ensure_layout();
    if page.loaded_from_disk || !page.persistence_load_error { return 2; }
    if page.tasks.len() != 7 { return 3; }

    // 1. Edit default task and click Save -> MUST be refused!
    if !click_node(page~, page.title_input_node_id) { return 4; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes(" [尝试覆盖]")));
    if !page.draft_dirty { return 5; }
    if page.save_draft_in_memory() { return 6; }
    if page.save_count != 0u64 || !page.draft_dirty { return 7; }
    if !bytes_contains(page.status_banner.as_slice(), "禁止覆盖原件") { return 8; }

    let after_save = fs.read_to_bytes(corrupt_path.as_slice()) match {
        .ok(b) => b,
        .err(_) => { return 9; }
    };
    if !bytes_eq(after_save.as_slice(), damaged_bytes.as_slice()) { return 10; }

    // 2. Open Confirm Modal and click Confirm -> MUST ALSO refuse overwrite and rollback `reviewed`!
    let prev_rev = page.tasks.as_slice()[page.selected_task_idx].reviewed;
    page.open_confirm_modal();
    if !page.modal_open { return 11; }
    page.close_confirm_modal(true);
    if page.modal_open { return 12; }
    if page.tasks.as_slice()[page.selected_task_idx].reviewed != prev_rev { return 13; }
    if !bytes_contains(page.status_banner.as_slice(), "禁止覆盖原件") { return 14; }

    let after_modal = fs.read_to_bytes(corrupt_path.as_slice()) match {
        .ok(b) => b,
        .err(_) => { return 15; }
    };
    if !bytes_eq(after_modal.as_slice(), damaged_bytes.as_slice()) { return 16; }

    let _ = fs.remove_file(corrupt_path.as_slice());
    return 0;
}

// Test 13 (P0-2 Regression): Unified 4096-task cap (`starter_max_tasks()`) enforced across
// parse, create_new_task, and disk save — NEVER writes an unopenable 4097-task file!
pub fn test_starter_4096_task_cap_prevents_unopenable_save() -> i32 {
    let tmp_dir = resolve_test_temp_dir();
    let stamp = i64(time.monotonic_ns());

    var cap_path: Vec<u8> = Vec.new();
    append_bytes(cap_path~, tmp_dir.as_slice());
    append_bytes(cap_path~, "/zui_starter_p02_4096_");
    append_i64(cap_path~, stamp);
    append_bytes(cap_path~, ".zdata");
    let _ = fs.remove_file(cap_path.as_slice());

    let max_n = app_page.starter_max_tasks();
    if max_n != 4096 { return 1; }

    // Build a valid 4096-task file (exact GPT-6 Round-25 repro!)
    var bulk: Vec<app_page.TaskItem> = Vec.new();
    let _ = bulk.reserve(max_n);
    var i: i64 = 1;
    while i <= max_n {
        var code: Vec<u8> = Vec.new();
        append_bytes(code~, "T-");
        append_i64(code~, i);
        bulk.push(app_page.TaskItem.new(i, code.as_slice(), "任务", "备注", "P1", false, 50));
        i += 1;
    }
    let raw_4096 = app_page.serialize_starter_tasks_v1(bulk.as_slice(), max_n + 1);
    let wrote = fs.write_bytes(cap_path.as_slice(), raw_4096.as_slice()) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !wrote { return 2; }

    var page = app_page.StarterAppPage.new_with_data_file(cap_path.as_slice());
    page.ensure_layout();
    if !page.loaded_from_disk || page.persistence_load_error || page.tasks.len() != 4096 { return 3; }

    // 1. Clicking "+ 新建任务" at 4096 MUST be refused before allocating next_task_id or pushing!
    let prev_next_id = page.next_task_id;
    page.create_new_task(1000u64);
    if page.tasks.len() != 4096 || page.next_task_id != prev_next_id { return 4; }
    if !bytes_contains(page.status_banner.as_slice(), "4096") { return 5; }

    // 2. Saving an edit at 4096 succeeds and reopens cleanly!
    page.toggle_draft_completed();
    if !page.save_draft_in_memory() { return 6; }
    var reopened = app_page.StarterAppPage.new_with_data_file(cap_path.as_slice());
    if !reopened.loaded_from_disk || reopened.persistence_load_error || reopened.tasks.len() != 4096 { return 7; }

    // 3. Defense-in-depth: even if tasks somehow exceeds 4096 in memory, disk save MUST refuse!
    page.tasks.push(app_page.TaskItem.new(4097, "T-4097", "越界任务", "不应落盘", "P1", false, 50));
    page.toggle_draft_completed();
    if page.save_draft_in_memory() { return 8; }
    if !bytes_contains(page.status_banner.as_slice(), "4096") { return 9; }

    // File on disk MUST STILL be valid & reopenable with 4096 tasks!
    var reopened2 = app_page.StarterAppPage.new_with_data_file(cap_path.as_slice());
    if !reopened2.loaded_from_disk || reopened2.persistence_load_error || reopened2.tasks.len() != 4096 { return 10; }

    let _ = fs.remove_file(cap_path.as_slice());
    return 0;
}

// Test 14: Focus-switch cancels stale IME preedit cleanly & rapid back-to-back IME commits preserve order.
pub fn test_starter_ime_focus_switch_cancels_preedit_and_rapid_commits() -> i32 {
    var page = app_page.StarterAppPage.new();
    page.ensure_layout();

    // Focus title input -> rapid back-to-back Chinese IME commits preserve order
    if !click_node(page~, page.title_input_node_id) { return 1; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImeCommit(clone_bytes("甲乙")));
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImeCommit(clone_bytes("丙丁")));
    if !bytes_contains(page.draft_title_bytes(), "甲乙丙丁") { return 2; }

    // Start IME preedit in title input, then click note input -> title preedit MUST cancel cleanly!
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImePreedit(clone_bytes("ceshi"), 5));
    if !page.title_editor.has_preedit() { return 3; }

    if !click_node(page~, page.note_input_node_id) { return 4; }
    if page.title_editor.has_preedit() { return 5; }
    if page.focus.focused_node_id != page.note_input_node_id { return 6; }

    // Start IME preedit in note input, then window loses focus -> note preedit MUST cancel cleanly!
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImePreedit(clone_bytes("beizhu"), 6));
    if !page.note_editor.has_preedit() { return 7; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.FocusChanged(false));
    if page.note_editor.has_preedit() { return 8; }
    return 0;
}

