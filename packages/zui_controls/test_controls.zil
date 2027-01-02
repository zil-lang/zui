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

// Test 10: In-place ControlTree updates preserve node_id, slot, BindingId, and FocusManager focus;
// set_node_item_key bumps binding_gen ONLY when ItemKey actually changes (rejecting ghost clicks on recycled rows).
pub fn test_inplace_control_tree_updates_and_item_key_rebind() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let inp_el = u.inp("Ctl w-200 h-32", "初始文本", "旧提示", 801u32);
    let chk_el = u.check("w-140 h-28", "自动筛选", false, 802u32);
    let key_a = zui_abi.ItemKey.new(1u64, 1u64, 10u64, 1u64);
    let key_b = zui_abi.ItemKey.new(1u64, 1u64, 20u64, 1u64);
    let row_el = u.list_item("w-200 h-28", key_a, false, "帧 #10", 803u32);
    let tab_btn1 = u.tab_btn("w-80 h-28", "概览", true, 804u32);
    let tab_btn2 = u.tab_btn("w-80 h-28", "详情", false, 805u32);
    let tab_p1 = u.txt("w-180 h-24", "面板1");
    let tab_p2 = u.txt("w-180 h-24", "面板2");
    var tdefs: Vec<zui_controls.TabDef> = Vec.new();
    tdefs.push(zui_controls.TabDef.new(1u32, "概览", tab_p1));
    tdefs.push(zui_controls.TabDef.new(2u32, "详情", tab_p2));
    let tabs_el = u.tabs("gap-4", 1u32, tdefs.as_slice());

    let tab_bar = u.row2("gap-4", tab_btn1, tab_btn2);
    let left_col = u.col3("Panel p-6 gap-6", inp_el, chk_el, row_el);
    let right_col = u.col2("Panel p-6 gap-6", tab_bar, tabs_el);
    let root_el = u.split("", 0.5, 160.0, 160.0, left_col, right_col);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, inp_el.node_id) { return 2; }

    let i_inp = tree.find_index_by_node_id(inp_el.node_id);
    let i_chk = tree.find_index_by_node_id(chk_el.node_id);
    let i_row = tree.find_index_by_node_id(row_el.node_id);
    let i_t1 = tree.find_index_by_node_id(tab_btn1.node_id);
    let i_t2 = tree.find_index_by_node_id(tab_btn2.node_id);
    let i_p1 = tree.find_index_by_node_id(tab_p1.node_id);
    let i_p2 = tree.find_index_by_node_id(tab_p2.node_id);
    let i_split = tree.find_index_by_node_id(root_el.node_id);

    let b_inp0 = tree.nodes.as_slice()[i_inp].binding;
    let b_chk0 = tree.nodes.as_slice()[i_chk].binding;
    let b_row0 = tree.nodes.as_slice()[i_row].binding;
    let slot_inp0 = tree.nodes.as_slice()[i_inp].slot;

    // 1. In-place text/placeholder/checked/selected/expanded/hidden/style_tokens/split_ratio/selection updates
    if !tree.set_node_text(inp_el.node_id, "更新文本") { return 3; }
    if tree.set_node_text(inp_el.node_id, "更新文本") { return 4; } // unchanged returns false
    if !bytes_match(tree.nodes.as_slice()[i_inp].text.as_slice(), "更新文本") { return 5; }

    if !tree.set_node_placeholder(inp_el.node_id, "新提示") { return 6; }
    if tree.set_node_placeholder(inp_el.node_id, "新提示") { return 7; }

    if !tree.set_node_checked(chk_el.node_id, true) { return 8; }
    if tree.set_node_checked(chk_el.node_id, true) { return 9; }
    if !tree.nodes.as_slice()[i_chk].checked { return 10; }

    if !tree.set_node_selected(row_el.node_id, true) { return 11; }
    if tree.set_node_selected(row_el.node_id, true) { return 12; }
    if !tree.nodes.as_slice()[i_row].selected { return 13; }

    if !tree.set_node_expanded(chk_el.node_id, true) { return 14; }
    if !tree.set_node_split_ratio(root_el.node_id, 0.62) { return 15; }
    if tree.set_node_split_ratio(root_el.node_id, 0.62) { return 16; }
    if zui_abi.f64_abs(tree.nodes.as_slice()[i_split].split_ratio - 0.62) > 1.0e-6 { return 17; }

    tree.set_node_selection(inp_el.node_id, 0, 6);
    if tree.nodes.as_slice()[i_inp].sel_start_byte != 0 || tree.nodes.as_slice()[i_inp].sel_end_byte != 6 { return 18; }

    // 2. Active tab toggle & Tabs active key switch in-place
    if !tree.set_node_active_tab(tab_btn1.node_id, false) { return 19; }
    if !tree.set_node_active_tab(tab_btn2.node_id, true) { return 20; }
    if tree.nodes.as_slice()[i_t1].is_active_tab || !tree.nodes.as_slice()[i_t2].is_active_tab { return 21; }

    if !tree.set_tabs_active_key(tabs_el.node_id, 2u32) { return 22; }
    if tree.set_tabs_active_key(tabs_el.node_id, 2u32) { return 23; }
    if !tree.nodes.as_slice()[i_p1].hidden || tree.nodes.as_slice()[i_p2].hidden { return 24; }

    // Verify node_id, slot, BindingId, and FocusManager focus are all preserved!
    if tree.nodes.as_slice()[i_inp].node_id != inp_el.node_id { return 25; }
    if tree.nodes.as_slice()[i_inp].slot != slot_inp0 { return 26; }
    if !tree.nodes.as_slice()[i_inp].binding.eq(b_inp0) { return 27; }
    if !tree.nodes.as_slice()[i_chk].binding.eq(b_chk0) { return 28; }
    if focus.focused_node_id != inp_el.node_id || !tree.nodes.as_slice()[i_inp].focused { return 29; }

    // 3. set_node_item_key with SAME ItemKey keeps binding_gen untouched
    if tree.set_node_item_key(row_el.node_id, key_a) { return 30; }
    if !tree.nodes.as_slice()[i_row].binding.eq(b_row0) { return 31; }

    // 4. set_node_item_key with DIFFERENT ItemKey updates item_key AND bumps binding_gen!
    if !tree.set_node_item_key(row_el.node_id, key_b) { return 32; }
    let b_row1 = tree.nodes.as_slice()[i_row].binding;
    if !tree.nodes.as_slice()[i_row].item_key.eq(key_b) { return 33; }
    if b_row1.eq(b_row0) || b_row1.binding_gen <= b_row0.binding_gen { return 34; }

    // Stale action using old binding_gen MUST be rejected by ActionRouter!
    var router = zui_controls.ActionRouter.new();
    let stale_act = router.dispatch_control_activation(tree^, focus^, row_el.node_id, b_row0, zui_controls.ActionSource.Pointer);
    let was_stale = stale_act.status match { zui_controls.ActionStatus.RejectedStaleBinding => true, _ => false };
    if !was_stale { return 35; }

    // Fresh binding succeeds and carries updated ItemKey!
    let live_act = router.dispatch_control_activation(tree^, focus^, row_el.node_id, b_row1, zui_controls.ActionSource.Pointer);
    if !zui_controls.action_status_is_ok(live_act.status) || !live_act.item_key.eq(key_b) { return 36; }

    // 5. set_node_hidden & set_node_style_tokens
    if !tree.set_node_hidden(chk_el.node_id, true) { return 37; }
    if !tree.nodes.as_slice()[i_chk].hidden { return 38; }
    if !tree.set_node_style_tokens(chk_el.node_id, "w-160 h-32") { return 39; }
    if tree.set_node_style_tokens(chk_el.node_id, "w-160 h-32") { return 40; }

    return 0;
}

// Test 11: update_styles_for_paint re-resolves styles on dark->light switch & caret without mutating rects,
// and paint_controls emits strictly balanced push_clip/pop_clip with zero bleed outside clipped boxes.
pub fn test_update_styles_for_paint_and_balanced_clipping() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let narrow_btn = u.btn("Sec w-64 h-30", "这是一段很长很长的中文按钮标题肯定超出64像素", 901u32);
    let inp_el = u.inp("Ctl w-180 h-32", "中文搜索", "", 902u32);
    let tab_act = u.tab_btn("w-80 h-28", "概览", true, 903u32);
    let pop_txt = u.txt("w-120 h-24", "弹窗说明");
    let pop_el = u.popup("w-150 h-50", narrow_btn.node_id, zui_abi.PopupAnchor.below(zui_abi.RectF.new(10.0, 40.0, 64.0, 30.0)), false, pop_txt);
    let panel_col = u.col3("Panel p-8 gap-6", narrow_btn, inp_el, tab_act);
    let root_el = u.stack2("", panel_col, pop_el);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, inp_el.node_id) { return 2; }

    let env = zui_abi.LayoutEnv.desktop(320.0, 220.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let dark_theme = zui_style.Theme.dark();
    let light_theme = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var cache = zui_text.GlyphRasterCache.new(1048576);

    zui_controls.layout_controls(tree~, env^, styles~, dark_theme^, fonts~, provider^);

    let i_panel = tree.find_index_by_node_id(panel_col.node_id);
    let i_btn = tree.find_index_by_node_id(narrow_btn.node_id);
    let i_inp = tree.find_index_by_node_id(inp_el.node_id);
    let i_tab = tree.find_index_by_node_id(tab_act.node_id);

    let rect_panel_before = tree.nodes.as_slice()[i_panel].rect;
    let rect_btn_before = tree.nodes.as_slice()[i_btn].rect;
    let rect_inp_before = tree.nodes.as_slice()[i_inp].rect;
    let bg_dark = tree.nodes.as_slice()[i_btn].resolved_style.bg_color;
    let caret_before = tree.nodes.as_slice()[i_inp].caret_rect;

    // Move selection in TextInput & flip tab_act -> inactive & switch dark -> light theme via update_styles_for_paint
    tree.set_node_selection(inp_el.node_id, 0, 6);
    let _ = tree.set_node_active_tab(tab_act.node_id, false);
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light_theme^);

    // 1. Node rects MUST be completely untouched (zero layout recomputation!)
    let rect_panel_after = tree.nodes.as_slice()[i_panel].rect;
    let rect_btn_after = tree.nodes.as_slice()[i_btn].rect;
    let rect_inp_after = tree.nodes.as_slice()[i_inp].rect;
    if rect_panel_after.x != rect_panel_before.x || rect_panel_after.w != rect_panel_before.w { return 3; }
    if rect_btn_after.x != rect_btn_before.x || rect_btn_after.w != rect_btn_before.w { return 4; }
    if rect_inp_after.x != rect_inp_before.x || rect_inp_after.w != rect_inp_before.w { return 5; }

    // 2. Resolved style updated to light theme & TabIdle!
    let bg_light = tree.nodes.as_slice()[i_btn].resolved_style.bg_color;
    if zui_style.linear_rgba_approx_eq(bg_dark, bg_light, 0.05) { return 6; }
    if !zui_style.linear_rgba_approx_eq(bg_light, light_theme.fore.default_shade(), 0.01) { return 7; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[i_tab].resolved_style.bg_color, light_theme.back.default_shade(), 0.01) { return 8; }

    // 3. Caret rect updated on focused TextInput using existing paragraph!
    if !tree.nodes.as_slice()[i_inp].has_caret { return 9; }
    if tree.nodes.as_slice()[i_inp].caret_rect.x <= caret_before.x { return 10; }

    // 4. Paint and verify PushClip / PopClip are strictly balanced and non-zero!
    var dl = zui_2d.DrawList.new();
    zui_controls.paint_controls(tree^, styles^, light_theme^, fonts~, cache~, dl~);

    var push_count: i64 = 0;
    var pop_count: i64 = 0;
    var depth: i64 = 0;
    var oi: i64 = 0;
    while oi < dl.ops.len() {
        dl.ops.as_slice()[oi] match {
            zui_2d.DrawOp.PushClip(_) => {
                push_count += 1;
                depth += 1;
            }
            zui_2d.DrawOp.PopClip => {
                pop_count += 1;
                depth -= 1;
                if depth < 0 { return 11; }
            }
            _ => {}
        };
        oi += 1;
    }
    if push_count < 4 || push_count != pop_count || depth != 0 { return 12; }

    // 5. Rasterize ONLY the narrow button (hide popup) and verify long text does NOT bleed past button right edge!
    let _ = tree.set_node_hidden(pop_el.node_id, true);
    var dl2 = zui_2d.DrawList.new();
    let clear_c = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(250u8, 250u8, 250u8));
    zui_controls.paint_controls(tree^, styles^, light_theme^, fonts~, cache~, dl2~);
    var surf = zui_2d.SoftwareSurface.new(320, 220, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf.clear(clear_c);
    surf.rasterize(dl2^);

    // Sample pixels well to the right of `narrow_btn` (at button's vertical center, x = btn.right() + 40),
    // which is inside `panel_col` background (NOT text ink!) — must match panel bg, not dark text ink!
    let panel_bg_srgb = tree.nodes.as_slice()[i_panel].resolved_style.bg_color.to_srgb8_straight();
    let sample_x = i64(rect_btn_before.right() + 40.0);
    let sample_y = i64(rect_btn_before.y + rect_btn_before.h * 0.5);
    let px = surf.get_srgb8(sample_x, sample_y);
    if zui_abi.f64_abs(f64(px.r) - f64(panel_bg_srgb.r)) > 6.0 { return 13; }

    return 0;
}

// Test 12: SharedTextEditor handles Home, End, Delete (including Shift selection & Chinese+ASCII grapheme forward delete)
// and set_text cleanly.
pub fn test_shared_text_editor_home_end_delete_and_set_text() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let hv = zui_abi.HostViewId.new(1u64, 1u64);
    let sid = zui_abi.SessionId.new(root, hv, 20u32, 1u64);
    let binding = zui_abi.BindingId.new(root, 20u32, 1u64, 1u64);
    let gesture = zui_abi.GestureToken.new(root, hv, 2u64, 100u64);
    let provider = zui_text.UnicodeProvider.builtin();
    var hub = zui_host.AsyncServiceHub.new(root, zui_abi.HostCapabilities.desktop_wayland());

    var ed = zui_controls.SharedTextEditor.open(sid, binding, "旧内容", false);

    // 1. set_text replaces full text cleanly and puts caret at end!
    let st_set = ed.set_text("中文AB测试", 100u64);
    let set_ok = st_set match { zui_host.EditStatus.Accepted => true, _ => false };
    if !set_ok { return 1; }
    if !bytes_match(ed.committed_bytes(), "中文AB测试") { return 2; }
    // "中文"(6) + "AB"(2) + "测试"(6) = 14 bytes
    if ed.caret_byte() != 14 || ed.sel_anchor() != 14 { return 3; }

    // 2. Home key moves caret to byte 0
    let home_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Home,
        physical_key: 36u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let out_home = ed.handle_key_event(home_key, gesture, hub~, provider^);
    let home_handled = out_home match { zui_controls.EditorKeyOutcome.Handled => true, _ => false };
    if !home_handled || ed.caret_byte() != 0 || ed.sel_anchor() != 0 { return 4; }

    // 3. Delete key at byte 0 removes full 3-byte Chinese grapheme "中" -> "文AB测试"
    let del_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Delete,
        physical_key: 46u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 300u64,
    };
    let out_del1 = ed.handle_key_event(del_key, gesture, hub~, provider^);
    let del1_ok = out_del1 match { zui_controls.EditorKeyOutcome.Handled => true, _ => false };
    if !del1_ok || !bytes_match(ed.committed_bytes(), "文AB测试") || ed.caret_byte() != 0 { return 5; }

    // 4. Move right 1 grapheme (past "文", byte 3) and Delete removes ASCII "A" -> "文B测试"
    ed.move_caret(1, false, provider^);
    if ed.caret_byte() != 3 { return 6; }
    let _ = ed.handle_key_event(del_key, gesture, hub~, provider^);
    if !bytes_match(ed.committed_bytes(), "文B测试") || ed.caret_byte() != 3 { return 7; }

    // 5. End key moves caret to end (byte 10); Delete at end is a safe no-op
    let end_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.End,
        physical_key: 35u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 400u64,
    };
    let _ = ed.handle_key_event(end_key, gesture, hub~, provider^);
    if ed.caret_byte() != 10 { return 8; }
    let _ = ed.handle_key_event(del_key, gesture, hub~, provider^);
    if !bytes_match(ed.committed_bytes(), "文B测试") { return 9; }

    // 6. Shift+Home selects entire text, then Delete clears it cleanly!
    let shift_home = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Home,
        physical_key: 36u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.new(true, false, false, false),
        timestamp_ns: 500u64,
    };
    let _ = ed.handle_key_event(shift_home, gesture, hub~, provider^);
    if ed.sel_anchor() != 10 || ed.caret_byte() != 0 { return 10; }
    let _ = ed.handle_key_event(del_key, gesture, hub~, provider^);
    if ed.committed_bytes().len() != 0 { return 11; }

    // Undo restores "文B测试"!
    if !ed.undo() || !bytes_match(ed.committed_bytes(), "文B测试") { return 12; }

    return 0;
}

// Test 13 (P0): Virtual list scroll keeps exact node_id & BindingId for surviving ItemKeys,
// preserves FocusManager focus on step 3 (item_id=4) so Space activates step 3 (NOT step 4!),
// reorders parent.children to desired_keys order + trailing child, and cancels revoked captures with ZERO ghost click!
pub fn test_virtual_list_scroll_preserves_focus_identity_and_cancels_revoked_captures() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let k0 = zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64); // step 0
    let k1 = zui_abi.ItemKey.new(1u64, 1u64, 2u64, 1u64); // step 1
    let k2 = zui_abi.ItemKey.new(1u64, 1u64, 3u64, 1u64); // step 2
    let k3 = zui_abi.ItemKey.new(1u64, 1u64, 4u64, 1u64); // step 3 (focused!)
    let k4 = zui_abi.ItemKey.new(1u64, 1u64, 5u64, 1u64); // step 4
    let k5 = zui_abi.ItemKey.new(1u64, 1u64, 6u64, 1u64); // step 5
    let k6 = zui_abi.ItemKey.new(1u64, 1u64, 7u64, 1u64); // step 6

    let r0 = u.list_item("w-240 h-28", k0, false, "步骤 #0", 1301u32);
    let r1 = u.list_item("w-240 h-28", k1, false, "步骤 #1", 1301u32);
    let r2 = u.list_item("w-240 h-28", k2, false, "步骤 #2", 1301u32);
    let r3 = u.list_item("w-240 h-28", k3, false, "步骤 #3", 1301u32);
    let r4 = u.list_item("w-240 h-28", k4, false, "步骤 #4", 1301u32);
    let empty_el = u.txt("w-240 h-24", "空列表");

    let list_kids: [zui_controls.El; 6] = [r0, r1, r2, r3, r4, empty_el];
    let list_col = u.col("p-4 gap-2", list_kids[0..6]^);

    var tree = u.finish_build(list_col) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };
    let _ = tree.set_node_hidden(empty_el.node_id, true);

    let env = zui_abi.LayoutEnv.desktop(300.0, 220.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    // Start a touch press capture on slot 0 (step 0) AND focus step 3 (item_id=4).
    let i_r0 = tree.find_index_by_node_id(r0.node_id);
    let i_r1 = tree.find_index_by_node_id(r1.node_id);
    let i_r3 = tree.find_index_by_node_id(r3.node_id);
    let b_r0_before = tree.nodes.as_slice()[i_r0].binding;
    let b_r1_before = tree.nodes.as_slice()[i_r1].binding;
    let b_r3_before = tree.nodes.as_slice()[i_r3].binding;

    let r0_rect = tree.nodes.as_slice()[i_r0].rect;
    let p_r0 = zui_abi.PointF.new(r0_rect.x + 12.0, r0_rect.y + 12.0);
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Down, p_r0, 1u64, 50u64, 100u64));

    // Explicitly focus step 3 (`item_id=4`)
    if !focus.focus_node(tree~, r3.node_id) { return 2; }
    if !focus.focused_item_key.eq(k3) { return 3; }

    // Scroll down 2 rows: visible keys become steps 2..6!
    let slot_ids: [u64; 5] = [r0.node_id, r1.node_id, r2.node_id, r3.node_id, r4.node_id];
    let trailing_ids: [u64; 1] = [empty_el.node_id];
    let desired: [zui_abi.ItemKey; 5] = [k2, k3, k4, k5, k6];

    let rec = tree.reconcile_virtual_list_slots(list_col.node_id, slot_ids[0..5]^, trailing_ids[0..1]^, desired[0..5]^);

    // 1. Exact reuse & rebind counts: steps 2,3,4 reused; steps 5,6 rebound into freed slots 0,1!
    if rec.reused_count != 3 || rec.rebound_count != 2 { return 4; }
    if rec.mounted_node_ids.len() != 5 { return 5; }

    // 2. Step 3 (desired[1]) MUST keep its EXACT SAME node_id AND exact same BindingId!
    let mounted_step3_nid = rec.mounted_node_ids.as_slice()[1];
    if mounted_step3_nid != r3.node_id { return 6; }
    let i_r3_after = tree.find_index_by_node_id(r3.node_id);
    if !tree.nodes.as_slice()[i_r3_after].binding.eq(b_r3_before) { return 7; }
    if !tree.nodes.as_slice()[i_r3_after].item_key.eq(k3) { return 8; }

    // Verify mounted_node_ids order: [r2, r3, r4, r0, r1]
    if rec.mounted_node_ids.as_slice()[0] != r2.node_id { return 9; }
    if rec.mounted_node_ids.as_slice()[2] != r4.node_id { return 10; }

    // Verify parent.children reordered in-place to [r2, r3, r4, r0, r1, empty_el]
    let p_idx = tree.find_index_by_node_id(list_col.node_id);
    if tree.nodes.as_slice()[p_idx].children.len() != 6 { return 11; }
    let ch0 = tree.nodes.as_slice()[p_idx].children.as_slice()[0];
    let ch1 = tree.nodes.as_slice()[p_idx].children.as_slice()[1];
    let ch5 = tree.nodes.as_slice()[p_idx].children.as_slice()[5];
    if tree.nodes.as_slice()[ch0].node_id != r2.node_id { return 12; }
    if tree.nodes.as_slice()[ch1].node_id != r3.node_id { return 13; }
    if tree.nodes.as_slice()[ch5].node_id != empty_el.node_id { return 14; }

    // 3. Revoked bindings MUST contain old bindings of slots 0 and 1 (steps 0 and 1)!
    if rec.revoked_bindings.len() != 2 { return 15; }
    var saw_b0 = false;
    var saw_b1 = false;
    var ri: i64 = 0;
    while ri < rec.revoked_bindings.len() {
        if rec.revoked_bindings.as_slice()[ri].eq(b_r0_before) { saw_b0 = true; }
        if rec.revoked_bindings.as_slice()[ri].eq(b_r1_before) { saw_b1 = true; }
        ri += 1;
    }
    if !saw_b0 || !saw_b1 { return 16; }

    // Cancel revoked captures -> releasing finger 7 produces ZERO ghost click!
    arena.cancel_revoked_bindings(tree~, rec.revoked_bindings.as_slice());
    let up_ghost = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.touch(7u64, zui_abi.PointerPhase.Up, p_r0, 1u64, 50u64, 150u64));
    if up_ghost.activated || router.dispatched_count() != 0 { return 17; }

    // 4. FocusManager.reconcile_after_rebuild MUST keep focus on step 3's node_id (NOT step 4)!
    focus.reconcile_after_rebuild(tree~);
    if focus.focused_node_id != r3.node_id { return 18; }
    if !focus.focused_binding.eq(b_r3_before) { return 19; }
    if !focus.focused_item_key.eq(k3) { return 20; }
    if !tree.nodes.as_slice()[i_r3_after].focused { return 21; }

    // 5. Dispatching KeyIntent.Space MUST activate step 3 (item_id=4), NOT step 4!
    let space_ev = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let act = router.dispatch_key_event(tree~, focus~, space_ev, false);
    if !zui_controls.action_status_is_ok(act.status) { return 22; }
    if act.node_id != r3.node_id || !act.item_key.eq(k3) || act.item_key.item_id != 4u64 { return 23; }

    return 0;
}

// Test 14 (P0): Scrolling focused item completely out of view clears focus (NEVER silently focuses unrelated item),
// and rebinding a non-keyed node also clears stale focus instead of silently adopting the new binding.
pub fn test_focus_cleared_when_item_scrolled_out_or_binding_rebound() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let k0 = zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64);
    let k1 = zui_abi.ItemKey.new(1u64, 1u64, 2u64, 1u64);
    let k2 = zui_abi.ItemKey.new(1u64, 1u64, 3u64, 1u64);
    let k3 = zui_abi.ItemKey.new(1u64, 1u64, 4u64, 1u64);
    let k4 = zui_abi.ItemKey.new(1u64, 1u64, 5u64, 1u64);

    let k10 = zui_abi.ItemKey.new(1u64, 1u64, 11u64, 1u64);
    let k11 = zui_abi.ItemKey.new(1u64, 1u64, 12u64, 1u64);
    let k12 = zui_abi.ItemKey.new(1u64, 1u64, 13u64, 1u64);
    let k13 = zui_abi.ItemKey.new(1u64, 1u64, 14u64, 1u64);
    let k14 = zui_abi.ItemKey.new(1u64, 1u64, 15u64, 1u64);

    let r0 = u.list_item("w-240 h-28", k0, false, "步骤 #0", 1401u32);
    let r1 = u.list_item("w-240 h-28", k1, false, "步骤 #1", 1401u32);
    let r2 = u.list_item("w-240 h-28", k2, false, "步骤 #2", 1401u32);
    let r3 = u.list_item("w-240 h-28", k3, false, "步骤 #3", 1401u32);
    let r4 = u.list_item("w-240 h-28", k4, false, "步骤 #4", 1401u32);
    let plain_btn = u.btn("w-120 h-32", "普通按钮", 1402u32);

    let list_kids: [zui_controls.El; 5] = [r0, r1, r2, r3, r4];
    let list_col = u.col("gap-2", list_kids[0..5]^);
    let root_el = u.col2("p-4 gap-4", plain_btn, list_col);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();

    // 1. Focus step 3 via focus_by_item_key
    if !focus.focus_by_item_key(tree~, k3) { return 2; }
    if focus.focused_node_id != r3.node_id || !focus.focused_item_key.eq(k3) { return 3; }

    // 2. Scroll far down to steps 10..14 (step 3 is completely scrolled out!)
    let slot_ids: [u64; 5] = [r0.node_id, r1.node_id, r2.node_id, r3.node_id, r4.node_id];
    let empty_trailing: [u64; 0] = [];
    let far_keys: [zui_abi.ItemKey; 5] = [k10, k11, k12, k13, k14];
    let rec = tree.reconcile_virtual_list_slots(list_col.node_id, slot_ids[0..5]^, empty_trailing[0..0]^, far_keys[0..5]^);
    if rec.reused_count != 0 || rec.rebound_count != 5 || rec.revoked_bindings.len() != 5 { return 4; }

    // Reconcile MUST clear focus — NEVER silently adopt step 13 (which now occupies r3's slot)!
    focus.reconcile_after_rebuild(tree~);
    if focus.focused_node_id != 0u64 { return 5; }
    if focus.focused_binding.is_valid() || focus.focused_item_key.is_valid() { return 6; }
    let i_r3 = tree.find_index_by_node_id(r3.node_id);
    if tree.nodes.as_slice()[i_r3].focused { return 7; }

    // 3. Focus a non-item-keyed node, rebind its binding_gen -> reconcile MUST clear focus instead of adopting new binding!
    if !focus.focus_node(tree~, plain_btn.node_id) { return 8; }
    if focus.focused_item_key.is_valid() { return 9; }
    let _ = tree.rebind_node(plain_btn.node_id);
    focus.reconcile_after_rebuild(tree~);
    if focus.focused_node_id != 0u64 || focus.focused_binding.is_valid() { return 10; }

    return 0;
}

// Test 15 (P1): Targeted partial paragraph relayout updates button text ("切换浅色" -> "切换深色")
// and TextInput caret in-place WITHOUT calling layout_controls, leaving all node rects untouched!
pub fn test_partial_paragraph_relayout_updates_glyphs_without_full_layout() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let theme_btn = u.btn("Sec w-108 h-32", "切换浅色", 1501u32);
    let auto_btn = u.btn("Sec", "短", 1502u32);
    let search_in = u.inp("Ctl w-200 h-32", "初始", "搜索", 1503u32);
    let root_el = u.col3("Panel p-8 gap-8", theme_btn, auto_btn, search_in);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, search_in.node_id) { return 2; }

    let env = zui_abi.LayoutEnv.desktop(320.0, 180.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    var cache = zui_text.GlyphRasterCache.new(1048576);

    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    let i_btn = tree.find_index_by_node_id(theme_btn.node_id);
    let i_auto = tree.find_index_by_node_id(auto_btn.node_id);
    let i_inp = tree.find_index_by_node_id(search_in.node_id);
    let rect_btn_before = tree.nodes.as_slice()[i_btn].rect;
    let rect_inp_before = tree.nodes.as_slice()[i_inp].rect;
    let caret_before = tree.nodes.as_slice()[i_inp].caret_rect;

    // Render baseline frame with "切换浅色"
    var dl_before = zui_2d.DrawList.new();
    zui_controls.paint_controls(tree^, styles^, theme^, fonts~, cache~, dl_before~);
    var surf_before = zui_2d.SoftwareSurface.new(320, 180, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    let bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(16u8, 18u8, 22u8));
    surf_before.clear(bg);
    surf_before.rasterize(dl_before^);
    let checksum_before = surf_before.checksum_u64();

    // Update ONLY theme_btn text in-place: "切换浅色" -> "切换深色", and call relayout_node_paragraph (NO layout_controls!)
    if !tree.set_node_text(theme_btn.node_id, "切换深色") { return 3; }
    let needs_parent = zui_controls.relayout_node_paragraph(tree~, theme_btn.node_id, env^, fonts~, provider^);
    if needs_parent { return 4; } // Fits cleanly in-place!

    // Node rects MUST remain completely untouched!
    let rect_btn_after = tree.nodes.as_slice()[i_btn].rect;
    if rect_btn_after.x != rect_btn_before.x || rect_btn_after.y != rect_btn_before.y
        || rect_btn_after.w != rect_btn_before.w || rect_btn_after.h != rect_btn_before.h
    {
        return 5;
    }

    // Verify paragraph in tree.paragraphs was updated to the new glyph layout ("切换深色" has codepoint U+6DF1 '深' != U+6D45 '浅')
    let pidx_btn = tree.find_paragraph_index(i_btn);
    if pidx_btn < 0 { return 6; }
    var saw_shen = false;
    var gi: i64 = 0;
    let gs = tree.paragraphs.as_slice()[pidx_btn].layout.glyphs.as_slice();
    while gi < gs.len() {
        if gs[gi].codepoint == 0x6DF1u32 { saw_shen = true; } // '深'
        if gs[gi].codepoint == 0x6D45u32 { return 7; } // '浅' must NOT remain!
        gi += 1;
    }
    if !saw_shen { return 8; }

    // Paint again WITHOUT layout_controls and verify rendered pixels actually changed!
    var dl_after = zui_2d.DrawList.new();
    zui_controls.paint_controls(tree^, styles^, theme^, fonts~, cache~, dl_after~);
    var surf_after = zui_2d.SoftwareSurface.new(320, 180, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    surf_after.clear(bg);
    surf_after.rasterize(dl_after^);
    let checksum_after = surf_after.checksum_u64();
    if checksum_after == checksum_before { return 9; }

    // Focused TextInput in-place text + selection update via relayout_node_paragraph updates caret_rect!
    let _ = tree.set_node_text(search_in.node_id, "初始输入更新");
    tree.set_node_selection(search_in.node_id, 18, 18);
    let inp_needs_parent = zui_controls.relayout_node_paragraph(tree~, search_in.node_id, env^, fonts~, provider^);
    if inp_needs_parent { return 10; }
    if !tree.nodes.as_slice()[i_inp].has_caret { return 11; }
    if tree.nodes.as_slice()[i_inp].caret_rect.x <= caret_before.x { return 12; }
    if tree.nodes.as_slice()[i_inp].rect.w != rect_inp_before.w { return 13; }

    // Auto-sized button overflowing its existing inner box MUST signal true (parent relayout needed)!
    let _ = tree.set_node_text(auto_btn.node_id, "这是一段明显超出原有自动宽度的超长按钮标题");
    let auto_needs_parent = zui_controls.relayout_node_paragraph(tree~, auto_btn.node_id, env^, fonts~, provider^);
    if !auto_needs_parent { return 14; }
    let _ = i_auto;

    return 0;
}

// Test 16 (P1): Independent live semantics sync (`sync_semantics_live`) updates SemanticsTree
// focused node & flags immediately after FocusManager.focus_node WITHOUT calling layout_controls!
pub fn test_independent_live_semantics_sync_without_layout() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let search_in = u.inp("Ctl w-200 h-32", "", "搜索事件", 1601u32);
    let action_btn = u.btn("Sec w-100 h-32", "切换浅色", 1602u32);
    let root_el = u.row2("p-8 gap-8", search_in, action_btn);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let env = zui_abi.LayoutEnv.desktop(360.0, 100.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    var focus = zui_controls.FocusManager.new();
    var a11y = zui_host.SemanticsTree.new(root);

    // Initial focus on action_btn -> sync_semantics
    if !focus.focus_node(tree~, action_btn.node_id) { return 2; }
    let sum0 = zui_controls.sync_semantics(tree^, a11y~);
    if sum0.focused_node_id != action_btn.node_id { return 3; }

    // Simulate Ctrl+F focus shift to search_in + in-place button text update, then call sync_semantics_live
    // WITHOUT calling layout_controls!
    if !focus.focus_node(tree~, search_in.node_id) { return 4; }
    let _ = tree.set_node_text(action_btn.node_id, "切换深色");
    let sum1 = zui_controls.sync_semantics_live(tree^, a11y~);

    if sum1.focused_node_id != search_in.node_id { return 5; }
    if sum1.next_rev <= sum0.next_rev { return 6; }

    // Verify SemanticsTree node flags & updated button label directly!
    var saw_search_focused = false;
    var saw_btn_unfocused_and_updated = false;
    var i: i64 = 0;
    while i < a11y.nodes.len() {
        let sn = a11y.nodes.as_slice()[i]^;
        if sn.node_id == search_in.node_id {
            if sn.flags.focused && sn.has_bounds {
                saw_search_focused = true;
            }
        } else if sn.node_id == action_btn.node_id {
            if !sn.flags.focused && bytes_match(string.as_bytes(sn.name^), "切换深色") {
                saw_btn_unfocused_and_updated = true;
            }
        }
        i += 1;
    }
    if !saw_search_focused || !saw_btn_unfocused_and_updated { return 7; }

    return 0;
}

// Test 17 (R5 P0 #2): Two visible ListItem rows sharing identical ItemKey (item_id=1) with occurrence=0 and occurrence=1
// mount onto distinct slots; Pointer click, Keyboard Space, and SemanticsAction on the 2nd row all return
// DispatchedAction.instance_key.occurrence == 1u32 (NEVER 0!), and SemanticsNode.instance_key.occurrence == 1u32!
pub fn test_duplicate_item_key_instances_pointer_space_and_semantics_action() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let shared_key = zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64);
    let inst0 = zui_abi.InstanceKey.new(1u32, 10u64, shared_key, 0u32);
    let inst1 = zui_abi.InstanceKey.new(1u32, 10u64, shared_key, 1u32);

    let r0 = u.list_item_instance("w-240 h-28", inst0, false, "重复事件 #1 (第一次)", 1701u32);
    let r1 = u.list_item_instance("w-240 h-28", inst1, false, "重复事件 #1 (第二次)", 1701u32);
    let list_col = u.col2("p-4 gap-4", r0, r1);

    var tree = u.finish_build(list_col) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    if r0.node_id == r1.node_id { return 2; }

    let env = zui_abi.LayoutEnv.desktop(320.0, 160.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    // Verify SemanticsNode carries exact instance_key for both occurrences via sync_semantics & sync_semantics_live
    var a11y = zui_host.SemanticsTree.new(root);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    let _ = zui_controls.sync_semantics_live(tree^, a11y~);

    var saw_occ0 = false;
    var saw_occ1 = false;
    var i: i64 = 0;
    while i < a11y.nodes.len() {
        let sn = a11y.nodes.as_slice()[i]^;
        if sn.node_id == r0.node_id {
            if !sn.instance_key.eq(inst0) || sn.instance_key.occurrence != 0u32 { return 3; }
            saw_occ0 = true;
        } else if sn.node_id == r1.node_id {
            if !sn.instance_key.eq(inst1) || sn.instance_key.occurrence != 1u32 { return 4; }
            saw_occ1 = true;
        }
        i += 1;
    }
    if !saw_occ0 || !saw_occ1 { return 5; }

    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    var arena = zui_controls.GestureArena.new();

    // 1. Pointer click on 2nd row (occurrence=1) -> DispatchedAction.instance_key.occurrence == 1u32
    let i_r1 = tree.find_index_by_node_id(r1.node_id);
    if i_r1 < 0 { return 6; }
    let r1_rect = tree.nodes.as_slice()[i_r1].rect;
    let p_r1 = zui_abi.PointF.new(r1_rect.x + r1_rect.w * 0.5, r1_rect.y + r1_rect.h * 0.5);

    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, p_r1, 1u64, 1u64, 100u64, 1u32));
    let up1 = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, p_r1, 1u64, 1u64, 150u64, 0u32));
    if !up1.activated || up1.action.node_id != r1.node_id { return 7; }
    if !up1.action.item_key.eq(shared_key) { return 8; }
    if !up1.action.instance_key.eq(inst1) || up1.action.instance_key.occurrence != 1u32 { return 9; }
    if focus.focused_node_id != r1.node_id || !focus.focused_instance_key.eq(inst1) { return 10; }

    // 2. Keyboard Space on focused 2nd row -> DispatchedAction.instance_key.occurrence == 1u32
    let space_ev = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 200u64,
    };
    let k_act = router.dispatch_key_event(tree~, focus~, space_ev, false);
    if !zui_controls.action_status_is_ok(k_act.status) || k_act.node_id != r1.node_id { return 11; }
    if !k_act.instance_key.eq(inst1) || k_act.instance_key.occurrence != 1u32 { return 12; }

    // 3. Accessibility SemanticsAction click on 2nd row -> DispatchedAction.instance_key.occurrence == 1u32
    let a11y_req = zui_host.SemanticsActionRequest {
        root: root,
        tree_gen: a11y.tree_gen,
        node_id: r1.node_id,
        binding: r1.binding,
        action_bit: zui_host.act_click(),
        item_key: shared_key,
    };
    let a_act = router.dispatch_semantics_action(tree~, focus~, a11y^, a11y_req);
    if !zui_controls.action_status_is_ok(a_act.status) || a_act.node_id != r1.node_id { return 13; }
    if !a_act.instance_key.eq(inst1) || a_act.instance_key.occurrence != 1u32 { return 14; }

    // 4. set_node_instance_key preserves binding when unchanged, and bumps binding_gen when occurrence changes!
    let b_before = tree.nodes.as_slice()[i_r1].binding;
    if tree.set_node_instance_key(r1.node_id, inst1) { return 15; }
    if !tree.nodes.as_slice()[i_r1].binding.eq(b_before) { return 16; }

    let inst2 = zui_abi.InstanceKey.new(1u32, 10u64, shared_key, 2u32);
    if !tree.set_node_instance_key(r1.node_id, inst2) { return 17; }
    let b_after = tree.nodes.as_slice()[i_r1].binding;
    if b_after.eq(b_before) || b_after.binding_gen <= b_before.binding_gen { return 18; }
    if !tree.nodes.as_slice()[i_r1].instance_key.eq(inst2) { return 19; }

    // Old binding rejected as stale!
    let stale_act = router.dispatch_control_activation(tree^, focus^, r1.node_id, b_before, zui_controls.ActionSource.Pointer);
    let was_stale = stale_act.status match { zui_controls.ActionStatus.RejectedStaleBinding => true, _ => false };
    if !was_stale { return 20; }

    return 0;
}

// Test 18 (R5 P0 #2 & #3): Reconciling virtual list instances after filtering out occurrence=0
// preserves occurrence=1's exact node_id, BindingId, and FocusManager focus (never colliding on shared ItemKey!).
pub fn test_reconcile_virtual_list_instances_preserves_second_occurrence_and_focus() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let shared_key = zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64);
    let other_key = zui_abi.ItemKey.new(1u64, 1u64, 2u64, 1u64);
    let inst0 = zui_abi.InstanceKey.new(1u32, 20u64, shared_key, 0u32);
    let inst1 = zui_abi.InstanceKey.new(1u32, 20u64, shared_key, 1u32);
    let inst_other = zui_abi.InstanceKey.new(1u32, 20u64, other_key, 0u32);

    let r0 = u.list_item_instance("w-240 h-28", inst0, false, "事件 #1 [occ=0]", 1801u32);
    let r1 = u.list_item_instance("w-240 h-28", inst1, false, "事件 #1 [occ=1]", 1801u32);
    let r2 = u.list_item_instance("w-240 h-28", inst_other, false, "事件 #2 [occ=0]", 1801u32);
    let list_col = u.col3("p-4 gap-2", r0, r1, r2);

    var tree = u.finish_build(list_col) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    let i_r0 = tree.find_index_by_node_id(r0.node_id);
    let i_r1 = tree.find_index_by_node_id(r1.node_id);
    let b_r0_before = tree.nodes.as_slice()[i_r0].binding;
    let b_r1_before = tree.nodes.as_slice()[i_r1].binding;

    // Focus occurrence=1 strictly by InstanceKey
    var focus = zui_controls.FocusManager.new();
    if !focus.focus_by_instance_key(tree~, inst1) { return 2; }
    if focus.focused_node_id != r1.node_id || !focus.focused_instance_key.eq(inst1) { return 3; }

    // Filter out occurrence=0 -> desired_instances becomes [inst1, inst_other]!
    let slot_ids: [u64; 3] = [r0.node_id, r1.node_id, r2.node_id];
    let empty_trailing: [u64; 0] = [];
    let desired_after_filter: [zui_abi.InstanceKey; 2] = [inst1, inst_other];

    let rec = tree.reconcile_virtual_list_instances(
        list_col.node_id,
        slot_ids[0..3]^,
        empty_trailing[0..0]^,
        desired_after_filter[0..2]^,
    );

    // inst1 and inst_other MUST both be reused in-place with ZERO rebind!
    if rec.reused_count != 2 || rec.rebound_count != 0 { return 4; }
    if rec.mounted_node_ids.len() != 2 { return 5; }
    if rec.mounted_node_ids.as_slice()[0] != r1.node_id { return 6; }
    if rec.mounted_node_ids.as_slice()[1] != r2.node_id { return 7; }

    // occurrence=1 MUST keep exact same node_id and exact same BindingId!
    if !tree.nodes.as_slice()[i_r1].binding.eq(b_r1_before) { return 8; }
    if !tree.nodes.as_slice()[i_r1].instance_key.eq(inst1) { return 9; }

    // Evicted occurrence=0 slot MUST have its old BindingId revoked, hidden=true, and keys cleared!
    if rec.revoked_bindings.len() != 1 || !rec.revoked_bindings.as_slice()[0].eq(b_r0_before) { return 10; }
    if !tree.nodes.as_slice()[i_r0].hidden { return 11; }
    if tree.nodes.as_slice()[i_r0].binding.eq(b_r0_before) { return 12; }
    if tree.nodes.as_slice()[i_r0].instance_key.is_valid() || tree.nodes.as_slice()[i_r0].item_key.is_valid() { return 13; }

    // Focus reconciliation MUST preserve focus on occurrence=1's exact node_id & BindingId!
    focus.reconcile_after_rebuild(tree~);
    if focus.focused_node_id != r1.node_id { return 14; }
    if !focus.focused_binding.eq(b_r1_before) { return 15; }
    if !focus.focused_instance_key.eq(inst1) { return 16; }
    if !tree.nodes.as_slice()[i_r1].focused || tree.nodes.as_slice()[i_r0].focused { return 17; }

    // Pressing Space activates occurrence=1!
    var router = zui_controls.ActionRouter.new();
    let space_ev = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 32u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 300u64,
    };
    let act = router.dispatch_key_event(tree~, focus~, space_ev, false);
    if !zui_controls.action_status_is_ok(act.status) || !act.instance_key.eq(inst1) || act.instance_key.occurrence != 1u32 {
        return 18;
    }

    // Now filter out occurrence=1 as well (leaving only inst_other) -> reconcile_after_rebuild MUST clear focus cleanly!
    let desired_only_other: [zui_abi.InstanceKey; 1] = [inst_other];
    let _ = tree.reconcile_virtual_list_instances(
        list_col.node_id,
        slot_ids[0..3]^,
        empty_trailing[0..0]^,
        desired_only_other[0..1]^,
    );
    focus.reconcile_after_rebuild(tree~);
    if focus.focused_node_id != 0u64 || focus.focused_instance_key.is_valid() || focus.focused_binding.is_valid() {
        return 19;
    }

    return 0;
}

// Test 19 (R5 P0 #3): restore_focus_checked for a dynamic row filtered out while its old node_id was rebound
// to a DIFFERENT row (#11) NEVER restores focus to #11 — instead lands on fallback_selected_instance (#1)!
// Also verifies first-visible-ListItem fallback, empty-list static fallback, and static binding check.
pub fn test_restore_focus_checked_dynamic_rebound_slot_and_static_binding() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let k1 = zui_abi.ItemKey.new(1u64, 1u64, 1u64, 1u64);
    let k5 = zui_abi.ItemKey.new(1u64, 1u64, 5u64, 1u64);
    let k6 = zui_abi.ItemKey.new(1u64, 1u64, 6u64, 1u64);
    let k11 = zui_abi.ItemKey.new(1u64, 1u64, 11u64, 1u64);
    let k99 = zui_abi.ItemKey.new(1u64, 1u64, 99u64, 1u64);

    let inst1 = zui_abi.InstanceKey.new(1u32, 30u64, k1, 0u32);
    let inst5 = zui_abi.InstanceKey.new(1u32, 30u64, k5, 0u32);
    let inst6 = zui_abi.InstanceKey.new(1u32, 30u64, k6, 0u32);
    let inst11 = zui_abi.InstanceKey.new(1u32, 30u64, k11, 0u32);
    let inst99 = zui_abi.InstanceKey.new(1u32, 30u64, k99, 0u32);

    let search_in = u.inp("Ctl w-200 h-32", "", "搜索", 1901u32);
    let static_btn = u.btn("Sec w-100 h-32", "操作", 1902u32);
    let r0 = u.list_item_instance("w-240 h-28", inst1, true, "事件 #1", 1903u32);
    let r1 = u.list_item_instance("w-240 h-28", inst5, false, "事件 #5", 1903u32);
    let r2 = u.list_item_instance("w-240 h-28", inst6, false, "事件 #6", 1903u32);
    let list_col = u.col3("gap-2", r0, r1, r2);
    let root_el = u.col3("p-4 gap-4", search_in, static_btn, list_col);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();

    // Focus dynamic row #5 (r1), capture its old node_id and binding before filtering
    if !focus.focus_by_instance_key(tree~, inst5) { return 2; }
    let old_r1_nid = focus.focused_node_id;
    let old_r1_binding = focus.focused_binding;
    if old_r1_nid != r1.node_id { return 3; }

    // Filter out #5 and introduce #11 -> slot r1 (old_r1_nid!) gets rebound to #11!
    let slot_ids: [u64; 3] = [r0.node_id, r1.node_id, r2.node_id];
    let empty_trailing: [u64; 0] = [];
    let desired1: [zui_abi.InstanceKey; 3] = [inst1, inst11, inst6];
    let rec1 = tree.reconcile_virtual_list_instances(
        list_col.node_id,
        slot_ids[0..3]^,
        empty_trailing[0..0]^,
        desired1[0..3]^,
    );
    if rec1.reused_count != 2 || rec1.rebound_count != 1 { return 4; }
    let i_r1 = tree.find_index_by_node_id(old_r1_nid);
    if !tree.nodes.as_slice()[i_r1].instance_key.eq(inst11) { return 5; }

    // Simulate focus temporarily moving to search_in, then restoring back to the dynamic row (#5):
    let _ = focus.focus_node(tree~, search_in.node_id);
    let restored1 = focus.restore_focus_checked(
        tree~,
        true,
        inst5,
        inst1,
        old_r1_nid,
        old_r1_binding,
        search_in.node_id,
    );
    if !restored1 { return 6; }
    // MUST NOT focus old_r1_nid (#11) — MUST land on fallback_selected_instance (#1 -> r0)!
    if focus.focused_node_id == old_r1_nid || focus.focused_instance_key.eq(inst11) { return 7; }
    if focus.focused_node_id != r0.node_id || !focus.focused_instance_key.eq(inst1) { return 8; }

    // Fallback step 3: if both target (inst5) and fallback_selected (inst99) are absent, lands on first visible ListItem (inst1)
    let _ = focus.focus_node(tree~, search_in.node_id);
    let restored2 = focus.restore_focus_checked(
        tree~,
        true,
        inst5,
        inst99,
        old_r1_nid,
        old_r1_binding,
        search_in.node_id,
    );
    if !restored2 || focus.focused_node_id != r0.node_id || !focus.focused_instance_key.eq(inst1) { return 9; }

    // Fallback step 4: when list becomes completely empty, lands on fallback_static_node_id (search_in)
    let empty_desired: [zui_abi.InstanceKey; 0] = [];
    let _ = tree.reconcile_virtual_list_instances(
        list_col.node_id,
        slot_ids[0..3]^,
        empty_trailing[0..0]^,
        empty_desired[0..0]^,
    );
    focus.clear_focus(tree~);
    let restored3 = focus.restore_focus_checked(
        tree~,
        true,
        inst5,
        inst1,
        old_r1_nid,
        old_r1_binding,
        search_in.node_id,
    );
    if !restored3 || focus.focused_node_id != search_in.node_id { return 10; }

    // Static restore (`is_dynamic == false`): matching BindingId restores static_btn; stale BindingId falls back to search_in!
    let i_sbtn = tree.find_index_by_node_id(static_btn.node_id);
    let b_sbtn_live = tree.nodes.as_slice()[i_sbtn].binding;
    focus.clear_focus(tree~);
    let restored_static_ok = focus.restore_focus_checked(
        tree~,
        false,
        zui_abi.InstanceKey.invalid(),
        zui_abi.InstanceKey.invalid(),
        static_btn.node_id,
        b_sbtn_live,
        search_in.node_id,
    );
    if !restored_static_ok || focus.focused_node_id != static_btn.node_id { return 11; }

    // Rebind static_btn -> old binding MUST be rejected and fall back to search_in!
    let _ = tree.rebind_node(static_btn.node_id);
    focus.clear_focus(tree~);
    let restored_static_stale = focus.restore_focus_checked(
        tree~,
        false,
        zui_abi.InstanceKey.invalid(),
        zui_abi.InstanceKey.invalid(),
        static_btn.node_id,
        b_sbtn_live,
        search_in.node_id,
    );
    if !restored_static_stale || focus.focused_node_id != search_in.node_id { return 12; }

    return 0;
}

fn check_node_paragraph_fits_box(tree: zui_controls.ControlTree^, node_id: u64, extra_left: f64) -> bool {
    let idx = tree.find_index_by_node_id(node_id);
    if idx < 0 { return false; }
    let pidx = tree.find_paragraph_index(idx);
    if pidx < 0 { return false; }
    let nd = tree.nodes.as_slice()[idx]^;
    let rs = nd.resolved_style;
    let inner_w = nd.rect.w - rs.padding.horizontal() - rs.border_width * 2.0 - extra_left;
    let para_w = tree.paragraphs.as_slice()[pidx].layout.metrics.width;
    return para_w > 0.0 && para_w <= inner_w + 0.5;
}

// Test 20 (R6-B): `sync_node_label_and_relayout` updates button label "复制位置" -> "复制" -> "复制位置"
// in-place while preserving exact `node_id`, `slot`, `BindingId`, `focused`, and `selected`,
// returning `false` on redundant identical updates and updating shaped glyphs without full `layout_controls`!
pub fn test_sync_node_label_and_relayout_preserves_identity_and_noop() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let copy_btn = u.btn("Sec px-6 py-4 fs-12 lh-16 w-84 h-32", "复制位置", 2001u32);
    let sibling_btn = u.btn("Sec px-6 py-4 fs-12 lh-16 w-64 h-32", "筛选", 2002u32);
    let root_el = u.row2("p-8 gap-6", copy_btn, sibling_btn);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, copy_btn.node_id) { return 2; }
    let _ = tree.set_node_selected(copy_btn.node_id, true);

    let env = zui_abi.LayoutEnv.desktop(320.0, 80.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    zui_controls.layout_controls(tree~, env^, styles~, theme^, fonts~, provider^);

    let idx = tree.find_index_by_node_id(copy_btn.node_id);
    if idx < 0 { return 3; }
    let orig_node_id = tree.nodes.as_slice()[idx].node_id;
    let orig_slot = tree.nodes.as_slice()[idx].slot;
    let orig_binding = tree.nodes.as_slice()[idx].binding;
    let orig_rect = tree.nodes.as_slice()[idx].rect;

    // 1. "复制位置" -> "复制": returns true, preserves identity/focus/selected/rect, updates paragraph glyphs!
    let changed1 = tree.sync_node_label_and_relayout(copy_btn.node_id, "复制", false, env^, fonts~, provider^);
    if !changed1 { return 4; }
    if tree.nodes.as_slice()[idx].node_id != orig_node_id { return 5; }
    if tree.nodes.as_slice()[idx].slot != orig_slot { return 6; }
    if !tree.nodes.as_slice()[idx].binding.eq(orig_binding) { return 7; }
    if !tree.nodes.as_slice()[idx].focused || !tree.nodes.as_slice()[idx].selected { return 8; }
    if !bytes_match(tree.nodes.as_slice()[idx].text.as_slice(), "复制") { return 9; }
    if tree.nodes.as_slice()[idx].rect.w != orig_rect.w { return 10; }

    let pidx1 = tree.find_paragraph_index(idx);
    if pidx1 < 0 { return 11; }
    let gs1 = tree.paragraphs.as_slice()[pidx1].layout.glyphs.as_slice();
    var saw_fu = false;
    var saw_zhi = false;
    var gi: i64 = 0;
    while gi < gs1.len() {
        if gs1[gi].codepoint == 0x590Du32 { saw_fu = true; }  // '复'
        if gs1[gi].codepoint == 0x5236u32 { saw_zhi = true; } // '制'
        if gs1[gi].codepoint == 0x4F4Du32 { return 12; }      // '位' must be gone!
        gi += 1;
    }
    if !saw_fu || !saw_zhi { return 13; }

    // 2. Redundant identical update ("复制" -> "复制", force_relayout=false) MUST return false (no-op)!
    if tree.sync_node_label_and_relayout(copy_btn.node_id, "复制", false, env^, fonts~, provider^) {
        return 14;
    }
    if tree.update_node_text_in_place(copy_btn.node_id, "复制") {
        return 15;
    }
    if !tree.nodes.as_slice()[idx].binding.eq(orig_binding) { return 16; }

    // 3. "复制" -> "复制位置": returns true, restores full 4-glyph label while keeping exact node_id & BindingId!
    let changed2 = tree.sync_node_label_and_relayout(copy_btn.node_id, "复制位置", false, env^, fonts~, provider^);
    if !changed2 { return 17; }
    if tree.nodes.as_slice()[idx].node_id != orig_node_id || !tree.nodes.as_slice()[idx].binding.eq(orig_binding) {
        return 18;
    }
    if !bytes_match(tree.nodes.as_slice()[idx].text.as_slice(), "复制位置") { return 19; }
    let pidx2 = tree.find_paragraph_index(idx);
    if pidx2 < 0 { return 20; }
    let gs2 = tree.paragraphs.as_slice()[pidx2].layout.glyphs.as_slice();
    var saw_wei = false;
    gi = 0;
    while gi < gs2.len() {
        if gs2[gi].codepoint == 0x4F4Du32 { saw_wei = true; } // '位' restored!
        gi += 1;
    }
    if !saw_wei { return 21; }

    // 4. Redundant identical update with `force_relayout=true` re-shapes in-place and returns true;
    //    missing `node_id` always returns false even with `force_relayout=true`.
    if !tree.sync_node_label_and_relayout(copy_btn.node_id, "复制位置", true, env^, fonts~, provider^) {
        return 22;
    }
    if tree.sync_node_label_and_relayout(999999u64, "复制", true, env^, fonts~, provider^) {
        return 23;
    }
    if !tree.nodes.as_slice()[idx].binding.eq(orig_binding) || !tree.nodes.as_slice()[idx].focused {
        return 24;
    }

    return 0;
}

// Test 21 (R6-B): Resizing a persistent toolbar + filter bar from 960x600 (Regular) -> 640x400 (Compact) -> 960x600
// using `zui_style.compute_toolbar_metrics` and `sync_node_style_and_text_in_place` preserves EVERY node_id,
// BindingId, and focus with ZERO horizontal clipping on every button, badge, and checkbox!
pub fn test_compact_640x400_resize_updates_controls_in_place_without_clipping() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    let m960 = zui_style.compute_toolbar_metrics(960.0);
    let m640 = zui_style.compute_toolbar_metrics(640.0);

    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let t_search = zui_style.format_sized_tokens("Ctl fs-13 lh-18", m960.search_w, m960.toolbar_h);
    let t_filter = zui_style.format_sized_tokens(m960.button_style_prefix(false), m960.btn_filter_w, m960.toolbar_h);
    let t_locate = zui_style.format_sized_tokens(m960.button_style_prefix(true), m960.btn_locate_w, m960.toolbar_h);
    let t_swap = zui_style.format_sized_tokens(m960.button_style_prefix(false), m960.btn_swap_w, m960.toolbar_h);
    let t_copy = zui_style.format_sized_tokens(m960.button_style_prefix(false), m960.btn_copy_w, m960.toolbar_h);
    let t_theme = zui_style.format_sized_tokens(m960.button_style_prefix(false), m960.btn_theme_w, m960.toolbar_h);
    let t_popup = zui_style.format_sized_tokens(m960.button_style_prefix(false), m960.btn_popup_w, m960.toolbar_h);
    let t_badge = zui_style.format_sized_tokens("fs-13 lh-18", m960.badge_avail_width(960.0), m960.toolbar_h - 4.0);

    let search_el = u.inp(t_search.as_slice(), "", "搜索", 2101u32);
    let filter_el = u.btn(t_filter.as_slice(), "筛选", 2102u32);
    let locate_el = u.btn(t_locate.as_slice(), "定位首差", 2103u32);
    let swap_el = u.btn(t_swap.as_slice(), "切换B", 2104u32);
    let copy_el = u.btn(t_copy.as_slice(), "复制位置", 2105u32);
    let theme_el = u.btn(t_theme.as_slice(), "切换浅色", 2106u32);
    let popup_el = u.btn(t_popup.as_slice(), "详情弹窗", 2107u32);
    let badge_el = u.txt(t_badge.as_slice(), "共 520/520 条");
    let tb_items: [zui_controls.El; 8] = [search_el, filter_el, locate_el, swap_el, copy_el, theme_el, popup_el, badge_el];
    let toolbar_el = u.row(m960.toolbar_row_tokens(), tb_items[0..8]^);

    let t_diff = zui_style.format_sized_tokens(m960.checkbox_style_prefix(), m960.checkbox_diff_w, 24.0);
    let t_fail = zui_style.format_sized_tokens(m960.checkbox_style_prefix(), m960.checkbox_fail_w, 24.0);
    let t_hint = zui_style.format_sized_tokens("tx-mut fs-13 lh-18", m960.filter_hint_avail_width(960.0), 22.0);
    let diff_el = u.check(t_diff.as_slice(), "仅看差异", false, 2108u32);
    let fail_el = u.check(t_fail.as_slice(), "仅看失败", false, 2109u32);
    let hint_el = u.txt(t_hint.as_slice(), "比对: 键/类/级/哈希/标题/目标/详情");
    let filter_bar_el = u.row3(m960.filter_bar_row_tokens(), diff_el, fail_el, hint_el);

    let root_el = u.col2("p-6 gap-4", toolbar_el, filter_bar_el);
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var focus = zui_controls.FocusManager.new();
    if !focus.focus_node(tree~, copy_el.node_id) { return 2; }

    let i_copy = tree.find_index_by_node_id(copy_el.node_id);
    let i_diff = tree.find_index_by_node_id(diff_el.node_id);
    let i_fail = tree.find_index_by_node_id(fail_el.node_id);
    let i_badge = tree.find_index_by_node_id(badge_el.node_id);
    let b_copy = tree.nodes.as_slice()[i_copy].binding;
    let b_diff = tree.nodes.as_slice()[i_diff].binding;
    let b_fail = tree.nodes.as_slice()[i_fail].binding;

    var styles = zui_style.StyleRegistry.new();
    let theme = zui_style.Theme.dark();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();

    // 1. Layout at 960x600 (Regular) -> all regular labels fit with zero clipping
    let env960 = zui_abi.LayoutEnv.desktop(960.0, 600.0, 1.0, 1u64);
    zui_controls.layout_controls(tree~, env960^, styles~, theme^, fonts~, provider^);
    if tree.nodes.as_slice()[i_badge].rect.right() > 960.0 { return 3; }
    if !check_node_paragraph_fits_box(tree^, filter_el.node_id, 0.0) { return 4; }
    if !check_node_paragraph_fits_box(tree^, locate_el.node_id, 0.0) { return 5; }
    if !check_node_paragraph_fits_box(tree^, swap_el.node_id, 0.0) { return 6; }
    if !check_node_paragraph_fits_box(tree^, copy_el.node_id, 0.0) { return 7; }
    if !check_node_paragraph_fits_box(tree^, theme_el.node_id, 0.0) { return 8; }
    if !check_node_paragraph_fits_box(tree^, popup_el.node_id, 0.0) { return 9; }
    if !check_node_paragraph_fits_box(tree^, badge_el.node_id, 0.0) { return 10; }
    if !check_node_paragraph_fits_box(tree^, diff_el.node_id, 24.0) { return 11; }
    if !check_node_paragraph_fits_box(tree^, fail_el.node_id, 24.0) { return 12; }

    // 2. Resize in-place to 640x400 (Compact) WITHOUT rebuilding ControlTree!
    let c_search = zui_style.format_sized_tokens("Ctl fs-12 lh-16", m640.search_w, m640.toolbar_h);
    let c_filter = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_filter_w, m640.toolbar_h);
    let c_locate = zui_style.format_sized_tokens(m640.button_style_prefix(true), m640.btn_locate_w, m640.toolbar_h);
    let c_swap = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_swap_w, m640.toolbar_h);
    let c_copy = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_copy_w, m640.toolbar_h);
    let c_theme = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_theme_w, m640.toolbar_h);
    let c_popup = zui_style.format_sized_tokens(m640.button_style_prefix(false), m640.btn_popup_w, m640.toolbar_h);
    let c_badge = zui_style.format_sized_tokens("fs-12 lh-16", m640.badge_avail_width(640.0), m640.toolbar_h - 4.0);
    let c_diff = zui_style.format_sized_tokens(m640.checkbox_style_prefix(), m640.checkbox_diff_w, 24.0);
    let c_fail = zui_style.format_sized_tokens(m640.checkbox_style_prefix(), m640.checkbox_fail_w, 24.0);
    let c_hint = zui_style.format_sized_tokens("tx-mut fs-12 lh-16", m640.filter_hint_avail_width(640.0), 22.0);

    let _ = tree.set_node_style_tokens(toolbar_el.node_id, m640.toolbar_row_tokens());
    let _ = tree.set_node_style_tokens(filter_bar_el.node_id, m640.filter_bar_row_tokens());
    let _ = tree.set_node_style_tokens(search_el.node_id, c_search.as_slice());
    let _ = tree.sync_node_style_and_text_in_place(filter_el.node_id, c_filter.as_slice(), "筛选");
    let _ = tree.sync_node_style_and_text_in_place(locate_el.node_id, c_locate.as_slice(), "首差");
    let _ = tree.sync_node_style_and_text_in_place(swap_el.node_id, c_swap.as_slice(), "切B");
    if !tree.sync_node_style_and_text_in_place(copy_el.node_id, c_copy.as_slice(), "复制") { return 13; }
    // Redundant compact update MUST return false!
    if tree.sync_node_style_and_text_in_place(copy_el.node_id, c_copy.as_slice(), "复制") { return 14; }
    let _ = tree.sync_node_style_and_text_in_place(theme_el.node_id, c_theme.as_slice(), "浅色");
    let _ = tree.sync_node_style_and_text_in_place(popup_el.node_id, c_popup.as_slice(), "弹窗");
    let _ = tree.set_node_style_tokens(badge_el.node_id, c_badge.as_slice());
    let _ = tree.sync_node_style_and_text_in_place(diff_el.node_id, c_diff.as_slice(), "仅差异");
    let _ = tree.sync_node_style_and_text_in_place(fail_el.node_id, c_fail.as_slice(), "仅失败");
    let _ = tree.set_node_style_tokens(hint_el.node_id, c_hint.as_slice());

    let env640 = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 2u64);
    zui_controls.layout_controls(tree~, env640^, styles~, theme^, fonts~, provider^);
    focus.reconcile_after_rebuild(tree~);

    // Every mounted identity & focus MUST stay intact!
    if !tree.nodes.as_slice()[i_copy].binding.eq(b_copy) || focus.focused_node_id != copy_el.node_id { return 15; }
    if !tree.nodes.as_slice()[i_diff].binding.eq(b_diff) || !tree.nodes.as_slice()[i_fail].binding.eq(b_fail) { return 16; }

    // Entire toolbar fits strictly within 640.0px AND every compact control fits its shaped glyphs cleanly!
    if tree.nodes.as_slice()[i_badge].rect.right() > 640.0 { return 17; }
    if !check_node_paragraph_fits_box(tree^, filter_el.node_id, 0.0) { return 18; }
    if !check_node_paragraph_fits_box(tree^, locate_el.node_id, 0.0) { return 19; }
    if !check_node_paragraph_fits_box(tree^, swap_el.node_id, 0.0) { return 20; }
    if !check_node_paragraph_fits_box(tree^, copy_el.node_id, 0.0) { return 21; }
    if !check_node_paragraph_fits_box(tree^, theme_el.node_id, 0.0) { return 22; }
    if !check_node_paragraph_fits_box(tree^, popup_el.node_id, 0.0) { return 23; }
    if !check_node_paragraph_fits_box(tree^, badge_el.node_id, 0.0) { return 24; }
    if !check_node_paragraph_fits_box(tree^, diff_el.node_id, 24.0) { return 25; }
    if !check_node_paragraph_fits_box(tree^, fail_el.node_id, 24.0) { return 26; }

    // 3. Resize back to 960x600 (Regular) in-place -> full labels & identity preserved!
    let _ = tree.sync_node_style_and_text_in_place(copy_el.node_id, t_copy.as_slice(), "复制位置");
    let _ = tree.sync_node_style_and_text_in_place(diff_el.node_id, t_diff.as_slice(), "仅看差异");
    let _ = tree.sync_node_style_and_text_in_place(fail_el.node_id, t_fail.as_slice(), "仅看失败");
    let env960_2 = zui_abi.LayoutEnv.desktop(960.0, 600.0, 1.0, 3u64);
    zui_controls.layout_controls(tree~, env960_2^, styles~, theme^, fonts~, provider^);
    focus.reconcile_after_rebuild(tree~);

    if !tree.nodes.as_slice()[i_copy].binding.eq(b_copy) || focus.focused_node_id != copy_el.node_id { return 27; }
    if !check_node_paragraph_fits_box(tree^, copy_el.node_id, 0.0) { return 28; }
    if !check_node_paragraph_fits_box(tree^, diff_el.node_id, 24.0) { return 29; }
    if !check_node_paragraph_fits_box(tree^, fail_el.node_id, 24.0) { return 30; }

    return 0;
}

// Test 22 (R8-W2): Selected ListItem rows, primary/selected buttons, and tabs resolve WCAG AA (>= 4.5:1)
// foreground/background contrast in BOTH Light and Dark themes (and >= 7.0:1 in HighContrast themes),
// fixing the Light-theme `#11161E` on `#005BB4` (2.73:1) regression while respecting explicit `tx-*` overrides.
pub fn test_selected_list_item_and_controls_wcag_aa_contrast_light_and_dark() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);

    let key0 = zui_abi.ItemKey.new(1u64, 1u64, 100u64, 1u64);
    let key1 = zui_abi.ItemKey.new(1u64, 1u64, 101u64, 1u64);
    let key2 = zui_abi.ItemKey.new(1u64, 1u64, 102u64, 1u64);
    let key3 = zui_abi.ItemKey.new(1u64, 1u64, 103u64, 1u64);

    let sel_row = u.list_item("Event py-2 w-240 h-28", key0, true, "帧 #42 首个差异", 2201u32);
    let idle_row = u.list_item("Event py-2 w-240 h-28", key1, false, "帧 #43 正常事件", 2202u32);
    let custom_tx_row = u.list_item("Event tx-warn py-2 w-240 h-28", key2, true, "自定义前景色行", 2203u32);
    let bg_main_row = u.list_item("bg-main py-2 w-240 h-28", key3, true, "显式主色背景行", 2204u32);

    let cta_btn = u.btn("Act w-96 h-32", "定位首差", 2205u32);
    let sec_btn = u.btn("Sec w-96 h-32", "复制位置", 2206u32);
    let plain_sel_btn = u.btn("w-96 h-32", "选中按钮", 2207u32);
    let tab_act = u.tab_btn("w-96 h-28", "概览页签", true, 2208u32);
    let tab_idle = u.tab_btn("w-96 h-28", "差异页签", false, 2209u32);

    let rows_col = u.col4("Panel p-6 gap-4", sel_row, idle_row, custom_tx_row, bg_main_row);
    let btns_row = u.row4("gap-6", cta_btn, sec_btn, plain_sel_btn, tab_act);
    let root_el = u.col3("p-8 gap-8", rows_col, btns_row, tab_idle);

    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };
    let _ = tree.set_node_selected(plain_sel_btn.node_id, true);

    let i_sel = tree.find_index_by_node_id(sel_row.node_id);
    let i_idle = tree.find_index_by_node_id(idle_row.node_id);
    let i_custom = tree.find_index_by_node_id(custom_tx_row.node_id);
    let i_bgmain = tree.find_index_by_node_id(bg_main_row.node_id);
    let i_cta = tree.find_index_by_node_id(cta_btn.node_id);
    let i_sec = tree.find_index_by_node_id(sec_btn.node_id);
    let i_psel = tree.find_index_by_node_id(plain_sel_btn.node_id);
    let i_tact = tree.find_index_by_node_id(tab_act.node_id);
    let i_tidle = tree.find_index_by_node_id(tab_idle.node_id);
    if i_sel < 0 || i_idle < 0 || i_custom < 0 || i_bgmain < 0 || i_cta < 0 || i_sec < 0 || i_psel < 0 || i_tact < 0 || i_tidle < 0 {
        return 2;
    }

    let env = zui_abi.LayoutEnv.desktop(600.0, 320.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();

    // 1. Light theme resolution via `layout_controls`:
    let light = zui_style.Theme.light();
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, provider^);

    let rs_sel_l = tree.nodes.as_slice()[i_sel].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_sel_l.bg_color, light.selected_bg_color(), 0.001) { return 3; }
    if !zui_style.linear_rgba_approx_eq(rs_sel_l.text_color, light.selected_fg_color(), 0.001) { return 4; }
    if zui_abi.contrast_ratio(rs_sel_l.text_color, rs_sel_l.bg_color) < 6.0 { return 5; }

    // Unselected row keeps standard `ink` foreground (and transparent bg on panel surface).
    let rs_idle_l = tree.nodes.as_slice()[i_idle].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_idle_l.text_color, light.ink.default_shade(), 0.001) { return 6; }

    // Explicit `tx-warn` on selected row is preserved rather than clobbered.
    let rs_custom_l = tree.nodes.as_slice()[i_custom].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_custom_l.bg_color, light.selected_bg_color(), 0.001) { return 7; }
    if !zui_style.linear_rgba_approx_eq(rs_custom_l.text_color, light.warn.default_shade(), 0.001) { return 8; }

    // Explicit `bg-main` without `tx-*` automatically gets contrasting foreground >= 4.5:1.
    let rs_bgmain_l = tree.nodes.as_slice()[i_bgmain].resolved_style;
    if zui_abi.contrast_ratio(rs_bgmain_l.text_color, rs_bgmain_l.bg_color) < 4.5 { return 9; }

    // Primary CTA, Secondary button, selected fallback button, and active/inactive tabs all pass >= 4.5:1 in Light theme.
    let rs_cta_l = tree.nodes.as_slice()[i_cta].resolved_style;
    let rs_sec_l = tree.nodes.as_slice()[i_sec].resolved_style;
    let rs_psel_l = tree.nodes.as_slice()[i_psel].resolved_style;
    let rs_tact_l = tree.nodes.as_slice()[i_tact].resolved_style;
    let rs_tidle_l = tree.nodes.as_slice()[i_tidle].resolved_style;
    if zui_abi.contrast_ratio(rs_cta_l.text_color, rs_cta_l.bg_color) < 4.5 { return 10; }
    if zui_abi.contrast_ratio(rs_sec_l.text_color, rs_sec_l.bg_color) < 4.5 { return 11; }
    if zui_abi.contrast_ratio(rs_psel_l.text_color, rs_psel_l.bg_color) < 6.0 { return 12; }
    if zui_abi.contrast_ratio(rs_tact_l.text_color, rs_tact_l.bg_color) < 4.5 { return 13; }
    if zui_abi.contrast_ratio(rs_tidle_l.text_color, rs_tidle_l.bg_color) < 4.5 { return 14; }

    // 2. Dark theme resolution via in-place `update_styles_for_paint`:
    let dark = zui_style.Theme.dark();
    zui_controls.update_styles_for_paint(tree~, env^, styles~, dark^);

    let rs_sel_d = tree.nodes.as_slice()[i_sel].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_sel_d.bg_color, dark.selected_bg_color(), 0.001) { return 15; }
    if !zui_style.linear_rgba_approx_eq(rs_sel_d.text_color, dark.selected_fg_color(), 0.001) { return 16; }
    if zui_abi.contrast_ratio(rs_sel_d.text_color, rs_sel_d.bg_color) < 6.0 { return 17; }

    let rs_custom_d = tree.nodes.as_slice()[i_custom].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_custom_d.text_color, dark.warn.default_shade(), 0.001) { return 18; }

    let rs_bgmain_d = tree.nodes.as_slice()[i_bgmain].resolved_style;
    if zui_abi.contrast_ratio(rs_bgmain_d.text_color, rs_bgmain_d.bg_color) < 4.5 { return 19; }

    let rs_cta_d = tree.nodes.as_slice()[i_cta].resolved_style;
    let rs_sec_d = tree.nodes.as_slice()[i_sec].resolved_style;
    let rs_psel_d = tree.nodes.as_slice()[i_psel].resolved_style;
    let rs_tact_d = tree.nodes.as_slice()[i_tact].resolved_style;
    let rs_tidle_d = tree.nodes.as_slice()[i_tidle].resolved_style;
    if zui_abi.contrast_ratio(rs_cta_d.text_color, rs_cta_d.bg_color) < 4.5 { return 20; }
    if zui_abi.contrast_ratio(rs_sec_d.text_color, rs_sec_d.bg_color) < 4.5 { return 21; }
    if zui_abi.contrast_ratio(rs_psel_d.text_color, rs_psel_d.bg_color) < 6.0 { return 22; }
    if zui_abi.contrast_ratio(rs_tact_d.text_color, rs_tact_d.bg_color) < 4.5 { return 23; }
    if zui_abi.contrast_ratio(rs_tidle_d.text_color, rs_tidle_d.bg_color) < 4.5 { return 24; }

    // 3. Forced HighContrast Dark & Light themes achieve >= 7.0:1 on selected rows and CTA buttons.
    var env_hc = env;
    env_hc.high_contrast = zui_abi.HighContrast.Forced;
    let hc_dark = zui_style.Theme.high_contrast_dark();
    zui_controls.update_styles_for_paint(tree~, env_hc^, styles~, hc_dark^);
    let rs_sel_hcd = tree.nodes.as_slice()[i_sel].resolved_style;
    let rs_cta_hcd = tree.nodes.as_slice()[i_cta].resolved_style;
    if zui_abi.contrast_ratio(rs_sel_hcd.text_color, rs_sel_hcd.bg_color) < 7.0 { return 25; }
    if zui_abi.contrast_ratio(rs_cta_hcd.text_color, rs_cta_hcd.bg_color) < 7.0 { return 26; }

    let hc_light = zui_style.Theme.high_contrast_light();
    zui_controls.update_styles_for_paint(tree~, env_hc^, styles~, hc_light^);
    let rs_sel_hcl = tree.nodes.as_slice()[i_sel].resolved_style;
    let rs_cta_hcl = tree.nodes.as_slice()[i_cta].resolved_style;
    if zui_abi.contrast_ratio(rs_sel_hcl.text_color, rs_sel_hcl.bg_color) < 7.0 { return 27; }
    if zui_abi.contrast_ratio(rs_cta_hcl.text_color, rs_cta_hcl.bg_color) < 7.0 { return 28; }

    return 0;
}

fn w1_test_theme_label_resolver(dark_i: i64, compact_i: i64) -> [u8]^ {
    if compact_i != 0 {
        return if dark_i != 0 { "浅色" } else { "深色" };
    }
    return if dark_i != 0 { "切换浅色" } else { "切换深色" };
}

fn w1_test_switch_label_resolver(compact_i: i64, single_i: i64) -> [u8]^ {
    if single_i != 0 {
        return if compact_i != 0 { "仅标记" } else { "仅看录制标记" };
    }
    return if compact_i != 0 { "仅差异" } else { "仅看差异" };
}

fn find_a11y_idx(a11y: zui_host.SemanticsTree^, node_id: u64) -> i64 {
    var i: i64 = 0;
    while i < a11y.nodes.len() {
        if a11y.nodes.as_slice()[i].node_id == node_id {
            return i;
        }
        i += 1;
    }
    return -1;
}

// Test 23 (W1): Static fast path (0 subscriptions), single-declaration derived2 button,
// minimal invalidation (paint-only vs layout), strict `dis:` precedence, zero-reparse drag,
// controlled switch mouse/keyboard parity + rejection rollback, and scope unmount revocation!
pub fn test_w1_declarative_binding_fast_path_dis_precedence_controlled_switch_and_unmount() -> i32 {
    let root_id = zui_abi.RootId.new(1u64, 1u64);
    var core_root = zui_core.Root.new(1u64, 1u64);
    let panel_scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 1; }
    };
    let static_scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 2; }
    };

    var graph = zui_core.ReactiveGraph.new(1u64);
    let sig_dark = graph.create_sig_bool(true) match { .ok(h) => h, .err(_) => { return 3; } };
    let sig_compact = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 4; } };
    let sig_disabled = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 5; } };
    let sig_switch = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 6; } };
    let sig_single = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 7; } };
    let sig_width = graph.create_sig_f64(120.0) match { .ok(h) => h, .err(_) => { return 8; } };
    let accent_packed = zui_controls.pack_srgb8_i64(210u8, 70u8, 50u8, 255u8);
    let sig_bg = graph.create_sig_i64(accent_packed) match { .ok(h) => h, .err(_) => { return 9; } };

    var u = zui_controls.UiBuilder.begin(root_id, 1u64);
    let empty_kids: Vec<zui_controls.El> = Vec.new();
    let root_el = u.col("p-8 gap-6", empty_kids.as_slice());
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 10; }
    };

    // 1. Static Fast Path: constant text, constant disabled, constant style -> ZERO reactive subscriptions!
    let static_btn_id = zui_controls.declare_bound_button(
        tree~,
        graph^,
        static_scope,
        root_el.node_id,
        zui_controls.TextSource.constant("静态按钮"),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec w-96 h-32",
        zui_controls.ZssBinding.none(),
        9001u32,
    );
    let static_sw_id = zui_controls.declare_controlled_switch(
        tree~,
        graph^,
        static_scope,
        root_el.node_id,
        zui_controls.TextSource.constant("非受控开关"),
        zui_controls.TextSource.same_as_label(),
        zui_controls.ControlledValue.uncontrolled(true, 9002u32),
        zui_controls.BoolSource.constant(false),
        "w-120 h-28",
        zui_controls.ZssBinding.none(),
    );
    if static_btn_id == 0u64 || static_sw_id == 0u64 { return 11; }
    if tree.binding_subscriptions() != 0 || tree.active_binding_count() != 0 { return 12; }

    // 2. Single-declaration dynamic button (Derived2 text + SameAsLabel a11y + disabled sig + width/bg sigs)
    var btn_zss = zui_controls.ZssBinding.with_size_sigs(
        zui_style.DynamicStyleParams.with_size(120.0, 34.0),
        sig_width,
        zui_core.SigHandle.invalid(),
    );
    btn_zss.bg_rgba_sig = sig_bg;

    let btn_id = zui_controls.declare_bound_button(
        tree~,
        graph^,
        panel_scope,
        root_el.node_id,
        zui_controls.TextSource.derived2(sig_dark, sig_compact, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.signal(sig_disabled),
        "Sec px-8 py-4 hov:bg-main dis:bg-mut dis:tx-mut dis:op-50",
        btn_zss,
        9010u32,
    );
    // 3. Single-declaration controlled switch
    let sw_id = zui_controls.declare_controlled_switch(
        tree~,
        graph^,
        panel_scope,
        root_el.node_id,
        zui_controls.TextSource.derived2(sig_compact, sig_single, w1_test_switch_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.ControlledValue.controlled(sig_switch, 9020u32),
        zui_controls.BoolSource.signal(sig_disabled),
        "px-4 py-2 dis:bg-mut dis:tx-mut",
        zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(120.0, 28.0)),
    );
    if btn_id == 0u64 || sw_id == 0u64 { return 13; }
    if tree.binding_subscriptions() <= 0 || tree.active_binding_count() != 2 { return 14; }

    var styles = zui_style.StyleRegistry.new();
    var fonts = zui_text.FontRegistry.with_default_linux_fonts();
    let provider = zui_text.UnicodeProvider.builtin();
    let env = zui_abi.LayoutEnv.desktop(640.0, 400.0, 1.0, 1u64);
    var dark = zui_style.Theme.dark();
    var light = zui_style.Theme.light();
    light.rev = 2u64;

    zui_controls.layout_controls(tree~, env^, styles~, dark^, fonts~, provider^);
    var a11y = zui_host.SemanticsTree.new(root_id);
    let _ = zui_controls.sync_semantics(tree^, a11y~);

    // Prime theme tracker once, then verify unchanged signals -> 0 evaluations!
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_dark, dark^, styles~, env^);
    let rep_idle = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_dark, dark^, styles~, env^);
    if rep_idle.bindings_evaluated != 0 || rep_idle.paint_only_updates != 0 || rep_idle.layout_updates != 0 {
        return 15;
    }

    let parses_cached = styles.zss_parse_count();

    // 4. Flip dark -> light (same-width text "切换浅色" -> "切换深色"): PAINT ONLY, 0 layout, 0 tree rebuild, 0 ZSS reparse!
    let _ = graph.set_bool(sig_dark, false);
    let rep_theme = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_dark, light^, styles~, env^);
    if rep_theme.bindings_evaluated != 1 { return 16; }
    if rep_theme.paint_only_updates < 1 || rep_theme.layout_updates != 0 || rep_theme.needs_layout || rep_theme.needs_tree_rebuild {
        return 17;
    }
    if rep_theme.semantics_updates < 1 || rep_theme.zss_reparses != 0 { return 18; }
    let bidx = tree.find_index_by_node_id(btn_id);
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换深色") { return 19; }
    if !bytes_match(tree.nodes.as_slice()[bidx].a11y_name.as_slice(), "切换深色") { return 20; }

    // 5. Continuous 20-step drag on width_sig: localized layout ONLY, ZERO tree rebuild, ZERO ZSS reparse!
    var step: i64 = 1;
    while step <= 20 {
        let _ = graph.set_f64(sig_width, 120.0 + f64(step) * 5.0);
        let rep_drag = zui_controls.sync_declarative_bindings(tree~, graph^, sig_dark, light^);
        if rep_drag.bindings_evaluated != 1 || rep_drag.layout_updates != 1 || rep_drag.needs_tree_rebuild || rep_drag.zss_reparses != 0 {
            return 21;
        }
        zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
        step += 1;
    }
    if styles.zss_parse_count() != parses_cached { return 22; }
    if zui_abi.f64_abs(tree.nodes.as_slice()[bidx].resolved_style.width - 220.0) > 0.01 { return 23; }

    // 6. Strict `dis:` precedence + readability guard on bound button: even with bg_rgba_sig active + hovered + pressed,
    //    enabling sig_disabled MUST apply `dis:bg-mut` AND keep disabled text contrast >= 3.0:1!
    tree.nodes.as_mut_slice()[bidx].hovered = true;
    tree.nodes.as_mut_slice()[bidx].pressed = true;
    let _ = graph.set_bool(sig_disabled, true);
    let rep_dis = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_dark, light^, styles~, env^);
    if rep_dis.bindings_evaluated != 2 || rep_dis.bindings_visited != 2 || rep_dis.linear_node_scans != 0 || rep_dis.layout_updates != 0 || rep_dis.zss_reparses != 0 { return 24; }
    let rs_dis = tree.nodes.as_slice()[bidx].resolved_style;
    if !zui_style.linear_rgba_approx_eq(rs_dis.bg_color, light.muted.default_shade(), 0.001) { return 25; }
    if zui_style.linear_rgba_approx_eq(rs_dis.text_color, rs_dis.bg_color, 0.01) { return 26; }
    if zui_abi.contrast_ratio(rs_dis.text_color, rs_dis.bg_color) < 3.0 { return 26; }

    // Disabled blocks mouse AND keyboard activation!
    var focus = zui_controls.FocusManager.new();
    var router = zui_controls.ActionRouter.new();
    let btn_binding = tree.nodes.as_slice()[bidx].binding;
    let act_dis = router.dispatch_control_activation(tree^, focus^, btn_id, btn_binding, zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(act_dis.status) { return 27; }

    // Re-enable controls
    let _ = graph.set_bool(sig_disabled, false);
    let _ = zui_controls.sync_declarative_bindings_styled(tree~, graph^, sig_dark, light^, styles~, env^);
    let rs_en = tree.nodes.as_slice()[bidx].resolved_style;
    let expected_bg = zui_controls.unpack_srgb8_i64(accent_packed);
    if !zui_style.linear_rgba_approx_eq(rs_en.bg_color, expected_bg, 0.001) { return 28; }

    // 7. Controlled switch: mouse click AND keyboard Space/Enter fire EXACT same action 9020!
    zui_controls.layout_controls(tree~, env^, styles~, light^, fonts~, provider^);
    let sw_idx = tree.find_index_by_node_id(sw_id);
    let sw_rect = tree.nodes.as_slice()[sw_idx].rect;
    let sw_pt = zui_abi.PointF.new(sw_rect.x + 12.0, sw_rect.y + sw_rect.h * 0.5);
    var arena = zui_controls.GestureArena.new();
    let _ = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, sw_pt, 1u64, 1u64, 10u64, 1u32));
    let up_sw = arena.process_pointer_event(tree~, focus~, router~, zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, sw_pt, 1u64, 1u64, 20u64, 0u32));
    if !up_sw.activated || up_sw.action.action_id != 9020u32 || !up_sw.action.desired_bool { return 29; }
    // Controller ACCEPTS -> updates source_sig to true -> visual + semantics both become true!
    let _ = graph.set_bool(sig_switch, up_sw.action.desired_bool);
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, sig_dark, light^);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    if !tree.nodes.as_slice()[sw_idx].checked { return 30; }
    let sem_sw_idx = find_a11y_idx(a11y^, sw_id);
    if sem_sw_idx < 0 || !a11y.nodes.as_slice()[sem_sw_idx].flags.checked { return 31; }

    // Keyboard Space on focused switch fires EXACT same action 9020!
    let sp_key = zui_abi.KeyEvent {
        intent: zui_abi.KeyIntent.Space,
        physical_key: 65u32,
        pressed: true,
        repeat: false,
        modifiers: zui_abi.Modifiers.none(),
        timestamp_ns: 30u64,
    };
    let act_kb = router.dispatch_key_event(tree~, focus~, sp_key, false);
    if !zui_controls.action_status_is_ok(act_kb.status) || act_kb.action_id != 9020u32 || act_kb.desired_bool {
        return 32;
    }
    // Simulate external controller REJECTION (leaves sig_switch == true, even if local checked was tentatively flipped):
    let _ = tree.set_node_checked(sw_id, false);
    let rep_reject = zui_controls.sync_declarative_bindings(tree~, graph^, sig_dark, light^);
    let _ = zui_controls.sync_semantics(tree^, a11y~);
    if rep_reject.paint_only_updates < 1 || rep_reject.semantics_updates < 1 { return 33; }
    // Both visual checked AND accessible semantic checked MUST roll back to confirmed `true`!
    if !tree.nodes.as_slice()[sw_idx].checked { return 34; }
    let sem_sw_idx2 = find_a11y_idx(a11y^, sw_id);
    if sem_sw_idx2 < 0 || !a11y.nodes.as_slice()[sem_sw_idx2].flags.checked { return 35; }

    // 8. Unmount / Scope Revocation: revokes all bindings & actions in `panel_scope`!
    let sw_old_binding = tree.nodes.as_slice()[sw_idx].binding;
    let revoked_n = zui_controls.unmount_scope(tree~, panel_scope);
    if revoked_n <= 0 || tree.binding_subscriptions() != 0 || tree.active_binding_count() != 0 { return 36; }

    // Mutating all previously subscribed signals MUST produce 0 binding evaluations!
    let _ = graph.set_bool(sig_dark, true);
    let _ = graph.set_bool(sig_compact, true);
    let _ = graph.set_bool(sig_switch, false);
    let _ = graph.set_f64(sig_width, 300.0);
    let rep_after_unmount = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if rep_after_unmount.bindings_evaluated != 0 || rep_after_unmount.layout_updates != 0 || rep_after_unmount.semantics_updates != 0 {
        return 37;
    }

    // Dispatching actions on unmounted nodes MUST be rejected (0 invocations)!
    let dispatched_before = router.dispatched_count();
    let act_stale_btn = router.dispatch_control_activation(tree^, focus^, btn_id, btn_binding, zui_controls.ActionSource.Pointer);
    let act_stale_sw = router.dispatch_control_activation(tree^, focus^, sw_id, sw_old_binding, zui_controls.ActionSource.Keyboard);
    let act_inv_sw = router.dispatch_control_activation(tree^, focus^, sw_id, zui_abi.BindingId.invalid(), zui_controls.ActionSource.Pointer);
    if zui_controls.action_status_is_ok(act_stale_btn.status)
        || zui_controls.action_status_is_ok(act_stale_sw.status)
        || zui_controls.action_status_is_ok(act_inv_sw.status)
        || router.dispatched_count() != dispatched_before
    {
        return 38;
    }

    // 9. 50-control scaling proof with 50 DISTINCT cold signals:
    //    - Dirty-hint fast path (`mark_signal_dirty` + `sync_dirty_signals_only`):
    //      `buckets_scanned == 1`, `controlled_switches_scanned == 0`, `bindings_visited == 1`,
    //      `bindings_evaluated == 1`, `linear_node_scans == 0`!
    //    - Full-poll fallback (`sync_declarative_bindings`): honestly reports `buckets_scanned >= 51`
    //      while STILL visiting & evaluating strictly 1 dirty binding and 0 linear node scans!
    let scale_scope = core_root.create_scope(core_root.root_scope()) match {
        .ok(s) => s,
        .err(_) => { return 40; }
    };
    let sig_hot = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 41; } };
    let hot_btn = zui_controls.declare_bound_button(
        tree~,
        graph^,
        scale_scope,
        root_el.node_id,
        zui_controls.TextSource.derived1(sig_hot, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec px-8 py-4 dis:bg-dis dis:tx-dis",
        zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(120.0, 28.0)),
        9100u32,
    );
    if hot_btn == 0u64 { return 43; }

    var k: i64 = 0;
    while k < 50 {
        let sig_cold_k = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 42; } };
        let _ = zui_controls.declare_bound_button(
            tree~,
            graph^,
            scale_scope,
            root_el.node_id,
            zui_controls.TextSource.derived1(sig_cold_k, w1_test_theme_label_resolver),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec px-8 py-4 dis:bg-dis dis:tx-dis",
            zui_controls.ZssBinding.static_params(zui_style.DynamicStyleParams.with_size(120.0, 28.0)),
            9200u32 + u32(k),
        );
        k += 1;
    }
    if tree.active_binding_count() != 51 { return 44; }

    // 9a. Explicit dirty-signal hint path: mutate ONLY `sig_hot` + `mark_signal_dirty(sig_hot)`!
    let _ = graph.set_bool(sig_hot, true);
    tree.binder.mark_signal_dirty(sig_hot);
    let rep_fast = zui_controls.sync_dirty_signals_only(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if rep_fast.buckets_scanned != 1
        || rep_fast.controlled_switches_scanned != 0
        || rep_fast.bindings_visited != 1
        || rep_fast.bindings_evaluated != 1
        || rep_fast.linear_node_scans != 0
    {
        return 45;
    }
    // Second dirty-only sync with no new hints -> 0 buckets scanned, 0 visited, 0 evaluated!
    let rep_fast_idle = zui_controls.sync_dirty_signals_only(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if rep_fast_idle.buckets_scanned != 0 || rep_fast_idle.bindings_visited != 0 || rep_fast_idle.bindings_evaluated != 0 {
        return 46;
    }

    // 9b. Automatic ReactiveGraph dirty-log sync (ZERO manual `mark_signal_dirty` hints!):
    //     `sync_declarative_bindings` automatically pulls ONLY `sig_hot` from `ReactiveGraph`'s dirty log:
    //     `used_incremental_dirty_path == true`, `dirty_signals_count == 1`, `buckets_scanned == 1`,
    //     `bindings_scanned == 1`, `bindings_visited == 1`, `bindings_evaluated == 1`, `total_registered_bindings == 51`!
    let _ = graph.set_bool(sig_hot, false);
    let rep_auto = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if !rep_auto.used_incremental_dirty_path
        || rep_auto.dirty_signals_count != 1
        || rep_auto.buckets_scanned != 1
        || rep_auto.bindings_scanned != 1
        || rep_auto.bindings_visited != 1
        || rep_auto.bindings_evaluated != 1
        || rep_auto.total_registered_bindings != 51
        || rep_auto.linear_node_scans != 0
    {
        return 47;
    }
    // Idle `sync_declarative_bindings` -> O(1) immediate return with 0 buckets & 0 bindings scanned!
    let rep_zero = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if !rep_zero.used_incremental_dirty_path
        || rep_zero.dirty_signals_count != 0
        || rep_zero.buckets_scanned != 0
        || rep_zero.bindings_scanned != 0
        || rep_zero.bindings_visited != 0
        || rep_zero.bindings_evaluated != 0
        || rep_zero.linear_node_scans != 0
    {
        return 48;
    }

    // 9c. Compaction fallback: if `ReactiveGraph`'s bounded log evicts past the tree's cursor,
    //     `sync_declarative_bindings` automatically falls back (`used_incremental_dirty_path == false`,
    //     `buckets_scanned >= 51`) while still evaluating strictly 1 dirty binding and re-latching cursor!
    graph.set_dirty_log_capacity(2);
    let _ = graph.set_bool(sig_hot, true);
    let _ = graph.set_bool(sig_hot, false);
    let _ = graph.set_bool(sig_hot, true);
    let rep_fallback = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if rep_fallback.used_incremental_dirty_path
        || rep_fallback.buckets_scanned < 51
        || rep_fallback.bindings_visited != 1
        || rep_fallback.bindings_evaluated != 1
        || rep_fallback.linear_node_scans != 0
    {
        return 49;
    }
    let rep_back_idle = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), light^);
    if !rep_back_idle.used_incremental_dirty_path || rep_back_idle.bindings_scanned != 0 || rep_back_idle.buckets_scanned != 0 {
        return 50;
    }

    return 0;
}

// 24. W1 Automatic O(dirty_readers) incremental sync across 36+ bindings, batch coalescing, and two independent trees!
pub fn test_w1_automatic_dirty_log_o_dirty_readers_and_multi_tree_cursors() -> i32 {
    let root_id = zui_abi.RootId.new(98u64, 1u64);
    var core_root = zui_core.Root.new(98u64, 1u64);
    let scope = core_root.create_scope(core_root.root_scope()) match { .ok(s) => s, .err(_) => { return 1; } };
    var graph = zui_core.ReactiveGraph.new(98u64);

    let sig_a = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_b = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };

    let empty_kids: Vec<zui_controls.El> = Vec.new();
    var u1 = zui_controls.UiBuilder.begin(root_id, 1u64);
    let r1 = u1.col("Panel", empty_kids.as_slice());
    var tree1 = u1.finish_build(r1) match { .ok(t) => t, .err(_) => { return 4; } };

    // 2 readers on sig_a, 1 reader on (sig_a + sig_b), and 33 cold readers on 33 distinct signals = 36 bindings total!
    let _ = zui_controls.declare_bound_button(
        tree1~, graph^, scope, r1.node_id,
        zui_controls.TextSource.derived1(sig_a, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 1u32,
    );
    let _ = zui_controls.declare_bound_button(
        tree1~, graph^, scope, r1.node_id,
        zui_controls.TextSource.derived1(sig_a, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 2u32,
    );
    let shared_ab = zui_controls.declare_bound_button(
        tree1~, graph^, scope, r1.node_id,
        zui_controls.TextSource.derived2(sig_a, sig_b, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 3u32,
    );
    var k: i64 = 0;
    while k < 33 {
        let sig_c = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 5; } };
        let _ = zui_controls.declare_bound_button(
            tree1~, graph^, scope, r1.node_id,
            zui_controls.TextSource.derived1(sig_c, w1_test_theme_label_resolver),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec", zui_controls.ZssBinding.none(), 100u32 + u32(k),
        );
        k += 1;
    }

    // Second independent ControlTree on the SAME ReactiveGraph observing `sig_b`!
    let root_id2 = zui_abi.RootId.new(99u64, 1u64);
    var u2 = zui_controls.UiBuilder.begin(root_id2, 1u64);
    let r2 = u2.col("Panel", empty_kids.as_slice());
    var tree2 = u2.finish_build(r2) match { .ok(t) => t, .err(_) => { return 6; } };
    let t2_btn = zui_controls.declare_bound_button(
        tree2~, graph^, scope, r2.node_id,
        zui_controls.TextSource.derived1(sig_b, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 200u32,
    );

    let theme = zui_style.Theme.dark();
    // Initial mount sync for both trees
    let rep_init1 = zui_controls.sync_declarative_bindings(tree1~, graph^, zui_core.SigHandle.invalid(), theme^);
    let rep_init2 = zui_controls.sync_declarative_bindings(tree2~, graph^, zui_core.SigHandle.invalid(), theme^);
    if rep_init1.total_registered_bindings != 36 || rep_init2.total_registered_bindings != 1 { return 7; }

    // 1. Mutate NOTHING -> bindings_scanned == 0, used_incremental_dirty_path == true!
    let rep_idle = zui_controls.sync_declarative_bindings(tree1~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_idle.used_incremental_dirty_path
        || rep_idle.dirty_signals_count != 0
        || rep_idle.bindings_scanned != 0
        || rep_idle.buckets_scanned != 0
        || rep_idle.total_registered_bindings != 36
    {
        return 8;
    }

    // 2. Mutate ONLY `sig_b` (1 reader in tree1, 1 reader in tree2) -> ZERO manual hints!
    let _ = graph.set_bool(sig_b, true);
    let rep_b1 = zui_controls.sync_declarative_bindings(tree1~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_b1.used_incremental_dirty_path
        || rep_b1.dirty_signals_count != 1
        || rep_b1.buckets_scanned != 1
        || rep_b1.bindings_scanned != 1
        || rep_b1.bindings_evaluated != 1
        || rep_b1.total_registered_bindings != 36
    {
        return 9;
    }
    // `tree2` independently sees `sig_b` too (its own cursor wasn't consumed by `tree1`)!
    let rep_b2 = zui_controls.sync_declarative_bindings(tree2~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_b2.used_incremental_dirty_path
        || rep_b2.dirty_signals_count != 1
        || rep_b2.bindings_scanned != 1
        || rep_b2.bindings_evaluated != 1
    {
        return 10;
    }
    let t2_idx = tree2.find_index_by_node_id(t2_btn);
    if !bytes_match(tree2.nodes.as_slice()[t2_idx].text.as_slice(), "切换浅色") { return 11; }

    // 3. Batch coalesce: mutate `sig_a` 3x and `sig_b` 1x inside begin_batch/end_batch:
    //    `dirty_signals_count == 2`, `shared_ab` visited ONCE -> `bindings_scanned == 3` (<< 36)!
    graph.begin_batch() match { .ok(_) => {}, .err(_) => { return 12; } };
    let _ = graph.set_bool(sig_a, true);
    let _ = graph.set_bool(sig_a, false);
    let _ = graph.set_bool(sig_a, true);
    let _ = graph.set_bool(sig_b, false);
    graph.end_batch() match { .ok(_) => {}, .err(_) => { return 13; } };

    let rep_batch = zui_controls.sync_declarative_bindings(tree1~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_batch.used_incremental_dirty_path
        || rep_batch.dirty_signals_count != 2
        || rep_batch.buckets_scanned != 2
        || rep_batch.bindings_scanned != 3
        || rep_batch.bindings_visited != 3
        || rep_batch.bindings_evaluated != 3
        || rep_batch.total_registered_bindings != 36
    {
        return 14;
    }
    let ab_idx = tree1.find_index_by_node_id(shared_ab);
    if !bytes_match(tree1.nodes.as_slice()[ab_idx].text.as_slice(), "切换浅色") { return 15; }
    return 0;
}

fn exact_active_binding_count_scan(tree: zui_controls.ControlTree^) -> i64 {
    var count: i64 = 0;
    let bs = tree.binder.bindings.as_slice();
    var i: i64 = 0;
    while i < bs.len() {
        if bs[i].active { count += 1; }
        i += 1;
    }
    return count;
}

// 25. W1 O(1) `live_binding_count` accuracy across register/revoke/unmount/reset
//     AND O(1) unsubscribed-signal skip across two independent ControlTrees sharing one ReactiveGraph!
pub fn test_w1_live_binding_count_and_o1_unrelated_signal_skip() -> i32 {
    var core_root = zui_core.Root.new(105u64, 1u64);
    let scope_a1 = core_root.create_scope(core_root.root_scope()) match { .ok(s) => s, .err(_) => { return 1; } };
    let scope_a2 = core_root.create_scope(core_root.root_scope()) match { .ok(s) => s, .err(_) => { return 2; } };
    let scope_b = core_root.create_scope(core_root.root_scope()) match { .ok(s) => s, .err(_) => { return 3; } };

    var graph = zui_core.ReactiveGraph.new(105u64);
    // Allocate a low-slot signal unsubscribed by Tree A (slot 0 -> maps to -1 inside Tree A's sig_slot_to_bucket!)
    let sig_low_unsub = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 4; } };

    let empty_kids: Vec<zui_controls.El> = Vec.new();
    var ua = zui_controls.UiBuilder.begin(zui_abi.RootId.new(105u64, 1u64), 1u64);
    let ra = ua.col("Panel", empty_kids.as_slice());
    var tree_a = ua.finish_build(ra) match { .ok(t) => t, .err(_) => { return 5; } };

    var sigs_a1: Vec<zui_core.SigHandle> = Vec.new();
    var sigs_a2: Vec<zui_core.SigHandle> = Vec.new();
    var i: i64 = 0;
    while i < 64 {
        let s1 = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 6; } };
        sigs_a1.push(s1);
        let _ = zui_controls.declare_bound_button(
            tree_a~, graph^, scope_a1, ra.node_id,
            zui_controls.TextSource.derived1(s1, w1_test_theme_label_resolver),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec", zui_controls.ZssBinding.none(), 1000u32 + u32(i),
        );
        let s2 = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 7; } };
        sigs_a2.push(s2);
        let _ = zui_controls.declare_bound_button(
            tree_a~, graph^, scope_a2, ra.node_id,
            zui_controls.TextSource.derived1(s2, w1_test_theme_label_resolver),
            zui_controls.TextSource.same_as_label(),
            zui_controls.BoolSource.constant(false),
            "Sec", zui_controls.ZssBinding.none(), 2000u32 + u32(i),
        );
        i += 1;
    }

    if tree_a.active_binding_count() != 128 || exact_active_binding_count_scan(tree_a^) != 128 {
        return 8;
    }

    // Independent Tree B on the SAME ReactiveGraph subscribing to high-slot signals (slot >= Tree A's table len!)
    var ub = zui_controls.UiBuilder.begin(zui_abi.RootId.new(106u64, 1u64), 1u64);
    let rb = ub.col("Panel", empty_kids.as_slice());
    var tree_b = ub.finish_build(rb) match { .ok(t) => t, .err(_) => { return 9; } };
    let sig_b0 = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 10; } };
    let sig_b1 = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 11; } };
    let _ = zui_controls.declare_bound_button(
        tree_b~, graph^, scope_b, rb.node_id,
        zui_controls.TextSource.derived1(sig_b0, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 3001u32,
    );
    let _ = zui_controls.declare_bound_button(
        tree_b~, graph^, scope_b, rb.node_id,
        zui_controls.TextSource.derived1(sig_b1, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 3002u32,
    );
    if tree_b.active_binding_count() != 2 || exact_active_binding_count_scan(tree_b^) != 2 {
        return 12;
    }

    let theme = zui_style.Theme.dark();
    let _ = zui_controls.sync_declarative_bindings(tree_a~, graph^, zui_core.SigHandle.invalid(), theme^);
    let _ = zui_controls.sync_declarative_bindings(tree_b~, graph^, zui_core.SigHandle.invalid(), theme^);

    // 1. Mutate BOTH a low-slot unsubscribed signal AND a high-slot Tree B signal on the shared ReactiveGraph:
    //    Tree A MUST skip BOTH in O(1) with `buckets_scanned == 0`, `bindings_scanned == 0`!
    let _ = graph.set_bool(sig_low_unsub, true);
    let _ = graph.set_bool(sig_b0, true);
    let rep_a_miss = zui_controls.sync_declarative_bindings(tree_a~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_a_miss.used_incremental_dirty_path
        || rep_a_miss.dirty_signals_count != 2
        || rep_a_miss.buckets_scanned != 0
        || rep_a_miss.bindings_scanned != 0
        || rep_a_miss.bindings_visited != 0
        || rep_a_miss.bindings_evaluated != 0
        || rep_a_miss.total_registered_bindings != 128
        || rep_a_miss.linear_node_scans != 0
    {
        return 13;
    }
    // Tree B still receives its own `sig_b0` update (and skips `sig_low_unsub` in O(1))!
    let rep_b_hit = zui_controls.sync_declarative_bindings(tree_b~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_b_hit.used_incremental_dirty_path
        || rep_b_hit.dirty_signals_count != 2
        || rep_b_hit.buckets_scanned != 1
        || rep_b_hit.bindings_scanned != 1
        || rep_b_hit.bindings_evaluated != 1
    {
        return 14;
    }

    // 2. Unmount `scope_a1` -> `live_binding_count` drops from 128 -> 64, and unmounted signals become O(1) misses!
    let rev_a1 = zui_controls.unmount_scope(tree_a~, scope_a1);
    if rev_a1 <= 0 || tree_a.active_binding_count() != 64 || exact_active_binding_count_scan(tree_a^) != 64 {
        return 15;
    }
    let _ = graph.set_bool(sigs_a1.at(0).*, true);
    let rep_unmounted = zui_controls.sync_declarative_bindings(tree_a~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_unmounted.used_incremental_dirty_path
        || rep_unmounted.buckets_scanned != 0
        || rep_unmounted.bindings_scanned != 0
        || rep_unmounted.bindings_evaluated != 0
        || rep_unmounted.total_registered_bindings != 64
    {
        return 16;
    }

    // Still-live `scope_a2` signal still updates cleanly!
    let _ = graph.set_bool(sigs_a2.at(0).*, true);
    let rep_a2_live = zui_controls.sync_declarative_bindings(tree_a~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep_a2_live.used_incremental_dirty_path
        || rep_a2_live.buckets_scanned != 1
        || rep_a2_live.bindings_scanned != 1
        || rep_a2_live.bindings_evaluated != 1
        || rep_a2_live.total_registered_bindings != 64
    {
        return 17;
    }

    // 3. Direct single binding deactivation (idempotent on repeat call) keeps `live_binding_count` exact!
    if !tree_a.binder.deactivate_binding(1) { return 18; }
    if tree_a.binder.deactivate_binding(1) { return 19; }
    if tree_a.active_binding_count() != 63 || exact_active_binding_count_scan(tree_a^) != 63 {
        return 20;
    }

    // 4. Unmount remaining `scope_a2` -> 0 live bindings; `reset()` on `tree_b` -> 0 live bindings!
    let _ = zui_controls.unmount_scope(tree_a~, scope_a2);
    if tree_a.active_binding_count() != 0 || exact_active_binding_count_scan(tree_a^) != 0 {
        return 21;
    }
    tree_b.binder.reset();
    if tree_b.active_binding_count() != 0 || exact_active_binding_count_scan(tree_b^) != 0 {
        return 22;
    }
    return 0;
}

// 26. W1 Regression (GPT-6 Round-16): Outer batch dirty signals survive inner tx abort for declarative sync
//     (both disjoint A/B writes and overlapping A/A writes) and update button text immediately on first sync!
pub fn test_w1_outer_batch_survives_inner_tx_abort_declarative_sync() -> i32 {
    let root_id = zui_abi.RootId.new(108u64, 1u64);
    var core_root = zui_core.Root.new(108u64, 1u64);
    let scope = core_root.create_scope(core_root.root_scope()) match { .ok(s) => s, .err(_) => { return 1; } };
    var graph = zui_core.ReactiveGraph.new(108u64);

    let sig_a = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_b = graph.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };

    let empty_kids: Vec<zui_controls.El> = Vec.new();
    var u = zui_controls.UiBuilder.begin(root_id, 1u64);
    let r = u.col("Panel", empty_kids.as_slice());
    var tree = u.finish_build(r) match { .ok(t) => t, .err(_) => { return 4; } };

    // Button depends ONLY on sig_a (initial false -> "切换深色", true -> "切换浅色")
    let btn_id = zui_controls.declare_bound_button(
        tree~, graph^, scope, r.node_id,
        zui_controls.TextSource.derived1(sig_a, w1_test_theme_label_resolver),
        zui_controls.TextSource.same_as_label(),
        zui_controls.BoolSource.constant(false),
        "Sec", zui_controls.ZssBinding.none(), 4001u32,
    );
    let bidx = tree.find_index_by_node_id(btn_id);
    if bidx < 0 { return 5; }

    let theme = zui_style.Theme.dark();
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换深色") { return 6; }
    if !bytes_match(tree.nodes.as_slice()[bidx].a11y_name.as_slice(), "切换深色") { return 7; }

    // 1. Disjoint A/B (exact GPT-6 Round-16 counterexample):
    //    begin_batch() -> set_bool(A, true) -> begin_tx(33) -> set_bool(B, true) -> abort_tx(33) -> end_batch()
    graph.begin_batch() match { .ok(_) => {}, .err(_) => { return 8; } };
    let _ = graph.set_bool(sig_a, true) match { .ok(v) => v, .err(_) => { return 9; } };
    graph.begin_tx(33u64) match { .ok(_) => {}, .err(_) => { return 10; } };
    let _ = graph.set_bool(sig_b, true) match { .ok(v) => v, .err(_) => { return 11; } };
    graph.abort_tx(33u64) match { .ok(_) => {}, .err(_) => { return 12; } };
    graph.end_batch() match { .ok(_) => {}, .err(_) => { return 13; } };

    if !(graph.get_bool(sig_a) match { .ok(v) => v, .err(_) => false }) { return 14; }
    if (graph.get_bool(sig_b) match { .ok(v) => v, .err(_) => true }) { return 15; }

    let rep1 = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep1.used_incremental_dirty_path
        || rep1.dirty_signals_count != 1
        || rep1.buckets_scanned != 1
        || rep1.bindings_scanned != 1
        || rep1.bindings_evaluated != 1
    {
        return 16;
    }
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换浅色") { return 17; }
    if !bytes_match(tree.nodes.as_slice()[bidx].a11y_name.as_slice(), "切换浅色") { return 18; }

    let rep1_idle = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep1_idle.used_incremental_dirty_path
        || rep1_idle.dirty_signals_count != 0
        || rep1_idle.buckets_scanned != 0
        || rep1_idle.bindings_scanned != 0
        || rep1_idle.bindings_evaluated != 0
    {
        return 19;
    }
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换浅色") { return 20; }

    // 2. Overlapping A/A write: reset A to false ("切换深色"), then:
    //    begin_batch() -> set_bool(A, true) -> begin_tx(34) -> set_bool(A, false) -> abort_tx(34) -> end_batch()
    let _ = graph.set_bool(sig_a, false) match { .ok(v) => v, .err(_) => { return 21; } };
    let _ = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换深色") { return 22; }

    graph.begin_batch() match { .ok(_) => {}, .err(_) => { return 23; } };
    let _ = graph.set_bool(sig_a, true) match { .ok(v) => v, .err(_) => { return 24; } };
    graph.begin_tx(34u64) match { .ok(_) => {}, .err(_) => { return 25; } };
    let _ = graph.set_bool(sig_a, false) match { .ok(v) => v, .err(_) => { return 26; } };
    graph.abort_tx(34u64) match { .ok(_) => {}, .err(_) => { return 27; } };
    graph.end_batch() match { .ok(_) => {}, .err(_) => { return 28; } };

    if !(graph.get_bool(sig_a) match { .ok(v) => v, .err(_) => false }) { return 29; }

    let rep2 = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep2.used_incremental_dirty_path
        || rep2.dirty_signals_count != 1
        || rep2.buckets_scanned != 1
        || rep2.bindings_scanned != 1
        || rep2.bindings_evaluated != 1
    {
        return 30;
    }
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换浅色") { return 31; }
    if !bytes_match(tree.nodes.as_slice()[bidx].a11y_name.as_slice(), "切换浅色") { return 32; }

    let rep2_idle = zui_controls.sync_declarative_bindings(tree~, graph^, zui_core.SigHandle.invalid(), theme^);
    if !rep2_idle.used_incremental_dirty_path
        || rep2_idle.dirty_signals_count != 0
        || rep2_idle.buckets_scanned != 0
        || rep2_idle.bindings_scanned != 0
        || rep2_idle.bindings_evaluated != 0
    {
        return 33;
    }
    if !bytes_match(tree.nodes.as_slice()[bidx].text.as_slice(), "切换浅色") { return 34; }
    return 0;
}

// Test 27 (W1 Fine-Grained ZSS Per-Node Style Dirty Queue, Zero-Scan Static Repaint, & Eviction-Safe Global Invalidation):
//   - 50-control tree: static `update_styles_for_paint` -> 0 cache hits, 0 evals, 0 token copies!
//   - Viewport resize alone -> STILL 0 cache hits & 0 evals!
//   - Hover / Focus / Disable 1 node -> ONLY 1 node evaluated & 1 cache hit (NOT 50!)
//   - Theme switch, high_contrast toggle, and StyleRegistry rule mutation (`rules_rev()` bump) ->
//     global invalidation refreshes all visible nodes cleanly even under tiny cache capacity (`max_entries=2` FIFO eviction!)
//   - Hidden subtree mutated/theme-switched while hidden -> unhiding marks subtree dirty & resolves fresh!
pub fn test_w1_zss_per_node_style_dirty_queue_and_invalidation() -> i32 {
    let root = zui_abi.RootId.new(270u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let container = u.col("Panel p-8 gap-4", [][0..0]^);
    let hidden_group = u.col("Panel p-4", [][0..0]^);
    let root_el = u.col2("bg-back p-8 gap-6", container, hidden_group);
    var tree = u.finish_build(root_el) match {
        .ok(t) => t,
        .err(_) => { return 1; }
    };

    var btn_ids: Vec<u64> = Vec.new();
    var k: i64 = 0;
    while k < 50 {
        let nid = tree.mount_child_node(
            zui_core.ScopeHandle.invalid(),
            container.node_id,
            zui_controls.ControlKind.Button,
            "Sec foc:bd-main dis:bg-mut px-8 py-4",
            zui_style.DynamicStyleParams.with_size(80.0, 26.0),
            "项",
            "项",
            false,
            false,
            false,
            8000u32 + u32(k),
            true,
        );
        if nid == 0u64 { return 2; }
        btn_ids.push(nid);
        k += 1;
    }

    // Mount 2 children inside `hidden_group` and hide the group before initial layout
    let h_child = tree.mount_child_node(
        zui_core.ScopeHandle.invalid(),
        hidden_group.node_id,
        zui_controls.ControlKind.Button,
        "Sec px-8 py-4",
        zui_style.DynamicStyleParams.with_size(80.0, 26.0),
        "隐藏项",
        "隐藏项",
        false,
        false,
        false,
        8900u32,
        true,
    );
    if h_child == 0u64 { return 3; }
    if !tree.set_node_hidden(hidden_group.node_id, true) { return 4; }

    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);
    var styles = zui_style.StyleRegistry.new();
    let dark = zui_style.Theme.dark();
    let light = zui_style.Theme.light();
    let hc_dark = zui_style.Theme.high_contrast_dark();
    var fonts = zui_text.FontRegistry.with_procedural_fallback();
    let provider = zui_text.UnicodeProvider.builtin();

    // Visible nodes: root + container + 50 buttons = 52 (hidden_group + h_child excluded!)
    zui_controls.layout_controls(tree~, env^, styles~, dark^, fonts~, provider^);
    if !tree.has_valid_style_pass || tree.last_style_evals != 52 || tree.last_style_token_copies != 0 {
        return 5;
    }

    // 1. Static `update_styles_for_paint` right after `layout_controls`: 0 evals, 0 cache hits, 0 token copies!
    let hits0 = styles.cache_hits();
    zui_controls.update_styles_for_paint(tree~, env^, styles~, dark^);
    if styles.cache_hits() != hits0 || tree.last_style_evals != 0 || tree.last_style_token_copies != 0 {
        return 6;
    }

    // Viewport-only resize does NOT invalidate logical ZSS styles!
    let env_resized = zui_abi.LayoutEnv.desktop(1024.0, 768.0, 1.0, 2u64);
    zui_controls.update_styles_for_paint(tree~, env_resized^, styles~, dark^);
    if styles.cache_hits() != hits0 || tree.last_style_evals != 0 || tree.last_style_token_copies != 0 {
        return 7;
    }

    // 2. Hover 1 node -> ONLY 1 eval & 1 cache hit (NOT 52)!
    let nid0 = btn_ids.as_slice()[0];
    let idx0 = tree.find_index_by_node_id(nid0);
    let bg_idle0 = tree.nodes.as_slice()[idx0].resolved_style.bg_color;
    let hits_b_hov = styles.cache_hits();
    if !tree.set_node_hovered(nid0, true) { return 8; }
    zui_controls.update_styles_for_paint(tree~, env^, styles~, dark^);
    if styles.cache_hits() - hits_b_hov != 1u64 || tree.last_style_evals != 1 || tree.last_style_token_copies != 0 {
        return 9;
    }
    let bg_hov0 = tree.nodes.as_slice()[idx0].resolved_style.bg_color;
    if zui_style.linear_rgba_approx_eq(bg_idle0, bg_hov0, 0.001) { return 10; }
    if !zui_style.linear_rgba_approx_eq(bg_hov0, dark.line.default_shade(), 0.01) { return 11; }

    // 3. Focus 1 node via FocusManager -> ONLY 1 eval & 1 cache hit!
    var focus = zui_controls.FocusManager.new();
    let nid1 = btn_ids.as_slice()[1];
    let idx1 = tree.find_index_by_node_id(nid1);
    let bd_idle1 = tree.nodes.as_slice()[idx1].resolved_style.border_color;
    let hits_b_foc = styles.cache_hits();
    if !focus.focus_node(tree~, nid1) { return 12; }
    zui_controls.update_styles_for_paint(tree~, env^, styles~, dark^);
    if styles.cache_hits() - hits_b_foc != 1u64 || tree.last_style_evals != 1 || tree.last_style_token_copies != 0 {
        return 13;
    }
    let bd_foc1 = tree.nodes.as_slice()[idx1].resolved_style.border_color;
    if zui_style.linear_rgba_approx_eq(bd_idle1, bd_foc1, 0.01) { return 14; }
    if !zui_style.linear_rgba_approx_eq(bd_foc1, dark.main.default_shade(), 0.01) { return 15; }

    // 4. Disable 1 node -> ONLY 1 eval & 1 cache hit!
    let nid2 = btn_ids.as_slice()[2];
    let idx2 = tree.find_index_by_node_id(nid2);
    let hits_b_dis = styles.cache_hits();
    if !tree.set_node_disabled(nid2, true) { return 16; }
    zui_controls.update_styles_for_paint(tree~, env^, styles~, dark^);
    if styles.cache_hits() - hits_b_dis != 1u64 || tree.last_style_evals != 1 || tree.last_style_token_copies != 0 {
        return 17;
    }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[idx2].resolved_style.bg_color, dark.muted.default_shade(), 0.01) {
        return 18;
    }

    // 5. Global invalidation: dark -> light theme refreshes all 52 visible nodes!
    let hits_b_theme = styles.cache_hits();
    zui_controls.update_styles_for_paint(tree~, env^, styles~, light^);
    if styles.cache_hits() - hits_b_theme != 52u64 || tree.last_style_evals != 52 {
        return 19;
    }
    let idx3 = tree.find_index_by_node_id(btn_ids.as_slice()[3]);
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[idx3].resolved_style.bg_color, light.fore.default_shade(), 0.01) {
        return 20;
    }

    // 6. Global invalidation: high_contrast toggle refreshes all 52 visible nodes!
    var env_hc = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 3u64);
    env_hc.high_contrast = zui_abi.HighContrast.Forced;
    let hits_b_hc = styles.cache_hits();
    zui_controls.update_styles_for_paint(tree~, env_hc^, styles~, hc_dark^);
    if styles.cache_hits() - hits_b_hc != 52u64 || tree.last_style_evals != 52 {
        return 21;
    }

    // 7. Hidden subtree unhidden after theme/HC switch: evaluates ONLY the 2 unhidden nodes (NOT all 54!)
    //    (First-ever evaluation of these 2 nodes may populate StyleRegistry cache misses, so check total lookups == 2!)
    let h_idx = tree.find_index_by_node_id(h_child);
    let lookups_b_unhide = styles.cache_hits() + styles.cache_misses();
    if !tree.set_node_hidden(hidden_group.node_id, false) { return 22; }
    zui_controls.update_styles_for_paint(tree~, env_hc^, styles~, hc_dark^);
    let lookups_a_unhide = styles.cache_hits() + styles.cache_misses();
    if lookups_a_unhide - lookups_b_unhide != 2u64 || tree.last_style_evals != 2 {
        return 23;
    }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[h_idx].resolved_style.bg_color, hc_dark.fore.default_shade(), 0.01) {
        return 24;
    }

    // 8. Tiny cache capacity (`max_entries = 2`, forcing heavy FIFO eviction) + `StyleRegistry` rule mutation:
    //    NO raw cache indices are held on ControlNode, so eviction & rule updates work 100% safely!
    var tiny_styles = zui_style.StyleRegistry.with_cache_capacity(2);
    if !tiny_styles.add_rule("accent-pill", "bg-ok tx-back") { return 25; }
    let rev_before = tiny_styles.rules_rev();
    if !tree.set_node_style_tokens(nid0, "accent-pill px-8 py-4") { return 26; }
    zui_controls.update_styles_for_paint(tree~, env^, tiny_styles~, light^);
    if tree.last_style_evals != 54 { return 27; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[idx0].resolved_style.bg_color, light.ok.default_shade(), 0.01) {
        return 28;
    }

    // Force multiple evictions in tiny_styles (capacity=2) with unrelated tokens
    let _ = tiny_styles.parse_cached_index("bg-warn px-2");
    let _ = tiny_styles.parse_cached_index("bg-err px-4");
    let _ = tiny_styles.parse_cached_index("bg-main px-6");

    // Static repaint after eviction STILL does 0 evals & uses node's own resolved_style safely!
    let hits_after_evict = tiny_styles.cache_hits();
    let misses_after_evict = tiny_styles.cache_misses();
    zui_controls.update_styles_for_paint(tree~, env^, tiny_styles~, light^);
    if tiny_styles.cache_hits() != hits_after_evict || tiny_styles.cache_misses() != misses_after_evict || tree.last_style_evals != 0 {
        return 29;
    }

    // Mutate rule `accent-pill` -> `bg-err tx-back`: bumps `rules_rev()` -> global invalidation refreshes all 54 nodes cleanly!
    if !tiny_styles.add_rule("accent-pill", "bg-err tx-back") { return 30; }
    if tiny_styles.rules_rev() <= rev_before { return 31; }
    zui_controls.update_styles_for_paint(tree~, env^, tiny_styles~, light^);
    if tree.last_style_evals != 54 { return 32; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[idx0].resolved_style.bg_color, light.err.default_shade(), 0.01) {
        return 33;
    }

    return 0;
}

// Test 28 (W1 Round-20 Regression — Distinct StyleRegistry Instances with Identical `rules_rev()`):
//   - Two separate `StyleRegistry.new()` instances `A` (`"accent-pill" -> "bg-ok tx-back"`) and
//     `B` (`"accent-pill" -> "bg-err tx-back"`) share the exact same `rules_rev()`, yet MUST NOT
//     cross-contaminate cached styles across `update_styles_for_paint` OR `layout_controls`!
pub fn test_w1_switch_same_version_distinct_style_registries_invalidates_paint_and_layout() -> i32 {
    var styles_a = zui_style.StyleRegistry.new();
    var styles_b = zui_style.StyleRegistry.new();
    if !styles_a.add_rule("accent-pill", "bg-ok tx-back") { return 1; }
    if !styles_b.add_rule("accent-pill", "bg-err tx-back") { return 2; }
    if styles_a.rules_rev() != styles_b.rules_rev() { return 3; }
    if styles_a.identity_stamp().eq(styles_b.identity_stamp()) { return 4; }

    // Explicit distinct registry IDs also produce distinct stamps even with identical rules!
    let id_reg_1 = zui_style.StyleRegistry.new_with_id(1u64);
    let id_reg_2 = zui_style.StyleRegistry.new_with_id(2u64);
    if id_reg_1.identity_stamp().eq(id_reg_2.identity_stamp()) { return 5; }

    let root = zui_abi.RootId.new(280u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let btn = u.btn("accent-pill px-8 py-4", "徽章", 1u32);
    var tree = u.finish_build(btn) match {
        .ok(t) => t,
        .err(_) => { return 6; }
    };
    let bidx = tree.find_index_by_node_id(btn.node_id);
    if bidx < 0 { return 7; }

    let env = zui_abi.LayoutEnv.desktop(400.0, 200.0, 1.0, 1u64);
    let light = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_procedural_fallback();
    let provider = zui_text.UnicodeProvider.builtin();

    // 1. Initial layout with registry A -> resolves `bg-ok`
    zui_controls.layout_controls(tree~, env^, styles_a~, light^, fonts~, provider^);
    if tree.last_style_evals != 1 { return 8; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.ok.default_shade(), 0.01) {
        return 9;
    }

    // 2. Switch to registry B (same `rules_rev()`!) and call `update_styles_for_paint` WITHOUT manual dirtying:
    //    MUST immediately invalidate & resolve `bg-err`!
    zui_controls.update_styles_for_paint(tree~, env^, styles_b~, light^);
    if tree.last_style_evals != 1 { return 10; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.err.default_shade(), 0.01) {
        return 11;
    }

    // 3. Subsequent static `update_styles_for_paint` with B -> 0 evals, 0 cache hits, stays `bg-err`!
    let b_hits_before = styles_b.cache_hits();
    zui_controls.update_styles_for_paint(tree~, env^, styles_b~, light^);
    if tree.last_style_evals != 0 || styles_b.cache_hits() != b_hits_before { return 12; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.err.default_shade(), 0.01) {
        return 13;
    }

    // 4. Switch back from B to A via `update_styles_for_paint` -> immediately returns to `bg-ok`!
    zui_controls.update_styles_for_paint(tree~, env^, styles_a~, light^);
    if tree.last_style_evals != 1 { return 14; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.ok.default_shade(), 0.01) {
        return 15;
    }

    // 5. Switch directly from A to B via `layout_controls` alone -> immediately updates to `bg-err`!
    zui_controls.layout_controls(tree~, env^, styles_b~, light^, fonts~, provider^);
    if tree.last_style_evals != 1 { return 16; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.err.default_shade(), 0.01) {
        return 17;
    }

    // 6. Switch directly back from B to A via `layout_controls` alone -> immediately returns to `bg-ok`!
    zui_controls.layout_controls(tree~, env^, styles_a~, light^, fonts~, provider^);
    if tree.last_style_evals != 1 { return 18; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[bidx].resolved_style.bg_color, light.ok.default_shade(), 0.01) {
        return 19;
    }

    return 0;
}

// Test 29 (W1 Round-22 Rule-Driven Relayout Coalescing & Encapsulation):
//   - `prepare_styles_and_layout_for_paint` runs `update_styles_for_paint` FIRST and coalesces layout:
//     * Cold mount: 1 layout pass with ZERO double style evaluations!
//     * Layout-affecting rule switch (`Act`: `min-w-96 bg-ok` -> `min-w-160 bg-ok`, same `rules_rev()`):
//       triggers EXACTLY 1 relayout (`did_layout == true`, `style_triggered_relayout == true`),
//       updates `rect.w` to `160.0` and shifts sibling right immediately, with ZERO double style evaluations!
//     * Pure color rule switch (`Act`: `min-w-160 bg-ok` -> `min-w-160 bg-err`, same `rules_rev()`):
//       `PaintOnly` diff -> `did_layout == false`, `style_triggered_relayout == false`, ZERO extra layout!
//     * Static repeat frame -> 0 evals, 0 cache hits, 0 token copies, 0 layout runs!
pub fn test_w1_prepare_styles_and_layout_coalescing_and_encapsulation() -> i32 {
    var reg_a = zui_style.StyleRegistry.new();
    var reg_b = zui_style.StyleRegistry.new();
    var reg_c = zui_style.StyleRegistry.new();
    if !reg_a.define_recipe("Act", "min-w-96 bg-ok") { return 1; }
    if !reg_b.define_recipe("Act", "min-w-160 bg-ok") { return 2; }
    if !reg_c.define_recipe("Act", "min-w-160 bg-err") { return 3; }
    if reg_a.rules_rev() != reg_b.rules_rev() || reg_b.rules_rev() != reg_c.rules_rev() { return 4; }

    let root = zui_abi.RootId.new(290u64, 1u64);
    var u = zui_controls.UiBuilder.begin(root, 1u64);
    let btn_save = u.btn("Act px-10 py-6", "保存设置", 1u32);
    let btn_undo = u.btn("Sec px-10 py-6", "撤销", 2u32);
    let row = u.row2("p-8 gap-8", btn_save, btn_undo);
    var tree = u.finish_build(row) match {
        .ok(t) => t,
        .err(_) => { return 5; }
    };
    let sidx = tree.find_index_by_node_id(btn_save.node_id);
    let uidx = tree.find_index_by_node_id(btn_undo.node_id);
    if sidx < 0 || uidx < 0 { return 6; }
    // Verify read-only dirty helper before first pass
    if !tree.node_is_style_dirty(sidx) || !tree.nodes.as_slice()[sidx].is_style_dirty() { return 7; }

    let env = zui_abi.LayoutEnv.desktop(560.0, 200.0, 1.0, 1u64);
    let light = zui_style.Theme.light();
    var fonts = zui_text.FontRegistry.with_procedural_fallback();
    let provider = zui_text.UnicodeProvider.builtin();
    let total_nodes = tree.node_count();

    // 1. Cold mount via `prepare_styles_and_layout_for_paint`: 1 layout, 0 double style evals!
    let lookups_a0 = reg_a.cache_hits() + reg_a.cache_misses();
    let p1 = zui_controls.prepare_styles_and_layout_for_paint(tree~, env^, reg_a~, light^, fonts~, provider^);
    let lookups_a1 = reg_a.cache_hits() + reg_a.cache_misses();
    if !p1.did_layout || p1.style_triggered_relayout { return 8; }
    if p1.style_evals != total_nodes || lookups_a1 - lookups_a0 != u64(total_nodes) { return 9; }
    if tree.node_is_style_dirty(sidx) || tree.nodes.as_slice()[sidx].is_style_dirty() { return 10; }
    let w1 = tree.nodes.as_slice()[sidx].rect.w;
    let ux1 = tree.nodes.as_slice()[uidx].rect.x;
    if zui_abi.f64_abs(w1 - 96.0) > 0.5 { return 11; }

    // 2. Static repeat with Registry A -> 0 evals, 0 cache hits, 0 token copies, 0 layout!
    let hits_a_static = reg_a.cache_hits();
    let p_static = zui_controls.prepare_styles_and_layout_for_paint(tree~, env^, reg_a~, light^, fonts~, provider^);
    if p_static.did_layout || p_static.style_triggered_relayout || p_static.style_evals != 0 { return 12; }
    if reg_a.cache_hits() != hits_a_static || tree.last_style_token_copies != 0 { return 13; }

    // 3. Switch to Registry B (`Act = min-w-160 bg-ok`, same `rules_rev()`!) WITHOUT manual `layout_dirty = true`:
    //    MUST detect `Layout` diff, run EXACTLY 1 relayout, update `rect.w == 160.0`, shift sibling right,
    //    and perform ZERO double style evaluations!
    if tree.layout_dirty { return 14; }
    let lookups_b0 = reg_b.cache_hits() + reg_b.cache_misses();
    let p2 = zui_controls.prepare_styles_and_layout_for_paint(tree~, env^, reg_b~, light^, fonts~, provider^);
    let lookups_b1 = reg_b.cache_hits() + reg_b.cache_misses();
    if !p2.did_layout || !p2.style_triggered_relayout || !tree.last_style_triggered_relayout { return 15; }
    if p2.style_evals != total_nodes || lookups_b1 - lookups_b0 != u64(total_nodes) { return 16; }
    if tree.layout_dirty { return 17; }
    let w2 = tree.nodes.as_slice()[sidx].rect.w;
    let ux2 = tree.nodes.as_slice()[uidx].rect.x;
    if zui_abi.f64_abs(w2 - 160.0) > 0.5 { return 18; }
    if zui_abi.f64_abs((ux2 - ux1) - 64.0) > 1.0 { return 19; }

    // 4. Switch to Registry C (`Act = min-w-160 bg-err`, same `rules_rev()`, pure color `PaintOnly`!):
    //    MUST update color, keep `rect.w == 160.0`, and trigger ZERO layout (`did_layout == false`)!
    let lookups_c0 = reg_c.cache_hits() + reg_c.cache_misses();
    let p3 = zui_controls.prepare_styles_and_layout_for_paint(tree~, env^, reg_c~, light^, fonts~, provider^);
    let lookups_c1 = reg_c.cache_hits() + reg_c.cache_misses();
    if p3.did_layout || p3.style_triggered_relayout || tree.layout_dirty { return 20; }
    if p3.style_evals != total_nodes || lookups_c1 - lookups_c0 != u64(total_nodes) { return 21; }
    if zui_abi.f64_abs(tree.nodes.as_slice()[sidx].rect.w - 160.0) > 0.5 { return 22; }
    if !zui_style.linear_rgba_approx_eq(tree.nodes.as_slice()[sidx].resolved_style.bg_color, light.err.default_shade(), 0.01) {
        return 23;
    }

    // 5. Static repeat with Registry C -> 0 evals, 0 cache hits, 0 misses, 0 token copies, 0 layout!
    let hits_c_static = reg_c.cache_hits();
    let misses_c_static = reg_c.cache_misses();
    let p4 = zui_controls.prepare_styles_and_layout_for_paint(tree~, env^, reg_c~, light^, fonts~, provider^);
    if p4.did_layout || p4.style_triggered_relayout || p4.style_evals != 0 { return 24; }
    if reg_c.cache_hits() != hits_c_static || reg_c.cache_misses() != misses_c_static { return 25; }
    if tree.last_style_evals != 0 || tree.last_style_token_copies != 0 { return 26; }

    return 0;
}

pub fn test_jl02_single_frame_draw_list_mixed_ui_and_mono_prepare_draw_list_glyphs() -> i32 {
    var fonts = zui_text.FontRegistry.with_procedural_fallback();
    let provider = zui_text.UnicodeProvider.builtin();
    var cache = zui_text.GlyphRasterCache.new(1048576);

    var ui_style = zui_abi.TextStyle.default_body();
    ui_style.font_size = 16.0;
    ui_style.line_height = 22.0;

    let mono_style = ui_style.with_font_family(zui_abi.FontFamily.Mono);

    // Lay out identical string "abc" at identical 16px size under BOTH Ui and Mono in the SAME FontRegistry.
    let ui_para = zui_text.layout_paragraph("abc", 1u64, ui_style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);
    let mono_para = zui_text.layout_paragraph("abc", 2u64, mono_style, 400.0, zui_abi.TextDirection.Ltr, fonts~, provider^);

    if ui_para.glyphs.len() != 3 || mono_para.glyphs.len() != 3 { return 1; }
    let f_ui = ui_para.glyphs.as_slice()[0].font;
    let f_mono = mono_para.glyphs.as_slice()[0].font;
    if !f_ui.is_valid() || !f_mono.is_valid() { return 2; }
    // Ui and Mono MUST resolve to distinct FontFaceIds!
    if f_ui.eq(f_mono) { return 3; }
    if !zui_abi.font_family_eq(fonts.face_font_family(f_ui), zui_abi.FontFamily.Ui) { return 4; }
    if !zui_abi.font_family_eq(fonts.face_font_family(f_mono), zui_abi.FontFamily.Mono) { return 5; }

    // Record BOTH runs into ONE DrawList and prepare ALL glyphs in ONE prepare_draw_list_glyphs pass!
    var dl = zui_2d.DrawList.new();
    let col = zui_abi.LinearRgba.from_straight(1.0f32, 1.0f32, 1.0f32, 1.0f32);
    dl.append_glyph_run(zui_abi.PointF.new(10.0, 20.0), ui_para.glyphs.as_slice(), col);
    dl.append_glyph_run(zui_abi.PointF.new(10.0, 50.0), mono_para.glyphs.as_slice(), col);

    let prepared = zui_controls.prepare_draw_list_glyphs(dl~, 1.0, fonts~, cache~);
    // 3 glyphs ('a','b','c') x 2 distinct families = 6 distinct masks & 6 distinct cache entries (ZERO collision!)
    if prepared != 6 { return 6; }
    if dl.masks.len() != 6 { return 7; }
    if cache.len() != 6 || cache.miss_count() != 6u64 || cache.hit_count() != 0u64 { return 8; }

    let q4 = zui_abi.quantize_glyph_pixel_size_q4(16.0);
    var gi: i64 = 0;
    while gi < 3 {
        let gu = ui_para.glyphs.as_slice()[gi];
        let gm = mono_para.glyphs.as_slice()[gi];
        let idx_u = dl.find_mask_index(gu.font, gu.glyph_id, q4);
        let idx_m = dl.find_mask_index(gm.font, gm.glyph_id, q4);
        if idx_u < 0 || idx_m < 0 || idx_u == idx_m { return 9; }
        if !dl.masks.as_slice()[idx_u].font.eq(f_ui) { return 10; }
        if !dl.masks.as_slice()[idx_m].font.eq(f_mono) { return 11; }
        gi += 1;
    }

    // Second frame with same DrawList shape hits all 6 entries from cache with ZERO extra misses.
    var dl2 = zui_2d.DrawList.new();
    dl2.append_glyph_run(zui_abi.PointF.new(10.0, 20.0), ui_para.glyphs.as_slice(), col);
    dl2.append_glyph_run(zui_abi.PointF.new(10.0, 50.0), mono_para.glyphs.as_slice(), col);
    let prepared2 = zui_controls.prepare_draw_list_glyphs(dl2~, 1.0, fonts~, cache~);
    if prepared2 != 6 { return 12; }
    if cache.hit_count() != 6u64 || cache.miss_count() != 6u64 { return 13; }

    // HiDPI 1.5x (24px) single pass populates 6 new physical-size entries (total 12) cleanly.
    var dl150 = zui_2d.DrawList.new();
    dl150.append_glyph_run(zui_abi.PointF.new(10.0, 20.0), ui_para.glyphs.as_slice(), col);
    dl150.append_glyph_run(zui_abi.PointF.new(10.0, 50.0), mono_para.glyphs.as_slice(), col);
    let prepared150 = zui_controls.prepare_draw_list_glyphs(dl150~, 1.5, fonts~, cache~);
    if prepared150 != 6 || cache.len() != 12 { return 14; }

    return 0;
}




