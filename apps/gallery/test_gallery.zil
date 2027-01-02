// Cross-platform test suite for ZUI Native Component Gallery (`apps/gallery/test_gallery.zil`).
// Runs identically on Linux and Windows (ZERO Win32 calls):
//   1. Catalog sidebar SearchField (`"Search"`, `"开关"`, `Esc` clear, `×` clear) & stable selection.
//   2. Live Search demo: Chinese/English input, IME preedit non-early-commit, IME commit, dynamic
//      placeholder/error/disabled, Esc single-fire clear (0 duplicate), and Reset.
//   3. Live Controlled Switch demo: mouse + keyboard Space unified action, Accept, Reject rollback
//      on visual & a11y, External direct set with 0 outbound request, and unmount stale-action guard.
//   4. Live Uncontrolled Switch (retains across theme switch), Button (click + disabled guard),
//      Layout demo, Light/Dark theme switch, and real compiled source catalog lookup.
//   5. 100% / 125% / 150% DPI & narrow-window zero-clipping / zero-overlap layout verification +
//      full scripted smoke replay (`smoke_checks.all_passed()`).

import std.string as string;
import zui_abi;
import zui_controls;
import zui_host;
import zui_win32_desktop as desktop;
import examples_catalog as catalog;
import gallery_page;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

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

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

fn click_node(page: gallery_page.GalleryPage~, node_id: u64) -> bool {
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

fn press_vk(page: gallery_page.GalleryPage~, vk: i64, ts: u64) {
    let (ke, ks) = desktop.translate_vk_to_key_event(vk, 1, true, zui_abi.Modifiers.none(), ts);
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.KeyDown(ke, ks));
}

fn find_a11y_idx(a11y: zui_host.SemanticsTree^, node_id: u64) -> i64 {
    let nodes = a11y.nodes.as_slice();
    var i: i64 = 0;
    while i < nodes.len() {
        if nodes[i].node_id == node_id {
            return i;
        }
        i += 1;
    }
    return -1;
}

// ============================================================================
// Test 1: Sidebar SearchField Filtering & Stable Selection Across Filter/Clear
// ============================================================================
pub fn test_gallery_catalog_sidebar_search_and_stable_selection() -> i32 {
    var page = gallery_page.GalleryPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    if page.catalog_entries.len() != 5 || page.filtered_count() != 5 { return 1; }
    if page.selected_example_id != catalog.example_id_search() { return 2; }

    let sb_in = page.sidebar_search.input_node_id;
    let sb_clr = page.sidebar_search.clear_btn_node_id;

    // 1. Focus sidebar SearchField and search "Search" -> 1 match (id=1)
    if !click_node(page~, sb_in) { return 3; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("Search")));
    if page.filtered_count() != 1 { return 4; }
    if page.selected_example_id != catalog.example_id_search() { return 5; }

    // 2. Press Esc to clear sidebar SearchField -> restores all 5 items
    press_vk(page~, 27, 100u64);
    if page.filtered_count() != 5 || page.sidebar_search.value_bytes().len() != 0 { return 6; }

    // 3. Select Controlled Switch (id=2), then filter by "Search" -> selection stays stable at id=2!
    let slot1 = page.catalog_slot_node_ids.as_slice()[1];
    if !click_node(page~, slot1) { return 7; }
    if page.selected_example_id != catalog.example_id_controlled_switch() { return 8; }

    if !click_node(page~, sb_in) { return 9; }
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("Search")));
    if page.filtered_count() != 1 { return 10; }
    if page.selected_example_id != catalog.example_id_controlled_switch() { return 11; }

    // Clear via Esc -> restores all 5 items and STILL preserves selected_example_id == 2!
    press_vk(page~, 27, 200u64);
    if page.filtered_count() != 5 || page.selected_example_id != catalog.example_id_controlled_switch() {
        return 12;
    }

    // 4. Chinese search "开关" -> matches Controlled Switch & Uncontrolled Switch (2 items)
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("开关")));
    if page.filtered_count() != 2 { return 13; }

    // Clear via sidebar SearchField Clear button `×`!
    if !click_node(page~, sb_clr) { return 14; }
    if page.filtered_count() != 5 || page.sidebar_search.value_bytes().len() != 0 { return 15; }

    // 5. Keyboard ArrowDown / ArrowUp navigation moves cleanly across catalog entries
    press_vk(page~, 40, 300u64); // Down: 2 -> 3 (Uncontrolled Switch)
    if page.selected_example_id != catalog.example_id_uncontrolled_switch() { return 16; }
    press_vk(page~, 38, 400u64); // Up: 3 -> 2 (Controlled Switch)
    if page.selected_example_id != catalog.example_id_controlled_switch() { return 17; }

    return 0;
}

// ============================================================================
// Test 2: Live Search Demo (CJK/English, IME, Placeholder, Disabled, Esc, Reset)
// ============================================================================
pub fn test_gallery_live_search_demo_ime_props_clear_and_reset() -> i32 {
    var page = gallery_page.GalleryPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    if page.demo_search.len() != 1 { return 1; }
    if !bytes_contains(page.selected_source_location_bytes(), "apps/gallery/examples_catalog.zil::mount_example_search") {
        return 2;
    }

    let input_nid = page.demo_search.as_slice()[0].input_node_id;
    if !click_node(page~, input_nid) { return 3; }

    // 1. Type Chinese/English text
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("Hello 中文")));
    if !bytes_eq(page.active_demo_search_value_bytes(), "Hello 中文") { return 4; }
    if page.demo_search.as_slice()[0].change_count != 1u64 { return 5; }

    let aidx1 = find_a11y_idx(page.a11y_tree^, input_nid);
    if aidx1 < 0 || !bytes_eq(string.as_bytes(page.a11y_tree.nodes.as_slice()[aidx1].value^), "Hello 中文") {
        return 6;
    }

    // 2. IME Preedit MUST NOT early-commit or bump change_count!
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImePreedit(clone_bytes("sousuo"), 6));
    if !page.demo_search.as_slice()[0].has_preedit() { return 7; }
    if !bytes_eq(page.active_demo_search_value_bytes(), "Hello 中文") { return 8; }
    if page.demo_search.as_slice()[0].change_count != 1u64 { return 9; }

    // 3. IME Commit updates committed text & bumps change_count ONCE
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.ImeCommit(clone_bytes("搜索")));
    if page.demo_search.as_slice()[0].has_preedit() { return 10; }
    if !bytes_eq(page.active_demo_search_value_bytes(), "Hello 中文搜索") { return 11; }
    if page.demo_search.as_slice()[0].change_count != 2u64 { return 12; }

    // 4. Property Inspector: dynamic placeholder update
    if !click_node(page~, page.prop_placeholder_btn_node_id) { return 13; }
    if page.placeholder_variant != 1 { return 14; }
    let iidx = page.tree.find_index_by_node_id(input_nid);
    if iidx < 0 || !bytes_contains(page.tree.nodes.as_slice()[iidx].placeholder.as_slice(), "自定义占位") {
        return 15;
    }

    // 5. Property Inspector: toggle error & disabled guard
    if !click_node(page~, page.prop_error_btn_node_id) { return 16; }
    if !page.demo_error || !page.demo_search.as_slice()[0].error { return 17; }

    if !click_node(page~, page.prop_disabled_btn_node_id) { return 18; }
    if !page.demo_disabled || !page.demo_search.as_slice()[0].disabled { return 19; }

    // Disabled blocks typing & Esc clear!
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.TextInput(clone_bytes("blocked")));
    press_vk(page~, 27, 300u64);
    if !bytes_eq(page.active_demo_search_value_bytes(), "Hello 中文搜索") { return 20; }
    if page.demo_search.as_slice()[0].change_count != 2u64 { return 21; }

    // 6. Re-enable, focus input, press Esc -> single clear event (change_count == 3, clear_count == 1)
    if !click_node(page~, page.prop_disabled_btn_node_id) { return 22; }
    if !click_node(page~, input_nid) { return 23; }
    press_vk(page~, 27, 400u64);
    if page.active_demo_search_value_bytes().len() != 0 { return 24; }
    if page.demo_search.as_slice()[0].change_count != 3u64 || page.demo_search.as_slice()[0].clear_count != 1u64 {
        return 25;
    }

    // Pressing Esc again on empty Search is a clean no-op (0 duplicate events)
    press_vk(page~, 27, 500u64);
    if page.demo_search.as_slice()[0].change_count != 3u64 || page.demo_search.as_slice()[0].clear_count != 1u64 {
        return 26;
    }

    // 7. Reset restores defaults cleanly
    if !click_node(page~, page.prop_reset_btn_node_id) { return 27; }
    if page.demo_disabled || page.demo_error || page.placeholder_variant != 0 { return 28; }
    if page.demo_search.len() != 1 || page.active_demo_search_value_bytes().len() != 0 { return 29; }

    return 0;
}

// ============================================================================
// Test 3: Live Controlled Switch (Accept, Reject, External 0-Req, Unmount Guard)
// ============================================================================
pub fn test_gallery_controlled_switch_accept_reject_external_and_unmount() -> i32 {
    var page = gallery_page.GalleryPage.new();
    let _ = page.render_frame(1024, 680, 1.0);

    // Switch to Controlled Switch (slot #1 -> id=2)
    let slot1 = page.catalog_slot_node_ids.as_slice()[1];
    if !click_node(page~, slot1) { return 1; }
    if page.selected_example_id != catalog.example_id_controlled_switch() { return 2; }
    if page.demo_search.len() != 0 || page.demo_switch.len() != 1 { return 3; }

    let sw_nid = page.demo_switch.as_slice()[0].node_id;
    let sw_idx = page.tree.find_index_by_node_id(sw_nid);
    if sw_idx < 0 || page.active_demo_switch_checked() { return 4; }

    // 1. Mouse click under Accept policy -> false -> true (visual + a11y updated!)
    if !click_node(page~, sw_nid) { return 5; }
    if !page.active_demo_switch_checked() { return 6; }
    if !page.tree.nodes.as_slice()[sw_idx].checked { return 7; }
    if page.demo_switch.as_slice()[0].request_count != 1u64 || page.demo_switch.as_slice()[0].accept_count != 1u64 {
        return 8;
    }
    let aidx1 = find_a11y_idx(page.a11y_tree^, sw_nid);
    if aidx1 < 0 || !page.a11y_tree.nodes.as_slice()[aidx1].flags.checked { return 9; }

    // 2. Toggle policy to Reject, re-focus Switch, press Space -> stays true, reject_count == 1!
    if !click_node(page~, page.prop_policy_btn_node_id) { return 10; }
    if page.switch_accept_policy { return 11; }
    let _ = page.focus.focus_node(page.tree~, sw_nid);
    press_vk(page~, 32, 200u64); // VK_SPACE
    if !page.active_demo_switch_checked() { return 12; }
    if !page.tree.nodes.as_slice()[sw_idx].checked { return 13; }
    if page.demo_switch.as_slice()[0].request_count != 2u64 || page.demo_switch.as_slice()[0].reject_count != 1u64 {
        return 14;
    }
    let aidx2 = find_a11y_idx(page.a11y_tree^, sw_nid);
    if aidx2 < 0 || !page.a11y_tree.nodes.as_slice()[aidx2].flags.checked { return 15; }

    // 3. External direct model update -> updates checked to false with 0 outbound toggle request!
    let req_before_ext = page.demo_switch.as_slice()[0].request_count;
    let total_req_before = page.total_requests;
    if !click_node(page~, page.prop_external_btn_node_id) { return 16; }
    if page.active_demo_switch_checked() { return 17; }
    if page.tree.nodes.as_slice()[sw_idx].checked { return 18; }
    if page.demo_switch.as_slice()[0].request_count != req_before_ext || page.total_requests != total_req_before {
        return 19;
    }
    let aidx3 = find_a11y_idx(page.a11y_tree^, sw_nid);
    if aidx3 < 0 || page.a11y_tree.nodes.as_slice()[aidx3].flags.checked { return 20; }

    // 4. Switching away cleanly unmounts Switch and invalidates stale bindings/actions!
    let old_binding = page.tree.nodes.as_slice()[sw_idx].binding;
    let slot3 = page.catalog_slot_node_ids.as_slice()[3]; // Button
    if !click_node(page~, slot3) { return 21; }
    if page.selected_example_id != catalog.example_id_button() || page.demo_switch.len() != 0 {
        return 22;
    }
    if page.tree.nodes.as_slice()[sw_idx].mounted || !page.tree.nodes.as_slice()[sw_idx].hidden {
        return 23;
    }
    let stale_act = page.router.dispatch_control_activation(
        page.tree^,
        page.focus^,
        sw_nid,
        old_binding,
        zui_controls.ActionSource.Pointer,
    );
    if zui_controls.action_status_is_ok(stale_act.status) { return 24; }

    return 0;
}

// ============================================================================
// Test 4: Uncontrolled Switch, Button, Layout, Light/Dark Theme & Source Lookup
// ============================================================================
pub fn test_gallery_uncontrolled_switch_button_layout_and_theme() -> i32 {
    var page = gallery_page.GalleryPage.new();
    let f_dark = page.render_frame(1024, 680, 1.0);
    let cs_dark = f_dark.surface.checksum_u64();
    if cs_dark == 0u64 { return 1; }

    // 1. Uncontrolled Switch retains toggled state across Dark -> Light theme switch!
    let slot2 = page.catalog_slot_node_ids.as_slice()[2];
    if !click_node(page~, slot2) { return 2; }
    if page.selected_example_id != catalog.example_id_uncontrolled_switch() || page.demo_switch.len() != 1 {
        return 3;
    }
    let usw_nid = page.demo_switch.as_slice()[0].node_id;
    if !click_node(page~, usw_nid) { return 4; }
    if !page.active_demo_switch_checked() { return 5; }

    // Toggle theme Dark -> Light -> pixels MUST differ AND uncontrolled switch stays `true`!
    if !click_node(page~, page.theme_btn_node_id) { return 6; }
    if page.dark_theme { return 7; }
    let f_light = page.render_frame(1024, 680, 1.0);
    if f_light.surface.checksum_u64() == cs_dark { return 8; }
    if !page.active_demo_switch_checked() { return 9; }

    // 2. Button demo: click increments counter; disabled blocks click!
    let slot3 = page.catalog_slot_node_ids.as_slice()[3];
    if !click_node(page~, slot3) { return 10; }
    if page.demo_button.len() != 1 { return 11; }
    let btn_nid = page.demo_button.as_slice()[0].button_node_id;
    if !click_node(page~, btn_nid) { return 12; }
    if page.demo_button_clicks != 1u64 { return 13; }

    if !click_node(page~, page.prop_disabled_btn_node_id) { return 14; }
    let _ = click_node(page~, btn_nid);
    if page.demo_button_clicks != 1u64 { return 15; }

    // 3. Layout demo + source catalog verification
    let slot4 = page.catalog_slot_node_ids.as_slice()[4];
    if !click_node(page~, slot4) { return 16; }
    if page.demo_layout.len() != 1 { return 17; }
    if !bytes_contains(page.selected_source_location_bytes(), "apps/gallery/examples_catalog.zil::mount_example_layout") {
        return 18;
    }
    let f_layout = page.render_frame(1024, 680, 1.0);
    if f_layout.surface.checksum_u64() == 0u64 { return 19; }

    return 0;
}

// ============================================================================
// Test 5: 100% / 125% / 150% DPI & Narrow Window Zero-Clipping + Full Smoke Replay
// ============================================================================

fn check_child_inside_parent(
    page: gallery_page.GalleryPage^,
    parent_id: u64,
    child_id: u64,
    check_text_box_h: bool,
) -> bool {
    let pidx = page.tree.find_index_by_node_id(parent_id);
    let cidx = page.tree.find_index_by_node_id(child_id);
    if pidx < 0 || cidx < 0 { return false; }
    let pr = page.tree.nodes.as_slice()[pidx].rect;
    let cn = page.tree.nodes.as_slice()[cidx]^;
    if cn.hidden || cn.rect.is_empty() { return false; }
    let cr = cn.rect;
    let eps = 0.05;
    if cr.w < 12.0 || cr.h < 12.0 { return false; }
    if cr.x < pr.x - eps || cr.y < pr.y - eps { return false; }
    if cr.right() > pr.right() + eps || cr.bottom() > pr.bottom() + eps { return false; }
    if check_text_box_h {
        let rs = cn.resolved_style;
        let min_h = rs.padding.top + rs.padding.bottom + rs.border_width * 2.0 + rs.line_height;
        if cr.h + eps < min_h { return false; }
    }
    return true;
}

fn verify_gallery_layout_bounds(
    page: gallery_page.GalleryPage~,
    w_px: i64,
    h_px: i64,
    dpi: u32,
    scale: f64,
) -> i32 {
    let _ = page.handle_desktop_event(desktop.DesktopInputEvent.DpiChanged(dpi, scale, w_px, h_px));
    page.ensure_layout();

    let env = page.current_layout_env();
    let lw = env.viewport.w;
    let lh = env.viewport.h;
    let eps = 0.05;

    let tb_idx = page.tree.find_index_by_node_id(page.top_bar_node_id);
    let cr_idx = page.tree.find_index_by_node_id(page.content_row_node_id);
    let lp_idx = page.tree.find_index_by_node_id(page.left_pane_node_id);
    let cp_idx = page.tree.find_index_by_node_id(page.center_pane_node_id);
    let rp_idx = page.tree.find_index_by_node_id(page.right_pane_node_id);
    if tb_idx < 0 || cr_idx < 0 || lp_idx < 0 || cp_idx < 0 || rp_idx < 0 { return 1; }

    let tb_r = page.tree.nodes.as_slice()[tb_idx].rect;
    let cr_r = page.tree.nodes.as_slice()[cr_idx].rect;
    let lp_r = page.tree.nodes.as_slice()[lp_idx].rect;
    let cp_r = page.tree.nodes.as_slice()[cp_idx].rect;
    let rp_r = page.tree.nodes.as_slice()[rp_idx].rect;

    // 1. All primary panes fit strictly inside viewport with ZERO sibling overlap!
    if tb_r.right() > lw + eps || cr_r.right() > lw + eps || cr_r.bottom() > lh + eps { return 2; }
    if tb_r.bottom() > cr_r.y + eps { return 3; }
    if lp_r.right() > cp_r.x + eps || cp_r.right() > rp_r.x + eps || rp_r.right() > lw + eps { return 4; }
    if lp_r.bottom() > lh + eps || cp_r.bottom() > lh + eps || rp_r.bottom() > lh + eps { return 5; }

    // 2. Top bar children fit inside top_bar
    if !check_child_inside_parent(page.*^, page.top_bar_node_id, page.top_title_node_id, true) { return 6; }
    if !check_child_inside_parent(page.*^, page.top_bar_node_id, page.theme_btn_node_id, true) { return 7; }
    if !check_child_inside_parent(page.*^, page.top_bar_node_id, page.telemetry_text_node_id, true) { return 8; }

    // 3. Left sidebar children (including reusable SearchField input!) fit inside left_pane
    if !check_child_inside_parent(page.*^, page.left_pane_node_id, page.sidebar_header_node_id, true) { return 9; }
    if !check_child_inside_parent(page.*^, page.left_pane_node_id, page.sidebar_search.input_node_id, true) { return 10; }
    let slots = page.catalog_slot_node_ids.as_slice();
    var si: i64 = 0;
    while si < slots.len() {
        if !check_child_inside_parent(page.*^, page.left_pane_node_id, slots[si], true) { return 11; }
        si += 1;
    }

    // 4. Center stage + docs children fit inside center_pane
    if !check_child_inside_parent(page.*^, page.center_pane_node_id, page.stage_title_node_id, true) { return 12; }
    if !check_child_inside_parent(page.*^, page.center_pane_node_id, page.stage_container_node_id, false) { return 13; }
    if !check_child_inside_parent(page.*^, page.center_pane_node_id, page.stage_state_node_id, true) { return 14; }
    if !check_child_inside_parent(page.*^, page.center_pane_node_id, page.docs_snippet_node_id, true) { return 15; }
    let primary_nid = page.active_demo_primary_node_id();
    if primary_nid != 0u64 {
        if !check_child_inside_parent(page.*^, page.stage_container_node_id, primary_nid, true) { return 16; }
    }

    // 5. Right inspector children fit inside right_pane
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_disabled_btn_node_id, true) { return 17; }
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_error_btn_node_id, true) { return 18; }
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_placeholder_btn_node_id, true) { return 19; }
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_policy_btn_node_id, true) { return 20; }
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_external_btn_node_id, true) { return 21; }
    if !check_child_inside_parent(page.*^, page.right_pane_node_id, page.prop_reset_btn_node_id, true) { return 22; }

    return 0;
}

pub fn test_gallery_dpi_narrow_layout_and_full_smoke_replay() -> i32 {
    var page = gallery_page.GalleryPage.new();

    // 1. Check 100%, 125%, 150% DPI on 1024x680 AND narrow 640x480 window!
    let rc100 = verify_gallery_layout_bounds(page~, 1024, 680, 96u32, 1.0);
    if rc100 != 0 { return 100 + rc100; }
    let rc125 = verify_gallery_layout_bounds(page~, 1024, 680, 120u32, 1.25);
    if rc125 != 0 { return 200 + rc125; }
    let rc150 = verify_gallery_layout_bounds(page~, 1024, 680, 144u32, 1.5);
    if rc150 != 0 { return 300 + rc150; }
    let rcnarrow = verify_gallery_layout_bounds(page~, 640, 480, 96u32, 1.0);
    if rcnarrow != 0 { return 400 + rcnarrow; }

    // Render valid BGRA32 DIB at 150% DPI
    let out_hi = page.render_frame(1024, 680, 1.5);
    let dib = desktop.pack_surface_to_win32_bgra32(out_hi.surface^);
    if !dib.is_valid_top_down() || dib.checksum == 0u64 { return 501; }

    // 2. Full end-to-end scripted smoke replay (matches live Windows HWND --smoke-hwnd!)
    var smoke_page = gallery_page.GalleryPage.new();
    var stats = desktop.DesktopFrameStats.new(1024, 680, 1.0);
    var closed = false;
    var guard: i32 = 0;
    var first_checksum: u64 = 0u64;

    while !closed && guard < 24 {
        if guard == 0 {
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
        guard += 1;
    }

    let final_out = smoke_page.render_frame(1024, 680, 1.0);
    if first_checksum == 0u64 || final_out.surface.checksum_u64() == first_checksum { return 502; }
    if !closed { return 503; }
    if !smoke_page.smoke_checks.all_passed() { return 504; }
    if smoke_page.dark_theme { return 505; }
    if smoke_page.selected_example_id != catalog.example_id_controlled_switch() { return 506; }
    if smoke_page.demo_switch.len() != 1 || smoke_page.demo_switch.as_slice()[0].reject_count != 1u64 {
        return 507;
    }

    return 0;
}
