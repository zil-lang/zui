import lib as ts_bridge;
import zui_abi;
import zui_style;
import zui_host;

fn approx_eq(a: f64, b: f64, eps: f64) -> bool {
    return zui_abi.f64_abs(a - b) <= eps;
}

fn slice_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

pub fn test_support_level_audit_table_and_prop_schema() -> i32 {
    // Verify tag support classifications
    if !ts_bridge.support_level_eq(ts_bridge.tag_support_level(ts_bridge.PortableTag.Button), ts_bridge.SupportLevel.AsIs) { return 1; }
    if !ts_bridge.support_level_eq(ts_bridge.tag_support_level(ts_bridge.PortableTag.Splitter), ts_bridge.SupportLevel.Adapted) { return 2; }
    if !ts_bridge.support_level_eq(ts_bridge.tag_support_level(ts_bridge.PortableTag.WebOnlyIframe), ts_bridge.SupportLevel.UnsupportedWebOnly) { return 3; }

    // Verify stable numeric PropId codes & support tiers
    let zss_schema = ts_bridge.lookup_prop_schema(ts_bridge.PropId.ClassZss);
    let split_schema = ts_bridge.lookup_prop_schema(ts_bridge.PropId.SplitRatio);
    let dom_html = ts_bridge.lookup_prop_schema(ts_bridge.PropId.DomInnerHtml);
    let dom_rect = ts_bridge.lookup_prop_schema(ts_bridge.PropId.DomGetBoundingClientRectSync);

    if zss_schema.code != 1u16 || !ts_bridge.support_level_eq(zss_schema.support, ts_bridge.SupportLevel.AsIs) { return 4; }
    if split_schema.code != 10u16 || !ts_bridge.support_level_eq(split_schema.support, ts_bridge.SupportLevel.Adapted) { return 5; }
    if !approx_eq(split_schema.default_f64, 0.5, 0.0001) { return 6; }
    if dom_html.code != 900u16 || !ts_bridge.support_level_eq(dom_html.support, ts_bridge.SupportLevel.UnsupportedWebOnly) { return 7; }
    if dom_rect.code != 902u16 || !ts_bridge.support_level_eq(dom_rect.support, ts_bridge.SupportLevel.UnsupportedWebOnly) { return 8; }

    // Verify formal SupportAuditRow table contains all 3 categories (AsIs, Adapted, UnsupportedWebOnly)
    let table = ts_bridge.portable_support_audit_table();
    var c_asis: i64 = 0;
    var c_adapted: i64 = 0;
    var c_unsup: i64 = 0;
    var i: i64 = 0;
    let s = table.as_slice();
    while i < s.len() {
        s[i].level match {
            ts_bridge.SupportLevel.AsIs => { c_asis += 1; }
            ts_bridge.SupportLevel.Adapted => { c_adapted += 1; }
            ts_bridge.SupportLevel.UnsupportedWebOnly => { c_unsup += 1; }
        };
        i += 1;
    }
    if c_asis < 3 || c_adapted < 3 || c_unsup < 3 { return 9; }

    return 0;
}

pub fn test_atomic_batch_commit_and_rollback_integrity() -> i32 {
    let root_id = zui_abi.RootId.new(1u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);

    // 1. Valid initial batch commits atomically, compiling ZSS tokens and binding handler 101
    var b1 = ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64);
    b1.push_op(ts_bridge.BridgeOp.create_node(10u64, ts_bridge.PortableTag.Button, 1u32, 10u32, 2u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(10u64, ts_bridge.PropId.ClassZss, ts_bridge.PropValue.zss_tokens("Act p-16"), 1u32, 11u32, 2u32));
    b1.push_op(ts_bridge.BridgeOp.bind_handler(10u64, ts_bridge.EventKind.Click, 101u64));

    let r1 = bridge.commit_batch(b1^, env^);
    r1.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 1; }
    };
    if bridge.published_rev != 1u64 || bridge.handler_gen != 1u64 { return 2; }
    if bridge.click_handler_of(10u64) != 101u64 { return 3; }
    if !approx_eq(bridge.resolved_style_of(10u64).padding.left, 16.0, 0.001) { return 4; }

    // 2. Failing batch containing valid mutations FIRST (new node 20 + handler swap 999) followed by
    // an UNSUPPORTED prop (`DomInnerHtml` at file=7, line=42, col=13): MUST roll back / never apply!
    var b_bad_prop = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b_bad_prop.push_op(ts_bridge.BridgeOp.create_node(20u64, ts_bridge.PortableTag.Div, 7u32, 40u32, 1u32));
    b_bad_prop.push_op(ts_bridge.BridgeOp.bind_handler(10u64, ts_bridge.EventKind.Click, 999u64));
    b_bad_prop.push_op(ts_bridge.BridgeOp.set_prop(10u64, ts_bridge.PropId.DomInnerHtml, ts_bridge.PropValue.utf8_v("<b>x</b>"), 7u32, 42u32, 13u32));

    let r_bad = bridge.commit_batch(b_bad_prop^, env^);
    r_bad.status match {
        ts_bridge.BatchStatus.RejectedUnsupportedProp => {}
        _ => { return 5; }
    };
    if r_bad.diag.file_id != 7u32 || r_bad.diag.line != 42u32 || r_bad.diag.col != 13u32 || r_bad.diag.prop_code != 900u16 {
        return 6;
    }
    // Previous projection & handlers MUST be 100% intact!
    if bridge.published_rev != 1u64 || bridge.handler_gen != 1u64 { return 7; }
    if bridge.has_node(20u64) { return 8; }
    if bridge.click_handler_of(10u64) != 101u64 { return 9; }

    // 3. Base revision mismatch -> RejectedBaseMismatch, state preserved
    var b_stale = ts_bridge.TsCommitBatch.new(root_id, 0u64, 2u64, 2u64);
    b_stale.push_op(ts_bridge.BridgeOp.bind_handler(10u64, ts_bridge.EventKind.Click, 888u64));
    let r_stale = bridge.commit_batch(b_stale^, env^);
    r_stale.status match {
        ts_bridge.BatchStatus.RejectedBaseMismatch => {}
        _ => { return 10; }
    };
    if bridge.click_handler_of(10u64) != 101u64 { return 11; }

    // 4. Handler throw -> RejectedHandlerThrow, preserves previous handlers & published_rev
    var b_throw = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b_throw.push_op(ts_bridge.BridgeOp.bind_handler(10u64, ts_bridge.EventKind.Click, 777u64));
    b_throw.mark_handler_throw(5u32, 99u32, 4u32);
    let r_throw = bridge.commit_batch(b_throw^, env^);
    r_throw.status match {
        ts_bridge.BatchStatus.RejectedHandlerThrow => {}
        _ => { return 12; }
    };
    if r_throw.diag.line != 99u32 || bridge.click_handler_of(10u64) != 101u64 { return 13; }

    // 5. Async pending yield -> PendingYield (flush returning alone is NOT success!)
    var b_yield = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b_yield.mark_pending_yield(5u32, 105u32, 8u32);
    let r_yield = bridge.commit_batch(b_yield^, env^);
    r_yield.status match {
        ts_bridge.BatchStatus.PendingYield => {}
        _ => { return 14; }
    };
    if bridge.published_rev != 1u64 { return 15; }

    // 6. ClearProp restores ZSS defaults cleanly
    var b_clear = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b_clear.push_op(ts_bridge.BridgeOp.clear_prop(10u64, ts_bridge.PropId.ClassZss, 1u32, 50u32, 1u32));
    let r_clear = bridge.commit_batch(b_clear^, env^);
    r_clear.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 16; }
    };
    if !approx_eq(bridge.resolved_style_of(10u64).padding.left, 0.0, 0.001) { return 17; }

    return 0;
}

pub fn test_expander_filter_aria_expanded_hidden_semantics_parity() -> i32 {
    // v0.6.2 §6.4 Component 1: Expander Filter (`aria-expanded` + `hidden` driven from ONE boolean)
    let root_id = zui_abi.RootId.new(2u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);

    var expander = ts_bridge.ExpanderFilter.new(100u64, 101u64, 102u64, false, 500u64);
    let mount_b = expander.build_mount_batch(root_id, 0u64, 1u64, 1u64, "Filter Options");
    let rm = bridge.commit_batch(mount_b^, env^);
    rm.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 1; }
    };

    // Initially collapsed: button aria-expanded=false, panel hidden=true in BOTH bridge AND SemanticsTree!
    if bridge.is_node_aria_expanded(101u64) || !bridge.is_node_hidden(102u64) { return 2; }
    if !ts_bridge.verify_expander_semantics_parity(bridge^, 101u64, 102u64, false) { return 3; }

    // Toggle open: single atomic batch flips button aria-expanded=true & panel hidden=false
    let open_b = expander.toggle_and_build_batch(root_id, 1u64, 2u64, 2u64);
    let ro = bridge.commit_batch(open_b^, env^);
    ro.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 4; }
    };
    if !bridge.is_node_aria_expanded(101u64) || bridge.is_node_hidden(102u64) { return 5; }
    if !ts_bridge.verify_expander_semantics_parity(bridge^, 101u64, 102u64, true) { return 6; }

    // Toggle closed again: atomic parity preserved
    let close_b = expander.toggle_and_build_batch(root_id, 2u64, 3u64, 3u64);
    let rc = bridge.commit_batch(close_b^, env^);
    rc.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 7; }
    };
    if !ts_bridge.verify_expander_semantics_parity(bridge^, 101u64, 102u64, false) { return 8; }

    // Verify AT SemanticsAction on toggle button is Accepted, while hidden panel is RejectedDisabled
    let btn_idx = bridge.find_node_index(101u64);
    let btn_binding = bridge.nodes.as_slice()[btn_idx].binding;
    let act_req = zui_host.SemanticsActionRequest {
        root: root_id,
        tree_gen: bridge.semantics.tree_gen,
        node_id: 101u64,
        binding: btn_binding,
        action_bit: zui_host.act_expand(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    bridge.semantics.validate_action(act_req) match {
        zui_host.SemanticsActionOutcome.Accepted => {}
        _ => { return 9; }
    };

    let pnl_idx = bridge.find_node_index(102u64);
    let pnl_binding = bridge.nodes.as_slice()[pnl_idx].binding;
    let hidden_req = zui_host.SemanticsActionRequest {
        root: root_id,
        tree_gen: bridge.semantics.tree_gen,
        node_id: 102u64,
        binding: pnl_binding,
        action_bit: zui_host.act_focus(),
        item_key: zui_abi.ItemKey.invalid(),
    };
    bridge.semantics.validate_action(hidden_req) match {
        zui_host.SemanticsActionOutcome.RejectedDisabled => {}
        _ => { return 10; }
    };

    return 0;
}

pub fn test_controlled_search_input_ime_and_stale_edit_seq() -> i32 {
    // v0.6.2 §6.4 Component 2: Controlled Search Input
    // Native immediate IME feedback + controlled edit_seq ack (stale ack MUST NOT overwrite newer typing!)
    let root_id = zui_abi.RootId.new(3u64, 1u64);
    let hv = zui_abi.HostViewId.new(1u64, 1u64);
    let sess_id = zui_abi.SessionId.new(root_id, hv, 0u32, 1u64);
    let binding = zui_abi.BindingId.new(root_id, 200u32, 1u64, 1u64);

    var search = ts_bridge.ControlledSearchInput.open(200u64, sess_id, binding, "");

    // User types via IME: preedit "bei" -> commit "北" (seq_a)
    search.on_native_preedit(sess_id, 1u64, "bei", 3) match {
        zui_host.EditStatus.Accepted => {}
        _ => { return 1; }
    };
    if !slice_eq(search.visible_preedit_bytes(), "bei") { return 2; }

    search.on_native_commit(sess_id, 2u64, "北") match {
        zui_host.EditStatus.Accepted => {}
        _ => { return 3; }
    };
    let seq_a = search.current_edit_seq();

    // User immediately types "京" BEFORE TS replies to seq_a! (seq_b > seq_a)
    search.on_native_commit(sess_id, 3u64, "京") match {
        zui_host.EditStatus.Accepted => {}
        _ => { return 4; }
    };
    let seq_b = search.current_edit_seq();
    if seq_b <= seq_a { return 5; }
    if !slice_eq(search.visible_committed_bytes(), "北京") { return 6; }

    // Stale TS ack arrives for `seq_a` carrying `"北"`: MUST BE IGNORED and MUST NOT clobber `"北京"`!
    search.apply_ts_controlled_ack(sess_id, seq_a, "北") match {
        ts_bridge.ControlledAckOutcome.IgnoredStaleAck => {}
        _ => { return 7; }
    };
    if !slice_eq(search.visible_committed_bytes(), "北京") { return 8; }

    // Fresh TS ack arrives for `seq_b` with normalized value `"北京(filtered)"` -> applied cleanly!
    search.apply_ts_controlled_ack(sess_id, seq_b, "北京(filtered)") match {
        ts_bridge.ControlledAckOutcome.AppliedConfirmed => {}
        _ => { return 9; }
    };
    if !slice_eq(search.visible_committed_bytes(), "北京(filtered)") { return 10; }

    // Sync confirmed value into TsBridgeRoot & verify bridge node value
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);
    var mb = ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64);
    mb.push_op(ts_bridge.BridgeOp.create_node(200u64, ts_bridge.PortableTag.Input, 2u32, 10u32, 1u32));
    let _ = bridge.commit_batch(mb^, env^);

    let sb = search.build_sync_batch(root_id, 1u64, 2u64, 1u64);
    let rs = bridge.commit_batch(sb^, env^);
    rs.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 11; }
    };
    if !slice_eq(bridge.value_bytes_of(200u64), "北京(filtered)") { return 12; }

    return 0;
}

pub fn test_splitter_pointer_down_frame_env_cancel_and_sync_layout_reject() -> i32 {
    // v0.6.2 §6.4 Component 3: Splitter
    // PointerDown reference frame + zui_style.compute_split_panes + cancel on env_rev change + sync forced layout reject
    let root_id = zui_abi.RootId.new(4u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(600.0, 400.0, 1.0, 5u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);

    var b_mount = ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64);
    b_mount.push_op(ts_bridge.BridgeOp.create_node(300u64, ts_bridge.PortableTag.Splitter, 3u32, 10u32, 1u32));
    b_mount.push_op(ts_bridge.BridgeOp.set_prop(300u64, ts_bridge.PropId.SplitRatio, ts_bridge.PropValue.f64_v(0.5), 3u32, 11u32, 1u32));
    let _ = bridge.commit_batch(b_mount^, env^);

    let rect = zui_abi.RectF.new(0.0, 0.0, 600.0, 400.0);
    if !bridge.publish_node_rect(300u64, rect, 5u64) { return 1; }

    // 1. Explicit `Adapted` last_published_rect() works and tags rev + env_rev
    bridge.last_published_rect(300u64) match {
        Option.Some(info) => {
            if !approx_eq(info.rect.w, 600.0, 0.001) || info.env_rev != 5u64 || info.published_rev != 1u64 {
                return 2;
            }
        }
        Option.None() => { return 3; }
    };

    // 2. Sync forced layout after style mutation in same callback is STRICTLY REJECTED (never returns stale rect!)
    bridge.begin_ts_callback_turn();
    bridge.note_style_mutation_in_callback();
    let forced_diag = bridge.reject_sync_dom_rect_query(9u32, 88u32, 12u32);
    if forced_diag.file_id != 9u32 || forced_diag.line != 88u32 || forced_diag.col != 12u32 || forced_diag.prop_code != 902u16 {
        return 4;
    }
    forced_diag.reason match {
        ts_bridge.DiagReason.SyncForcedLayoutAfterStyleWrite => {}
        _ => { return 5; }
    };
    bridge.end_ts_callback_turn();

    // 3. PointerDown captures reference frame at env_rev=5; drag +60 -> 360 & 240 via zui_style.compute_split_panes!
    var cfg = zui_style.SplitConfig.horizontal(0.5);
    var splitter = ts_bridge.PortableSplitter.new(300u64, cfg);
    splitter.begin_drag(rect, rect, zui_abi.Transform2D.identity(), zui_abi.PointF.new(300.0, 200.0), 5u64);

    let u1 = splitter.update_drag(zui_abi.PointF.new(360.0, 200.0), 5u64);
    u1.status match {
        ts_bridge.SplitterDragStatus.Updated => {}
        _ => { return 6; }
    };
    if !approx_eq(u1.panes.first_extent, 360.0, 0.001) || !approx_eq(u1.panes.second_extent, 240.0, 0.001) {
        return 7;
    }
    if !approx_eq(u1.ratio, 0.6, 0.0001) { return 8; }

    // 4. Mid-drag viewport env_rev changes (5 -> 6): MUST explicitly cancel drag!
    let u_cancel = splitter.update_drag(zui_abi.PointF.new(400.0, 200.0), 6u64);
    u_cancel.status match {
        ts_bridge.SplitterDragStatus.CancelledViewportChanged => {}
        _ => { return 9; }
    };
    u_cancel.diag.reason match {
        ts_bridge.DiagReason.ViewportEnvRevChanged => {}
        _ => { return 10; }
    };
    // Ratio stays at last valid 0.6, never corrupted by stale-frame math
    if !approx_eq(splitter.config.ratio, 0.6, 0.0001) { return 11; }

    // 5. Explicit remap on new viewport (width 1000, env_rev=6) allows safe continuation
    let rect2 = zui_abi.RectF.new(0.0, 0.0, 1000.0, 400.0);
    splitter.remap_drag_frame(rect2, rect2, zui_abi.Transform2D.identity(), zui_abi.PointF.new(600.0, 200.0), 6u64);
    let u_remap = splitter.update_drag(zui_abi.PointF.new(700.0, 200.0), 6u64);
    u_remap.status match {
        ts_bridge.SplitterDragStatus.Updated => {}
        _ => { return 12; }
    };
    if !approx_eq(u_remap.panes.first_extent, 700.0, 0.001) || !approx_eq(u_remap.panes.second_extent, 300.0, 0.001) {
        return 13;
    }

    // 6. Commit updated ratio back to TsBridgeRoot
    let rb = splitter.build_ratio_batch(root_id, 1u64, 2u64, 1u64);
    let env6 = zui_abi.LayoutEnv.desktop(1000.0, 400.0, 1.0, 6u64);
    let rr = bridge.commit_batch(rb^, env6^);
    rr.status match {
        ts_bridge.BatchStatus.Committed => {}
        _ => { return 14; }
    };

    return 0;
}

pub fn test_unsupported_tag_remove_node_and_disabled_zss_recompute() -> i32 {
    let root_id = zui_abi.RootId.new(5u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(800.0, 600.0, 1.0, 1u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);

    // Mount two nodes (btn 10 with Act recipe, div 11)
    var b1 = ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64);
    b1.push_op(ts_bridge.BridgeOp.create_node(10u64, ts_bridge.PortableTag.Button, 1u32, 1u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(10u64, ts_bridge.PropId.ClassZss, ts_bridge.PropValue.zss_tokens("Act"), 1u32, 2u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.create_node(11u64, ts_bridge.PortableTag.Div, 1u32, 3u32, 1u32));
    let r1 = bridge.commit_batch(b1^, env^);
    r1.status match { ts_bridge.BatchStatus.Committed => {} _ => { return 1; } };
    if bridge.node_count() != 2 { return 2; }

    // Unsupported tag (`WebOnlyIframe`) in batch with RemoveNode(11) -> whole batch rejected, node 11 survives!
    var b_iframe = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b_iframe.push_op(ts_bridge.BridgeOp.remove_node(11u64));
    b_iframe.push_op(ts_bridge.BridgeOp.create_node(12u64, ts_bridge.PortableTag.WebOnlyIframe, 4u32, 77u32, 9u32));
    let r_if = bridge.commit_batch(b_iframe^, env^);
    r_if.status match { ts_bridge.BatchStatus.RejectedUnsupportedProp => {} _ => { return 3; } };
    if r_if.diag.file_id != 4u32 || r_if.diag.line != 77u32 || r_if.diag.col != 9u32 { return 4; }
    if !bridge.has_node(11u64) || bridge.has_node(12u64) { return 5; }

    // Valid batch: Disable btn 10 (triggers ZSS `dis:op-50` + `dis:bg-mut` recompute) and remove div 11
    var b2 = ts_bridge.TsCommitBatch.new(root_id, 1u64, 2u64, 2u64);
    b2.push_op(ts_bridge.BridgeOp.set_prop(10u64, ts_bridge.PropId.Disabled, ts_bridge.PropValue.bool_v(true), 1u32, 10u32, 1u32));
    b2.push_op(ts_bridge.BridgeOp.remove_node(11u64));
    let r2 = bridge.commit_batch(b2^, env^);
    r2.status match { ts_bridge.BatchStatus.Committed => {} _ => { return 6; } };
    if bridge.node_count() != 1 || bridge.has_node(11u64) { return 7; }
    if !approx_eq(bridge.resolved_style_of(10u64).opacity, 0.5, 0.001) { return 8; }
    if bridge.semantics.nodes.len() != 1 || bridge.semantics.nodes.as_slice()[0].flags.enabled { return 9; }

    return 0;
}

pub fn test_revoked_search_session_and_clamped_scaled_splitter() -> i32 {
    let root_id = zui_abi.RootId.new(6u64, 1u64);
    let hv = zui_abi.HostViewId.new(1u64, 1u64);
    let sess_id = zui_abi.SessionId.new(root_id, hv, 0u32, 1u64);
    let binding = zui_abi.BindingId.new(root_id, 210u32, 1u64, 1u64);

    var search = ts_bridge.ControlledSearchInput.open(210u64, sess_id, binding, "abc");
    search.session.revoke();
    search.apply_ts_controlled_ack(sess_id, search.current_edit_seq(), "overwrite") match {
        ts_bridge.ControlledAckOutcome.RejectedRevokedSession => {}
        _ => { return 1; }
    };
    if !slice_eq(search.visible_committed_bytes(), "abc") { return 2; }

    // Clamped splitter with 2x scale transform: pointer +120px in 2x space -> +60px logical ->
    // net 600, ratio 0.5 -> 360 raw -> clamped to first_max = 320 & second = 280!
    var cfg = zui_style.SplitConfig.horizontal(0.5);
    cfg.has_first_max = true;
    cfg.first_max = 320.0;
    var splitter = ts_bridge.PortableSplitter.new(310u64, cfg);
    let rect = zui_abi.RectF.new(0.0, 0.0, 600.0, 400.0);
    splitter.begin_drag(rect, rect, zui_abi.Transform2D.scale(2.0, 2.0), zui_abi.PointF.new(600.0, 200.0), 10u64);
    let res = splitter.update_drag(zui_abi.PointF.new(720.0, 200.0), 10u64);
    res.status match { ts_bridge.SplitterDragStatus.Updated => {} _ => { return 3; } };
    if !approx_eq(res.panes.first_extent, 320.0, 0.001) || !approx_eq(res.panes.second_extent, 280.0, 0.001) {
        return 4;
    }

    return 0;
}

pub fn test_switch_checked_size_and_node_key_props() -> i32 {
    let root_id = zui_abi.RootId.new(7u64, 1u64);
    let env = zui_abi.LayoutEnv.desktop(640.0, 480.0, 1.0, 1u64);
    var bridge = ts_bridge.TsBridgeRoot.new(root_id);

    if !ts_bridge.support_level_eq(ts_bridge.tag_support_level(ts_bridge.PortableTag.Switch), ts_bridge.SupportLevel.AsIs) {
        return 1;
    }
    let chk_s = ts_bridge.lookup_prop_schema(ts_bridge.PropId.Checked);
    let w_s = ts_bridge.lookup_prop_schema(ts_bridge.PropId.WidthPx);
    let h_s = ts_bridge.lookup_prop_schema(ts_bridge.PropId.HeightPx);
    let k_s = ts_bridge.lookup_prop_schema(ts_bridge.PropId.NodeKey);
    if chk_s.code != 17u16 || w_s.code != 18u16 || h_s.code != 19u16 || k_s.code != 20u16 {
        return 2;
    }

    var b1 = ts_bridge.TsCommitBatch.new(root_id, 0u64, 1u64, 1u64);
    b1.push_op(ts_bridge.BridgeOp.create_node(40u64, ts_bridge.PortableTag.Switch, 1u32, 10u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(40u64, ts_bridge.PropId.NodeKey, ts_bridge.PropValue.utf8_v("high_refresh_switch"), 1u32, 11u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(40u64, ts_bridge.PropId.AriaLabel, ts_bridge.PropValue.utf8_v("高刷新率 (120Hz)"), 1u32, 12u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(40u64, ts_bridge.PropId.Checked, ts_bridge.PropValue.bool_v(true), 1u32, 13u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(40u64, ts_bridge.PropId.WidthPx, ts_bridge.PropValue.f64_v(320.0), 1u32, 14u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.set_prop(40u64, ts_bridge.PropId.HeightPx, ts_bridge.PropValue.f64_v(32.0), 1u32, 15u32, 1u32));
    b1.push_op(ts_bridge.BridgeOp.bind_handler(40u64, ts_bridge.EventKind.Click, 77u64));

    let r1 = bridge.commit_batch(b1^, env^);
    r1.status match { ts_bridge.BatchStatus.Committed => {} _ => { return 3; } };
    if bridge.find_node_by_key("high_refresh_switch") != 40u64 { return 4; }
    if !bridge.is_node_checked(40u64) || bridge.is_node_disabled(40u64) { return 5; }
    if bridge.semantics.nodes.len() != 1 || !bridge.semantics.nodes.as_slice()[0].flags.checked { return 6; }

    return 0;
}

pub fn test_controlled_input_mid_string_insert_and_utf8_boundary_rewrite() -> i32 {
    let root_id = zui_abi.RootId.new(8u64, 1u64);
    let hv = zui_abi.HostViewId.new(1u64, 1u64);
    let sess_id = zui_abi.SessionId.new(root_id, hv, 0u32, 1u64);
    let binding = zui_abi.BindingId.new(root_id, 220u32, 1u64, 1u64);

    var search = ts_bridge.ControlledSearchInput.open(220u64, sess_id, binding, "");
    let _ = search.on_native_commit(sess_id, 1u64, "渲染");
    if search.current_edit_seq() != 2u64 { return 1; }
    if !slice_eq(search.visible_committed_bytes(), "渲染") { return 2; }
    if search.selection_start_byte() != 6 || search.selection_end_byte() != 6 { return 3; }

    // Ack seq 2, then move caret to byte 3 (between '渲' and '染') without bumping edit_seq
    search.apply_ts_controlled_prop(sess_id, true, 2u64, "渲染") match {
        ts_bridge.ControlledAckOutcome.AppliedConfirmed => {}
        _ => { return 4; }
    };
    if !search.set_native_selection(sess_id, 3, 3) { return 5; }
    if search.current_edit_seq() != 2u64 { return 6; }
    if search.selection_start_byte() != 3 || search.selection_end_byte() != 3 { return 7; }

    // Controlled rewrite "渲染" (caret byte 3, char 1) -> "A渲染" (byte 3 is inside '渲'!)
    // MUST remap caret to byte 1 (char 1, valid UTF-8 boundary between 'A' and '渲')!
    search.apply_ts_controlled_prop(sess_id, false, 0u64, "A渲染") match {
        ts_bridge.ControlledAckOutcome.AppliedConfirmed => {}
        _ => { return 8; }
    };
    if !slice_eq(search.visible_committed_bytes(), "A渲染") { return 9; }
    if !ts_bridge.is_utf8_char_boundary(search.visible_committed_bytes(), search.selection_start_byte()) { return 10; }
    if search.selection_start_byte() != 1 || search.selection_end_byte() != 1 { return 11; }

    // Move caret between '渲' and '染' (byte 4 in "A渲染") and insert "新" -> "A渲新染", caret byte 7!
    if !search.set_native_selection(sess_id, 4, 4) { return 12; }
    let _ = search.on_native_commit(sess_id, 2u64, "新");
    if !slice_eq(search.visible_committed_bytes(), "A渲新染") { return 13; }
    if search.selection_start_byte() != 7 || search.selection_end_byte() != 7 { return 14; }

    return 0;
}
