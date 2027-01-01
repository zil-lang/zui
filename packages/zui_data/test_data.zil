// Comprehensive unit tests for packages/zui_data (v0.6.2 Chapter 3 Data, Virtualization, Query & Replay).

import std.fs as fs;
import std.string;
import zui_abi;
import lib as zui_data;

extern "C" fn exit(code: i32);

fn fail(code: i32) -> i32 {
    trust { exit(code); }
    return code;
}

fn make_item(source_id: u64, id: i64) -> zui_abi.ItemKey {
    return zui_abi.ItemKey.new(source_id, 1u64, u64(id + 1), 1u64);
}

fn make_inst(source_id: u64, id: i64) -> zui_abi.InstanceKey {
    return zui_abi.InstanceKey.new(1u32, 1u64, make_item(source_id, id), 0u32);
}

fn make_inst_vec(source_id: u64, count: i64) -> Vec<zui_abi.InstanceKey> {
    var out: Vec<zui_abi.InstanceKey> = Vec.new();
    let _ = out.reserve(count);
    var i: i64 = 0;
    while i < count {
        out.push(make_inst(source_id, i));
        i += 1;
    }
    return out;
}

pub fn test_source_caps_paged_stitching_and_ring_log_anchor() -> i32 {
    // 1. SourceCaps flags are strictly independent: known_exact_len does NOT imply random_index_seek or key_lookup.
    var caps = zui_data.SourceCaps.minimal();
    caps.known_exact_len = true;
    if caps.supports_anchor(zui_data.AnchorKind.Index(5)) { return fail(1); }
    if caps.supports_anchor(zui_data.AnchorKind.Key(make_item(1u64, 5))) { return fail(2); }
    if caps.supports_anchor(zui_data.AnchorKind.End()) { return fail(3); }
    if !caps.supports_anchor(zui_data.AnchorKind.Start()) { return fail(4); }

    // 2. PagedSource forward stitching + version mismatch rejection + reverse_page enforcement.
    let pcaps = zui_data.SourceCaps.paged_cursor(false, false);
    var src = zui_data.PagedSource.new(10u64, 1u64, 100u64, 1u64, pcaps);
    if !src.validate_anchor(zui_data.AnchorKind.Index(3)).eq(zui_data.WindowStatus.SeekUnsupported) { return fail(5); }

    var p1: Vec<zui_abi.ItemKey> = Vec.new();
    p1.push(make_item(10u64, 0));
    p1.push(make_item(10u64, 1));
    let tok_next1 = zui_data.PageToken.new(11u64, 100u64, 1u64, 1u64);
    let st_init = src.load_initial_page(
        0,
        p1.as_slice(),
        false,
        true,
        Option.<zui_data.PageToken>.None(),
        Option.<zui_data.PageToken>.Some(tok_next1),
        zui_data.CountEstimate.LowerBound(2),
    );
    if !st_init.is_ready() || src.loaded_count() != 2 { return fail(6); }

    // Reject backward stitch when reverse_page == false.
    let st_back = src.stitch_page(
        tok_next1,
        true,
        p1.as_slice(),
        false,
        Option.<zui_data.PageToken>.None(),
        zui_data.CountEstimate.LowerBound(2),
    );
    if !st_back.eq(zui_data.WindowStatus.SeekUnsupported) { return fail(7); }

    // Reject stitching a token with a mismatched query_id or sort_rev!
    let bad_query_tok = zui_data.PageToken.new(11u64, 999u64, 1u64, 1u64);
    let bad_sort_tok = zui_data.PageToken.new(11u64, 100u64, 1u64, 2u64);
    var p2: Vec<zui_abi.ItemKey> = Vec.new();
    p2.push(make_item(10u64, 2));
    p2.push(make_item(10u64, 3));
    if !src.stitch_page(bad_query_tok, false, p2.as_slice(), false, Option.<zui_data.PageToken>.None(), zui_data.CountEstimate.Exact(4)).eq(zui_data.WindowStatus.AnchorInvalidated) {
        return fail(8);
    }
    if !src.stitch_page(bad_sort_tok, false, p2.as_slice(), false, Option.<zui_data.PageToken>.None(), zui_data.CountEstimate.Exact(4)).eq(zui_data.WindowStatus.AnchorInvalidated) {
        return fail(9);
    }
    if src.loaded_count() != 2 || src.rejected_stitch_count != 3u64 { return fail(10); }

    // Valid token stitches cleanly.
    let st_ok = src.stitch_page(tok_next1, false, p2.as_slice(), false, Option.<zui_data.PageToken>.None(), zui_data.CountEstimate.Exact(4));
    if !st_ok.is_ready() || src.loaded_count() != 4 || src.view.count_estimate.exact_or_neg1() != 4 { return fail(11); }

    // 3. Ring-buffer log anchor policy:
    //    - Tailing follows newly appended tail.
    //    - Scrolling up keeps anchor stationary across appends while un-evicted.
    //    - Ring eviction advances anchor to earliest reachable successor & sets truncated = true.
    var ring = zui_data.RingLogAnchor.new_ring(20u64, 1u64, 100, true);
    let t0 = ring.append_entries(50);
    if t0 || !ring.tailing || ring.anchor_seq != 49 { return fail(12); }

    // User scrolls up to seq 10 -> tailing disabled!
    ring.scroll_to_seq(10);
    if ring.tailing || ring.anchor_seq != 10 { return fail(13); }

    // Append 30 more (total 80 <= cap 100): anchor stays at 10, not truncated.
    let t1 = ring.append_entries(30);
    if t1 || ring.truncated || ring.anchor_seq != 10 || ring.total_appended != 80 { return fail(14); }

    // Append 40 more (total 120, cap 100 -> earliest_seq becomes 20, evicting anchor 10!):
    let t2 = ring.append_entries(40);
    if !t2 || !ring.truncated || ring.earliest_seq != 20 || ring.anchor_seq != 20 || ring.reachable_len() != 100 {
        return fail(15);
    }
    return 0;
}

pub fn test_var_height_fenwick_index_1000_rows() -> i32 {
    var vh = zui_data.VarHeightIndex.new(1000, 36.0);
    if vh.len() != 1000 { return fail(1); }
    if zui_abi.f64_abs(vh.total_height() - 36000.0) > 0.001 { return fail(2); }

    // Update row 42 height to 120.0 (+84.0 delta), row 10 to 20.0 (-16.0 negative delta), row 500 to 88.5 (+52.5 delta).
    if !vh.set_measured(42, 120.0) { return fail(3); }
    if !vh.set_measured(10, 20.0) { return fail(4); }
    if !vh.set_measured(500, 88.5) { return fail(5); }
    if vh.measured_count != 3 { return fail(6); }

    // Verify exact O(log N) prefix sums.
    let off10 = vh.row_offset(10); // 10 * 36 = 360
    let off11 = vh.row_offset(11); // 360 + 20 = 380
    let off42 = vh.row_offset(42); // 42 * 36 - 16 = 1496
    let off43 = vh.row_offset(43); // 1496 + 120 = 1616
    let off500 = vh.row_offset(500); // 500 * 36 - 16 + 84 = 18068
    let total = vh.total_height(); // 36000 - 16 + 84 + 52.5 = 36120.5

    if zui_abi.f64_abs(off10 - 360.0) > 0.001 { return fail(7); }
    if zui_abi.f64_abs(off11 - 380.0) > 0.001 { return fail(8); }
    if zui_abi.f64_abs(off42 - 1496.0) > 0.001 { return fail(9); }
    if zui_abi.f64_abs(off43 - 1616.0) > 0.001 { return fail(10); }
    if zui_abi.f64_abs(off500 - 18068.0) > 0.001 { return fail(11); }
    if zui_abi.f64_abs(total - 36120.5) > 0.001 { return fail(12); }

    // Verify exact O(log N) binary-lift offset_to_row across negative & positive delta boundaries.
    let hit10 = vh.offset_to_row(375.0); // inside row 10 [360, 380)
    if !hit10.valid || hit10.row_index != 10 || zui_abi.f64_abs(hit10.row_top - 360.0) > 0.001 || zui_abi.f64_abs(hit10.intra_offset - 15.0) > 0.001 {
        return fail(13);
    }
    let hit42 = vh.offset_to_row(1550.0); // inside row 42 [1496, 1616)
    if !hit42.valid || hit42.row_index != 42 || zui_abi.f64_abs(hit42.row_top - 1496.0) > 0.001 || zui_abi.f64_abs(hit42.intra_offset - 54.0) > 0.001 {
        return fail(14);
    }
    let hit43 = vh.offset_to_row(1616.0); // exact boundary of row 43
    if !hit43.valid || hit43.row_index != 43 || zui_abi.f64_abs(hit43.intra_offset) > 0.001 {
        return fail(15);
    }
    let hit500 = vh.offset_to_row(18100.0); // inside row 500 [18068, 18156.5)
    if !hit500.valid || hit500.row_index != 500 || zui_abi.f64_abs(hit500.row_height - 88.5) > 0.001 {
        return fail(16);
    }

    // Revision invalidation resets measured deltas while preserving estimated_h.
    let inv = vh.sync_env_revisions(2u64, 900.0, 1.5);
    if !inv || vh.measured_count != 0 || zui_abi.f64_abs(vh.estimated_h - 36.0) > 0.001 {
        return fail(17);
    }
    if zui_abi.f64_abs(vh.total_height() - 36000.0) > 0.001 { return fail(18); }
    if zui_abi.f64_abs(vh.row_offset(43) - 1548.0) > 0.001 { return fail(19); }
    return 0;
}

pub fn test_vlist_fixed_sliding_window_overlap_reuse_and_reorder() -> i32 {
    let keys = make_inst_vec(1u64, 200);
    var vlist = zui_data.VirtualList.new_fixed(32.0, 2, 4);

    // Initial mount: scroll_y=0, viewport_h=320 (10 visible rows + 2 overscan -> [0, 12)).
    let s0 = vlist.sync_viewport(0.0, 320.0, 1u64, keys.as_slice());
    if s0.visible_start != 0 || s0.visible_end_exclusive != 12 { return fail(1); }
    if s0.mounted_new_count != 12 { return fail(2); }

    // Record slot and binding_gen for row 5 (which stays inside overlap after scrolling).
    let k5 = keys.as_slice()[5];
    let slot5_before = vlist.find_mounted_slot(k5);
    if slot5_before < 0 { return fail(3); }
    let gen5_before = vlist.mounted.as_slice()[slot5_before].binding_gen;

    // Pure scroll down to row 4 (128.0px) with unchanged source_order_rev -> O(Delta) fast path!
    let s1 = vlist.sync_viewport(128.0, 320.0, 1u64, keys.as_slice());
    if !s1.used_overlap_fast_path || s1.used_key_reorder_path { return fail(4); }
    if s1.visible_start != 2 || s1.visible_end_exclusive != 16 { return fail(5); }
    // Overlap of [0, 12) and [2, 16) is [2, 12) -> 10 rows reused in place!
    // Leaving [0, 2) = 2 rows, entering [12, 16) = 4 rows -> touched_rows == 6!
    if s1.reused_by_overlap != 10 || s1.touched_rows != 6 { return fail(6); }
    if s1.rebound_count != 2 { return fail(7); }

    // Row 5 MUST keep the exact same mounted slot and binding_gen!
    let slot5_after = vlist.find_mounted_slot(k5);
    if slot5_after != slot5_before { return fail(8); }
    if vlist.mounted.as_slice()[slot5_after].binding_gen != gen5_before { return fail(9); }

    // Rebound slot (row 12 reused from retired row) MUST have incremented binding_gen == 2!
    let slot12 = vlist.find_mounted_slot(keys.as_slice()[12]);
    if slot12 < 0 || vlist.mounted.as_slice()[slot12].binding_gen != 2u64 { return fail(10); }

    // Arbitrary reorder: reverse rows [2..16) and bump source_order_rev -> O(W_old + W_new)!
    var reordered = make_inst_vec(1u64, 200);
    let rk = reordered.as_mut_slice();
    var l: i64 = 2;
    var r: i64 = 15;
    while l < r {
        let tmp = rk[l];
        rk[l] = rk[r];
        rk[r] = tmp;
        l += 1;
        r -= 1;
    }

    let s2 = vlist.sync_viewport(128.0, 320.0, 2u64, reordered.as_slice());
    if !s2.used_key_reorder_path || s2.reused_by_key != 14 || s2.rebound_count != 0 { return fail(11); }

    // Row k5 moved from index 5 to index 12 (since 2+15-5 = 12), preserving exact slot & binding_gen!
    let slot5_reord = vlist.find_mounted_slot(k5);
    if slot5_reord != slot5_before { return fail(12); }
    let row5_obj = vlist.mounted.as_slice()[slot5_reord];
    if row5_obj.row_index != 12 || row5_obj.binding_gen != gen5_before { return fail(13); }
    if zui_abi.f64_abs(row5_obj.y - 384.0) > 0.001 { return fail(14); }
    return 0;
}

pub fn test_vlist_anchor_preservation_insert_delete_and_height_change() -> i32 {
    let keys = make_inst_vec(1u64, 100);
    var vlist = zui_data.VirtualList.new_fixed(32.0, 2, 4);

    // Scroll to row 50 + intra-row offset 12.5px -> scroll_y = 1612.5
    let _ = vlist.sync_viewport(1612.5, 320.0, 1u64, keys.as_slice());
    let anchor = vlist.capture_anchor(keys.as_slice());
    if !anchor.valid || anchor.old_row_index != 50 { return fail(1); }
    if zui_abi.f64_abs(anchor.intra_row_offset - 12.5) > 0.001 { return fail(2); }

    // 1) Insert 5 new items BEFORE row 50 -> anchor moves to index 55, scroll_y shifts by +160.0!
    var after_insert: Vec<zui_abi.InstanceKey> = Vec.new();
    var p: i64 = 0;
    while p < 5 {
        after_insert.push(make_inst(1u64, 1000 + p));
        p += 1;
    }
    var i: i64 = 0;
    while i < 100 {
        after_insert.push(keys.as_slice()[i]);
        i += 1;
    }
    let res_ins = vlist.resolve_anchor(anchor, after_insert.as_slice(), 320.0);
    let ok_ins = res_ins.outcome match { zui_data.AnchorOutcome.Preserved => true, _ => false };
    if !ok_ins || res_ins.resolved_row != 55 || zui_abi.f64_abs(res_ins.new_scroll_y - (55.0 * 32.0 + 12.5)) > 0.001 {
        return fail(3);
    }

    // 2) Delete the anchored item (original row 50) -> falls back to original next sibling (original row 51)!
    var after_del_anchor: Vec<zui_abi.InstanceKey> = Vec.new();
    i = 0;
    while i < 100 {
        if i != 50 {
            after_del_anchor.push(keys.as_slice()[i]);
        }
        i += 1;
    }
    let res_del = vlist.resolve_anchor(anchor, after_del_anchor.as_slice(), 320.0);
    let ok_next = res_del.outcome match { zui_data.AnchorOutcome.FallbackNext => true, _ => false };
    if !ok_next || res_del.resolved_row != 50 || !after_del_anchor.as_slice()[50].eq(keys.as_slice()[51]) {
        return fail(4);
    }

    // 3) Delete BOTH anchor (50) and original next sibling (51) -> falls back to original prev sibling (49)!
    var after_del_both: Vec<zui_abi.InstanceKey> = Vec.new();
    i = 0;
    while i < 100 {
        if i != 50 && i != 51 {
            after_del_both.push(keys.as_slice()[i]);
        }
        i += 1;
    }
    let res_prev = vlist.resolve_anchor(anchor, after_del_both.as_slice(), 320.0);
    let ok_prev = res_prev.outcome match { zui_data.AnchorOutcome.FallbackPrev => true, _ => false };
    if !ok_prev || res_prev.resolved_row != 49 || !after_del_both.as_slice()[49].eq(keys.as_slice()[49]) {
        return fail(5);
    }

    // 4) Variable-height anchor survival when an earlier row grows by +60px!
    var vvar = zui_data.VirtualList.new_variable(100, 32.0, 2, 4);
    let _ = vvar.sync_viewport(50.0 * 32.0 + 8.0, 320.0, 1u64, keys.as_slice());
    let vanchor = vvar.capture_anchor(keys.as_slice());
    let _ = vvar.heights.set_measured(10, 92.0); // +60.0px above anchor
    let res_vh = vvar.resolve_anchor(vanchor, keys.as_slice(), 320.0);
    let ok_vh = res_vh.outcome match { zui_data.AnchorOutcome.Preserved => true, _ => false };
    if !ok_vh || res_vh.resolved_row != 50 || zui_abi.f64_abs(res_vh.new_scroll_y - (50.0 * 32.0 + 60.0 + 8.0)) > 0.001 {
        return fail(6);
    }
    return 0;
}

pub fn test_vlist_pinned_composing_row_and_quota_protection() -> i32 {
    let keys = make_inst_vec(1u64, 200);
    var vlist = zui_data.VirtualList.new_fixed(32.0, 1, 4);
    let _ = vlist.sync_viewport(0.0, 320.0, 1u64, keys.as_slice());

    // Pin row 3 with active IME composition + edit draft state.
    let k3 = keys.as_slice()[3];
    let pin3 = vlist.request_pin(k3, zui_data.pin_reason_ime() | zui_data.pin_reason_active_edit());
    if !pin3.is_pinned() { return fail(1); }
    if !vlist.set_row_edit_draft_rev(k3, 77u64) { return fail(2); }
    let slot3 = vlist.find_mounted_slot(k3);
    if slot3 < 0 { return fail(3); }
    let bgen3 = vlist.mounted.as_slice()[slot3].binding_gen;

    // Scroll far away (row 120, scroll_y = 3840.0): row 3 MUST survive as offscreen_pinned!
    let s_far = vlist.sync_viewport(3840.0, 320.0, 1u64, keys.as_slice());
    if s_far.kept_offscreen_pinned != 1 || vlist.offscreen_pinned_count() != 1 { return fail(4); }

    let slot3_far = vlist.find_mounted_slot(k3);
    if slot3_far != slot3 { return fail(5); }
    let row3_far = vlist.mounted.as_slice()[slot3_far];
    if !row3_far.offscreen_pinned || row3_far.is_hit_testable() || row3_far.is_paintable() { return fail(6); }
    if row3_far.edit_draft_rev != 77u64 || row3_far.binding_gen != bgen3 { return fail(7); }

    // Scroll back to top: row 3 seamlessly promotes back onscreen with state & identity intact!
    let s_back = vlist.sync_viewport(0.0, 320.0, 1u64, keys.as_slice());
    if s_back.promoted_from_pinned != 1 || vlist.offscreen_pinned_count() != 0 { return fail(8); }
    let row3_back = vlist.mounted.as_slice()[slot3];
    if row3_back.offscreen_pinned || !row3_back.is_hit_testable() || !row3_back.is_paintable() { return fail(9); }
    if row3_back.edit_draft_rev != 77u64 || row3_back.binding_gen != bgen3 { return fail(10); }

    // Quota protection (max_pinned = 4): fill remaining 3 slots with active edits/pointer capture.
    if !vlist.request_pin(keys.as_slice()[4], zui_data.pin_reason_active_edit()).is_pinned() { return fail(11); }
    if !vlist.request_pin(keys.as_slice()[5], zui_data.pin_reason_pointer_capture()).is_pinned() { return fail(12); }
    if !vlist.request_pin(keys.as_slice()[6], zui_data.pin_reason_ime()).is_pinned() { return fail(13); }
    if vlist.pinned_count() != 4 { return fail(14); }

    // 5th pin request MUST be rejected with QuotaProtected, protecting all 4 existing active edits!
    let p5 = vlist.request_pin(keys.as_slice()[7], zui_data.pin_reason_ime());
    let protected = p5 match { zui_data.PinOutcome.QuotaProtected => true, _ => false };
    if !protected || vlist.pinned_count() != 4 || vlist.pin_reasons_for(k3) == 0u32 { return fail(15); }

    // If a non-edit focus pin occupies a slot, a higher-priority IME pin MAY evict ONLY the focus pin.
    let _ = vlist.release_pin(keys.as_slice()[6], zui_data.pin_reason_ime());
    if !vlist.request_pin(keys.as_slice()[8], zui_data.pin_reason_focus_retained()).is_pinned() { return fail(16); }
    let p_evict = vlist.request_pin(keys.as_slice()[9], zui_data.pin_reason_ime());
    let evicted = p_evict match { zui_data.PinOutcome.EvictedLowerPriority => true, _ => false };
    if !evicted || vlist.pin_reasons_for(keys.as_slice()[8]) != 0u32 || vlist.pin_reasons_for(k3) == 0u32 {
        return fail(17);
    }
    return 0;
}

pub fn test_async_query_stale_discard_cancellation_and_swr() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var coord = zui_data.AsyncQueryCoordinator.new(root, 42u64);

    // Submit query #1 and query #2 (latest-wins).
    let r1 = coord.submit(zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all()));
    let r2 = coord.submit(zui_data.QueryFilter.from_bytes("差异", true, false, zui_data.category_mask_all()));
    if r2.req_seq <= r1.req_seq || r2.query_gen <= r1.query_gen { return fail(1); }
    if coord.is_receipt_live(r1) || !coord.is_receipt_live(r2) { return fail(2); }

    // Late completion for stale receipt #1 MUST be discarded and counted!
    var stale_res: Vec<i64> = Vec.new();
    stale_res.push(1);
    let o1 = coord.complete(r1, stale_res, 1u64);
    if !o1.eq(zui_data.CompleteOutcome.DiscardedStale) || coord.stale_discard_count != 1u64 { return fail(3); }
    if coord.has_committed_result { return fail(4); }

    // Completion for latest receipt #2 succeeds.
    var res2: Vec<i64> = Vec.new();
    res2.push(8);
    res2.push(42);
    let o2 = coord.complete(r2, res2, 1u64);
    if !o2.eq(zui_data.CompleteOutcome.Accepted) || !coord.has_committed_result || coord.committed_result.len() != 2 {
        return fail(5);
    }
    if !coord.status.eq(zui_data.QueryStatus.Ready) { return fail(6); }

    // Submit query #3 -> StaleWhileRefreshing retains committed result #2!
    let r3 = coord.submit(zui_data.QueryFilter.from_bytes("网络", false, false, zui_data.category_mask_all()));
    if !coord.status.eq(zui_data.QueryStatus.StaleWhileRefreshing) { return fail(7); }
    if !coord.has_committed_result || coord.committed_result.len() != 2 { return fail(8); }

    // Explicit cancellation immediately revokes r3 while retaining SWR committed result #2.
    coord.cancel();
    if coord.is_receipt_live(r3) || !coord.status.eq(zui_data.QueryStatus.Cancelled) { return fail(9); }
    var res3: Vec<i64> = Vec.new();
    res3.push(3);
    let o3 = coord.complete(r3, res3, 1u64);
    if !o3.eq(zui_data.CompleteOutcome.DiscardedCancelled) || coord.cancelled_discard_count != 1u64 { return fail(10); }
    if coord.committed_result.len() != 2 || coord.committed_result.matched_indices.as_slice()[1] != 42 { return fail(11); }

    // Mismatched coordinator receipt rejected.
    let rogue = zui_data.QueryReceipt { root: root, coordinator_id: 999u64, query_gen: r3.query_gen, req_seq: r3.req_seq };
    let o_rogue = coord.complete(rogue, Vec.new(), 1u64);
    if !o_rogue.eq(zui_data.CompleteOutcome.DiscardedMismatchedCoordinator) { return fail(12); }
    return 0;
}

pub fn test_chinese_replay_document_search_and_filters() -> i32 {
    let doc = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    if doc.len() != 520 || !doc.is_present() { return fail(1); }

    // 1. UTF-8 Chinese substring search: "输入法"
    let f_ime = zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all());
    let r_ime = zui_data.filter_replay_document(doc^, f_ime^, 1u64);
    if r_ime.matched_indices.len() < 80 { return fail(2); }
    let first_ime = doc.events.at(r_ime.matched_indices.as_slice()[0]);
    if !zui_data.utf8_contains_fold(string.as_bytes(first_ime.title^), "输入法") { return fail(3); }

    // 2. UTF-8 Chinese substring search: "差异"
    let f_diff_txt = zui_data.QueryFilter.from_bytes("差异", false, false, zui_data.category_mask_all());
    let r_diff_txt = zui_data.filter_replay_document(doc^, f_diff_txt^, 2u64);
    if r_diff_txt.matched_indices.len() < 40 { return fail(4); }

    // 3. ASCII/numeric token search: "42" must match step 42!
    let f_42 = zui_data.QueryFilter.from_bytes("42", false, false, zui_data.category_mask_all());
    let r_42 = zui_data.filter_replay_document(doc^, f_42^, 3u64);
    var found_42 = false;
    var i: i64 = 0;
    let m42 = r_42.matched_indices.as_slice();
    while i < m42.len() {
        if m42[i] == 42 { found_42 = true; }
        i += 1;
    }
    if !found_42 { return fail(5); }

    // 4. Structured filter: only_diff = true
    let f_only_diff = zui_data.QueryFilter.from_bytes("", true, false, zui_data.category_mask_all());
    let r_only_diff = zui_data.filter_replay_document(doc^, f_only_diff^, 4u64);
    if r_only_diff.matched_indices.len() < 20 { return fail(6); }
    let md = r_only_diff.matched_indices.as_slice();
    var has_step_42_diff = false;
    i = 0;
    while i < md.len() {
        let ev = doc.events.at(md[i]);
        if !ev.has_diff { return fail(7); }
        if md[i] == 42 { has_step_42_diff = true; }
        i += 1;
    }
    if !has_step_42_diff { return fail(8); }

    // 5. Structured filter: only_failed = true
    let f_fail = zui_data.QueryFilter.from_bytes("", false, true, zui_data.category_mask_all());
    let r_fail = zui_data.filter_replay_document(doc^, f_fail^, 5u64);
    if r_fail.matched_indices.len() < 10 { return fail(9); }
    let mf = r_fail.matched_indices.as_slice();
    i = 0;
    while i < mf.len() {
        if !doc.events.at(mf[i]).severity.is_failed() { return fail(10); }
        i += 1;
    }

    // 6. Category filter: Render only
    let f_ren = zui_data.QueryFilter.from_bytes("", false, false, zui_data.cat_render());
    let r_ren = zui_data.filter_replay_document(doc^, f_ren^, 6u64);
    if r_ren.matched_indices.len() < 80 { return fail(11); }
    let mr = r_ren.matched_indices.as_slice();
    i = 0;
    while i < mr.len() {
        if !doc.events.at(mr[i]).category.eq(zui_data.EventCategory.Render) { return fail(12); }
        i += 1;
    }
    return 0;
}

pub fn test_two_recording_offline_first_diff_comparator() -> i32 {
    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    var doc_b = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 520);

    // 1. Identical recordings (different source_id, same steps/hashes) -> NoDiff!
    let rep_eq = zui_data.compare_recordings(doc_a^, doc_b^);
    if !rep_eq.is_no_diff() || rep_eq.compared_steps != 520 || rep_eq.total_diff_steps != 0 {
        return fail(1);
    }

    // 2. Introduce divergences at step 137 (StateHashMismatch) and step 300 (SeverityMismatch).
    let old_h137 = doc_b.events.at(137).state_hash;
    doc_b.events.at_mut(137).state_hash = old_h137 |^ 999999u64;
    doc_b.events.at_mut(300).severity = zui_data.EventSeverity.Error;

    let rep_diff = zui_data.compare_recordings(doc_a^, doc_b^);
    if rep_diff.is_no_diff() || rep_diff.total_diff_steps != 2 || rep_diff.first_diff_step() != 137 {
        return fail(2);
    }
    let first_ok = rep_diff.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 137
                && info.reason.eq(zui_data.DiffReason.StateHashMismatch)
                && info.key_a.item_id == 138u64
                && info.key_b.item_id == 138u64
                && doc_a.find_step_by_key(info.key_a) == 137
        },
        _ => false,
    };
    if !first_ok { return fail(3); }

    // 3. Incompatible format versions MUST be distinguished from diffs!
    var doc_v2 = doc_a.clone();
    doc_v2.format_version = 2u32;
    let rep_fmt = zui_data.compare_recordings(doc_a^, doc_v2^);
    let fmt_ok = rep_fmt.status match {
        zui_data.DiffStatus.IncompatibleFormat(fm) => fm.ver_a == 1u32 && fm.ver_b == 2u32,
        _ => false,
    };
    if !fmt_ok { return fail(4); }

    // 4. Missing recording MUST be explicitly reported as MissingRecording!
    let missing = zui_data.ReplayDocument.empty_missing();
    let rep_miss = zui_data.compare_recordings(doc_a^, missing^);
    let miss_ok = rep_miss.status match {
        zui_data.DiffStatus.MissingRecording() => true,
        _ => false,
    };
    if !miss_ok { return fail(5); }

    // 5. Length mismatch detected at exact truncation point.
    var doc_short = doc_a.clone();
    let _ = doc_short.events.pop();
    let rep_len = zui_data.compare_recordings(doc_a^, doc_short^);
    let len_ok = rep_len.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => info.step_index == 519 && info.reason.eq(zui_data.DiffReason.LengthMismatch),
        _ => false,
    };
    if !len_ok { return fail(6); }
    return 0;
}

pub fn test_var_height_resize_and_clear_measured() -> i32 {
    var vh = zui_data.VarHeightIndex.new(50, 40.0);
    let _ = vh.set_measured(5, 80.0);   // +40
    let _ = vh.set_measured(45, 20.0);  // -20
    if zui_abi.f64_abs(vh.total_height() - 2020.0) > 0.001 { return fail(1); }

    // Small growth (<= 64 rows): uses O(Delta log N) BIT node fill.
    vh.resize(70);
    if vh.len() != 70 || zui_abi.f64_abs(vh.total_height() - 2820.0) > 0.001 { return fail(2); }
    if zui_abi.f64_abs(vh.row_offset(60) - 2420.0) > 0.001 { return fail(3); }

    // Large growth (> 64 rows): uses O(N) linear BIT rebuild.
    vh.resize(300);
    if vh.len() != 300 || zui_abi.f64_abs(vh.total_height() - 12020.0) > 0.001 { return fail(4); }
    let hit60 = vh.offset_to_row(2425.0);
    if !hit60.valid || hit60.row_index != 60 || zui_abi.f64_abs(hit60.intra_offset - 5.0) > 0.001 { return fail(5); }

    // Clear a single measured row and verify exact restoration.
    let _ = vh.clear_measured(5);
    if vh.is_measured(5) || vh.measured_count != 1 { return fail(6); }
    if zui_abi.f64_abs(vh.total_height() - 11980.0) > 0.001 { return fail(7); }

    // Shrink drops measured row 45 and preserves O(1) prefix tree validity.
    vh.resize(30);
    if vh.len() != 30 || vh.measured_count != 0 || zui_abi.f64_abs(vh.total_height() - 1200.0) > 0.001 { return fail(8); }
    return 0;
}

pub fn test_replay_query_and_vlist_end_to_end_pipeline() -> i32 {
    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    var doc_b = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 520);
    let old_h = doc_b.events.at(215).state_hash;
    doc_b.events.at_mut(215).state_hash = old_h |^ 12345u64;

    // 1. Run AsyncQueryCoordinator + filter_replay_document for Chinese query "输入法".
    var coord = zui_data.AsyncQueryCoordinator.new(zui_abi.RootId.new(1u64, 1u64), 7u64);
    let filter = zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all());
    let receipt = coord.submit(filter.clone());
    let fres = zui_data.filter_replay_document(doc_a^, filter^, 1u64);
    let outcome = coord.complete(receipt, fres.matched_indices, doc_a.source_gen);
    if !outcome.eq(zui_data.CompleteOutcome.Accepted) || coord.committed_result.len() < 80 { return fail(1); }

    // 2. Project matched ReplayEvents into VirtualList InstanceKeys and sync viewport.
    var matched_keys: Vec<zui_abi.InstanceKey> = Vec.new();
    let idxs = coord.committed_result.matched_indices.as_slice();
    var i: i64 = 0;
    while i < idxs.len() {
        let ev = doc_a.events.at(idxs[i]);
        matched_keys.push(zui_abi.InstanceKey.new(1u32, 10u64, ev.item_key, 0u32));
        i += 1;
    }
    var vlist = zui_data.VirtualList.new_variable(matched_keys.len(), 44.0, 2, 4);
    let s0 = vlist.sync_viewport(0.0, 440.0, 1u64, matched_keys.as_slice());
    if s0.mounted_new_count != 12 { return fail(2); }

    // 3. Measure expanded Chinese detail row 3 (height 110.0) & scroll -> overlap coordinates refresh!
    let _ = vlist.heights.set_measured(3, 110.0);
    let s1 = vlist.sync_viewport(88.0, 440.0, 1u64, matched_keys.as_slice());
    if !s1.used_overlap_fast_path || s1.reused_by_overlap <= 0 { return fail(3); }
    let slot4 = vlist.find_mounted_slot(matched_keys.as_slice()[4]);
    if slot4 < 0 { return fail(4); }
    // Row 4 offset = 3 * 44 + 110 = 242.0!
    if zui_abi.f64_abs(vlist.mounted.as_slice()[slot4].y - 242.0) > 0.001 { return fail(5); }

    // 4. Offline first-diff comparator locates step 215 and jumps full-document VirtualList to it!
    let report = zui_data.compare_recordings(doc_a^, doc_b^);
    let first_step = report.first_diff_step();
    if first_step != 215 { return fail(6); }
    let all_keys = doc_a.collect_instance_keys(2u32, 20u64);
    var full_vlist = zui_data.VirtualList.new_fixed(36.0, 2, 4);
    let jump_y = full_vlist.row_offset_for(first_step, all_keys.len());
    let _ = full_vlist.sync_viewport(jump_y, 360.0, 1u64, all_keys.as_slice());
    if full_vlist.find_mounted_slot(all_keys.as_slice()[215]) < 0 { return fail(7); }
    return 0;
}

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

pub fn test_external_zrec_file_roundtrip_and_swappable_first_diff() -> i32 {
    let path_a = "/tmp/zui_test_baseline_a.zrec";
    let path_b = "/tmp/zui_test_cand_b_42.zrec";
    let path_c = "/tmp/zui_test_cand_c_108.zrec";
    let path_v2 = "/tmp/zui_test_bad_v2.zrec";
    let path_missing = "/tmp/zui_test_nonexistent_recording_99999.zrec";

    let orig_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 240);
    let orig_b = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 240, 42, false);
    let orig_c = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 240, 108, true);

    // 1. Save external `.zrec` files to disk.
    if !zui_data.save_recording_file(path_a, orig_a^) { return fail(1); }
    if !zui_data.save_recording_file(path_b, orig_b^) { return fail(2); }
    if !zui_data.save_recording_file(path_c, orig_c^) { return fail(3); }
    let v2_ok = fs.write_bytes(path_v2, "ZUI_REPLAY_V2\n") match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !v2_ok { return fail(4); }

    // Ensure missing path truly does not exist.
    let _ = fs.remove_file(path_missing);

    // 2. Load them back from disk via `load_recording_file`.
    let a = zui_data.load_recording_file(path_a, 10u64, 1u64);
    let b = zui_data.load_recording_file(path_b, 20u64, 1u64);
    let c = zui_data.load_recording_file(path_c, 30u64, 1u64);
    let bad_v2 = zui_data.load_recording_file(path_v2, 40u64, 1u64);
    let missing = zui_data.load_recording_file(path_missing, 50u64, 1u64);

    if !a.is_present() || a.len() != 240 || a.format_version != 1u32 { return fail(5); }
    if !b.is_present() || b.len() != 240 || b.format_version != 1u32 { return fail(6); }
    if !c.is_present() || c.len() != 240 || c.format_version != 1u32 { return fail(7); }
    if !bad_v2.is_present() || bad_v2.format_version != 2u32 { return fail(8); }
    if missing.is_present() { return fail(9); }

    // 3. Verify UTF-8 Chinese titles, details, hit targets, state hashes, and metadata match byte-for-byte!
    if !bytes_eq(string.as_bytes(a.recording_name^), string.as_bytes(orig_a.recording_name^)) { return fail(10); }
    var i: i64 = 0;
    while i < 240 {
        let ea0 = orig_a.events.at(i);
        let ea1 = a.events.at(i);
        if ea1.step_index != ea0.step_index { return fail(11); }
        if ea1.item_key.item_id != ea0.item_key.item_id { return fail(12); }
        if ea1.timestamp_us != ea0.timestamp_us { return fail(13); }
        if !ea1.category.eq(ea0.category) { return fail(14); }
        if !ea1.severity.eq(ea0.severity) { return fail(15); }
        if ea1.state_hash != ea0.state_hash { return fail(16); }
        if ea1.has_diff != ea0.has_diff { return fail(17); }
        if !bytes_eq(string.as_bytes(ea1.title^), string.as_bytes(ea0.title^)) { return fail(18); }
        if !bytes_eq(string.as_bytes(ea1.detail^), string.as_bytes(ea0.detail^)) { return fail(19); }
        if !bytes_eq(string.as_bytes(ea1.hit_target^), string.as_bytes(ea0.hit_target^)) { return fail(20); }
        i += 1;
    }

    // Verify Chinese UTF-8 search on loaded external recording matches original!
    let f_ime = zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all());
    let r_orig = zui_data.filter_replay_document(orig_a^, f_ime^, 1u64);
    let r_loaded = zui_data.filter_replay_document(a^, f_ime^, 1u64);
    if r_loaded.matched_indices.len() != r_orig.matched_indices.len() || r_loaded.matched_indices.len() < 30 {
        return fail(21);
    }

    // 4. Verify compare_recordings(a, b) -> FirstDiffAt(step=42, StateHashMismatch).
    let rep_ab = zui_data.compare_recordings(a^, b^);
    let ab_ok = rep_ab.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 42
                && info.reason.eq(zui_data.DiffReason.StateHashMismatch)
                && info.key_a.item_id == 43u64
                && info.key_b.item_id == 43u64
        },
        _ => false,
    };
    if !ab_ok || rep_ab.total_diff_steps != 1 { return fail(22); }

    // 5. Swap candidate b -> c and verify compare_recordings(a, c) -> FirstDiffAt(step=108, TitleMismatch)!
    let rep_ac = zui_data.compare_recordings(a^, c^);
    let ac_ok = rep_ac.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 108
                && info.reason.eq(zui_data.DiffReason.TitleMismatch)
                && info.key_a.item_id == 109u64
                && info.key_b.item_id == 109u64
        },
        _ => false,
    };
    if !ac_ok || rep_ac.total_diff_steps != 1 { return fail(23); }

    // 6. Verify compare_recordings(a, missing) -> MissingRecording.
    let rep_miss = zui_data.compare_recordings(a^, missing^);
    let miss_ok = rep_miss.status match {
        zui_data.DiffStatus.MissingRecording() => true,
        _ => false,
    };
    if !miss_ok { return fail(24); }

    // 7. Verify compare_recordings(a, bad_v2) -> IncompatibleFormat(1, 2).
    let rep_v2 = zui_data.compare_recordings(a^, bad_v2^);
    let v2_cmp_ok = rep_v2.status match {
        zui_data.DiffStatus.IncompatibleFormat(fm) => fm.ver_a == 1u32 && fm.ver_b == 2u32,
        _ => false,
    };
    if !v2_cmp_ok { return fail(25); }

    // 8. Clean up temp files via std.fs.remove_file.
    let _ = fs.remove_file(path_a);
    let _ = fs.remove_file(path_b);
    let _ = fs.remove_file(path_c);
    let _ = fs.remove_file(path_v2);
    return 0;
}

pub fn test_zrec_format_sanitization_comments_crlf_and_unrecognized_header() -> i32 {
    // 1. Encode sanitization: embedded \t, \n, \r in title/detail/hit_target must not break TSV structure.
    var doc = zui_data.ReplayDocument.new(1u64, 1u64, zui_data.replay_format_v1(), "带制表符\t换行\n名称");
    doc.push_event(zui_data.ReplayEvent {
        item_key: zui_abi.ItemKey.new(1u64, 1u64, 1001u64, 1u64),
        occurrence: 0u32,
        step_index: 0,
        timestamp_us: 123456,
        category: zui_data.EventCategory.Audio,
        severity: zui_data.EventSeverity.Warn,
        title: zui_data.string_from_bytes_lossless("中文标题\t分段\n续行"),
        detail: zui_data.string_from_bytes_lossless("详情\r\n包含控制字符\t保留中文"),
        hit_target: zui_data.string_from_bytes_lossless("panel/node\t0"),
        state_hash: 18446744073709551615u64, // u64::MAX lossless decimal roundtrip!
        has_diff: true,
        row_rev: 1u64,
    });

    let encoded = zui_data.encode_recording_v1(doc^);
    let decoded = zui_data.decode_recording_v1(encoded.as_slice(), 7u64, 2u64);
    if !decoded.is_present() || decoded.len() != 1 || decoded.format_version != 1u32 { return fail(1); }
    let ev = decoded.events.at(0);
    if ev.step_index != 0 || ev.item_key.item_id != 1001u64 || ev.timestamp_us != 123456 { return fail(2); }
    if !ev.category.eq(zui_data.EventCategory.Audio) || !ev.severity.eq(zui_data.EventSeverity.Warn) { return fail(3); }
    if ev.state_hash != 18446744073709551615u64 || !ev.has_diff { return fail(4); }
    if !bytes_eq(string.as_bytes(ev.title^), "中文标题 分段 续行") { return fail(5); }
    if !bytes_eq(string.as_bytes(ev.detail^), "详情  包含控制字符 保留中文") { return fail(6); }
    if !bytes_eq(string.as_bytes(ev.hit_target^), "panel/node 0") { return fail(7); }

    // 2. Comments, blank lines, and CRLF line endings decode cleanly.
    let raw_crlf = "ZUI_REPLAY_V1\r\n# 注释行应被跳过\r\n\r\n5\t6\t83335\t2\t3\t9876543210123456789\t1\t渲染帧#5\t高DPI缩放校验\tcanvas/5\r\n";
    let d_crlf = zui_data.decode_recording_v1(raw_crlf, 8u64, 1u64);
    if !d_crlf.is_present() || d_crlf.len() != 1 { return fail(8); }
    let ev_c = d_crlf.events.at(0);
    if ev_c.step_index != 5 || ev_c.item_key.item_id != 6u64 || ev_c.state_hash != 9876543210123456789u64 { return fail(9); }
    if !ev_c.category.eq(zui_data.EventCategory.Render) || !ev_c.severity.eq(zui_data.EventSeverity.Diff) { return fail(10); }
    if !bytes_eq(string.as_bytes(ev_c.title^), "渲染帧#5") || !bytes_eq(string.as_bytes(ev_c.hit_target^), "canvas/5") { return fail(11); }

    // 3. Unrecognized header sets format_version = 999u32 -> IncompatibleFormat(1, 999).
    let d_bad = zui_data.decode_recording_v1("UNKNOWN_HEADER\n0\t1\t0\t0\t0\t0\t0\ta\tb\tc\n", 9u64, 1u64);
    if !d_bad.is_present() || d_bad.format_version != 999u32 { return fail(12); }
    let rep_bad = zui_data.compare_recordings(decoded^, d_bad^);
    let bad_ok = rep_bad.status match {
        zui_data.DiffStatus.IncompatibleFormat(fm) => fm.ver_a == 1u32 && fm.ver_b == 999u32,
        _ => false,
    };
    if !bad_ok { return fail(13); }
    return 0;
}

pub fn test_checked_recording_loader_statuses_and_empty_v1() -> i32 {
    let path_missing = "/tmp/zui_test_checked_missing_88888.zrec";
    let path_v2 = "/tmp/zui_test_checked_v2.zrec";
    let path_garbage = "/tmp/zui_test_checked_garbage.zrec";
    let path_empty_v1 = "/tmp/zui_test_checked_empty_v1.zrec";
    let path_valid_v1 = "/tmp/zui_test_checked_valid_v1.zrec";

    let _ = fs.remove_file(path_missing);

    let ok_v2 = fs.write_bytes(path_v2, "ZUI_REPLAY_V2\n# future format\n") match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !ok_v2 { return fail(1); }

    let ok_garbage = fs.write_bytes(path_garbage, "NOT_A_RECORDING\ngarbage bytes\n") match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !ok_garbage { return fail(2); }

    let ok_empty_v1 = fs.write_bytes(path_empty_v1, "ZUI_REPLAY_V1\n# name=空录制-v1\n") match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !ok_empty_v1 { return fail(3); }

    let orig_valid = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 60);
    if !zui_data.save_recording_file(path_valid_v1, orig_valid^) { return fail(4); }

    // 1. Missing file -> MissingFile, found_version == 0, !doc.is_present().
    let r_miss = zui_data.load_recording_file_checked(path_missing, 10u64, 1u64);
    if r_miss.status.is_ok() || !r_miss.status.eq(zui_data.LoadRecordingStatus.MissingFile) { return fail(5); }
    if r_miss.found_version != 0u32 || r_miss.doc.is_present() { return fail(6); }

    // 2. ZUI_REPLAY_V2 -> IncompatibleVersion, found_version == 2.
    let r_v2 = zui_data.load_recording_file_checked(path_v2, 20u64, 1u64);
    if r_v2.status.is_ok() || !r_v2.status.eq(zui_data.LoadRecordingStatus.IncompatibleVersion) { return fail(7); }
    if r_v2.found_version != 2u32 || r_v2.doc.format_version != 2u32 { return fail(8); }

    // 3. Garbage file -> UnrecognizedFormat, found_version == 999.
    let r_garb = zui_data.load_recording_file_checked(path_garbage, 30u64, 1u64);
    if r_garb.status.is_ok() || !r_garb.status.eq(zui_data.LoadRecordingStatus.UnrecognizedFormat) { return fail(9); }
    if r_garb.found_version != 999u32 || r_garb.doc.format_version != 999u32 { return fail(10); }

    // 3b. Unparseable / 0 version headers -> UnrecognizedFormat, found_version == 999.
    let r_v0 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V0\n", 31u64, 1u64);
    if r_v0.status.is_ok() || !r_v0.status.eq(zui_data.LoadRecordingStatus.UnrecognizedFormat) || r_v0.found_version != 999u32 {
        return fail(11);
    }
    let r_vbad = zui_data.decode_recording_v1_checked("ZUI_REPLAY_Vabc\n", 32u64, 1u64);
    if r_vbad.status.is_ok() || !r_vbad.status.eq(zui_data.LoadRecordingStatus.UnrecognizedFormat) || r_vbad.found_version != 999u32 {
        return fail(12);
    }
    let r_empty_bytes = zui_data.decode_recording_v1_checked("", 33u64, 1u64);
    if r_empty_bytes.status.is_ok() || !r_empty_bytes.status.eq(zui_data.LoadRecordingStatus.UnrecognizedFormat) || r_empty_bytes.found_version != 999u32 {
        return fail(13);
    }

    // 4. Header-only ZUI_REPLAY_V1 -> Ok, found_version == 1, doc.is_present() == true, doc.len() == 0!
    let r_empty_v1 = zui_data.load_recording_file_checked(path_empty_v1, 40u64, 1u64);
    if !r_empty_v1.status.is_ok() || !r_empty_v1.status.eq(zui_data.LoadRecordingStatus.Ok) { return fail(14); }
    if r_empty_v1.found_version != 1u32 || !r_empty_v1.doc.is_present() || r_empty_v1.doc.len() != 0 { return fail(15); }
    if !bytes_eq(string.as_bytes(r_empty_v1.doc.recording_name^), "空录制-v1") { return fail(16); }

    // 5. Valid v1 file -> Ok, found_version == 1, doc.is_present() == true, doc.len() == 60.
    let r_valid = zui_data.load_recording_file_checked(path_valid_v1, 50u64, 1u64);
    if !r_valid.status.is_ok() || !r_valid.status.eq(zui_data.LoadRecordingStatus.Ok) { return fail(17); }
    if r_valid.found_version != 1u32 || !r_valid.doc.is_present() || r_valid.doc.len() != 60 { return fail(18); }

    let _ = fs.remove_file(path_v2);
    let _ = fs.remove_file(path_garbage);
    let _ = fs.remove_file(path_empty_v1);
    let _ = fs.remove_file(path_valid_v1);
    return 0;
}

pub fn test_detail_mismatch_and_comparison_scope_description() -> i32 {
    let scope_desc = zui_data.comparison_scope_description_cn();
    if !bytes_eq(scope_desc, "比较字段: 业务键/分类/级别/状态哈希/标题/目标/详情（不含时间戳与录制标记）") {
        return fail(1);
    }

    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 60);
    var doc_b = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 60);

    // Modifying ONLY timestamp_us and has_diff remains NoDiff per documented comparison scope.
    let old_ts5 = doc_b.events.at(5).timestamp_us;
    let old_diff5 = doc_b.events.at(5).has_diff;
    doc_b.events.at_mut(5).timestamp_us = old_ts5 + 99999;
    doc_b.events.at_mut(5).has_diff = !old_diff5;
    let rep_ignored = zui_data.compare_recordings(doc_a^, doc_b^);
    if !rep_ignored.is_no_diff() || rep_ignored.total_diff_steps != 0 { return fail(2); }

    // Modifying ONLY step 17's detail MUST produce FirstDiffAt(17, DetailMismatch), NOT NoDiff!
    doc_b.events.at_mut(17).detail = zui_data.string_from_bytes_lossless("修改后的详情文本-仅步骤17");
    let rep_detail = zui_data.compare_recordings(doc_a^, doc_b^);
    if rep_detail.is_no_diff() || rep_detail.total_diff_steps != 1 || rep_detail.first_diff_step() != 17 {
        return fail(3);
    }
    let detail_ok = rep_detail.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 17
                && info.reason.eq(zui_data.DiffReason.DetailMismatch)
                && info.key_a.item_id == 18u64
                && info.key_b.item_id == 18u64
        },
        _ => false,
    };
    if !detail_ok { return fail(4); }

    // DiffReason.eq distinguishes DetailMismatch from other variants.
    let r_det = zui_data.DiffReason.DetailMismatch;
    if !r_det.eq(zui_data.DiffReason.DetailMismatch) { return fail(5); }
    if r_det.eq(zui_data.DiffReason.TitleMismatch) { return fail(6); }
    if r_det.eq(zui_data.DiffReason.None) { return fail(7); }
    return 0;
}

pub fn test_diff_aware_pair_filtering_and_step_lookup() -> i32 {
    // Use 520 events where baked-in `ev.has_diff` marks 31 rows and does NOT mark step 108.
    let doc_a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let doc_c = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);

    // Sanity check: single-recording `only_diff` returns 31 baked-in rows (not step 108).
    let legacy_f = zui_data.QueryFilter.from_bytes("", true, false, zui_data.category_mask_all());
    let legacy_r = zui_data.filter_replay_document(doc_a^, legacy_f^, 1u64);
    if legacy_r.matched_indices.len() != 31 { return fail(1); }

    // Compare A vs C -> diff ONLY at step 108 (TitleMismatch).
    let rep_ac = zui_data.compare_recordings(doc_a^, doc_c^);
    if rep_ac.total_diff_steps != 1 || rep_ac.first_diff_step() != 108 { return fail(2); }
    if !zui_data.diff_report_has_step(rep_ac^, 108) { return fail(3); }
    if zui_data.diff_report_has_step(rep_ac^, 42) || zui_data.diff_report_has_step(rep_ac^, 0) { return fail(4); }

    let found_108 = zui_data.find_step_diff(rep_ac^, 108) match {
        Option.Some(e) => e.step_index == 108 && e.reason.eq(zui_data.DiffReason.TitleMismatch),
        Option.None() => false,
    };
    if !found_108 { return fail(5); }

    // 1. A vs C with `only_compare_diff = true` yields EXACTLY 1 row ([108]), NOT 31 rows!
    let opts_cmp = zui_data.PairFilterOptions.from_bytes("", true, false, false, zui_data.category_mask_all());
    let res_cmp = zui_data.filter_replay_against_diff(doc_a^, rep_ac^, opts_cmp^, 10u64);
    if res_cmp.matched_indices.len() != 1 || res_cmp.matched_indices.as_slice()[0] != 108 { return fail(6); }
    if res_cmp.diff_count != 1 || res_cmp.total_scanned != 520 || res_cmp.result_rev != 10u64 { return fail(7); }

    // 2. A vs C with `query = "输入法"` + `only_compare_diff = true` yields [108]!
    let opts_ime = zui_data.PairFilterOptions.from_bytes("输入法", true, false, false, zui_data.category_mask_all());
    let res_ime = zui_data.filter_replay_against_diff(doc_a^, rep_ac^, opts_ime^, 11u64);
    if res_ime.matched_indices.len() != 1 || res_ime.matched_indices.as_slice()[0] != 108 || res_ime.diff_count != 1 {
        return fail(8);
    }

    // 3. A vs C with non-matching query `"音频"` + `only_compare_diff = true` yields 0 rows!
    let opts_miss_q = zui_data.PairFilterOptions.from_bytes("音频", true, false, false, zui_data.category_mask_all());
    let res_miss_q = zui_data.filter_replay_against_diff(doc_a^, rep_ac^, opts_miss_q^, 12u64);
    if res_miss_q.matched_indices.len() != 0 || res_miss_q.diff_count != 0 { return fail(9); }

    // 4. `only_recorded_flag = true` stays cleanly separated from comparison diff (31 baked-in rows, 0 compare diffs).
    let opts_rec = zui_data.PairFilterOptions.from_bytes("", false, true, false, zui_data.category_mask_all());
    let res_rec = zui_data.filter_replay_against_diff(doc_a^, rep_ac^, opts_rec^, 13u64);
    if res_rec.matched_indices.len() != 31 || res_rec.diff_count != 0 { return fail(10); }

    // 5. Unfiltered A vs C yields all 520 rows with `diff_count == 1` (step 108).
    let opts_all = zui_data.PairFilterOptions.from_bytes("", false, false, false, zui_data.category_mask_all());
    let res_all = zui_data.filter_replay_against_diff(doc_a^, rep_ac^, opts_all^, 14u64);
    if res_all.matched_indices.len() != 520 || res_all.diff_count != 1 { return fail(11); }

    // 6. A vs A (`NoDiff`): `only_compare_diff = true` yields 0 rows!
    let rep_aa = zui_data.compare_recordings(doc_a^, doc_a^);
    if !rep_aa.is_no_diff() { return fail(12); }
    let res_aa = zui_data.filter_replay_against_diff(doc_a^, rep_aa^, opts_cmp^, 15u64);
    if res_aa.matched_indices.len() != 0 || res_aa.diff_count != 0 { return fail(13); }
    let res_aa_all = zui_data.filter_replay_against_diff(doc_a^, rep_aa^, opts_all^, 16u64);
    if res_aa_all.matched_indices.len() != 520 || res_aa_all.diff_count != 0 { return fail(14); }

    // 7. Single-recording (`MissingRecording`): `diff_count` falls back to `ev.has_diff` (31).
    let missing = zui_data.ReplayDocument.empty_missing();
    let rep_miss = zui_data.compare_recordings(doc_a^, missing^);
    let res_single = zui_data.filter_replay_against_diff(doc_a^, rep_miss^, opts_all^, 17u64);
    if res_single.matched_indices.len() != 520 || res_single.diff_count != 31 { return fail(15); }

    // 8. Multi-diff binary search accuracy across boundary and interior steps.
    var doc_multi = doc_a.clone();
    doc_multi.events.at_mut(0).detail = zui_data.string_from_bytes_lossless("首步详情差异");
    doc_multi.events.at_mut(17).detail = zui_data.string_from_bytes_lossless("中段详情差异");
    doc_multi.events.at_mut(108).title = zui_data.string_from_bytes_lossless("中段标题差异");
    let old_h519 = doc_multi.events.at(519).state_hash;
    doc_multi.events.at_mut(519).state_hash = old_h519 |^ 77u64;
    let rep_multi = zui_data.compare_recordings(doc_a^, doc_multi^);
    if rep_multi.total_diff_steps != 4 { return fail(16); }
    let res_multi = zui_data.filter_replay_against_diff(doc_a^, rep_multi^, opts_cmp^, 18u64);
    let mm = res_multi.matched_indices.as_slice();
    if mm.len() != 4 || mm[0] != 0 || mm[1] != 17 || mm[2] != 108 || mm[3] != 519 || res_multi.diff_count != 4 {
        return fail(17);
    }
    return 0;
}

pub fn test_strict_zrec_v1_malformed_row_diagnostics() -> i32 {
    // 1. LoadRecordingStatus.MalformedRow equality & is_ok.
    let st_m = zui_data.LoadRecordingStatus.MalformedRow;
    if st_m.is_ok() || !st_m.eq(zui_data.LoadRecordingStatus.MalformedRow) { return fail(1); }
    if st_m.eq(zui_data.LoadRecordingStatus.Ok) || st_m.eq(zui_data.LoadRecordingStatus.UnrecognizedFormat) {
        return fail(2);
    }

    // 2. Round-3 counterexample: append truncated row `520\t521\t100\n` to a valid 520-event v1 file.
    //    Line 1 = header, Line 2 = `# name=...`, Lines 3..522 = 520 events, Line 523 = truncated row!
    let doc_520 = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    var raw_trunc = zui_data.encode_recording_v1(doc_520^);
    let bad_tail = "520\t521\t100\n";
    var k: i64 = 0;
    while k < bad_tail.len() {
        raw_trunc.push(bad_tail[k]);
        k += 1;
    }

    let r_trunc = zui_data.decode_recording_v1_checked(raw_trunc.as_slice(), 10u64, 1u64);
    if r_trunc.status.is_ok() || !r_trunc.status.eq(zui_data.LoadRecordingStatus.MalformedRow) { return fail(3); }
    if r_trunc.found_version != 1u32 || r_trunc.error_line != 523 || r_trunc.error_field != 4 { return fail(4); }
    if r_trunc.doc.is_present() || r_trunc.doc.len() != 0 { return fail(5); }

    // Same counterexample via load_recording_file_checked on disk.
    let path_bad = "/tmp/zui_test_r4_malformed_523.zrec";
    let wrote = fs.write_bytes(path_bad, raw_trunc.as_slice()) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !wrote { return fail(6); }
    let r_file = zui_data.load_recording_file_checked(path_bad, 10u64, 1u64);
    let _ = fs.remove_file(path_bad);
    if !r_file.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_file.error_line != 523 || r_file.error_field != 4 {
        return fail(7);
    }

    // 3. Extra unescaped tab (10 tabs = 11 fields) on line 4 (with comment + blank lines) -> error_line == 4, error_field == 10.
    let raw_extra_tab = "ZUI_REPLAY_V1\n# comment\n\n0\t1\t100\t0\t0\t99\t0\ttitle\tdetail\ttarget\textra\n";
    let r_extra = zui_data.decode_recording_v1_checked(raw_extra_tab, 11u64, 1u64);
    if !r_extra.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_extra.error_line != 4 || r_extra.error_field != 10 {
        return fail(8);
    }

    // 4. Individual bad typed fields 1..7 report exact 1-based error_line and error_field.
    let r_f1 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\nabc\t1\t100\t0\t0\t99\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f1.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f1.error_line != 2 || r_f1.error_field != 1 { return fail(9); }

    let r_f2 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t-5\t100\t0\t0\t99\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f2.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f2.error_line != 2 || r_f2.error_field != 2 { return fail(10); }

    let r_f3 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t12x\t0\t0\t99\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f3.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f3.error_line != 2 || r_f3.error_field != 3 { return fail(11); }

    let r_f4 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\tbad\t0\t99\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f4.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f4.error_line != 2 || r_f4.error_field != 4 { return fail(12); }

    let r_f5 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\t0\t999999999999\t99\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f5.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f5.error_line != 2 || r_f5.error_field != 5 { return fail(13); }

    let r_f6 = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\t0\t0\tnope\t0\tt\td\th\n", 12u64, 1u64);
    if !r_f6.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f6.error_line != 2 || r_f6.error_field != 6 { return fail(14); }

    let r_f7a = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\t0\t0\t99\tmaybe\tt\td\th\n", 12u64, 1u64);
    if !r_f7a.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f7a.error_line != 2 || r_f7a.error_field != 7 { return fail(15); }

    let r_f7b = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\t0\t0\t99\t2\tt\td\th\n", 12u64, 1u64);
    if !r_f7b.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f7b.error_line != 2 || r_f7b.error_field != 7 { return fail(16); }

    let r_f7c = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n0\t1\t100\t0\t0\t99\t\tt\td\th\n", 12u64, 1u64);
    if !r_f7c.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_f7c.error_line != 2 || r_f7c.error_field != 7 { return fail(17); }

    // 5. Strict boolean parser accepts "0", "1", "true", "false" (case-insensitive).
    let raw_bools = "ZUI_REPLAY_V1\n0\t1\t0\t0\t0\t1\t0\ta\tb\tc\n1\t2\t1\t0\t0\t2\t1\ta\tb\tc\n2\t3\t2\t0\t0\t3\tTrUe\ta\tb\tc\n3\t4\t3\t0\t0\t4\tFaLsE\ta\tb\tc\n";
    let r_bools = zui_data.decode_recording_v1_checked(raw_bools, 13u64, 1u64);
    if !r_bools.status.is_ok() || r_bools.error_line != 0 || r_bools.error_field != 0 || r_bools.doc.len() != 4 {
        return fail(18);
    }
    if r_bools.doc.events.at(0).has_diff || !r_bools.doc.events.at(1).has_diff
        || !r_bools.doc.events.at(2).has_diff || r_bools.doc.events.at(3).has_diff
    {
        return fail(19);
    }

    // 6. Valid header-only `ZUI_REPLAY_V1\n` (plus optional comments/empty lines) still returns Ok with len == 0.
    let r_hdr_only = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n", 14u64, 1u64);
    if !r_hdr_only.status.is_ok() || r_hdr_only.error_line != 0 || r_hdr_only.error_field != 0 { return fail(20); }
    if !r_hdr_only.doc.is_present() || r_hdr_only.doc.len() != 0 { return fail(21); }

    let r_hdr_comm = zui_data.decode_recording_v1_checked("ZUI_REPLAY_V1\n# 仅头部与注释\n\n", 15u64, 1u64);
    if !r_hdr_comm.status.is_ok() || !r_hdr_comm.doc.is_present() || r_hdr_comm.doc.len() != 0 { return fail(22); }
    return 0;
}

pub fn test_bilateral_diff_entries_and_bilateral_pair_filter_symmetry() -> i32 {
    let doc_1 = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 1);
    let doc_3 = zui_data.ReplayDocument.build_chinese_demo(2u64, 1u64, 3);
    let opts_diff = zui_data.PairFilterOptions.from_bytes("", true, false, false, zui_data.category_mask_all());
    let opts_all = zui_data.PairFilterOptions.from_bytes("", false, false, false, zui_data.category_mask_all());

    // 1. 1-event A vs 3-event B: MUST emit per-step LengthMismatch for BOTH step 1 and step 2 with valid present_key!
    let rep_13 = zui_data.compare_recordings(doc_1^, doc_3^);
    if rep_13.compared_steps != 3 || rep_13.total_diff_steps != 2 || rep_13.first_diff_step() != 1 {
        return fail(1);
    }
    let first_13_ok = rep_13.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 1
                && !info.has_a
                && info.has_b
                && info.key_a.item_id == 0u64
                && info.key_b.item_id == 2u64
                && info.present_key.item_id == 2u64
                && info.reason.eq(zui_data.DiffReason.LengthMismatch)
        },
        _ => false,
    };
    if !first_13_ok { return fail(2); }
    let d13 = rep_13.diffs.as_slice();
    if d13.len() != 2 { return fail(3); }
    if d13[0].step_index != 1 || d13[0].has_a || !d13[0].has_b || d13[0].present_key.item_id != 2u64 { return fail(4); }
    if d13[1].step_index != 2 || d13[1].has_a || !d13[1].has_b || d13[1].present_key.item_id != 3u64 { return fail(5); }

    let f_13_diff = zui_data.filter_replay_pair_bilateral(doc_1^, doc_3^, rep_13^, opts_diff^, 10u64);
    let r13 = f_13_diff.rows.as_slice();
    let m13 = f_13_diff.matched_indices.as_slice();
    if r13.len() != 2 || m13.len() != 2 || f_13_diff.diff_count != 2 || f_13_diff.total_scanned != 3 { return fail(6); }
    if m13[0] != 1 || m13[1] != 2 { return fail(7); }
    if r13[0].step_index != 1 || r13[0].has_a || !r13[0].has_b || r13[0].item_key.item_id != 2u64 || !r13[0].is_diff {
        return fail(8);
    }
    if r13[1].step_index != 2 || r13[1].has_a || !r13[1].has_b || r13[1].item_key.item_id != 3u64 || !r13[1].is_diff {
        return fail(9);
    }

    let f_13_all = zui_data.filter_replay_pair_bilateral(doc_1^, doc_3^, rep_13^, opts_all^, 11u64);
    if f_13_all.rows.len() != 3 || f_13_all.diff_count != 2 { return fail(10); }
    if f_13_all.rows.as_slice()[0].item_key.item_id != 1u64 || f_13_all.rows.as_slice()[0].is_diff { return fail(11); }

    // 2. 3-event A vs 1-event B: exact bilateral symmetry!
    let rep_31 = zui_data.compare_recordings(doc_3^, doc_1^);
    if rep_31.compared_steps != 3 || rep_31.total_diff_steps != 2 || rep_31.first_diff_step() != 1 {
        return fail(12);
    }
    let first_31_ok = rep_31.status match {
        zui_data.DiffStatus.FirstDiffAt(info) => {
            info.step_index == 1
                && info.has_a
                && !info.has_b
                && info.key_a.item_id == 2u64
                && info.key_b.item_id == 0u64
                && info.present_key.item_id == 2u64
                && info.reason.eq(zui_data.DiffReason.LengthMismatch)
        },
        _ => false,
    };
    if !first_31_ok { return fail(13); }
    let d31 = rep_31.diffs.as_slice();
    if d31.len() != 2 || !d31[0].has_a || d31[0].has_b || d31[0].present_key.item_id != 2u64 { return fail(14); }
    if !d31[1].has_a || d31[1].has_b || d31[1].present_key.item_id != 3u64 { return fail(15); }

    let f_31_diff = zui_data.filter_replay_pair_bilateral(doc_3^, doc_1^, rep_31^, opts_diff^, 12u64);
    let r31 = f_31_diff.rows.as_slice();
    let m31 = f_31_diff.matched_indices.as_slice();
    if r31.len() != 2 || m31.len() != 2 || f_31_diff.diff_count != 2 || f_31_diff.total_scanned != 3 { return fail(16); }
    if m31[0] != 1 || m31[1] != 2 { return fail(17); }
    if r31[0].step_index != 1 || !r31[0].has_a || r31[0].has_b || r31[0].item_key.item_id != 2u64 || !r31[0].is_diff {
        return fail(18);
    }
    if r31[1].step_index != 2 || !r31[1].has_a || r31[1].has_b || r31[1].item_key.item_id != 3u64 || !r31[1].is_diff {
        return fail(19);
    }

    // 3. Candidate-only UTF-8 title/detail edits are searchable in bilateral filter even if baseline lacks the text!
    var doc_cand_edit = doc_3.clone();
    doc_cand_edit.events.at_mut(0).title = zui_data.string_from_bytes_lossless("候选专属标题-独有关键字");
    let rep_edit = zui_data.compare_recordings(doc_1^, doc_cand_edit^);
    let opts_cand_q = zui_data.PairFilterOptions.from_bytes("独有关键字", false, false, false, zui_data.category_mask_all());
    let f_cand_q = zui_data.filter_replay_pair_bilateral(doc_1^, doc_cand_edit^, rep_edit^, opts_cand_q^, 13u64);
    if f_cand_q.rows.len() != 1 || f_cand_q.rows.as_slice()[0].step_index != 0 || !f_cand_q.rows.as_slice()[0].is_diff {
        return fail(20);
    }
    return 0;
}

pub fn test_async_query_dual_source_stale_rejection() -> i32 {
    let root = zui_abi.RootId.new(1u64, 1u64);
    var coord = zui_data.AsyncQueryCoordinator.new(root, 77u64);

    // 1. Submit & accept pair query on (source_a_gen=1, source_b_gen=1).
    let r1 = coord.submit_pair(zui_data.QueryFilter.from_bytes("差异", true, false, zui_data.category_mask_all()), 1u64, 1u64);
    if !coord.is_pair_receipt_live(r1, 1u64, 1u64) { return fail(1); }
    var m1: Vec<i64> = Vec.new();
    m1.push(42);
    let o1 = coord.complete_pair(r1, m1, 1u64, 1u64);
    if !o1.eq(zui_data.CompleteOutcome.Accepted) || coord.committed_result.source_gen != 1u64 || coord.committed_result.source_b_gen != 1u64 {
        return fail(2);
    }

    // 2. Submit pair #2 on (1, 1), then B reloads to gen=2 (A unchanged at 1):
    //    complete_pair with mismatched live source_b_gen=2 MUST return DiscardedStale!
    let r2 = coord.submit_pair(zui_data.QueryFilter.from_bytes("输入法", false, false, zui_data.category_mask_all()), 1u64, 1u64);
    var m2_stale: Vec<i64> = Vec.new();
    m2_stale.push(99);
    let o2_stale_b = coord.complete_pair(r2, m2_stale, 1u64, 2u64);
    if !o2_stale_b.eq(zui_data.CompleteOutcome.DiscardedStale) || coord.stale_discard_count != 1u64 {
        return fail(3);
    }
    // Committed SWR result from #1 MUST remain intact!
    if coord.committed_result.len() != 1 || coord.committed_result.matched_indices.as_slice()[0] != 42 {
        return fail(4);
    }

    // 3. Also when sync_source_gens advances source_b_gen to 2, completing r2 with old (1, 1) MUST be DiscardedStale!
    coord.sync_source_gens(1u64, 2u64);
    if coord.is_receipt_live(r2) || coord.is_pair_receipt_live(r2, 1u64, 1u64) { return fail(5); }
    var m2_old: Vec<i64> = Vec.new();
    m2_old.push(100);
    let o2_old = coord.complete_pair(r2, m2_old, 1u64, 1u64);
    if !o2_old.eq(zui_data.CompleteOutcome.DiscardedStale) || coord.stale_discard_count != 2u64 {
        return fail(6);
    }

    // 4. Stale source_a_gen rejection even when source_b_gen is unchanged.
    let r3 = coord.submit_pair(zui_data.QueryFilter.from_bytes("渲染", false, false, zui_data.category_mask_all()), 1u64, 2u64);
    let o3_stale_a = coord.complete_pair(r3, Vec.new(), 2u64, 2u64);
    if !o3_stale_a.eq(zui_data.CompleteOutcome.DiscardedStale) || coord.stale_discard_count != 3u64 {
        return fail(7);
    }

    // 5. Fresh submission on matching (1, 2) succeeds cleanly.
    var m3_ok: Vec<i64> = Vec.new();
    m3_ok.push(108);
    let o3_ok = coord.complete_pair(r3, m3_ok, 1u64, 2u64);
    if !o3_ok.eq(zui_data.CompleteOutcome.Accepted) || coord.committed_result.source_gen != 1u64 || coord.committed_result.source_b_gen != 2u64 {
        return fail(8);
    }
    if coord.committed_result.len() != 1 || coord.committed_result.matched_indices.as_slice()[0] != 108 {
        return fail(9);
    }
    return 0;
}

pub fn test_vlist_screen_bounds_exclude_overscan_at_bottom() -> i32 {
    let keys = make_inst_vec(1u64, 520);
    var vlist = zui_data.VirtualList.new_fixed(28.0, 2, 4);

    // 1. At top (scroll_y = 0, viewport_h = 280 -> 10 on-screen rows [0, 10), overscan [0, 12)).
    let s_top = vlist.sync_viewport(0.0, 280.0, 1u64, keys.as_slice());
    if vlist.screen_start != 0 || vlist.screen_end != 10 { return fail(1); }
    if s_top.screen_start != 0 || s_top.screen_end != 10 { return fail(2); }
    if vlist.visible_start != 0 || vlist.visible_end_exclusive != 12 { return fail(3); }

    // 2. Mid-list (row 100 -> scroll_y = 2800): screen [100, 110), visible with overscan [98, 112).
    let s_mid = vlist.sync_viewport(100.0 * 28.0, 280.0, 1u64, keys.as_slice());
    if vlist.screen_start != 100 || vlist.screen_end != 110 { return fail(4); }
    if s_mid.screen_start != 100 || s_mid.screen_end != 110 { return fail(5); }
    if vlist.visible_start != 98 || vlist.visible_end_exclusive != 112 { return fail(6); }

    // 3. Round-3 counterexample: jump to last item 519!
    //    screen_start/screen_end MUST be [510, 520) so 519 is strictly inside [screen_start, screen_end),
    //    while visible_start/visible_end_exclusive include overscan [508, 520).
    let jump_last_y = vlist.row_offset_for(519, 520);
    let s_bot = vlist.sync_viewport(jump_last_y, 280.0, 1u64, keys.as_slice());
    if vlist.screen_start != 510 || vlist.screen_end != 520 { return fail(7); }
    if s_bot.screen_start != 510 || s_bot.screen_end != 520 { return fail(8); }
    if !(519 >= vlist.screen_start && 519 < vlist.screen_end) { return fail(9); }
    if vlist.visible_start != 508 || vlist.visible_end_exclusive != 520 { return fail(10); }

    // 4. Variable-height mode at bottom also keeps item 519 strictly inside [screen_start, screen_end)
    //    and strictly separates overscan in visible_start!
    var vvar = zui_data.VirtualList.new_variable(520, 28.0, 2, 4);
    let _ = vvar.heights.set_measured(515, 56.0);
    let jump_var_y = vvar.row_offset_for(519, 520);
    let s_vbot = vvar.sync_viewport(jump_var_y, 280.0, 1u64, keys.as_slice());
    if !(519 >= vvar.screen_start && 519 < vvar.screen_end) { return fail(11); }
    if s_vbot.screen_start != vvar.screen_start || s_vbot.screen_end != vvar.screen_end { return fail(12); }
    if !(vvar.visible_start < vvar.screen_start) || vvar.visible_end_exclusive != 520 { return fail(13); }
    return 0;
}

pub fn test_zrec_v1_category_and_severity_domain_validation() -> i32 {
    // 1. Checked enum code helpers accept ONLY valid v1 domain codes (category 0..=5, severity 0..=3).
    var c: u32 = 0u32;
    while c <= 5u32 {
        let ok_c = zui_data.EventCategory.from_code_checked(c) match {
            Option.Some(v) => v.code() == c,
            Option.None() => false,
        };
        if !ok_c { return fail(1); }
        c += 1u32;
    }
    let bad_c6 = zui_data.EventCategory.from_code_checked(6u32) match { Option.None() => true, _ => false };
    let bad_c99 = zui_data.EventCategory.from_code_checked(99u32) match { Option.None() => true, _ => false };
    if !bad_c6 || !bad_c99 { return fail(2); }

    var s: u32 = 0u32;
    while s <= 3u32 {
        let ok_s = zui_data.EventSeverity.from_code_checked(s) match {
            Option.Some(v) => v.code() == s,
            Option.None() => false,
        };
        if !ok_s { return fail(3); }
        s += 1u32;
    }
    let bad_s4 = zui_data.EventSeverity.from_code_checked(4u32) match { Option.None() => true, _ => false };
    let bad_s99 = zui_data.EventSeverity.from_code_checked(99u32) match { Option.None() => true, _ => false };
    if !bad_s4 || !bad_s99 { return fail(4); }

    // 2. Round-4 P0 #1 counterexample: line 1 = header, line 2 = `# name=...`, line 3 = event 0.
    //    Changing line 3 field 4 (category_id) from `0` to `99` MUST fail with MalformedRow(line=3, field=4),
    //    NEVER Ok or NoDiff!
    let base_raw = "ZUI_REPLAY_V1\n# name=域校验基准\n0\t1\t0\t0\t0\t12345\t0\t事件零\t详情零\ttarget/0\n";
    let r_base = zui_data.decode_recording_v1_checked(base_raw, 1u64, 1u64);
    if !r_base.status.is_ok() || r_base.doc.len() != 1 { return fail(5); }

    let bad_cat_raw = "ZUI_REPLAY_V1\n# name=域校验坏分类\n0\t1\t0\t99\t0\t12345\t0\t事件零\t详情零\ttarget/0\n";
    let r_bad_cat = zui_data.decode_recording_v1_checked(bad_cat_raw, 2u64, 1u64);
    if r_bad_cat.status.is_ok() || !r_bad_cat.status.eq(zui_data.LoadRecordingStatus.MalformedRow) { return fail(6); }
    if r_bad_cat.error_line != 3 || r_bad_cat.error_field != 4 { return fail(7); }
    if r_bad_cat.doc.is_present() || r_bad_cat.doc.len() != 0 { return fail(8); }
    // Comparing baseline against rejected doc MUST NOT produce NoDiff!
    let cmp_bad_cat = zui_data.compare_recordings(r_base.doc^, r_bad_cat.doc^);
    if cmp_bad_cat.is_no_diff() { return fail(9); }

    // Boundary category_id == 6u32 on line 3 -> MalformedRow(line=3, field=4).
    let bad_cat6_raw = "ZUI_REPLAY_V1\n# name=边界分类\n0\t1\t0\t6\t0\t12345\t0\t事件零\t详情零\ttarget/0\n";
    let r_bad_cat6 = zui_data.decode_recording_v1_checked(bad_cat6_raw, 2u64, 1u64);
    if !r_bad_cat6.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_bad_cat6.error_line != 3 || r_bad_cat6.error_field != 4 {
        return fail(10);
    }

    // 3. Round-4 P0 #1 counterexample: changing line 3 field 5 (severity_id) from `0` to `99`
    //    MUST fail with MalformedRow(line=3, field=5), NEVER Ok or NoDiff!
    let bad_sev_raw = "ZUI_REPLAY_V1\n# name=域校验坏级别\n0\t1\t0\t0\t99\t12345\t0\t事件零\t详情零\ttarget/0\n";
    let r_bad_sev = zui_data.decode_recording_v1_checked(bad_sev_raw, 3u64, 1u64);
    if r_bad_sev.status.is_ok() || !r_bad_sev.status.eq(zui_data.LoadRecordingStatus.MalformedRow) { return fail(11); }
    if r_bad_sev.error_line != 3 || r_bad_sev.error_field != 5 { return fail(12); }
    if r_bad_sev.doc.is_present() || r_bad_sev.doc.len() != 0 { return fail(13); }
    let cmp_bad_sev = zui_data.compare_recordings(r_base.doc^, r_bad_sev.doc^);
    if cmp_bad_sev.is_no_diff() { return fail(14); }

    // Boundary severity_id == 4u32 on line 3 -> MalformedRow(line=3, field=5).
    let bad_sev4_raw = "ZUI_REPLAY_V1\n# name=边界级别\n0\t1\t0\t0\t4\t12345\t0\t事件零\t详情零\ttarget/0\n";
    let r_bad_sev4 = zui_data.decode_recording_v1_checked(bad_sev4_raw, 3u64, 1u64);
    if !r_bad_sev4.status.eq(zui_data.LoadRecordingStatus.MalformedRow) || r_bad_sev4.error_line != 3 || r_bad_sev4.error_field != 5 {
        return fail(15);
    }

    // 4. All valid category codes (0..5) and severity codes (0..3) decode cleanly with exact values.
    let valid_all = "ZUI_REPLAY_V1\n# name=全合法枚举\n0\t1\t0\t0\t0\t10\t0\ta\tb\tc\n1\t2\t1\t1\t1\t11\t0\ta\tb\tc\n2\t3\t2\t2\t2\t12\t0\ta\tb\tc\n3\t4\t3\t3\t3\t13\t1\ta\tb\tc\n4\t5\t4\t4\t0\t14\t0\ta\tb\tc\n5\t6\t5\t5\t1\t15\t0\ta\tb\tc\n";
    let r_all = zui_data.decode_recording_v1_checked(valid_all, 4u64, 1u64);
    if !r_all.status.is_ok() || r_all.doc.len() != 6 { return fail(16); }
    if !r_all.doc.events.at(5).category.eq(zui_data.EventCategory.State) { return fail(17); }
    if !r_all.doc.events.at(3).severity.eq(zui_data.EventSeverity.Diff) { return fail(18); }
    return 0;
}

pub fn test_stable_event_instance_identity_duplicate_keys_and_fast_path() -> i32 {
    // 1. Duplicate business key `item_id == 1` at step #0 and step #1 (plus another dup at step #3).
    let dup_a_raw = "ZUI_REPLAY_V1\n# name=重复业务键A\n0\t1\t100\t0\t0\t111\t0\t首条输入事件\t仅步0独有\ttarget/0\n1\t1\t200\t2\t1\t222\t0\t次条渲染事件\t仅步1筛选命中\ttarget/1\n2\t2\t300\t1\t0\t333\t0\t独立布局事件\t步2\ttarget/2\n3\t1\t400\t5\t2\t444\t0\t第三条重复键\t步3\ttarget/3\n";
    let res_a = zui_data.decode_recording_v1_checked(dup_a_raw, 1u64, 7u64);
    if !res_a.status.is_ok() || res_a.doc.len() != 4 { return fail(1); }
    let doc_a = res_a.doc;

    if doc_a.events.at(0).occurrence != 0u32 { return fail(2); }
    if doc_a.events.at(1).occurrence != 1u32 { return fail(3); }
    if doc_a.events.at(2).occurrence != 0u32 { return fail(4); }
    if doc_a.events.at(3).occurrence != 2u32 { return fail(5); }

    let key1 = doc_a.events.at(0).item_key;
    if !doc_a.events.at(1).item_key.eq(key1) || !doc_a.events.at(3).item_key.eq(key1) { return fail(6); }

    // 2. Exact instance lookup distinguishes duplicate ItemKeys by occurrence!
    if doc_a.find_index_by_instance(key1, 0u32) != 0 { return fail(7); }
    if doc_a.find_index_by_instance(key1, 1u32) != 1 { return fail(8); }
    if doc_a.find_index_by_instance(key1, 2u32) != 3 { return fail(9); }
    if doc_a.find_index_by_instance(key1, 3u32) != -1 { return fail(10); }
    // Backwards-compatible `find_step_by_key` still returns first match (0).
    if doc_a.find_step_by_key(key1) != 0 { return fail(11); }

    // 3. `event_instance_key` and `collect_instance_keys` produce distinct InstanceKeys for duplicate ItemKeys.
    let ik0 = doc_a.event_instance_key(0, 1u32, 99u64);
    let ik1 = doc_a.event_instance_key(1, 1u32, 99u64);
    let ik3 = doc_a.event_instance_key(3, 1u32, 99u64);
    if ik0.eq(ik1) || ik1.eq(ik3) || ik0.occurrence != 0u32 || ik1.occurrence != 1u32 || ik3.occurrence != 2u32 {
        return fail(12);
    }
    if doc_a.event_instance_key(-1, 1u32, 99u64).is_valid() || doc_a.event_instance_key(4, 1u32, 99u64).is_valid() {
        return fail(13);
    }
    let collected = doc_a.collect_instance_keys(1u32, 99u64);
    if collected.len() != 4 || !collected.as_slice()[1].eq(ik1) || !collected.as_slice()[3].eq(ik3) {
        return fail(14);
    }

    // 4. Bilateral filter preserves step #1's original `occurrence == 1u32` and `instance_key`
    //    even when step #0 is filtered OUT! (NEVER renumbered to 0!)
    //    Also include B-only trailing rows with duplicate item_id == 9 to verify B-only occurrence preservation.
    let dup_b_raw = "ZUI_REPLAY_V1\n# name=重复业务键B\n0\t1\t100\t0\t0\t111\t0\t首条输入事件\t仅步0独有\ttarget/0\n1\t1\t200\t2\t1\t222\t0\t次条渲染事件\t仅步1筛选命中\ttarget/1\n2\t2\t300\t1\t0\t333\t0\t独立布局事件\t步2\ttarget/2\n3\t1\t400\t5\t2\t444\t0\t第三条重复键\t步3\ttarget/3\n4\t9\t500\t0\t0\t555\t0\t仅B尾部首条\t尾部A\ttarget/4\n5\t9\t600\t0\t0\t666\t0\t仅B尾部重复\t尾部命中B\ttarget/5\n";
    let res_b = zui_data.decode_recording_v1_checked(dup_b_raw, 2u64, 11u64);
    if !res_b.status.is_ok() || res_b.doc.len() != 6 { return fail(15); }
    let doc_b = res_b.doc;
    if doc_b.events.at(4).occurrence != 0u32 || doc_b.events.at(5).occurrence != 1u32 { return fail(16); }

    let rep_ab = zui_data.compare_recordings(doc_a^, doc_b^);
    let opts_all = zui_data.PairFilterOptions.from_bytes("", false, false, false, zui_data.category_mask_all());
    let f_all = zui_data.filter_replay_pair_bilateral(doc_a^, doc_b^, rep_ab^, opts_all^, 1u64);
    if f_all.rows.len() != 6 { return fail(17); }
    let row0_unfiltered = f_all.rows.as_slice()[0];
    let row1_unfiltered = f_all.rows.as_slice()[1];
    let row5_unfiltered = f_all.rows.as_slice()[5];
    if row0_unfiltered.occurrence != 0u32 || row1_unfiltered.occurrence != 1u32 { return fail(18); }
    if row0_unfiltered.instance_key.eq(row1_unfiltered.instance_key) { return fail(19); }
    if row5_unfiltered.has_a || !row5_unfiltered.has_b || row5_unfiltered.occurrence != 1u32 { return fail(20); }
    if row5_unfiltered.instance_key.occurrence != 1u32 || !row5_unfiltered.instance_key.item.eq(doc_b.events.at(5).item_key) {
        return fail(21);
    }

    // Filter OUT step #0 so only step #1 matches: step #1 MUST keep occurrence == 1u32 and exact same InstanceKey!
    let opts_only_step1 = zui_data.PairFilterOptions.from_bytes("仅步1筛选命中", false, false, false, zui_data.category_mask_all());
    let f_step1 = zui_data.filter_replay_pair_bilateral(doc_a^, doc_b^, rep_ab^, opts_only_step1^, 2u64);
    if f_step1.rows.len() != 1 { return fail(22); }
    let filtered_row1 = f_step1.rows.as_slice()[0];
    if filtered_row1.step_index != 1 || filtered_row1.occurrence != 1u32 { return fail(23); }
    if !filtered_row1.instance_key.eq(row1_unfiltered.instance_key) { return fail(24); }

    // Filter OUT B-only step #4 so only B-only step #5 matches: step #5 MUST keep occurrence == 1u32 and exact same InstanceKey!
    let opts_only_step5 = zui_data.PairFilterOptions.from_bytes("尾部命中B", false, false, false, zui_data.category_mask_all());
    let f_step5 = zui_data.filter_replay_pair_bilateral(doc_a^, doc_b^, rep_ab^, opts_only_step5^, 3u64);
    if f_step5.rows.len() != 1 { return fail(25); }
    let filtered_row5 = f_step5.rows.as_slice()[0];
    if filtered_row5.step_index != 5 || filtered_row5.occurrence != 1u32 { return fail(26); }
    if !filtered_row5.instance_key.eq(row5_unfiltered.instance_key) { return fail(27); }

    // 5. Unique-key fast path: every event in `build_chinese_demo(1, 1, 520)` has `occurrence == 0u32`.
    let demo = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    if demo.len() != 520 { return fail(28); }
    var i: i64 = 0;
    while i < demo.len() {
        if demo.events.at(i).occurrence != 0u32 { return fail(29); }
        i += 1;
    }
    if demo.find_index_by_instance(demo.events.at(42).item_key, 0u32) != 42 { return fail(30); }
    if demo.find_index_by_instance(demo.events.at(42).item_key, 1u32) != -1 { return fail(31); }
    return 0;
}



