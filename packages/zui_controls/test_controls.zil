// Comprehensive test suite for `zui_controls` (v0.6.2 §1, §5.1, §5.6-5.7).

import std.string;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_host;
import lib as zui_controls;

fn bytes_match(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// Test 1: Candidate validation rejects double-mount, cross-root, stale-round, and duplicate tab keys.
pub fn test_candidate_validation_rejections() -> i32 {
    let root1 = zui_abi.RootId.new(1u64, 1u64);
    let root2 = zui_abi.RootId.new(2u64, 1u64);

    // 1a. Double-mount same El rejected
    var u1 = zui_controls.UiBuilder.begin(root1, 1u64);
    let b = u1.btn("", "OK", 10u32);
    let r1 = u1.col2("", b, b);
    let res1 = u1.finish_build(r1);
    let ok1 = res1 match {
        .ok(_) => false,
        .err(e) => zui_controls.build_error_tag(e) == 4, // DoubleMountEl
    };
    if !ok1 { return 1; }

    // 1b. Cross-root El rejected
    var u2_other = zui_controls.UiBuilder.begin(root2, 1u64);
    let foreign_el = u2_other.txt("", "foreign");
    var u2 = zui_controls.UiBuilder.begin(root1, 1u64);
    let local_el = u2.txt("", "local");
    let r2 = u2.col2("", local_el, foreign_el);
    let res2 = u2.finish_build(r2);
    let ok2 = res2 match {
        .ok(_) => false,
        .err(e) => zui_controls.build_error_tag(e) == 2, // CrossRootEl
    };
    if !ok2 { return 2; }

    // 1c. Stale-round El rejected
    var u3_old = zui_controls.UiBuilder.begin(root1, 1u64);
    let stale_el = u3_old.txt("", "old");
    var u3 = zui_controls.UiBuilder.begin(root1, 2u64);
    let fresh_el = u3.txt("", "fresh");
    let r3 = u3.col2("", fresh_el, stale_el);
    let res3 = u3.finish_build(r3);
    let ok3 = res3 match {
        .ok(_) => false,
        .err(e) => zui_controls.build_error_tag(e) == 3, // StaleRoundEl
    };
    if !ok3 { return 3; }

    // 1d. Duplicate TabDef keys rejected on candidate commit
    var u4 = zui_controls.UiBuilder.begin(root1, 1u64);
    let tc1 = u4.txt("", "Tab A");
    let tc2 = u4.txt("", "Tab B");
    var tdefs: Vec<zui_controls.TabDef> = Vec.new();
    tdefs.push(zui_controls.TabDef.new(7u32, "A", tc1));
    tdefs.push(zui_controls.TabDef.new(7u32, "B", tc2));
    let r4 = u4.tabs("", 7u32, tdefs.as_slice());
    let res4 = u4.finish_build(r4);
    let ok4 = res4 match {
        .ok(_) => false,
        .err(e) => zui_controls.build_error_tag(e) == 6, // DuplicateTabKey
    };
    if !ok4 { return 4; }

    return 0;
}

// Test 2: Mouse, Keyboard, Touch, and Accessibility all activate the same ActionRouter action;
// Touch leaves ZERO sticky hover; Mouse hover & Touch coexist independently; Checkbox carries seen_bool + optimistic op.
pub fn test_unified_activation_and_touch_hover_isolation() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let btn_el = u.btn("w:120 h:36", "提交", 101u32);
    let chk_el = u.check("w:160 h:32", "自动刷新", false, 102u32);
    let root_el = u.col2("p:8 gap:8", btn_el, chk_el);
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let env = zui_abi.LayoutEnv.desktop(400.0, 300.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var a11y = zui_host.SemanticsTree.new(root);
    let _ = zui_controls.sync_semantics(tree^, a11y~);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    let bidx = tree.find_index_by_node_id(btn_el.node_id);
    let cidx = tree.find_index_by_node_id(chk_el.node_id);
    if bidx < 0 || cidx < 0 { return 2; }
    let brect = tree.nodes.as_slice()[bidx].rect;
    let crect = tree.nodes.as_slice()[cidx].rect;
    let bpt = zui_abi.PointF.new(brect.x + brect.w * 0.5, brect.y + brect.h * 0.5);
    let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);

    // 1. Mouse press & release on button -> activates ONCE
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, bpt, 1u64, 1u64, 100u64, 1u32));
    let m_up = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, bpt, 1u64, 1u64, 200u64, 0u32));
    if !m_up.activated || m_up.action.action_id != 101u32 { return 3; }
    if router.dispatched_count() != 1 { return 4; }

    // 2. Keyboard Space on focused button -> activates same action_id
    let k_ev = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 300u64,
    };
    let k_act = router.dispatch_key_event(tree~, focus~, k_ev, false);
    if !zui_controls.action_status_is_ok(k_act.status) || k_act.action_id != 101u32 { return 5; }
    if router.dispatched_count() != 2 { return 6; }

    // 3. Mouse hovers button while Touch taps checkbox ->
    //    Checkbox activates with seen_bool=false, desired_bool=true, optimistic op enqueued,
    //    Touch leaves ZERO sticky hover on checkbox, AND mouse hover on button stays intact!
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.HoverEnter, bpt, 1u64, 2u64, 350u64, 0u32));
    if !tree.nodes.as_slice()[bidx].hovered { return 7; }

    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(99u64, zui_abi.PointerPhase.Down, cpt, 1u64, 3u64, 400u64));
    if tree.nodes.as_slice()[cidx].hovered { return 8; } // Touch MUST NEVER set hover!
    let t_up = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(99u64, zui_abi.PointerPhase.Up, cpt, 1u64, 3u64, 450u64));
    if !t_up.activated || t_up.action.action_id != 102u32 { return 9; }
    if t_up.action.seen_bool || !t_up.action.desired_bool { return 10; }
    if t_up.action.optimistic_op_seq == 0u64 { return 11; }
    if !router.optimistic.effective_bool(chk_el.binding, false) { return 12; }
    if tree.nodes.as_slice()[cidx].hovered { return 13; } // ZERO sticky hover after touch Up!
    if !tree.nodes.as_slice()[bidx].hovered { return 14; } // Independent mouse hover preserved!

    // 4. Accessibility SemanticsAction activates exact same button action!
    let a11y_req = zui_host.SemanticsActionRequest {
        root: root,
        tree_gen: a11y.tree_gen,
        node_id: btn_el.node_id,
        binding: btn_el.binding,
        action_bit: zui_host.act_click(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    let a_act = router.dispatch_semantics_action(tree~, focus~, a11y^, a11y_req);
    if !zui_controls.action_status_is_ok(a_act.status) || a_act.action_id != 101u32 { return 15; }
    if router.dispatched_count() != 4 { return 16; }

    return 0;
}

// Test 3: Drag beyond slop cancels tap; rebind or surface detach during press yields ZERO ghost click; IncompleteContent guard.
pub fn test_drag_slop_rebind_and_incomplete_content_guard() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let btn_a = u.btn("w:160 h:40", "按钮A", 201u32);
    let btn_inc = u.btn("w:160 h:40", "加载中", 202u32);
    let btn_inc2 = u.incomplete_content(btn_inc, true);
    let root_el = u.col2("p:8 gap:8", btn_a, btn_inc2);
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let env = zui_abi.LayoutEnv.desktop(400.0, 300.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    let aidx = tree.find_index_by_node_id(btn_a.node_id);
    let arect = tree.nodes.as_slice()[aidx].rect;
    let p0 = zui_abi.PointF.new(arect.x + 10.0, arect.y + 10.0);
    let p_drag = zui_abi.PointF.new(arect.x + 30.0, arect.y + 10.0); // 20px > 8px drag slop

    // 1. Drag beyond slop cancels tap and wins drag capture -> release does NOT activate!
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, p0, 1u64, 10u64, 100u64, 1u32));
    let mv = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, p_drag, 1u64, 10u64, 150u64, 1u32));
    if !mv.drag_started { return 2; }
    let up_drag = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, p_drag, 1u64, 10u64, 200u64, 0u32));
    if up_drag.activated || router.dispatched_count() != 0 { return 3; }

    // 2. Rebind during active press -> ZERO ghost click on release!
    let old_b = tree.nodes.as_slice()[aidx].binding;
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(5u64, zui_abi.PointerPhase.Down, p0, 1u64, 11u64, 300u64));
    let _ = tree.rebind_node(btn_a.node_id);
    arena.on_node_rebound(tree~, old_b);
    let up_rebind = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(5u64, zui_abi.PointerPhase.Up, p0, 1u64, 11u64, 350u64));
    if up_rebind.activated || router.dispatched_count() != 0 { return 4; }

    // 3. Surface detach during active press -> ZERO ghost click on late Up!
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, p0, 1u64, 12u64, 400u64, 1u32));
    arena.on_surface_detached(tree~);
    let up_det = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, p0, 1u64, 12u64, 450u64, 0u32));
    if up_det.activated || router.dispatched_count() != 0 { return 5; }

    // 4. IncompleteContent guard rejects confirm activation
    let inc_act = router.dispatch_control_activation(tree^, focus^, btn_inc2.node_id, btn_inc2.binding, zui_controls.ActionSource.Keyboard);
    let is_inc_rej = inc_act.status match { zui_controls.ActionStatus.RejectedIncompleteContent => true, _ => false };
    if !is_inc_rej { return 6; }

    return 0;
}

// Test 4: ModalBoundary traps focus & pointer hit-tests, Esc cancels 1 layer at a time, and restores focus to surviving trigger.
pub fn test_modal_boundary_focus_trap_and_esc_layers() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let bg_btn = u.btn("w:120 h:32", "背景按钮", 301u32);
    let trig_btn = u.btn("w:120 h:32", "打开弹窗", 302u32);
    let m_btn1 = u.btn("w:100 h:32", "确认", 303u32);
    let m_btn2 = u.btn("w:100 h:32", "取消", 304u32);
    let modal_body = u.row2("gap:8", m_btn1, m_btn2);
    let anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(20.0, 60.0, 120.0, 32.0));
    let modal_pop = u.popup("w:240 h:80", trig_btn.node_id, anchor, true, modal_body);
    let main_col = u.col2("p:8 gap:8", bg_btn, trig_btn);
    let root_el = u.stack2("", main_col, modal_pop);
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    // Start with modal hidden
    let midx = tree.find_index_by_node_id(modal_pop.node_id);
    tree.nodes.as_mut_slice()[midx].hidden = true;
    tree.active_modal_idx = -1;

    let env = zui_abi.LayoutEnv.desktop(400.0, 300.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();

    // Focus trigger button, then open modal
    if !focus.focus_node(tree~, trig_btn.node_id) { return 2; }
    focus.push_modal(tree~, modal_pop.node_id);
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    // Focus MUST now be trapped inside modal (m_btn1)
    if focus.focused_node_id != m_btn1.node_id { return 3; }

    // Tab cycles strictly m_btn1 -> m_btn2 -> m_btn1 (NEVER bg_btn or trig_btn!)
    let next1 = focus.move_focus(tree~, true);
    let next2 = focus.move_focus(tree~, true);
    if next1 != m_btn2.node_id || next2 != m_btn1.node_id { return 4; }

    // Pointer hit-test on bg_btn MUST be blocked by active modal boundary!
    let bg_idx = tree.find_index_by_node_id(bg_btn.node_id);
    let bg_rect = tree.nodes.as_slice()[bg_idx].rect;
    let bg_pt = zui_abi.PointF.new(bg_rect.x + 5.0, bg_rect.y + 5.0);
    let hit = zui_controls.hit_test_tree(tree^, focus^, bg_pt);
    if hit == bg_idx { return 5; }

    // ActionRouter MUST reject background button while modal is open!
    let bg_act = router.dispatch_control_activation(tree^, focus^, bg_btn.node_id, bg_btn.binding, zui_controls.ActionSource.Pointer);
    let blocked = bg_act.status match { zui_controls.ActionStatus.RejectedBlockedByModal => true, _ => false };
    if !blocked { return 6; }

    // Esc Layer 1: active IME preedit -> cancels ONLY IME, modal MUST stay open!
    let esc1 = router.handle_esc_one_layer(tree~, focus~, true);
    if zui_controls.esc_layer_tag(esc1) != 1 || !focus.has_active_modal() { return 7; }

    // Esc Layer 2: no IME -> closes modal AND restores focus to surviving trigger button!
    let esc2 = router.handle_esc_one_layer(tree~, focus~, false);
    if zui_controls.esc_layer_tag(esc2) != 2 || focus.has_active_modal() { return 8; }
    if focus.focused_node_id != trig_btn.node_id { return 9; }

    // Esc Layer 3: clears focus!
    let esc3 = router.handle_esc_one_layer(tree~, focus~, false);
    if zui_controls.esc_layer_tag(esc3) != 3 || focus.focused_node_id != 0u64 { return 10; }

    return 0;
}

// Test 5: SharedTextEditor with Chinese IME (Enter commits preedit without submitting form!),
// UAX #29 grapheme motion & Backspace, CmdHistory undo/redo, and GM #2 async clipboard paste.
pub fn test_shared_chinese_text_editor_ime_undo_and_async_paste() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hv = zui_abi.HostViewId.new(1u64, 1u64);
    let sid = zui_abi.SessionId.new(root, hv, 10u32, 1u64);
    let binding = zui_abi.BindingId.new(root, 10u32, 1u64, 1u64);
    let gesture = zui_abi.GestureToken.new(root, hv, 1u64, 100u64);
    let provider = zui_text.UnicodeProvider.builtin();
    var hub = zui_host.AsyncServiceHub.new(root, zui_abi.HostCapabilities.desktop_wayland());

    var ed = zui_controls.SharedTextEditor.open(sid, binding, "事件:", false);
    if !bytes_match(ed.committed_bytes(), "事件:") { return 1; }

    // 1. Start Chinese IME preedit "搜索" (6 UTF-8 bytes)
    let st_pre = ed.set_ime_preedit("搜索", 6);
    let pre_ok = st_pre match { zui_host.EditStatus.Accepted => true, _ => false };
    if !pre_ok || !ed.has_preedit() { return 2; }
    // Committed text MUST NOT change while composing
    if !bytes_match(ed.committed_bytes(), "事件:") { return 3; }
    if !bytes_match(ed.display_text_bytes().as_slice(), "事件:搜索") { return 4; }

    // 2. Pressing Enter (Confirm) during IME commits composition and MUST NOT submit enclosing form!
    let enter_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Confirm,
        physical_key: 13u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let out_ime = ed.handle_key_event(enter_key, gesture, hub~, provider^);
    let was_ime_commit = out_ime match { zui_controls.EditorKeyOutcome.ImePreeditCommitted => true, _ => false };
    if !was_ime_commit { return 5; }
    if ed.has_preedit() || !bytes_match(ed.committed_bytes(), "事件:搜索") { return 6; }

    // Pressing Enter again with NO preedit requests form submission!
    let out_sub = ed.handle_key_event(enter_key, gesture, hub~, provider^);
    let was_submit = out_sub match { zui_controls.EditorKeyOutcome.SubmitRequested => true, _ => false };
    if !was_submit { return 7; }

    // 3. Insert Emoji ZWJ family "👨‍👩‍👧" (18 bytes) and verify grapheme arrow & Backspace!
    let _ = ed.insert_text("👨‍👩‍👧", 300u64);
    let end_after_emoji = ed.caret_byte();
    ed.move_caret(-1, false, provider^);
    // Moving left 1 grapheme MUST jump all 18 bytes of "👨‍👩‍👧"!
    if end_after_emoji - ed.caret_byte() != 18 { return 8; }
    ed.move_caret(1, false, provider^);
    let _ = ed.backspace_grapheme(provider^, 400u64);
    if !bytes_match(ed.committed_bytes(), "事件:搜索") { return 9; }

    // 4. Undo/Redo via zui_core.CmdHistory!
    if !ed.can_undo() { return 10; }
    if !ed.undo() { return 11; }
    if !bytes_match(ed.committed_bytes(), "事件:搜索👨‍👩‍👧") { return 12; }
    if !ed.undo() { return 13; }
    if !bytes_match(ed.committed_bytes(), "事件:搜索") { return 14; }
    if !ed.redo() { return 15; }
    if !bytes_match(ed.committed_bytes(), "事件:搜索👨‍👩‍👧") { return 16; }

    // Undo back to "事件:搜索" before async paste test
    let _ = ed.undo();

    // 5. GM Rule #2 Async Clipboard Paste via zui_host.AsyncServiceHub
    let paste_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Paste,
        physical_key: 86u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(false, true, false, false),
        timestamp_ns: 500u64,
    };
    let paste_out = ed.handle_key_event(paste_key, gesture, hub~, provider^);
    let ticket = paste_out match {
        zui_controls.EditorKeyOutcome.PasteRequested(t) => t,
        _ => { return 17; }
    };
    if !hub.fulfill(ticket, " 42", true) { return 18; }
    if !ed.apply_paste_completion(hub^, ticket, 600u64) { return 19; }
    if !bytes_match(ed.committed_bytes(), "事件:搜索 42") { return 20; }

    // 6. Update layout & caret geometry with real FreeType+HarfBuzz fonts
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let crect = ed.update_layout_and_caret(zui_abi.TextStyle.default_body(), 300.0, 5u64, fonts~, provider^);
    if crect.h <= 0.0 || crect.x <= 0.0 { return 21; }
    let cg = ed.session.query_caret_geometry(sid, 5u64);
    let cg_valid = cg.status match { zui_host.GeometryStatus.Valid => true, _ => false };
    if !cg_valid { return 22; }

    return 0;
}

// Test 6: End-to-End Chinese panel -> layout_controls -> paint_controls -> SoftwareSurface.rasterize -> sync_semantics.
pub fn test_end_to_end_chinese_panel_paint_and_semantics() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let title = u.txt("w:300 h:26", "事件回放检查器");
    let search_in = u.inp("w:280 h:34", "搜索事件 42", "输入关键词", 401u32);
    let search_in2 = u.set_selection(search_in, 0, 6);
    let filter_btn_raw = u.btn("w:120 h:34", "立即筛选", 402u32);
    let filter_btn_exp = u.expanded(filter_btn_raw, true);
    let filter_btn = u.name(filter_btn_exp, "筛选按钮");
    let err_chk = u.check("w:160 h:30", "仅显示错误", true, 403u32);
    let row0 = u.list_item("w:280 h:28", zui_abi.ItemKey.new(1u64, 1u64, 100u64, 1u64), true, "帧 #100 布局完成", 404u32);
    let row1 = u.list_item("w:280 h:28", zui_abi.ItemKey.new(1u64, 1u64, 101u64, 1u64), false, "帧 #101 渲染完成", 404u32);
    let hidden_raw = u.btn("w:100 h:30", "隐藏按钮", 499u32);
    let hidden_slot = u.show(false, hidden_raw);

    let toolbar = u.row2("gap:8", filter_btn, err_chk);
    let items: [zui_controls.El; 5] = [title, search_in2, toolbar, row0, row1];
    let main_col = u.col("p:12 gap:8", items[0..5]^);
    let root_el = u.col2("", main_col, hidden_slot);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, search_in2.node_id) { return 2; }

    let env = zui_abi.LayoutEnv.desktop(400.0, 320.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var raster_cache = zui_text.GlyphRasterCache.new(1048576);

    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    // Paint into real zui_2d.DrawList
    var dl = zui_2d.DrawList.new();
    zui_controls.paint_controls(tree^, styles^, theme^, fonts~, raster_cache~, dl~);

    if dl.op_count() < 8 { return 3; }
    if dl.glyph_count() < 15 { return 4; }
    if dl.mask_count() < 8 { return 5; }

    // Rasterize onto zui_2d.SoftwareSurface and verify real non-background pixels!
    var surf = zui_2d.SoftwareSurface.new(400, 320, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    let bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(16u8, 18u8, 22u8));
    surf.clear(bg);
    let bg_checksum = surf.checksum_u64();
    surf.rasterize(dl^);
    let painted_checksum = surf.checksum_u64();
    if painted_checksum == bg_checksum { return 6; }

    // Count pixels that differ from clear background (verifying real controls & Chinese glyphs rendered!)
    var changed_px: i64 = 0;
    var y: i64 = 0;
    while y < 320 {
        var x: i64 = 0;
        while x < 400 {
            let px = surf.get_srgb8(x, y);
            if px.r != 16u8 || px.g != 18u8 || px.b != 22u8 {
                changed_px += 1;
            }
            x += 2;
        }
        y += 2;
    }
    if changed_px < 500 { return 7; }

    // Verify SemanticsTree projection
    var a11y = zui_host.SemanticsTree.new(root);
    let sum = zui_controls.sync_semantics(tree^, a11y~);
    if sum.node_count < 7 { return 8; }
    if sum.focused_node_id != search_in2.node_id { return 9; }

    // Check hidden_raw is EXCLUDED from a11y, while filter_btn has expanded==true & name=="筛选按钮",
    // err_chk has checked==true, and row0 has selected==true!
    var saw_filter = false;
    var saw_chk = false;
    var saw_row0 = false;
    var saw_hidden = false;
    var i: i64 = 0;
    while i < a11y.nodes.len() {
        let sn = a11y.nodes.as_slice()[i]^;
        if sn.node_id == filter_btn.node_id {
            saw_filter = true;
            if !sn.flags.expanded || !sn.has_bounds { return 10; }
            if !bytes_match(string.as_bytes(sn.name^), "筛选按钮") { return 11; }
        } else if sn.node_id == err_chk.node_id {
            saw_chk = true;
            if !sn.flags.checked { return 12; }
        } else if sn.node_id == row0.node_id {
            saw_row0 = true;
            if !sn.flags.selected { return 13; }
        } else if sn.node_id == hidden_raw.node_id {
            saw_hidden = true;
        }
        i += 1;
    }
    if !saw_filter || !saw_chk || !saw_row0 || saw_hidden { return 14; }

    return 0;
}

// Test 7: Split pane, Tabs active/inactive visibility, when/keep hidden pause, and disabled control skipping.
pub fn test_split_tabs_when_keep_and_disabled() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let left_btn = u.btn("w:100 h:32", "左栏", 501u32);
    let dis_raw = u.btn("w:100 h:32", "禁用", 502u32);
    let dis_btn = u.disabled(dis_raw, true);
    let tab1_btn = u.btn("w:100 h:32", "页签1内容", 503u32);
    let tab2_btn = u.btn("w:100 h:32", "页签2内容", 504u32);

    var tdefs: Vec<zui_controls.TabDef> = Vec.new();
    tdefs.push(zui_controls.TabDef.new(1u32, "总览", tab1_btn));
    tdefs.push(zui_controls.TabDef.new(2u32, "详情", tab2_btn));
    let tabs_el = u.tabs("gap:4", 1u32, tdefs.as_slice());

    let kept_raw = u.btn("w:100 h:32", "保活隐藏", 505u32);
    let kept_hidden = u.keep(false, kept_raw);
    let when_raw = u.btn("w:100 h:32", "未挂载", 506u32);
    let when_off = u.when(false, when_raw);

    let right_col = u.col4("gap:6", dis_btn, tabs_el, kept_hidden, when_off);
    let root_el = u.split("", 0.4, 120.0, 180.0, left_btn, right_col);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let env = zui_abi.LayoutEnv.desktop(500.0, 300.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    // Split panes positioned side-by-side: right_col.x > left_btn.x
    let lidx = tree.find_index_by_node_id(left_btn.node_id);
    let ridx = tree.find_index_by_node_id(right_col.node_id);
    if !(tree.nodes.as_slice()[ridx].rect.x > tree.nodes.as_slice()[lidx].rect.x + 100.0) { return 2; }

    // Tab traversal MUST skip disabled, inactive tab2, keep(false), and when(false)!
    // Only focusable live nodes are: left_btn -> tab1_btn -> left_btn!
    var focus = zui_controls.FocusManager.new();
    let f1 = focus.move_focus(tree~, true);
    let f2 = focus.move_focus(tree~, true);
    let f3 = focus.move_focus(tree~, true);
    if f1 != left_btn.node_id || f2 != tab1_btn.node_id || f3 != left_btn.node_id { return 3; }

    // Disabled and hidden activations MUST be rejected by ActionRouter!
    var router = zui_controls.ActionRouter.new();
    let a_dis = router.dispatch_control_activation(tree^, focus^, dis_btn.node_id, dis_btn.binding, zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(a_dis.status) { return 4; }
    let a_tab2 = router.dispatch_control_activation(tree^, focus^, tab2_btn.node_id, tab2_btn.binding, zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(a_tab2.status) { return 5; }
    let a_kept = router.dispatch_control_activation(tree^, focus^, kept_raw.node_id, kept_raw.binding, zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(a_kept.status) { return 6; }

    return 0;
}

// Test 8: Modal fallback focus restore when trigger becomes disabled, and multi-touch pointer isolation by (device_id, pointer_id, seq_gen).
pub fn test_modal_fallback_restore_and_multitouch_isolation() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let btn1 = u.btn("w:120 h:36", "按钮1", 601u32);
    let btn2 = u.btn("w:120 h:36", "按钮2", 602u32);
    let m_ok = u.btn("w:100 h:32", "确定", 603u32);
    let modal = u.popup("w:160 h:60", btn1.node_id, zui_abi.PopupAnchor.below(zui_abi.RectF.new(0.0, 40.0, 120.0, 36.0)), true, m_ok);
    let main_row = u.row2("p:8 gap:12", btn1, btn2);
    let root_el = u.stack2("", main_row, modal);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let midx = tree.find_index_by_node_id(modal.node_id);
    tree.nodes.as_mut_slice()[midx].hidden = true;
    tree.active_modal_idx = -1;

    let env = zui_abi.LayoutEnv.desktop(400.0, 200.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    // 1. Multi-touch: Finger 1 down on btn1, Finger 2 down on btn2 simultaneously;
    //    Finger 2 lifts first -> activates btn2; Finger 1 lifts second -> activates btn1; zero sticky hover!
    let i1 = tree.find_index_by_node_id(btn1.node_id);
    let i2 = tree.find_index_by_node_id(btn2.node_id);
    let r1 = tree.nodes.as_slice()[i1].rect;
    let r2 = tree.nodes.as_slice()[i2].rect;
    let p1 = zui_abi.PointF.new(r1.x + r1.w * 0.5, r1.y + r1.h * 0.5);
    let p2 = zui_abi.PointF.new(r2.x + r2.w * 0.5, r2.y + r2.h * 0.5);

    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Down, p1, 1u64, 100u64, 10u64));
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(2u64, zui_abi.PointerPhase.Down, p2, 1u64, 101u64, 20u64));
    if arena.active_pointer_count() != 2 { return 2; }

    let up2 = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(2u64, zui_abi.PointerPhase.Up, p2, 1u64, 101u64, 30u64));
    if !up2.activated || up2.action.action_id != 602u32 { return 3; }
    if arena.active_pointer_count() != 1 { return 4; }

    let up1 = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(1u64, zui_abi.PointerPhase.Up, p1, 1u64, 100u64, 40u64));
    if !up1.activated || up1.action.action_id != 601u32 { return 5; }
    if arena.active_pointer_count() != 0 { return 6; }
    if tree.nodes.as_slice()[i1].hovered || tree.nodes.as_slice()[i2].hovered { return 7; }

    // 2. Focus btn1 -> open modal -> disable btn1 -> close modal -> focus MUST fall back to surviving btn2!
    let _ = focus.focus_node(tree~, btn1.node_id);
    focus.push_modal(tree~, modal.node_id);
    tree.nodes.as_mut_slice()[i1].disabled = true;
    let _ = focus.pop_modal(tree~);
    if focus.focused_node_id != btn2.node_id { return 8; }

    return 0;
}

// Test 9: Button visual hierarchy (Act vs Sec), active vs inactive Tab distinction (3px bottom accent underline),
// and high-contrast TextInput placeholder rendering.
pub fn test_button_hierarchy_tab_underline_and_placeholder_contrast() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let cta_btn = u.btn("Act w-96 h-32", "定位首差", 701u32);
    let sec_btn = u.btn("Sec w-96 h-32", "复制位置", 702u32);
    let tab_act = u.tab_btn("w-96 h-28", "概览页签", true, 703u32);
    let tab_idle = u.tab_btn("w-96 h-28", "差异页签", false, 704u32);
    let search_in = u.inp("Ctl w-220 h-32", "", "搜索事件（中文/编号）", 705u32);

    let row_btns = u.row4("gap-8 items-center", cta_btn, sec_btn, tab_act, tab_idle);
    let root_el = u.col2("p-10 gap-10", row_btns, search_in);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let env = zui_abi.LayoutEnv.desktop(480.0, 140.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var cache = zui_text.GlyphRasterCache.new(2 * 1024 * 1024);

    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    let i_cta = tree.find_index_by_node_id(cta_btn.node_id);
    let i_sec = tree.find_index_by_node_id(sec_btn.node_id);
    let i_tact = tree.find_index_by_node_id(tab_act.node_id);
    let i_tidle = tree.find_index_by_node_id(tab_idle.node_id);
    let i_inp = tree.find_index_by_node_id(search_in.node_id);
    if i_cta < 0 || i_sec < 0 || i_tact < 0 || i_tidle < 0 || i_inp < 0 { return 2; }

    let rs_cta = tree.nodes.as_slice()[i_cta].resolved_style;
    let rs_sec = tree.nodes.as_slice()[i_sec].resolved_style;
    let rs_tact = tree.nodes.as_slice()[i_tact].resolved_style;
    let rs_tidle = tree.nodes.as_slice()[i_tidle].resolved_style;

    // 1. Primary CTA uses `main` fill; Secondary uses `fore` fill + 1px `line` border (NOT bright blue!).
    if !zui_style.linear_rgba_approx_eq(rs_cta.bg_color, theme.main.default_shade(), 0.005) { return 3; }
    if !zui_style.linear_rgba_approx_eq(rs_sec.bg_color, theme.fore.default_shade(), 0.005) { return 4; }
    if zui_style.linear_rgba_approx_eq(rs_sec.bg_color, theme.main.default_shade(), 0.05) { return 5; }
    if rs_sec.border_width < 0.9 { return 6; }

    // 2. TabAct uses `fore` fill + 2px `main` border + is_active_tab; TabIdle uses `back` fill + `muted` text + 1px `line` border.
    if !tree.nodes.as_slice()[i_tact].is_active_tab || tree.nodes.as_slice()[i_tidle].is_active_tab { return 7; }
    if !zui_style.linear_rgba_approx_eq(rs_tact.bg_color, theme.fore.default_shade(), 0.005) { return 8; }
    if !zui_style.linear_rgba_approx_eq(rs_tact.border_color, theme.main.default_shade(), 0.005) { return 9; }
    if rs_tact.border_width < 1.9 { return 10; }
    if !zui_style.linear_rgba_approx_eq(rs_tidle.bg_color, theme.back.default_shade(), 0.005) { return 11; }
    if !zui_style.linear_rgba_approx_eq(rs_tidle.text_color, theme.muted.default_shade(), 0.005) { return 12; }

    // 3. Explicit h-28 on tabs is preserved (not stretched to 32px).
    let r_tact = tree.nodes.as_slice()[i_tact].rect;
    let r_tidle = tree.nodes.as_slice()[i_tidle].rect;
    if zui_abi.f64_abs(r_tact.h - 28.0) > 0.5 || zui_abi.f64_abs(r_tidle.h - 28.0) > 0.5 { return 13; }

    // 4. Paint to real SoftwareSurface and verify pixel distinction:
    //    - CTA center fill matches `theme.main`
    //    - Sec inner background is dark elevated surface (distinct from bright blue CTA)
    //    - TabAct bottom 2px center pixel matches `theme.main` (3px accent underline!)
    //    - TabIdle bottom 2px center pixel does NOT match `theme.main`!
    var dl = zui_2d.DrawList.new();
    dl.fill_rect(env.viewport, zui_abi.CornerRadiiF.zero(), theme.back.default_shade());
    zui_controls.paint_controls(tree^, styles^, theme^, fonts~, cache~, dl~);

    var surf = zui_2d.SoftwareSurface.new(480, 140, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.rasterize(dl^);

    let main_srgb = theme.main.default_shade().to_srgb8_straight();
    let r_cta = tree.nodes.as_slice()[i_cta].rect;
    let r_sec = tree.nodes.as_slice()[i_sec].rect;

    // Sample corner interior pixel (away from text) of CTA vs Sec:
    let px_cta = surf.get_srgb8(i64(r_cta.x + 6.0), i64(r_cta.y + 6.0));
    let px_sec = surf.get_srgb8(i64(r_sec.x + 6.0), i64(r_sec.y + 6.0));
    if zui_abi.f64_abs(f64(px_cta.b) - f64(main_srgb.b)) > 8.0 { return 14; }
    if zui_abi.f64_abs(f64(px_sec.b) - f64(main_srgb.b)) < 40.0 { return 15; }

    // Sample bottom underline pixel of TabAct vs TabIdle:
    let px_tact_ul = surf.get_srgb8(i64(r_tact.x + r_tact.w * 0.5), i64(r_tact.bottom() - 2.0));
    let px_tidle_ul = surf.get_srgb8(i64(r_tidle.x + r_tidle.w * 0.5), i64(r_tidle.bottom() - 2.0));
    if zui_abi.f64_abs(f64(px_tact_ul.b) - f64(main_srgb.b)) > 10.0 { return 16; }
    if zui_abi.f64_abs(f64(px_tidle_ul.b) - f64(main_srgb.b)) < 40.0 { return 17; }

    // 5. TextInput placeholder paragraph exists, is_placeholder == true, and uses high-contrast `theme.muted` (>= 5.0 on back).
    let pidx_inp = tree.find_paragraph_index(i_inp);
    if pidx_inp < 0 || !tree.paragraphs.as_slice()[pidx_inp].is_placeholder { return 18; }
    if zui_abi.contrast_ratio(theme.muted.default_shade(), theme.back.default_shade()) < 5.0 { return 19; }

    return 0;
}

