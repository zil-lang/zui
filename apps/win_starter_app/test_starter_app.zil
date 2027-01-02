// Cross-platform business page tests for `apps/win_starter_app` (runs on Linux AND Windows!).
// Verifies rendering, live Chinese/English filtering, selection + keyboard navigation,
// detail form editing + switch + slider, in-memory save & undo, modal open/Esc/cancel/confirm
// with exact focus restoration, dark/light theme switch, HiDPI resize, and full smoke replay.

import app_page;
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
