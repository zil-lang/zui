// Tests for zui_host: §5.6 TextSession, §5.7 Semantics, GM #2 Async Services, §6.5 Five-Lifecycle Recovery.

import std.string;
import zui_abi;
import zui_core;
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

pub fn test_scheduler_deadlines_budget_and_wake_timeout() -> i32 {
    var host = zui_host.HostDriver.new_headless(1u64, 800.0, 600.0, 1.0);
    host.mark_frame_presented();

    // 1. Clean idle step: no frame needed, no deadline armed, full idle timeout returned.
    let s0 = host.step(10000000u64, 16);
    if s0.needs_frame || s0.earliest_deadline_ns != 0u64 || s0.processed_events != 0 || s0.remaining_work != 0 {
        return 1;
    }
    if host.next_wake_timeout_ms(10000000u64, 100) != 100 { return 2; }
    if host.next_wake_timeout_ms(10000000u64, -1) != -1 { return 3; }

    // 2. Schedule two future deadlines (50ms and 20ms) -> earliest is 20ms; at 10ms neither fires.
    host.schedule_wake_at(50000000u64);
    host.schedule_wake_at(20000000u64);
    let s1 = host.step(10000000u64, 16);
    if s1.needs_frame || s1.earliest_deadline_ns != 20000000u64 || s1.processed_events != 0 {
        return 4;
    }
    if host.next_wake_timeout_ms(10000000u64, 100) != 10 { return 5; }
    if host.next_wake_timeout_ms(10000000u64, 5) != 5 { return 6; }
    if host.next_wake_timeout_ms(10000000u64, -1) != 10 { return 7; }

    // 3. Advance monotonic clock to 20ms -> 20ms timer fires, 50ms remains earliest future deadline.
    let s2 = host.step(20000000u64, 16);
    if !s2.needs_frame || s2.processed_events < 1 || s2.earliest_deadline_ns != 50000000u64 || !host.dirty_paint {
        return 8;
    }
    if !host.on_present_result(zui_host.PresentOutcome.Accepted) { return 9; }

    // Between 20ms and 50ms: strictly idle with 50ms deadline still armed.
    let s3 = host.step(30000000u64, 16);
    if s3.needs_frame || s3.earliest_deadline_ns != 50000000u64 { return 10; }
    if host.next_wake_timeout_ms(30000000u64, 100) != 20 { return 11; }

    // At 50ms: second timer fires and no future deadlines remain.
    let s4 = host.step(50000000u64, 16);
    if !s4.needs_frame || s4.earliest_deadline_ns != 0u64 || s4.processed_events < 1 { return 12; }
    if !host.on_present_result(zui_host.PresentOutcome.Accepted) { return 13; }

    // 4. Bounded budget_steps: 4 dirty targets with budget 2 processes 2 and leaves remaining_work == 2.
    host.scheduler.mark_target_dirty(101u64, zui_core.wake_paint());
    host.scheduler.mark_target_dirty(102u64, zui_core.wake_paint());
    host.scheduler.mark_target_dirty(103u64, zui_core.wake_paint());
    host.scheduler.mark_target_dirty(104u64, zui_core.wake_paint());

    let sb1 = host.step(60000000u64, 2);
    if !sb1.needs_frame || sb1.processed_events != 2 || sb1.remaining_work != 2 { return 14; }
    if host.next_wake_timeout_ms(60000000u64, 100) != 0 { return 15; }

    let sb2 = host.step(60000000u64, 10);
    if !sb2.needs_frame || sb2.processed_events < 2 || sb2.remaining_work != 0 { return 16; }

    // After accepting present, next step is cleanly idle.
    if !host.on_present_result(zui_host.PresentOutcome.Accepted) { return 17; }
    let s_idle = host.step(60000000u64, 10);
    if s_idle.needs_frame || s_idle.remaining_work != 0 || s_idle.processed_events != 0 { return 18; }
    return 0;
}

pub fn test_present_outcome_receipt_preserves_damage_on_rejection() -> i32 {
    let o_acc = zui_host.PresentOutcome.Accepted;
    let o_stale = zui_host.PresentOutcome.RejectedStaleSurface;
    let o_lost = zui_host.PresentOutcome.RejectedDeviceLost;
    let o_back = zui_host.PresentOutcome.DeferredBackpressure;
    if !o_acc.is_accepted() { return 1; }
    if o_stale.is_accepted() { return 2; }
    if o_lost.is_accepted() { return 3; }
    if o_back.is_accepted() { return 4; }
    if !o_stale.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 5; }
    if o_acc.eq(zui_host.PresentOutcome.DeferredBackpressure) { return 6; }

    var host = zui_host.HostDriver.new_headless(1u64, 640.0, 480.0, 1.0);
    // Initial host has dirty_layout and dirty_paint set.
    if !host.dirty_paint || !host.dirty_layout { return 7; }

    // RejectedStaleSurface MUST NOT clear dirty_paint or dirty_layout!
    if host.on_present_result(zui_host.PresentOutcome.RejectedStaleSurface) { return 8; }
    if !host.dirty_paint || !host.dirty_layout { return 9; }

    // RejectedDeviceLost MUST NOT clear dirty_paint or dirty_layout!
    if host.on_present_result(zui_host.PresentOutcome.RejectedDeviceLost) { return 10; }
    if !host.dirty_paint || !host.dirty_layout { return 11; }

    // DeferredBackpressure MUST preserve dirty_paint AND arm pending_wake so loop retries!
    host.pending_wake = false;
    if host.on_present_result(zui_host.PresentOutcome.DeferredBackpressure) { return 12; }
    if !host.dirty_paint || !host.pending_wake { return 13; }
    if host.next_wake_timeout_ms(1000u64, 100) != 0 { return 14; }

    // Next step MUST still demand a frame because damage was preserved!
    let retry_step = host.step(1000u64, 16);
    if !retry_step.needs_frame { return 15; }

    // Only Accepted clears dirty flags & pending_wake!
    if !host.on_present_result(zui_host.PresentOutcome.Accepted) { return 16; }
    if host.dirty_paint || host.dirty_layout || host.pending_wake { return 17; }
    let idle_step = host.step(1000u64, 16);
    if idle_step.needs_frame { return 18; }
    return 0;
}

pub fn test_present_receipt_stale_env_and_partial_dirty_coverage() -> i32 {
    let o_stale_env = zui_host.PresentOutcome.RejectedStaleEnv;
    if o_stale_env.is_accepted() { return 1; }
    if !o_stale_env.eq(zui_host.PresentOutcome.RejectedStaleEnv) { return 2; }
    if o_stale_env.eq(zui_host.PresentOutcome.RejectedStaleSurface) { return 3; }

    var host = zui_host.HostDriver.new_headless(1u64, 640.0, 480.0, 1.0);
    if host.env.rev != 1u64 || host.layout_dirty_rev != 1u64 || host.paint_dirty_rev != 1u64 { return 4; }

    // Viewport change advances env.rev -> 2 and bumps layout/paint dirty revisions.
    host.on_viewport_changed(900.0, 600.0, 1.0);
    if host.env.rev != 2u64 || host.layout_dirty_rev != 2u64 || host.paint_dirty_rev != 2u64 { return 5; }
    if !host.dirty_layout || !host.dirty_paint || !host.pending_wake { return 6; }

    // 1. Late/stale env_rev == 1 accepted receipt MUST be rejected and preserve ALL dirty flags!
    let stale_env_rcpt = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 1u64, 1u64, 1u64, 1u64
    );
    if host.on_present_receipt(stale_env_rcpt) { return 7; }
    if !host.dirty_layout || !host.dirty_paint || !host.pending_wake { return 8; }
    if host.late_present_receipts != 1u64 { return 9; }

    // 2. Rejected stale-env receipt also increments late_present_receipts and preserves dirty flags.
    let rej_env_rcpt = zui_host.PresentReceipt.rejected(
        host.surface, host.device, 1u64, 2u64, zui_host.PresentOutcome.RejectedStaleEnv
    );
    if host.on_present_receipt(rej_env_rcpt) { return 10; }
    if !host.dirty_layout || !host.dirty_paint || !host.pending_wake { return 11; }
    if host.late_present_receipts != 2u64 { return 12; }

    // 3. Stale surface receipt MUST be rejected and preserve dirty flags.
    let wrong_surf = zui_abi.SurfaceId.new(1u64, 99u64);
    let stale_surf_rcpt = zui_host.PresentReceipt.accepted(
        wrong_surf, host.device, 2u64, 3u64, 2u64, 2u64
    );
    if host.on_present_receipt(stale_surf_rcpt) { return 13; }
    if !host.dirty_layout || !host.dirty_paint || !host.pending_wake { return 14; }
    if host.late_present_receipts != 3u64 { return 15; }

    // 4. Same env_rev == 2, but newer layout_dirty_rev == 3 while receipt only covered layout_rev == 2!
    host.mark_layout_dirty();
    if host.layout_dirty_rev != 3u64 || host.paint_dirty_rev != 3u64 { return 16; }

    let partial_rcpt = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 2u64, 4u64, 2u64, 3u64
    );
    if !host.on_present_receipt(partial_rcpt) { return 17; }
    // Newer dirty_layout MUST remain true, and pending_wake MUST stay true because dirty_layout is still set!
    if !host.dirty_layout || host.dirty_paint || !host.pending_wake { return 18; }
    if host.last_presented_env_rev != 2u64 || host.last_presented_output_seq != 4u64 { return 19; }

    // 5. Same env_rev == 2 with newer paint_dirty_rev == 4 while receipt covers layout 3 but only paint 3.
    host.mark_paint_dirty();
    if host.paint_dirty_rev != 4u64 { return 20; }
    let partial_paint_rcpt = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 2u64, 5u64, 3u64, 3u64
    );
    if !host.on_present_receipt(partial_paint_rcpt) { return 21; }
    if host.dirty_layout || !host.dirty_paint || !host.pending_wake { return 22; }

    // 6. Full coverage receipt (env_rev == 2, layout >= 3, paint >= 4) clears ALL 3 flags!
    let full_rcpt = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 2u64, 6u64, host.layout_dirty_rev, host.paint_dirty_rev
    );
    if !host.on_present_receipt(full_rcpt) { return 23; }
    if host.dirty_layout || host.dirty_paint || host.pending_wake { return 24; }
    if host.last_presented_env_rev != 2u64 || host.last_presented_output_seq != 6u64 { return 25; }
    return 0;
}

pub fn test_r6_monotonic_receipt_order_and_late_rejection_isolation() -> i32 {
    var host = zui_host.HostDriver.new_headless(1u64, 640.0, 480.0, 1.0);
    // Capture env_rev=1 candidate before resize.
    let cand_rev1 = zui_host.PresentCandidate.capture(host^, 1u64);

    // Resize -> env_rev = 2.
    host.on_viewport_changed(900.0, 600.0, 1.0);
    // Old env_rev=1 candidate MUST fail pre-submit validation!
    if !host.validate_present_candidate(cand_rev1).eq(zui_host.PresentOutcome.RejectedStaleEnv) {
        return 1;
    }

    // Build seq 11 accepted receipt, mark paint dirty, then build seq 12 accepted receipt.
    let r11 = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 2u64, 11u64, host.layout_dirty_rev, host.paint_dirty_rev
    );
    host.mark_paint_dirty();
    let r12 = zui_host.PresentReceipt.accepted(
        host.surface, host.device, 2u64, 12u64, host.layout_dirty_rev, host.paint_dirty_rev
    );

    // Deliver seq 12 FIRST -> accepted, clears all dirty flags, watermark becomes 12!
    if !host.on_present_receipt(r12) { return 2; }
    if host.dirty_layout || host.dirty_paint || host.pending_wake { return 3; }
    if host.last_presented_output_seq != 12u64 { return 4; }

    // Deliver out-of-order seq 11 AFTER seq 12 -> MUST return false, MUST NOT regress watermark to 11!
    if host.on_present_receipt(r11) { return 5; }
    if host.last_presented_output_seq != 12u64 { return 6; }
    if host.dirty_layout || host.dirty_paint || host.pending_wake { return 7; }
    if host.late_present_receipts != 1u64 { return 8; }

    // Deliver duplicate seq 12 -> MUST return false and keep clean state!
    if host.on_present_receipt(r12) { return 9; }
    if host.last_presented_output_seq != 12u64 || host.late_present_receipts != 2u64 { return 10; }

    // Deliver late rev 1 rejection AFTER rev 2 is clean -> MUST NOT re-dirty rev 2's dirty_paint!
    let late_rej_rev1 = cand_rev1.into_receipt(zui_host.PresentOutcome.RejectedStaleEnv);
    if host.on_present_receipt(late_rej_rev1) { return 11; }
    if host.dirty_paint || host.dirty_layout || host.pending_wake { return 12; }
    if host.late_present_receipts != 3u64 { return 13; }

    // Deliver late rev 1 DeferredBackpressure -> STILL belongs to old env_rev 1, MUST NOT re-dirty rev 2!
    let late_bp_rev1 = cand_rev1.into_receipt(zui_host.PresentOutcome.DeferredBackpressure);
    if host.on_present_receipt(late_bp_rev1) { return 14; }
    if host.dirty_paint || host.dirty_layout || host.pending_wake { return 15; }
    if host.late_present_receipts != 4u64 { return 16; }

    // Current env_rev=2 strictly newer seq 13 DeferredBackpressure DOES arm retry cleanly.
    let cur_bp = zui_host.PresentReceipt.rejected(
        host.surface, host.device, 2u64, 13u64, zui_host.PresentOutcome.DeferredBackpressure
    );
    if host.on_present_receipt(cur_bp) { return 17; }
    if !host.dirty_paint || !host.pending_wake { return 18; }
    return 0;
}

pub fn test_r25_async_clipboard_overcap_prequeue_rejection_and_empty_string() -> i32 {
    var host = zui_host.HostDriver.new_with_caps(
        1u64, 800.0, 600.0, 1.0, zui_abi.HostCapabilities.desktop_win32()
    );
    let tok = host.mint_gesture_token(1000u64);
    let max_cap = zui_host.service_max_payload_bytes(); // 1,048,576 (1 MiB)
    if max_cap != 1048576 { return 1; }

    // 1. Over-cap 1,048,577-byte ASCII write MUST be rejected BEFORE queueing (pending_count == 0, NOT queued as "")!
    var over_cap: Vec<u8> = Vec.new();
    let _ = over_cap.reserve(1048577);
    var i: i64 = 0;
    while i < 1048577 {
        over_cap.push(65u8);
        i += 1;
    }
    let r_over = host.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText, tok, 10u64, 1u32, 1u64, over_cap.as_slice(),
    );
    let over_rej = r_over.status match { zui_host.ServiceStatus.PayloadTooLarge => true, _ => false };
    if !over_rej { return 2; }
    if host.services.pending_count() != 0 || host.services.entries.len() != 0 { return 3; }

    // 2. Intentional empty string "" (0 bytes) write MUST be accepted cleanly!
    let r_empty = host.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText, tok, 10u64, 1u32, 1u64, "",
    );
    let empty_pend = r_empty.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !empty_pend { return 4; }
    if host.services.pending_count() != 1 || host.services.entries.len() != 1 { return 5; }
    if string.byte_len(host.services.entries.as_slice()[0].payload^) != 0 { return 6; }
    if !host.services.fulfill(r_empty.ticket, "", true) { return 7; }
    if host.services.pending_count() != 0 { return 8; }

    // 3. Exact 1,048,576-byte (1 MiB) write MUST be accepted cleanly with full payload preserved!
    let exact_slice = over_cap.as_slice()[0..1048576];
    let r_exact = host.services.submit_request(
        zui_host.ServiceKind.ClipboardWriteText, tok, 10u64, 1u32, 1u64, exact_slice,
    );
    let exact_pend = r_exact.status match { zui_host.ServiceStatus.Pending => true, _ => false };
    if !exact_pend { return 9; }
    if host.services.pending_count() != 1 { return 10; }
    if string.byte_len(host.services.entries.as_slice()[1].payload^) != 1048576 { return 11; }
    if !host.services.fulfill(r_exact.ticket, "", true) { return 12; }
    if host.services.pending_count() != 0 { return 13; }

    // 4. Over-cap fulfill (1,048,577 bytes) on pending read MUST fail with PayloadTooLarge (never Fulfilled as "")!
    let r_read = host.services.submit_request(
        zui_host.ServiceKind.ClipboardReadText, tok, 10u64, 1u32, 1u64, "",
    );
    if host.services.fulfill(r_read.ticket, over_cap.as_slice(), true) { return 14; }
    let read_over_st = host.services.poll_status(r_read.ticket) match {
        zui_host.ServiceStatus.PayloadTooLarge => true,
        _ => false,
    };
    if !read_over_st { return 15; }
    host.services.read_fulfilled_bytes(r_read.ticket) match {
        Option.None() => {}
        Option.Some(_) => { return 16; }
    };
    return 0;
}
