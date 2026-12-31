// Tests for zui_host: §5.6 TextSession, §5.7 Semantics, GM #2 Async Services, §6.5 Five-Lifecycle Recovery.

import std.string;
import zui_abi;
import lib as zui_host;

pub fn test_text_session_chinese_ime_and_surface_host_recovery() -> i32 {
    // v0.6.2 §6.5 exact recovery scenario:
    // Committed "北", composing "京", surface destroyed, host_view swapped, late write on old session rejected!
    var host = zui_host.HostDriver.new_headless(1u64, 800.0, 600.0, 1.5);
    let binding = zui_abi.BindingId.new(host.root, 42u32, 1u64, 1u64);
    let sess1 = host.mint_text_session_id(42u32);
    var ts = zui_host.TextSession.open(sess1, binding, "北", 1u64, false);

    // Begin composing "京"
    let st1 = ts.set_preedit(sess1, 1u64, 1u64, "京", 3);
    let ok1 = st1 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !ok1 { return 1; }

    // 1) Destroy surface: committed "北" and active preedit "京" MUST survive!
    host.detach_surface();
    ts.on_surface_detached();
    if !ts.active || !ts.preedit_active { return 2; }
    if ts.committed_bytes().len() != 3 { return 3; }

    // 2) Swap host view & revoke old session: committed "北" survives, unconfirmed "京" NOT auto-committed!
    let _ = host.swap_host_view();
    ts.revoke();
    if ts.committed_bytes().len() != 3 || !ts.local_candidate_preserved { return 4; }

    // Late write arriving on old sess1 MUST be rejected!
    let late = ts.commit_preedit(sess1, 1u64, 2u64, "京");
    let rej = late match { zui_host.EditStatus.SessionRevoked => true, _ => false };
    if !rej { return 5; }

    // 3) Rebind new surface + new session on surviving editor and commit "京" -> "北京"
    let _ = host.attach_surface(800.0, 600.0, 1.5);
    let sess2 = host.mint_text_session_id(42u32);
    ts.rebind_session(sess2);
    let st2 = ts.commit_preedit(sess2, 1u64, 1u64, "京");
    let ok2 = st2 match { zui_host.EditStatus.Accepted => true, _ => false };
    if !ok2 || ts.committed_bytes().len() != 6 || ts.doc_rev != 2u64 { return 6; }

    // Duplicate req_seq ignored!
    let dup = ts.commit_preedit(sess2, 2u64, 1u64, "!");
    let dup_ok = dup match { zui_host.EditStatus.DuplicateIgnored => true, _ => false };
    if !dup_ok { return 7; }
    return 0;
}

pub fn test_utf16_offset_mapping_and_password_isolation() -> i32 {
    // v0.6.2 §5.6: "A😀中" -> after emoji: UTF-8=5, UTF-16=3, scalar=2.
    let s = "A😀中";
    if zui_host.utf16_to_utf8_byte(s, 3) != 5 { return 1; }
    if zui_host.utf8_byte_to_scalar(s, 5) != 2 { return 2; }
    // Splitting surrogate pair at UTF-16 offset 2 must be rejected (-1).
    if zui_host.utf16_to_utf8_byte(s, 2) != -1 { return 3; }

    // Password session must never expose plaintext in snapshot!
    let root = zui_abi.RootId.new(1u64, 1u64);
    let sess = zui_abi.SessionId.new(root, zui_abi.HostViewId.new(1u64, 1u64), 1u32, 1u64);
    let bind = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    let pw = zui_host.TextSession.open(sess, bind, "s3cr3t", 1u64, true);
    let snap = pw.snapshot();
    if string.byte_len(snap.surrounding_text^) != 0 { return 4; }
    return 0;
}

pub fn test_async_clipboard_gesture_and_revocation() -> i32 {
    // GM Rule #2: clipboard requires valid gesture token & async receipt; revoking discards late delivery.
    var host = zui_host.HostDriver.new_with_caps(
        1u64, 800.0, 600.0, 1.0, zui_abi.HostCapabilities.desktop_wayland()
    );
    // Without gesture -> DeniedNoGesture
    let no_g = host.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText,
        zui_abi.GestureToken.none(),
        10u64, 1u32, 1u64, "",
    );
    let denied = no_g.status match { zui_host.ServiceStatus.DeniedNoGesture => true, _ => false };
    if !denied { return 1; }

    // With valid gesture -> Pending -> Fulfilled
    let tok = host.mint_gesture_token(1000u64);
    let r1 = host.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText, tok, 10u64, 1u32, 1u64, "",
    );
    let pend = r1.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !pend { return 2; }
    if !host.services.fulfill(r1.ticket, "粘贴中文", true) { return 3; }
    host.services.read_fulfilled_bytes(r1.ticket) match {
        Option.Some(txt) => {
            if string.byte_len(txt^) != 12 { return 4; }
        }
        Option.None() => { return 5; }
    };

    // Second request revoked before completion -> late fulfill rejected!
    let r2 = host.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText, tok, 20u64, 2u32, 1u64, "",
    );
    host.services.revoke_owner(20u64);
    if host.services.fulfill(r2.ticket, "stale", true) { return 6; }
    return 0;
}

pub fn test_semantics_single_focus_and_incomplete_content_guard() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var tree = zui_host.SemanticsTree.new(root);
    let b1 = zui_abi.BindingId.new(root, 1u32, 1u64, 1u64);
    let b2 = zui_abi.BindingId.new(root, 2u32, 1u64, 1u64);

    var f1 = zui_host.SemanticsFlags.default_flags();
    f1.focusable = true; f1.focused = true;
    var f2 = zui_host.SemanticsFlags.default_flags();
    f2.focusable = true; f2.focused = true; f2.incomplete_content = true;

    tree.push_node(zui_host.SemanticsNode.new(1u64, b1, zui_host.SemanticsRole.Button, "按钮1", "", f1, zui_host.act_click(), 0u64));
    tree.push_node(zui_host.SemanticsNode.new(2u64, b2, zui_host.SemanticsRole.Button, "确认交易", "", f2, zui_host.act_click() | zui_host.act_cancel(), 0u64));
    let _ = tree.publish_snapshot();

    // Only node 2 may remain focused (single focus invariant!).
    if tree.nodes.as_slice()[0].flags.focused { return 1; }
    if !tree.nodes.as_slice()[1].flags.focused { return 2; }

    // IncompleteContent blocks Click but allows Cancel!
    let click_req = zui_host.SemanticsActionRequest {
        root: root, tree_gen: tree.tree_gen, node_id: 2u64, binding: b2,
        action_bit: zui_host.act_click(), item_key: zui_abi.ItemKey.invalid(),
    };
    let res1 = tree.validate_action(click_req);
    let blocked = res1 match { zui_host.SemanticsActionOutcome.RejectedIncompleteContent => true, _ => false };
    if !blocked { return 3; }

    let cancel_req = zui_host.SemanticsActionRequest {
        root: root, tree_gen: tree.tree_gen, node_id: 2u64, binding: b2,
        action_bit: zui_host.act_cancel(), item_key: zui_abi.ItemKey.invalid(),
    };
    let res2 = tree.validate_action(cancel_req);
    let allowed = res2 match { zui_host.SemanticsActionOutcome.Accepted => true, _ => false };
    if !allowed { return 4; }
    return 0;
}

pub fn test_cross_surface_pointer_and_idle_step_and_popup_anchor() -> i32 {
    var host = zui_host.HostDriver.new_headless(1u64, 400.0, 300.0, 1.0);
    // Down on surface gen 1, detach & reattach surface gen 2 -> Up MUST NOT activate!
    if !host.record_pointer_phase(zui_abi.PointerPhase.Down) { return 1; }
    host.detach_surface();
    let _ = host.attach_surface(400.0, 300.0, 1.0);
    if host.record_pointer_phase(zui_abi.PointerPhase.Up) { return 2; }
    if host.cancelled_pointer_sequences != 1 { return 3; }

    // Idle after presenting frame -> step().needs_frame MUST be false!
    host.mark_frame_presented();
    let step = host.step(1000u64, 100);
    if step.needs_frame { return 4; }

    // GM Rule #1 PopupAnchor at bottom-right flips above & slides inside parent surface!
    let anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(350.0, 270.0, 40.0, 24.0));
    let placed = host.open_popup(1u64, zui_abi.BindingId.new(host.root, 1u32, 1u64, 1u64), anchor, zui_abi.SizeF.new(120.0, 80.0));
    if placed.right() > 400.0 || placed.bottom() > 300.0 || placed.y >= 270.0 { return 5; }
    return 0;
}
