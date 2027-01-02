// Comprehensive unit test suite for `zui_components`
// Covers:
//   1. SearchField CJK/English editing, mid-string selection replace, grapheme Backspace/Delete,
//      Home/End, IME preedit (no early commit), IME cancel, IME commit (single change event).
//   2. SearchField keyboard Esc & Clear button `×` single-fire clear (0 duplicate events on empty),
//      disabled guards, focus-loss preedit cancellation, dynamic placeholder/disabled/error/size/value,
//      and unmount revocation.
//   3. SwitchField Controlled mode: unified mouse + keyboard Space action_id, accept/reject rollback
//      on visual + a11y, external model update with 0 request loopback, disabled blocks both inputs,
//      unmount invalidates stale actions without harming sibling widgets.
//   4. SwitchField Uncontrolled mode retains toggled value across repaints, syncs, and theme switches.
//   5. ZSS & Cost Verification: light vs dark resolved colors, `dis:` override over dynamic bg,
//      paint-only dynamic color (`layout_updates == 0`), text-width change hit-rect sync, and
//      continuous width resize (`zss_reparses == 0`).

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_host;
import zui_controls;
import lib as zui_components;

fn bytes_match(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn make_key(intent: zui_abi.KeyIntent, shift: bool, ts: u64) -> zui_abi.KeyEvent {
    var mods = zui_abi.Modifiers.none();
    mods.shift = shift;
    return zui_abi.KeyEvent {
        intent: intent,
        physical_key: 0u32,
        pressed: true,
        repeat: false,
        modifiers: mods,
        timestamp_ns: ts,
    };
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

fn resolve_width_test_label(long_flag: i64, unused: i64) -> [u8]^ {
    let _ = unused;
    return if long_flag != 0 { "非常长的动态文本按钮标签" } else { "短" };
}

fn make_base_tree(root_id: zui_abi.RootId) -> zui_controls.ControlTree {
    var u = zui_controls.UiBuilder.begin(root_id, 1u64);
    let empty_kids: Vec<zui_controls.El> = Vec.new();
    let root_el = u.col("p-8 gap-8 bg-back", empty_kids.as_slice());
    return u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => zui_controls.ControlTree.empty(root_id),
    };
}

// ============================================================================
// Test 1: SearchField CJK/English Editing, Selection, Grapheme Ops & IME
// ============================================================================
pub fn test_search_field_editing_and_ime() -> i32 {
    if zui_components.components_version() < 100u32 { return 1; }

    var core_root = zui_core.Root.new(1u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 2; }
    };
    let graph = zui_core.ReactiveGraph.new(1u64);
    var tree = make_base_tree(root_id);
    if tree.node_count() <= 0 { return 3; }
    let root_nid = tree.nodes.as_slice()[0].node_id;
    let unicode = zui_text.UnicodeProvider.builtin();

    let cfg = zui_components.SearchConfig.new("搜索组件...", 1001u32, 1002u32)
        .with_size(280.0, 34.0);
    var sf = zui_components.SearchField.mount(tree~, graph^, scope, root_nid, cfg);

    if sf.container_node_id == 0u64 || sf.input_node_id == 0u64 || sf.clear_btn_node_id == 0u64 {
        return 4;
    }
    if !sf.owns_node(sf.container_node_id) || !sf.owns_node(sf.input_node_id) || !sf.owns_node(sf.clear_btn_node_id) {
        return 5;
    }
    if sf.owns_node(root_nid) { return 6; }

    // Initial clear button hidden when empty
    let cidx = tree.find_index_by_node_id(sf.clear_btn_node_id);
    if cidx < 0 || !tree.nodes.as_slice()[cidx].hidden { return 7; }

    // 1. English + Chinese text input
    let c1 = sf.handle_text_input(tree~, "Hello ", 10u64);
    if !c1.handled || !c1.value_changed || c1.cleared || !c1.needs_redraw { return 8; }
    let c2 = sf.handle_text_input(tree~, "你好世界", 20u64);
    if !c2.handled || !c2.value_changed || sf.change_count != 2u64 { return 9; }
    if !bytes_match(sf.value_bytes(), "Hello 你好世界") { return 10; }
    if tree.nodes.as_slice()[cidx].hidden { return 11; } // Clear button now visible!

    // 2. Grapheme Backspace deletes exactly one CJK grapheme ("界")
    let bs = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Backspace, false, 30u64));
    if !bs.handled || !bs.value_changed || bs.cleared { return 12; }
    if !bytes_match(sf.value_bytes(), "Hello 你好世") { return 13; }
    if sf.change_count != 3u64 { return 14; }

    // 3. Home + Delete deletes forward ('H')
    let _ = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Home, false, 40u64));
    let dl = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Delete, false, 50u64));
    if !dl.handled || !dl.value_changed { return 15; }
    if !bytes_match(sf.value_bytes(), "ello 你好世") { return 16; }

    // 4. Mid-string selection replace: move right 5 graphemes ("ello "), shift-select 2 CJK graphemes ("你好"), insert "中国"
    var k: i64 = 0;
    while k < 5 {
        let _ = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.ArrowRight, false, 60u64 + u64(k)));
        k += 1;
    }
    let _ = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.ArrowRight, true, 70u64));
    let _ = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.ArrowRight, true, 71u64));
    let rep = sf.handle_text_input(tree~, "中国", 80u64);
    if !rep.handled || !rep.value_changed { return 17; }
    if !bytes_match(sf.value_bytes(), "ello 中国世") { return 18; }

    // 5. End moves caret to end
    let _ = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.End, false, 90u64));
    if sf.editor.caret_byte() != sf.value_bytes().len() { return 19; }

    // 6. IME preedit updates display WITHOUT early commit or bumping change_count!
    let cc_before_ime = sf.change_count;
    let pre = sf.handle_ime_preedit(tree~, "sousuo", 6);
    if !pre.handled || pre.value_changed || pre.cleared || !pre.needs_redraw { return 20; }
    if !sf.has_preedit() { return 21; }
    if sf.change_count != cc_before_ime { return 22; }
    if !bytes_match(sf.value_bytes(), "ello 中国世") { return 23; }
    let disp_pre = sf.display_text_bytes();
    if !bytes_match(disp_pre.as_slice(), "ello 中国世sousuo") { return 24; }
    let iidx = tree.find_index_by_node_id(sf.input_node_id);
    if iidx < 0 || !bytes_match(tree.nodes.as_slice()[iidx].text.as_slice(), "ello 中国世sousuo") {
        return 25;
    }

    // 7. IME cancel restores committed display cleanly without touching committed value
    let can = sf.handle_ime_cancel(tree~);
    if !can.handled || can.value_changed || sf.has_preedit() { return 26; }
    if sf.change_count != cc_before_ime { return 27; }
    if !bytes_match(sf.value_bytes(), "ello 中国世") { return 28; }
    if !bytes_match(tree.nodes.as_slice()[iidx].text.as_slice(), "ello 中国世") { return 29; }

    // 8. IME preedit -> IME commit bumps change_count ONCE and updates committed text!
    let _ = sf.handle_ime_preedit(tree~, "jie", 3);
    let com = sf.handle_ime_commit(tree~, "界", 100u64);
    if !com.handled || !com.value_changed || com.cleared || !com.needs_redraw { return 30; }
    if sf.has_preedit() { return 31; }
    if sf.change_count != cc_before_ime + 1u64 { return 32; }
    if !bytes_match(sf.value_bytes(), "ello 中国世界") { return 33; }
    if !bytes_match(tree.nodes.as_slice()[iidx].text.as_slice(), "ello 中国世界") { return 34; }

    return 0;
}

// ============================================================================
// Test 2: SearchField Esc/Clear Single-Fire, Disabled, Focus-Loss, Dynamic Props
// ============================================================================
pub fn test_search_field_clear_disabled_focus_and_dynamic_props() -> i32 {
    var core_root = zui_core.Root.new(2u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    let graph = zui_core.ReactiveGraph.new(1u64);
    var tree = make_base_tree(root_id);
    let root_nid = tree.nodes.as_slice()[0].node_id;
    let unicode = zui_text.UnicodeProvider.builtin();

    let cfg = zui_components.SearchConfig.new("筛选关键字", 2001u32, 2002u32)
        .with_initial_value("初始查询")
        .with_size(260.0, 34.0);
    var sf = zui_components.SearchField.mount(tree~, graph^, scope, root_nid, cfg);

    let iidx = tree.find_index_by_node_id(sf.input_node_id);
    let cidx = tree.find_index_by_node_id(sf.clear_btn_node_id);
    if iidx < 0 || cidx < 0 { return 2; }
    if tree.nodes.as_slice()[cidx].hidden { return 3; } // Initial value non-empty -> clear btn visible

    // 1. Keyboard Esc clears non-empty search -> EXACTLY 1 change & 1 clear event!
    let esc1 = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Cancel, false, 10u64));
    if !esc1.handled || !esc1.value_changed || !esc1.cleared || !esc1.needs_redraw { return 4; }
    if sf.change_count != 1u64 || sf.clear_count != 1u64 { return 5; }
    if sf.value_bytes().len() != 0 { return 6; }
    if !tree.nodes.as_slice()[cidx].hidden { return 7; } // Clear btn hidden after empty!

    // 2. Pressing Esc AGAIN when already empty -> safe no-op, 0 duplicate events!
    let esc2 = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Cancel, false, 20u64));
    if esc2.value_changed || esc2.cleared { return 8; }
    if sf.change_count != 1u64 || sf.clear_count != 1u64 { return 9; }

    // 3. Re-populate and click Clear button `×` through GestureArena -> EXACTLY 1 clear event!
    let _ = sf.handle_text_input(tree~, "ZUI", 30u64);
    if sf.change_count != 2u64 || tree.nodes.as_slice()[cidx].hidden { return 10; }

    let env = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let light = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    let crect = tree.nodes.as_slice()[cidx].rect;
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, 1u64, 1u64, 40u64, 1u32));
    let up = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, 1u64, 1u64, 50u64, 0u32));
    if !up.activated || up.action.action_id != 2002u32 { return 11; }

    let act_clr = sf.handle_action(tree~, up.action.action_id, 50u64);
    if !act_clr.handled || !act_clr.value_changed || !act_clr.cleared { return 12; }
    if sf.change_count != 3u64 || sf.clear_count != 2u64 { return 13; }
    if sf.value_bytes().len() != 0 { return 14; }

    // 4. Clicking Clear when ALREADY empty -> 0 duplicate events!
    let act_clr2 = sf.handle_action(tree~, 2002u32, 60u64);
    if act_clr2.value_changed || act_clr2.cleared { return 15; }
    if sf.change_count != 3u64 || sf.clear_count != 2u64 { return 16; }

    // 5. Disabled mode cancels active preedit and blocks typing, IME, keyboard, and clear!
    let _ = sf.handle_text_input(tree~, "保留", 70u64);
    let _ = sf.handle_ime_preedit(tree~, "pinyin", 6);
    if !sf.has_preedit() { return 17; }
    sf.set_disabled(tree~, true);
    if sf.has_preedit() { return 18; } // Active preedit cancelled when becoming disabled!
    if !tree.nodes.as_slice()[iidx].disabled || !tree.nodes.as_slice()[cidx].disabled { return 19; }

    let cc_dis = sf.change_count;
    let t_dis = sf.handle_text_input(tree~, "abc", 80u64);
    let p_dis = sf.handle_ime_preedit(tree~, "zz", 2);
    let m_dis = sf.handle_ime_commit(tree~, "字", 81u64);
    let k_dis = sf.handle_key_event(tree~, unicode^, make_key(zui_abi.KeyIntent.Cancel, false, 82u64));
    let a_dis = sf.handle_action(tree~, 2002u32, 83u64);
    if t_dis.handled || p_dis.handled || m_dis.handled || k_dis.handled || a_dis.handled { return 20; }
    if sf.change_count != cc_dis || !bytes_match(sf.value_bytes(), "保留") { return 21; }

    // 6. Focus loss cancels active preedit cleanly
    sf.set_disabled(tree~, false);
    let _ = focus.focus_node(tree~, sf.input_node_id);
    if !sf.is_focused(focus^) { return 22; }
    let _ = sf.handle_ime_preedit(tree~, "ceshi", 5);
    if !sf.has_preedit() { return 23; }
    focus.clear_focus(tree~);
    sf.on_focus_lost(tree~);
    if sf.has_preedit() || sf.is_focused(focus^) { return 24; }
    if !bytes_match(sf.value_bytes(), "保留") { return 25; }

    // 7. Dynamic set_placeholder, set_error, set_value, set_size
    sf.set_placeholder(tree~, "新的占位提示");
    if !bytes_match(tree.nodes.as_slice()[iidx].placeholder.as_slice(), "新的占位提示") { return 26; }
    if !bytes_match(tree.nodes.as_slice()[iidx].a11y_name.as_slice(), "新的占位提示") { return 27; }

    sf.set_error(tree~, true);
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
    let err_bd = tree.nodes.as_slice()[iidx].resolved_style.border_color;
    if !zui_style.linear_rgba_approx_eq(err_bd, light.err.default_shade(), 0.001) { return 28; }
    if !bytes_match(sf.value_bytes(), "保留") { return 29; } // Editor text preserved across set_error!

    sf.set_error(tree~, false);
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
    let norm_bd = tree.nodes.as_slice()[iidx].resolved_style.border_color;
    if !zui_style.linear_rgba_approx_eq(norm_bd, light.line.default_shade(), 0.001) { return 30; }

    // Programmatic set_value does not duplicate user change_count
    let cc_prog = sf.change_count;
    sf.set_value(tree~, "程序设置", 90u64);
    if sf.change_count != cc_prog || !bytes_match(sf.value_bytes(), "程序设置") { return 31; }

    // Semantics reflects current value & enabled state
    var a11y = zui_host.SemanticsTree.new(root_id);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    let sidx = find_a11y_idx(a11y^, sf.input_node_id);
    if sidx < 0 || !bytes_match(string.as_bytes(a11y.nodes.as_slice()[sidx].value^), "程序设置") { return 32; }

    // 8. Unmount revokes node and blocks subsequent edits/actions
    sf.unmount(tree~);
    let post_unm = sf.handle_text_input(tree~, "nope", 100u64);
    if post_unm.handled || !sf.unmounted { return 33; }

    return 0;
}

// ============================================================================
// Test 3: SwitchField Controlled Mode, Unified Mouse+Keyboard, Reject, Unmount
// ============================================================================
pub fn test_switch_field_controlled_modes_and_unmount() -> i32 {
    var core_root = zui_core.Root.new(3u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    var graph = zui_core.ReactiveGraph.new(1u64);
    let sig_checked = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_disabled = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };
    let sig_sib_checked = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => { return 4; } };

    var tree = make_base_tree(root_id);
    let root_nid = tree.nodes.as_slice()[0].node_id;

    let sw_cfg = zui_components.SwitchConfig.controlled(
        zui_controls.TextSource.constant("启用实时渲染"),
        sig_checked,
        3001u32,
    )
        .with_disabled(zui_controls.BoolSource.signal(sig_disabled))
        .with_size(200.0, 32.0);
    var sw = zui_components.SwitchField.mount(tree~, graph^, scope, root_nid, sw_cfg);

    // Sibling switch in the SAME scope to prove single-component unmount does not break siblings!
    let sib_cfg = zui_components.SwitchConfig.controlled(
        zui_controls.TextSource.constant("同作用域兄弟开关"),
        sig_sib_checked,
        3002u32,
    ).with_size(200.0, 32.0);
    var sib = zui_components.SwitchField.mount(tree~, graph^, scope, root_nid, sib_cfg);

    let env = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let light = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let unicode = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);

    var a11y = zui_host.SemanticsTree.new(root_id);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    let sw_idx = tree.find_index_by_node_id(sw.node_id);
    if sw_idx < 0 { return 5; }
    let sw_rect = tree.nodes.as_slice()[sw_idx].rect;
    let sw_pt = zui_abi.PointF.new(sw_rect.x + sw_rect.w * 0.5, sw_rect.y + sw_rect.h * 0.5);

    // 1. Mouse click activates action 3001 -> external ACCEPT updates signal + node + a11y!
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, sw_pt, 1u64, 1u64, 10u64, 1u32));
    let up = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, sw_pt, 1u64, 1u64, 20u64, 0u32));
    if !up.activated || up.action.action_id != 3001u32 { return 6; }

    let r_acc = sw.request_toggle(tree~, graph~, true);
    if !r_acc.requested || !r_acc.accepted || r_acc.rejected || !r_acc.current_checked || r_acc.action_id != 3001u32 {
        return 7;
    }
    if sw.request_count != 1u64 || sw.accept_count != 1u64 || sw.reject_count != 0u64 { return 8; }
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    if !sw.is_checked(graph^) || !tree.nodes.as_slice()[sw_idx].checked { return 9; }
    let sidx1 = find_a11y_idx(a11y^, sw.node_id);
    if sidx1 < 0 || !a11y.nodes.as_slice()[sidx1].flags.checked { return 10; }

    // 2. Keyboard Space hits the EXACT SAME action_id (3001) -> external REJECT preserves confirmed `true`!
    let kb_act = router.dispatch_key_event(tree~, focus~, make_key(zui_abi.KeyIntent.Space, false, 30u64), false);
    if !zui_controls.action_status_is_ok(kb_act.status) || kb_act.action_id != 3001u32 { return 11; }

    // Simulate tentative optimistic flip before rejection -> reject MUST roll back visual & a11y!
    let _ = tree.set_node_checked(sw.node_id, false);
    let r_rej = sw.request_toggle(tree~, graph~, false);
    if !r_rej.requested || r_rej.accepted || !r_rej.rejected || !r_rej.current_checked { return 12; }
    if sw.request_count != 2u64 || sw.accept_count != 1u64 || sw.reject_count != 1u64 { return 13; }
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    if !sw.is_checked(graph^) || !tree.nodes.as_slice()[sw_idx].checked { return 14; }
    let sidx2 = find_a11y_idx(a11y^, sw.node_id);
    if sidx2 < 0 || !a11y.nodes.as_slice()[sidx2].flags.checked { return 15; }

    // 3. External model update via `set_external_checked` updates UI & a11y with 0 outbound request_count bump!
    let req_before_ext = sw.request_count;
    sw.set_external_checked(graph~, false);
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    if sw.request_count != req_before_ext { return 16; }
    if sw.is_checked(graph^) || tree.nodes.as_slice()[sw_idx].checked { return 17; }
    let sidx3 = find_a11y_idx(a11y^, sw.node_id);
    if sidx3 < 0 || a11y.nodes.as_slice()[sidx3].flags.checked { return 18; }

    // 4. Disabled switch blocks BOTH mouse click AND keyboard Space AND request_toggle!
    let _ = graph.set_bool(sig_disabled, true);
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if !sw.is_disabled(tree^) { return 19; }

    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, sw_pt, 1u64, 2u64, 40u64, 1u32));
    let up_dis = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, sw_pt, 1u64, 2u64, 50u64, 0u32));
    if up_dis.activated { return 20; }
    let kb_dis = router.dispatch_key_event(tree~, focus~, make_key(zui_abi.KeyIntent.Space, false, 60u64), false);
    if zui_controls.action_status_is_ok(kb_dis.status) { return 21; }
    let r_dis = sw.request_toggle(tree~, graph~, true);
    if r_dis.requested || r_dis.accepted || sw.request_count != req_before_ext { return 22; }

    // Re-enable, then unmount `sw`: stale actions MUST be rejected, sibling MUST remain alive!
    let _ = graph.set_bool(sig_disabled, false);
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    let old_binding = tree.nodes.as_slice()[sw_idx].binding;
    sw.unmount(tree~);

    let stale_act = router.dispatch_control_activation(tree^, focus^, sw.node_id, old_binding, zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(stale_act.status) { return 23; }
    let r_unm = sw.request_toggle(tree~, graph~, true);
    if r_unm.requested || sw.request_count != req_before_ext { return 24; }

    // Sibling switch in the same scope still toggles cleanly!
    let r_sib = sib.request_toggle(tree~, graph~, true);
    if !r_sib.requested || !r_sib.accepted || r_sib.current_checked { return 25; }

    return 0;
}

// ============================================================================
// Test 4: SwitchField Uncontrolled Mode Retains Value Across Repaints & Syncs
// ============================================================================
pub fn test_switch_field_uncontrolled_persistence() -> i32 {
    var core_root = zui_core.Root.new(4u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    var graph = zui_core.ReactiveGraph.new(1u64);
    let sig_unrelated = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };

    var tree = make_base_tree(root_id);
    let root_nid = tree.nodes.as_slice()[0].node_id;

    let cfg = zui_components.SwitchConfig.uncontrolled(
        zui_controls.TextSource.constant("非受控本地开关"),
        false,
        4001u32,
    ).with_size(190.0, 30.0);
    var sw = zui_components.SwitchField.mount(tree~, graph^, scope, root_nid, cfg);

    let env = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let light = zui_style.Theme.light();
    var dark = zui_style.Theme.dark();
    dark.rev = 2u64;
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let unicode = zui_text.UnicodeProvider.builtin();
    var a11y = zui_host.SemanticsTree.new(root_id);

    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);
    let sw_idx = tree.find_index_by_node_id(sw.node_id);
    if sw_idx < 0 || tree.nodes.as_slice()[sw_idx].checked { return 3; }

    // Toggle ON in uncontrolled mode
    let r1 = sw.request_toggle(tree~, graph~, false);
    if !r1.requested || !r1.accepted || !r1.current_checked { return 4; }
    if !sw.is_checked(graph^) || !tree.nodes.as_slice()[sw_idx].checked { return 5; }

    // Run multiple sync + theme switch + relayout + paint + semantics cycles -> MUST retain `true`!
    let _ = graph.set_bool(sig_unrelated, true);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_unrelated, light^, styles~, env^);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_unrelated, dark^, styles~, env^);
    zui_controls.layout_controls(tree~, env^, styles~, dark^, fonts~, unicode^);
    var dl = zui_2d.DrawList.new();
    zui_controls.paint_controls_logical(tree^, styles^, dark^, dl~);
    let _ = zui_controls.sync_semantics(tree^, a11y~);

    if !sw.is_checked(graph^) || !tree.nodes.as_slice()[sw_idx].checked { return 6; }
    let sidx = find_a11y_idx(a11y^, sw.node_id);
    if sidx < 0 || !a11y.nodes.as_slice()[sidx].flags.checked { return 7; }

    // Toggle OFF -> becomes `false` and retains `false` across sync + paint
    let r2 = sw.request_toggle(tree~, graph~, true);
    if !r2.requested || !r2.accepted || r2.current_checked { return 8; }
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_unrelated, light^, styles~, env^);
    if sw.is_checked(graph^) || tree.nodes.as_slice()[sw_idx].checked { return 9; }

    return 0;
}

// ============================================================================
// Test 5: ZSS & Cost Verification (Themes, `dis:` Override, Paint-Only, Hit Rect, 0 Reparse)
// ============================================================================
pub fn test_zss_theme_dis_precedence_and_cost_invariants() -> i32 {
    var core_root = zui_core.Root.new(5u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    var graph = zui_core.ReactiveGraph.new(1u64);
    let sig_theme_dark = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_bg = graph.create_sig_i64(zui_controls.pack_srgb8_i64(220u8, 60u8, 40u8, 255u8)) match { .ok(h) => h, .err(_) => { return 3; } };
    let sig_dis = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 4; } };
    let sig_width = graph.create_sig_f64(140.0) match { .ok(h) => h, .err(_) => { return 5; } };
    let sig_long_label = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 6; } };
    let sig_sw = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 7; } };

    var tree = make_base_tree(root_id);
    let root_nid = tree.nodes.as_slice()[0].node_id;

    // Exercise all 4 primitive helpers + SwitchField + SearchField
    let col_id = zui_components.mount_col(tree~, scope, root_nid, "col gap-6", zui_style.DynamicStyleParams.none());
    let row_id = zui_components.mount_row(tree~, scope, col_id, "row items-center gap-8", zui_style.DynamicStyleParams.none());
    let title_id = zui_components.mount_text(
        tree~,
        graph^,
        scope,
        row_id,
        zui_controls.TextSource.constant("ZSS 成本与主题验证"),
        "tx-ink fs-14 lh-20",
        zui_style.DynamicStyleParams.none(),
    );
    if col_id == 0u64 || row_id == 0u64 || title_id == 0u64 { return 8; }

    // Bound button whose text width changes dynamically (auto-width so hit rect grows!)
    let grow_btn_id = zui_components.mount_button(
        tree~,
        graph^,
        scope,
        row_id,
        zui_controls.TextSource.derived1(sig_long_label, resolve_width_test_label),
        zui_controls.BoolSource.constant(false),
        "Sec px-10 py-6 r-6 bg-fore tx-ink bd-line bw-1 dis:bg-dis dis:tx-dis dis:bd-dis",
        zui_controls.ZssBinding.none(),
        5001u32,
    );

    // SwitchField with dynamic bg_rgba_sig + width_sig + disabled_sig
    var sw_binding = zui_controls.ZssBinding.with_size_sigs(
        zui_style.DynamicStyleParams.with_size(140.0, 32.0),
        sig_width,
        zui_core.SigHandle.invalid(),
    );
    sw_binding.bg_rgba_sig = sig_bg;

    let sw_cfg = zui_components.SwitchConfig.controlled(
        zui_controls.TextSource.constant("动态样式开关"),
        sig_sw,
        5002u32,
    )
        .with_disabled(zui_controls.BoolSource.signal(sig_dis))
        .with_zss_binding(sw_binding);
    var sw = zui_components.SwitchField.mount(tree~, graph^, scope, col_id, sw_cfg);

    let sf_cfg = zui_components.SearchConfig.new("搜索...", 5003u32, 5004u32).with_size(220.0, 34.0);
    var sf = zui_components.SearchField.mount(tree~, graph^, scope, col_id, sf_cfg);

    let env = zui_abi.LayoutEnv.desktop(800.0, 480.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let light = zui_style.Theme.light();
    var dark = zui_style.Theme.dark();
    dark.rev = 2u64;
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let unicode = zui_text.UnicodeProvider.builtin();

    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);

    // 1. Light vs Dark resolved colors differ cleanly!
    let sf_idx = tree.find_index_by_node_id(sf.input_node_id);
    let sw_idx = tree.find_index_by_node_id(sw.node_id);
    let btn_idx = tree.find_index_by_node_id(grow_btn_id);
    if sf_idx < 0 || sw_idx < 0 || btn_idx < 0 { return 9; }

    let light_bg = tree.nodes.as_slice()[sf_idx].resolved_style.bg_color;
    let light_tx = tree.nodes.as_slice()[sf_idx].resolved_style.text_color;

    let _ = graph.set_bool(sig_theme_dark, true);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, dark^, styles~, env^);
    let dark_bg = tree.nodes.as_slice()[sf_idx].resolved_style.bg_color;
    let dark_tx = tree.nodes.as_slice()[sf_idx].resolved_style.text_color;
    if zui_style.linear_rgba_approx_eq(light_bg, dark_bg, 0.01) { return 10; }
    if zui_style.linear_rgba_approx_eq(light_tx, dark_tx, 0.01) { return 11; }

    // Switch back to light and capture cached parse count
    let _ = graph.set_bool(sig_theme_dark, false);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
    let parses_cached = styles.zss_parse_count();

    // 2. Paint-only dynamic color change (`bg_rgba_sig`) -> `layout_updates == 0`, `zss_reparses == 0`!
    let blue_packed = zui_controls.pack_srgb8_i64(45u8, 120u8, 225u8, 255u8);
    let _ = graph.set_i64(sig_bg, blue_packed);
    let rep_paint = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
    if rep_paint.layout_updates != 0 || rep_paint.needs_layout || rep_paint.paint_only_updates < 1 || rep_paint.zss_reparses != 0 {
        return 12;
    }
    let expected_blue = zui_controls.unpack_srgb8_i64(blue_packed);
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sw_idx].resolved_style.bg_color, expected_blue, 0.001) {
        return 13;
    }

    // 3. `dis:` strictly overrides dynamic background color when disabled (and preserves readable contrast!)
    let _ = graph.set_bool(sig_dis, true);
    let rep_dis = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
    if rep_dis.layout_updates != 0 || rep_dis.zss_reparses != 0 { return 14; }
    let rs_dis = tree.nodes.as_slice()[sw_idx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_dis.bg_color, light.disabled_bg_color(), 0.001) { return 15; }
    if !zui_style.linear_rgba_approx_eq(rs_dis.border_color, light.disabled_border_color(), 0.001) { return 16; }
    if zui_abi.contrast_ratio(rs_dis.text_color, rs_dis.bg_color) < 3.0 { return 17; }

    // Re-enable -> dynamic blue bg returns!
    let _ = graph.set_bool(sig_dis, false);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sw_idx].resolved_style.bg_color, expected_blue, 0.001) {
        return 18;
    }

    // 4. Text-width change syncs hit rect cleanly!
    let short_rect = tree.nodes.as_slice()[btn_idx].rect;
    let _ = graph.set_bool(sig_long_label, true);
    let rep_text = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
    if rep_text.layout_updates < 1 || !rep_text.needs_layout || rep_text.zss_reparses != 0 { return 19; }
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);
    let long_rect = tree.nodes.as_slice()[btn_idx].rect;
    if long_rect.w <= short_rect.w + 20.0 { return 20; }

    // Verify mouse hit-test succeeds on the newly expanded right region of the button!
    var focus = zui_controls.FocusManager.new();
    let expanded_pt = zui_abi.PointF.new(long_rect.x + long_rect.w - 8.0, long_rect.y + long_rect.h * 0.5);
    let hit_idx = zui_controls.hit_test_tree(tree^, focus^, expanded_pt);
    if hit_idx != btn_idx { return 21; }

    // 5. Continuous 20-step width resize produces `zss_reparses == 0`!
    let parses_before_resize = styles.zss_parse_count();
    var step: i64 = 1;
    while step <= 20 {
        let new_w = 140.0 + f64(step) * 6.0;
        let _ = graph.set_f64(sig_width, new_w);
        let rep_w = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_theme_dark, light^, styles~, env^);
        if rep_w.zss_reparses != 0 || rep_w.layout_updates != 1 { return 22; }
        sf.set_size(tree~, 220.0 + f64(step) * 4.0, 34.0);
        zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
        step += 1;
    }
    if styles.zss_parse_count() != parses_before_resize { return 23; }
    if styles.zss_parse_count() != parses_cached { return 24; }
    if zui_abi.f64_abs(tree.nodes.as_slice()[sw_idx].resolved_style.width - 260.0) > 0.01 { return 25; }

    return 0;
}

// ============================================================================
// Test 6: SearchField Reactive `disabled_sig`, SwitchField `set_error` + `set_size`
// ============================================================================
pub fn test_reactive_disabled_sig_and_switch_error_size() -> i32 {
    var core_root = zui_core.Root.new(6u64, 1u64);
    let root_id = core_root.root_id();
    let scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    var graph = zui_core.ReactiveGraph.new(1u64);
    let sig_sf_dis = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_sw_val = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };
    let sig_sw_dis = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 4; } };
    let sig_sw_bg = graph.create_sig_i64(zui_controls.pack_srgb8_i64(40u8, 160u8, 100u8, 255u8)) match { .ok(h) => h, .err(_) => { return 5; } };

    var tree = make_base_tree(root_id);
    let root_nid = tree.nodes.as_slice()[0].node_id;

    let sf_cfg = zui_components.SearchConfig.new("响应式搜索", 6001u32, 6002u32)
        .with_disabled_sig(sig_sf_dis)
        .with_size(240.0, 34.0);
    var sf = zui_components.SearchField.mount(tree~, graph^, scope, root_nid, sf_cfg);

    let sf_no_clear_cfg = zui_components.SearchConfig.new("无清除按钮", 6003u32, 0u32)
        .with_clear_button(false);
    let sf_no_clear = zui_components.SearchField.mount(tree~, graph^, scope, root_nid, sf_no_clear_cfg);
    if sf_no_clear.clear_btn_node_id != 0u64 { return 6; }

    let sw_zss = zui_controls.ZssBinding.with_color_sigs(
        zui_style.DynamicStyleParams.with_size(180.0, 32.0),
        sig_sw_bg,
        zui_core.SigHandle.invalid(),
        zui_core.SigHandle.invalid(),
    );
    let sw_cfg = zui_components.SwitchConfig.controlled(
        zui_controls.TextSource.constant("错误与尺寸测试开关"),
        sig_sw_val,
        6004u32,
    )
        .with_disabled(zui_controls.BoolSource.signal(sig_sw_dis))
        .with_zss_binding(sw_zss);
    var sw = zui_components.SwitchField.mount(tree~, graph^, scope, root_nid, sw_cfg);

    let env = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let light = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let unicode = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, unicode^);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);

    // 1. Reactive `disabled_sig` disables & re-enables SearchField seamlessly!
    let _ = graph.set_bool(sig_sf_dis, true);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);
    let blocked = sf.handle_text_input(tree~, "blocked", 10u64);
    if blocked.handled || sf.value_bytes().len() != 0 { return 7; }

    let _ = graph.set_bool(sig_sf_dis, false);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);
    let allowed = sf.handle_text_input(tree~, "ok", 20u64);
    if !allowed.handled || !allowed.value_changed || !bytes_match(sf.value_bytes(), "ok") { return 8; }

    // 2. SwitchField `set_error(true)` shows error border when enabled,
    //    while `dis:bd-dis` & `dis:bg-dis` STILL strictly win when disabled!
    let sw_idx = tree.find_index_by_node_id(sw.node_id);
    if sw_idx < 0 { return 9; }
    sw.set_error(tree~, true);
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sw_idx].resolved_style.border_color, light.err.default_shade(), 0.001) {
        return 10;
    }

    let _ = graph.set_bool(sig_sw_dis, true);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sw_idx].resolved_style.border_color, light.disabled_border_color(), 0.001) {
        return 11;
    }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sw_idx].resolved_style.bg_color, light.disabled_bg_color(), 0.001) {
        return 12;
    }

    let _ = graph.set_bool(sig_sw_dis, false);
    sw.set_error(tree~, false);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);

    // 3. SwitchField `set_size` persists across subsequent paint-only `bg_rgba_sig` updates!
    sw.set_size(tree~, 225.0, 36.0);
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
    if zui_abi.f64_abs(tree.nodes.as_slice()[sw_idx].resolved_style.width - 225.0) > 0.01 { return 13; }

    let _ = graph.set_i64(sig_sw_bg, zui_controls.pack_srgb8_i64(180u8, 90u8, 220u8, 255u8));
    let rep_bg = zui_controls.sync_declarative_bindings_styled(tree~, graph^, zui_core.SigHandle.invalid(), light^, styles~, env^);
    if rep_bg.layout_updates != 0 || rep_bg.zss_reparses != 0 { return 14; }
    if zui_abi.f64_abs(tree.nodes.as_slice()[sw_idx].resolved_style.width - 225.0) > 0.01 { return 15; }

    return 0;
}
