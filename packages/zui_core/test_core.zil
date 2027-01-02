// Comprehensive unit tests for zui_core (v0.6.2 Core Runtime).
import lib as zui_core;
import zui_abi;
import std.string;

// ---- Helper Calc functions (top-level fn pointers for clean, deterministic DAG tests) ----

fn calc_double_a(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let sig_a = g.calc_input_sig(me, 0)!;
    let a = g.track_sig_i64(me, sig_a)!;
    return zui_core.SigVal.I64(a * 2);
}

fn calc_plus_five_a(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let sig_a = g.calc_input_sig(me, 0)!;
    let a = g.track_sig_i64(me, sig_a)!;
    return zui_core.SigVal.I64(a + 5);
}

fn calc_sum_two_calcs(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let cb = g.calc_input_calc(me, 0)!;
    let cc = g.calc_input_calc(me, 1)!;
    let b = g.track_calc_i64(me, cb)!;
    let c = g.track_calc_i64(me, cc)!;
    return zui_core.SigVal.I64(b + c);
}

fn calc_is_positive(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let sig_a = g.calc_input_sig(me, 0)!;
    let a = g.track_sig_i64(me, sig_a)!;
    return zui_core.SigVal.Bool(a > 0);
}

fn calc_bool_to_code(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let cb = g.calc_input_calc(me, 0)!;
    let flag = g.track_calc_bool(me, cb)!;
    return zui_core.SigVal.I64(if flag { 100 } else { -100 });
}

fn calc_cycle_hop(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let peer = g.calc_input_calc(me, 0)!;
    let v = g.track_calc_i64(me, peer)!;
    return zui_core.SigVal.I64(v + 1);
}

fn calc_illegal_write(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let sig_a = g.calc_input_sig(me, 0)!;
    let _ = g.set_i64(sig_a, 999)!;
    return zui_core.SigVal.I64(0);
}

fn eq_i64_ref(a: i64^, b: i64^) -> bool {
    return a.* == b.*;
}

// ---- Test 1: Non-wrapping generation retirement & two gen-1 stores distinction ----

pub fn test_slot_store_retirement_and_store_distinction() -> i32 {
    var s1 = zui_core.SlotStore.<i64>.new(1u64, 1u64);
    var s2 = zui_core.SlotStore.<i64>.new(2u64, 1u64);

    let h1 = s1.alloc(111) match { .ok(h) => h, .err(_) => { return 1; } };
    let h2 = s2.alloc(222) match { .ok(h) => h, .err(_) => { return 2; } };

    // Both are slot 0, gen 1, store_gen 1, but different store_id => MUST NOT be accepted cross-store.
    if h1.slot != 0u32 || h2.slot != 0u32 || h1.gen != 1u64 || h2.gen != 1u64 { return 3; }
    s2.get(h1) match {
        .ok(_) => { return 4; }
        .err(e) => {
            e match {
                zui_core.StoreError.WrongStore => {}
                _ => { return 5; }
            };
        }
    };

    // Free-list reuse advances generation (1 -> 2), revoking h1.
    let v1 = s1.remove(h1) match { .ok(v) => v, .err(_) => { return 6; } };
    if v1 != 111 { return 7; }
    s1.get(h1) match {
        .ok(_) => { return 8; }
        .err(e) => {
            e match {
                zui_core.StoreError.Revoked => {}
                _ => { return 9; }
            };
        }
    };

    let h1_reused = s1.alloc(333) match { .ok(h) => h, .err(_) => { return 10; } };
    if h1_reused.slot != 0u32 || h1_reused.gen != 2u64 { return 11; }

    // Advance slot 0 to gen_max() and remove -> MUST retire permanently (never wrap or reuse!).
    let h_max = s1.advance_slot_gen_to(h1_reused, zui_abi.gen_max()) match {
        .ok(h) => h,
        .err(_) => { return 12; }
    };
    let _ = s1.remove(h_max) match { .ok(v) => v, .err(_) => { return 13; } };

    if s1.retired_count() != 1 || s1.free_count() != 0 { return 14; }
    s1.slot_state(0u32) match {
        zui_core.SlotState.Retired => {}
        _ => { return 15; }
    };

    // Next allocation MUST NOT reuse retired slot 0; it must allocate slot 1 with gen 1.
    let h_next = s1.alloc(444) match { .ok(h) => h, .err(_) => { return 16; } };
    if h_next.slot != 1u32 || h_next.gen != 1u64 { return 17; }

    // Old exhausted handle remains permanently Revoked.
    s1.get(h_max) match {
        .ok(_) => { return 18; }
        .err(e) => {
            e match {
                zui_core.StoreError.Revoked => {}
                _ => { return 19; }
            };
        }
    };
    return 0;
}

// ---- Test 2: Root / Scope / Instance reuse key & revoke-before-reclaim ----

pub fn test_scope_reuse_and_revoke_before_reclaim() -> i32 {
    var root = zui_core.Root.new(7u64, 1u64);
    let rscope = root.root_scope();
    let child_scope = root.create_scope(rscope) match { .ok(s) => s, .err(_) => { return 1; } };

    // Structural reuse key (parent_scope, local_pos, widget_kind)
    let key_a = zui_core.ReuseKey.by_pos(child_scope, 0u32, 10u32);
    let m1 = root.mount_or_reuse_instance(key_a) match { .ok(m) => m, .err(_) => { return 2; } };
    if m1.reused { return 3; }

    // Mounting same key reuses instance and preserves BindingId.
    let m2 = root.mount_or_reuse_instance(key_a) match { .ok(m) => m, .err(_) => { return 4; } };
    if !m2.reused || !m2.binding.eq(m1.binding) { return 5; }

    // Different widget_kind at same pos creates a separate instance.
    let key_b = zui_core.ReuseKey.by_pos(child_scope, 0u32, 20u32);
    let m3 = root.mount_or_reuse_instance(key_b) match { .ok(m) => m, .err(_) => { return 6; } };
    if m3.reused || m3.binding.eq(m1.binding) { return 7; }

    // Attach active edges, then rebind -> old BindingId & ActionBindingId IMMEDIATELY dead, edges cleared, teardown queued.
    let dummy_target = zui_abi.SlotHandle.new(zui_abi.StoreTag.new(99u64, 1u64), 0u32, 1u64);
    root.attach_edge(m1.instance, 1u32, dummy_target) match { .ok(_) => {}, .err(_) => { return 8; } };
    root.attach_edge(m1.instance, 2u32, dummy_target) match { .ok(_) => {}, .err(_) => { return 9; } };

    let new_bid = root.rebind_instance(m1.instance) match { .ok(b) => b, .err(_) => { return 10; } };
    if root.is_binding_alive(m1.binding) { return 11; }
    if root.is_action_alive(m1.action_binding) { return 12; }
    if !root.is_binding_alive(new_bid) { return 13; }
    let edge_cnt = root.active_edge_count(m1.instance) match { .ok(c) => c, .err(_) => { return 14; } };
    if edge_cnt != 0 { return 15; }
    if root.pending_teardown_count() != 1 { return 16; }

    // Revoke child_scope -> revokes both instances + scope, old handles return explicit Revoked error.
    let revoked_cnt = root.revoke_scope(child_scope) match { .ok(c) => c, .err(_) => { return 17; } };
    if revoked_cnt != 3 { return 18; }
    if root.is_scope_alive(child_scope) || root.is_binding_alive(new_bid) || root.is_binding_alive(m3.binding) {
        return 19;
    }
    root.get_binding(m1.instance) match {
        .ok(_) => { return 20; }
        .err(e) => {
            e match {
                zui_core.ScopeError.Revoked => {}
                _ => { return 21; }
            };
        }
    };
    let td = root.drain_teardown_queue();
    if td.len() != 4 { return 22; }
    if root.pending_teardown_count() != 0 { return 23; }
    return 0;
}

// ---- Test 3: Revoked Sig returns explicit Revoked error (never false/0) + TypedSigStore<T> ----

pub fn test_sig_revoke_returns_explicit_revoked_and_typed_store() -> i32 {
    var g = zui_core.ReactiveGraph.new(1u64);
    let sb = g.create_sig_bool(true) match { .ok(h) => h, .err(_) => { return 1; } };
    let si = g.create_sig_i64(42) match { .ok(h) => h, .err(_) => { return 2; } };
    let ss = g.create_sig_str(zui_core.str_from_bytes_safe("hello")) match { .ok(h) => h, .err(_) => { return 3; } };

    g.revoke_sig(sb) match { .ok(_) => {}, .err(_) => { return 4; } };
    g.revoke_sig(si) match { .ok(_) => {}, .err(_) => { return 5; } };
    g.revoke_sig(ss) match { .ok(_) => {}, .err(_) => { return 6; } };

    g.get_bool(sb) match {
        .ok(_) => { return 7; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.Revoked => {}
                _ => { return 8; }
            };
        }
    };
    g.get_i64(si) match {
        .ok(_) => { return 9; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.Revoked => {}
                _ => { return 10; }
            };
        }
    };
    g.get_str(ss) match {
        .ok(_) => { return 11; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.Revoked => {}
                _ => { return 12; }
            };
        }
    };

    // Generic TypedSigStore<i64> with equality cutoff and revoke.
    var ts = zui_core.TypedSigStore.<i64>.new(50u64, 1u64);
    let th = ts.create(77) match { .ok(h) => h, .err(_) => { return 13; } };
    let ch1 = ts.set_with_eq(th, 77, eq_i64_ref) match { .ok(b) => b, .err(_) => { return 14; } };
    if ch1 { return 15; }
    let ch2 = ts.set_with_eq(th, 88, eq_i64_ref) match { .ok(b) => b, .err(_) => { return 16; } };
    if !ch2 { return 17; }
    ts.revoke(th) match { .ok(_) => {}, .err(_) => { return 18; } };
    ts.get(th) match {
        .ok(_) => { return 19; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.Revoked => {}
                _ => { return 20; }
            };
        }
    };
    return 0;
}

// ---- Test 4: Diamond Calc glitch-freedom + equality cutoff ----

pub fn test_diamond_calc_glitch_freedom_and_equality_cutoff() -> i32 {
    var g = zui_core.ReactiveGraph.new(2u64);
    let sig_a = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 1; } };

    var in_b: Vec<zui_core.DepTarget> = Vec.new();
    in_b.push(zui_core.DepTarget.Sig(sig_a));
    let calc_b = g.create_calc(calc_double_a, in_b, 1) match { .ok(h) => h, .err(_) => { return 2; } };

    var in_c: Vec<zui_core.DepTarget> = Vec.new();
    in_c.push(zui_core.DepTarget.Sig(sig_a));
    let calc_c = g.create_calc(calc_plus_five_a, in_c, 2) match { .ok(h) => h, .err(_) => { return 3; } };

    var in_d: Vec<zui_core.DepTarget> = Vec.new();
    in_d.push(zui_core.DepTarget.Calc(calc_b));
    in_d.push(zui_core.DepTarget.Calc(calc_c));
    let calc_d = g.create_calc(calc_sum_two_calcs, in_d, 3) match { .ok(h) => h, .err(_) => { return 4; } };

    g.watch_calc(calc_d) match { .ok(_) => {}, .err(_) => { return 5; } };

    // Initial evaluation: A=10 => B=20, C=15, D=35
    let d1 = g.eval_calc_i64(calc_d) match { .ok(v) => v, .err(_) => { return 6; } };
    if d1 != 35 { return 7; }
    let cnt1 = g.calc_eval_count(calc_d) match { .ok(c) => c, .err(_) => { return 8; } };
    if cnt1 != 1u64 { return 9; }

    // Update A=20 -> B=40, C=25, D=65; D MUST evaluate ONCE with consistent new B and C!
    let changed = g.set_i64(sig_a, 20) match { .ok(c) => c, .err(_) => { return 10; } };
    if !changed { return 11; }
    let d2 = g.eval_calc_i64(calc_d) match { .ok(v) => v, .err(_) => { return 12; } };
    if d2 != 65 { return 13; }
    let cnt2 = g.calc_eval_count(calc_d) match { .ok(c) => c, .err(_) => { return 14; } };
    if cnt2 != 2u64 { return 15; }

    // Equality cutoff on Sig: writing same value 20 does NOT advance rev or re-eval D.
    let rev_before = g.model_rev().rev;
    let changed_same = g.set_i64(sig_a, 20) match { .ok(c) => c, .err(_) => { return 16; } };
    if changed_same { return 17; }
    if g.model_rev().rev != rev_before { return 18; }
    let d3 = g.eval_calc_i64(calc_d) match { .ok(v) => v, .err(_) => { return 19; } };
    if d3 != 65 { return 20; }
    let cnt3 = g.calc_eval_count(calc_d) match { .ok(c) => c, .err(_) => { return 21; } };
    if cnt3 != 2u64 { return 22; }

    // Equality cutoff on Calc: E = (A > 0), F = code(E). Changing A 20 -> 30 keeps E == true, so F MUST NOT re-eval!
    var in_e: Vec<zui_core.DepTarget> = Vec.new();
    in_e.push(zui_core.DepTarget.Sig(sig_a));
    let calc_e = g.create_calc(calc_is_positive, in_e, 4) match { .ok(h) => h, .err(_) => { return 23; } };
    var in_f: Vec<zui_core.DepTarget> = Vec.new();
    in_f.push(zui_core.DepTarget.Calc(calc_e));
    let calc_f = g.create_calc(calc_bool_to_code, in_f, 5) match { .ok(h) => h, .err(_) => { return 24; } };
    g.watch_calc(calc_f) match { .ok(_) => {}, .err(_) => { return 25; } };

    let f1 = g.eval_calc_i64(calc_f) match { .ok(v) => v, .err(_) => { return 26; } };
    if f1 != 100 { return 27; }
    let _ = g.set_i64(sig_a, 30) match { .ok(c) => c, .err(_) => { return 28; } };
    let f2 = g.eval_calc_i64(calc_f) match { .ok(v) => v, .err(_) => { return 29; } };
    if f2 != 100 { return 30; }
    let f_evals = g.calc_eval_count(calc_f) match { .ok(c) => c, .err(_) => { return 31; } };
    if f_evals != 1u64 { return 32; }
    return 0;
}

// ---- Test 5: Calc cycle detection + write-during-derive rejection + cold disconnect ----

pub fn test_calc_cycle_write_guard_and_cold_disconnect() -> i32 {
    var g = zui_core.ReactiveGraph.new(3u64);

    // Cycle: X -> Y -> X
    let cx = g.create_calc(calc_cycle_hop, Vec.new(), 10) match { .ok(h) => h, .err(_) => { return 1; } };
    let cy = g.create_calc(calc_cycle_hop, Vec.new(), 11) match { .ok(h) => h, .err(_) => { return 2; } };
    var ix: Vec<zui_core.DepTarget> = Vec.new();
    ix.push(zui_core.DepTarget.Calc(cy));
    var iy: Vec<zui_core.DepTarget> = Vec.new();
    iy.push(zui_core.DepTarget.Calc(cx));
    g.set_calc_inputs(cx, ix) match { .ok(_) => {}, .err(_) => { return 3; } };
    g.set_calc_inputs(cy, iy) match { .ok(_) => {}, .err(_) => { return 4; } };

    g.eval_calc(cx) match {
        .ok(_) => { return 5; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.CycleDetected => {}
                _ => { return 6; }
            };
        }
    };

    // Derived evaluation phase guard: writing a signal inside Calc MUST return WriteDuringDerive!
    let sig_a = g.create_sig_i64(5) match { .ok(h) => h, .err(_) => { return 7; } };
    var iw: Vec<zui_core.DepTarget> = Vec.new();
    iw.push(zui_core.DepTarget.Sig(sig_a));
    let c_bad = g.create_calc(calc_illegal_write, iw, 12) match { .ok(h) => h, .err(_) => { return 8; } };
    g.eval_calc(c_bad) match {
        .ok(_) => { return 9; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.WriteDuringDerive => {}
                _ => { return 10; }
            };
        }
    };
    // Verify sig_a was NOT mutated!
    let a_val = g.get_i64(sig_a) match { .ok(v) => v, .err(_) => { return 11; } };
    if a_val != 5 { return 12; }

    // Cold disconnection when last downstream leaves: A -> B -> D.
    var ib: Vec<zui_core.DepTarget> = Vec.new();
    ib.push(zui_core.DepTarget.Sig(sig_a));
    let cb = g.create_calc(calc_double_a, ib, 13) match { .ok(h) => h, .err(_) => { return 13; } };
    var id: Vec<zui_core.DepTarget> = Vec.new();
    id.push(zui_core.DepTarget.Calc(cb));
    id.push(zui_core.DepTarget.Calc(cb));
    let cd = g.create_calc(calc_sum_two_calcs, id, 14) match { .ok(h) => h, .err(_) => { return 14; } };
    g.watch_calc(cd) match { .ok(_) => {}, .err(_) => { return 15; } };
    let v = g.eval_calc_i64(cd) match { .ok(x) => x, .err(_) => { return 16; } };
    if v != 20 { return 17; }
    let rc_warm = g.sig_reader_count(sig_a) match { .ok(c) => c, .err(_) => { return 18; } };
    if rc_warm != 1 { return 19; }

    // Unwatching cd disconnects cd and cascades cold disconnect to cb -> sig_a has 0 readers!
    g.unwatch_calc(cd) match { .ok(_) => {}, .err(_) => { return 20; } };
    let rc_cold = g.sig_reader_count(sig_a) match { .ok(c) => c, .err(_) => { return 21; } };
    if rc_cold != 0 { return 22; }
    let b_cold = g.calc_is_cold(cb) match { .ok(c) => c, .err(_) => { return 23; } };
    let d_cold = g.calc_is_cold(cd) match { .ok(c) => c, .err(_) => { return 24; } };
    if !b_cold || !d_cold { return 25; }
    return 0;
}

// ---- Test 6: ASig stale-request discard & explicit cancellation ----

pub fn test_asig_latest_wins_and_cancellation() -> i32 {
    var g = zui_core.ReactiveGraph.new(4u64);
    let root_id = zui_abi.RootId.new(1u64, 1u64);
    let ah = g.create_asig_pending() match { .ok(h) => h, .err(_) => { return 1; } };

    let t1 = g.asig_begin_request(ah, root_id, 1u64) match { .ok(t) => t, .err(_) => { return 2; } };
    let t2 = g.asig_begin_request(ah, root_id, 1u64) match { .ok(t) => t, .err(_) => { return 3; } };

    // Stale t1 resolves late -> MUST be discarded!
    let ok1 = g.asig_resolve(ah, t1, zui_core.SigVal.I64(100)) match { .ok(b) => b, .err(_) => { return 4; } };
    if ok1 { return 5; }

    // Current t2 resolves -> accepted -> Ready(200).
    let ok2 = g.asig_resolve(ah, t2, zui_core.SigVal.I64(200)) match { .ok(b) => b, .err(_) => { return 6; } };
    if !ok2 { return 7; }

    // Start refresh t3 -> state MUST be Refreshing(200, seq=3) preserving stale value.
    let t3 = g.asig_begin_request(ah, root_id, 1u64) match { .ok(t) => t, .err(_) => { return 8; } };
    let st3 = g.asig_state(ah) match { .ok(s) => s, .err(_) => { return 9; } };
    st3 match {
        zui_core.ASigState.Refreshing(v, seq) => {
            if seq != t3.req_seq { return 10; }
            v match {
                zui_core.SigVal.I64(n) => { if n != 200 { return 11; } }
                _ => { return 12; }
            };
        }
        _ => { return 13; }
    };

    // Explicit cancel revokes receipt immediately -> late t3 resolve & fail both discarded!
    let cancelled = g.asig_cancel(ah) match { .ok(b) => b, .err(_) => { return 14; } };
    if !cancelled { return 15; }
    let late_ok = g.asig_resolve(ah, t3, zui_core.SigVal.I64(999)) match { .ok(b) => b, .err(_) => { return 16; } };
    let late_fail = g.asig_fail(ah, t3, 500) match { .ok(b) => b, .err(_) => { return 17; } };
    if late_ok || late_fail { return 18; }

    // Start t4 and fail -> Failed(Some(200), 404).
    let t4 = g.asig_begin_request(ah, root_id, 1u64) match { .ok(t) => t, .err(_) => { return 19; } };
    let fail4 = g.asig_fail(ah, t4, 404) match { .ok(b) => b, .err(_) => { return 20; } };
    if !fail4 { return 21; }
    let st4 = g.asig_state(ah) match { .ok(s) => s, .err(_) => { return 22; } };
    st4 match {
        zui_core.ASigState.Failed(stale_opt, code) => {
            if code != 404 { return 23; }
            stale_opt match {
                Option.Some(v) => {
                    v match {
                        zui_core.SigVal.I64(n) => { if n != 200 { return 24; } }
                        _ => { return 25; }
                    };
                }
                Option.None() => { return 26; }
            };
        }
        _ => { return 27; }
    };
    return 0;
}

// ---- Test 7: KeySel A->B notifies ONLY A and B buckets & deletes empty buckets ----

pub fn test_keysel_selective_notify_and_bucket_cleanup() -> i32 {
    var ks = zui_core.KeySel.new();
    let ka = zui_abi.ItemKey.new(1u64, 1u64, 10u64, 1u64);
    let kb = zui_abi.ItemKey.new(1u64, 1u64, 20u64, 1u64);
    let kc = zui_abi.ItemKey.new(1u64, 1u64, 30u64, 1u64);

    let _ = ks.subscribe(ka, 101u64);
    let _ = ks.subscribe(ka, 102u64);
    let _ = ks.subscribe(kb, 201u64);
    let _ = ks.subscribe(kc, 301u64);
    if ks.bucket_count() != 3 { return 1; }

    // Select A -> wakes 101, 102 only.
    let w1 = ks.select_single(ka);
    if w1.len() != 2 { return 2; }
    if ks.bucket_notify_count(ka) != 1u64 || ks.bucket_notify_count(kb) != 0u64 || ks.bucket_notify_count(kc) != 0u64 {
        return 3;
    }

    // Change selection A -> B -> wakes ONLY A's (101, 102) and B's (201); C MUST remain untouched!
    let w2 = ks.select_single(kb);
    if w2.len() != 3 { return 4; }
    if ks.bucket_notify_count(ka) != 2u64 || ks.bucket_notify_count(kb) != 1u64 || ks.bucket_notify_count(kc) != 0u64 {
        return 5;
    }
    if ks.is_selected(ka) || !ks.is_selected(kb) || ks.is_selected(kc) { return 6; }

    // Re-selecting B wakes nobody.
    let w3 = ks.select_single(kb);
    if w3.len() != 0 { return 7; }

    // Unsubscribing last reader of C immediately deletes C's bucket!
    let removed = ks.unsubscribe(kc, 301u64);
    if !removed || ks.bucket_count() != 2 { return 8; }
    return 0;
}

// ---- Test 8: batch coalescing + tx atomic rollback on inner failure ----

pub fn test_batch_coalescing_and_tx_rollback() -> i32 {
    var g = zui_core.ReactiveGraph.new(5u64);
    let s1 = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 1; } };
    let s2 = g.create_sig_i64(20) match { .ok(h) => h, .err(_) => { return 2; } };

    // Batch coalesces multiple writes to s1 into ONE notification and ONE ModelRev advance.
    let rev0 = g.model_rev().rev;
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 3; } };
    let _ = g.set_i64(s1, 11) match { .ok(b) => b, .err(_) => { return 4; } };
    let _ = g.set_i64(s1, 12) match { .ok(b) => b, .err(_) => { return 5; } };
    let _ = g.set_i64(s1, 13) match { .ok(b) => b, .err(_) => { return 6; } };
    if g.sig_notify_count(s1) match { .ok(n) => n, .err(_) => 99u64 } != 0u64 { return 7; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 8; } };
    if g.sig_notify_count(s1) match { .ok(n) => n, .err(_) => 99u64 } != 1u64 { return 9; }
    if g.model_rev().rev != rev0 + 1u64 { return 10; }

    // Atomic tx: nested same-owner joins outer; foreign owner rejected; inner abort rolls back ENTIRE tx!
    let rev_pre_tx = g.model_rev().rev;
    g.begin_tx(77u64) match { .ok(_) => {}, .err(_) => { return 11; } };
    let _ = g.set_i64(s1, 500) match { .ok(b) => b, .err(_) => { return 12; } };

    // Foreign owner MUST be rejected with TxWrongOwner.
    g.begin_tx(88u64) match {
        .ok(_) => { return 13; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.TxWrongOwner => {}
                _ => { return 14; }
            };
        }
    };

    // Nested tx by same owner joins outer, writes s2, then aborts!
    g.begin_tx(77u64) match { .ok(_) => {}, .err(_) => { return 15; } };
    let _ = g.set_i64(s2, 900) match { .ok(b) => b, .err(_) => { return 16; } };
    g.abort_tx(77u64) match { .ok(_) => {}, .err(_) => { return 17; } };

    // Outer commit MUST fail with TxPoisoned and roll back BOTH s1 (back to 13) and s2 (back to 20)!
    g.commit_tx(77u64) match {
        .ok(_) => { return 18; }
        .err(e) => {
            e match {
                zui_core.ReactiveError.TxPoisoned => {}
                _ => { return 19; }
            };
        }
    };

    let v1 = g.get_i64(s1) match { .ok(v) => v, .err(_) => { return 20; } };
    let v2 = g.get_i64(s2) match { .ok(v) => v, .err(_) => { return 21; } };
    if v1 != 13 || v2 != 20 { return 22; }
    if g.model_rev().rev != rev_pre_tx { return 23; }
    return 0;
}

// ---- Test 9: tent (Draft) conflict rejection preserving editable draft + rebase + cancel ----

pub fn test_tent_draft_conflict_preserves_draft_and_cancel() -> i32 {
    var g = zui_core.ReactiveGraph.new(6u64);
    let sa = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 1; } };
    let sb = g.create_sig_i64(20) match { .ok(h) => h, .err(_) => { return 2; } };

    var draft = zui_core.Draft.begin(g^, 1u64);
    let ra = draft.read_i64(g^, sa) match { .ok(v) => v, .err(_) => { return 3; } };
    if ra != 10 { return 4; }
    draft.write_i64(g^, sa, 15) match { .ok(_) => {}, .err(_) => { return 5; } };
    draft.write_i64(g^, sb, 25) match { .ok(_) => {}, .err(_) => { return 6; } };

    // Committed graph MUST remain untouched while draft is tentative.
    if (g.get_i64(sa) match { .ok(v) => v, .err(_) => -1 }) != 10 { return 7; }
    if (g.get_i64(sb) match { .ok(v) => v, .err(_) => -1 }) != 20 { return 8; }

    // Concurrent external write creates conflict on sa!
    let _ = g.set_i64(sa, 99) match { .ok(b) => b, .err(_) => { return 9; } };

    // Confirm MUST fail with Conflict and PRESERVE the entire editable draft!
    draft.confirm(g~) match {
        .ok(_) => { return 10; }
        .err(e) => {
            e match {
                zui_core.TxError.Conflict => {}
                _ => { return 11; }
            };
        }
    };
    if !draft.is_active() || draft.overlay_len() != 2 || draft.conflict_count() != 1u64 { return 12; }
    // User's tentative edits are still readable & editable in the draft!
    if (draft.read_i64(g^, sa) match { .ok(v) => v, .err(_) => -1 }) != 15 { return 13; }
    if (draft.read_i64(g^, sb) match { .ok(v) => v, .err(_) => -1 }) != 25 { return 14; }
    // Committed graph still has external values (not partially applied!).
    if (g.get_i64(sa) match { .ok(v) => v, .err(_) => -1 }) != 99 { return 15; }
    if (g.get_i64(sb) match { .ok(v) => v, .err(_) => -1 }) != 20 { return 16; }

    // Rebase + adjust + confirm succeeds atomically!
    draft.rebase(g^) match { .ok(_) => {}, .err(_) => { return 17; } };
    draft.write_i64(g^, sa, 105) match { .ok(_) => {}, .err(_) => { return 18; } };
    let _ = draft.confirm(g~) match { .ok(r) => r, .err(_) => { return 19; } };
    if draft.is_active() { return 20; }
    if (g.get_i64(sa) match { .ok(v) => v, .err(_) => -1 }) != 105 { return 21; }
    if (g.get_i64(sb) match { .ok(v) => v, .err(_) => -1 }) != 25 { return 22; }

    // Cancel discards overlay cleanly without touching committed graph.
    var d2 = zui_core.Draft.begin(g^, 2u64);
    d2.write_i64(g^, sa, 999) match { .ok(_) => {}, .err(_) => { return 23; } };
    d2.cancel();
    if d2.is_active() || d2.overlay_len() != 0 { return 24; }
    if (g.get_i64(sa) match { .ok(v) => v, .err(_) => -1 }) != 105 { return 25; }
    return 0;
}

// ---- Test 10: Cmd Undo/Redo coalescing & monotonic ModelRev ----

pub fn test_cmd_undo_redo_coalescing_and_monotonic_rev() -> i32 {
    var g = zui_core.ReactiveGraph.new(7u64);
    let slider = g.create_sig_i64(0) match { .ok(h) => h, .err(_) => { return 1; } };
    var hist = zui_core.CmdHistory.new(500000000u64, 64);

    // Drag updates within 500ms coalesce into ONE undo entry preserving original before=0.
    let r1 = hist.execute_set_i64(g~, slider, 10, 42u64, 1000000000u64) match { .ok(r) => r, .err(_) => { return 2; } };
    let r2 = hist.execute_set_i64(g~, slider, 25, 42u64, 1100000000u64) match { .ok(r) => r, .err(_) => { return 3; } };
    let r3 = hist.execute_set_i64(g~, slider, 50, 42u64, 1200000000u64) match { .ok(r) => r, .err(_) => { return 4; } };
    if hist.undo_len() != 1 { return 5; }
    if !(r1.rev < r2.rev && r2.rev < r3.rev) { return 6; }

    // Non-coalescing command pushes second undo entry.
    let r4 = hist.execute_set_i64(g~, slider, 80, 0u64, 2000000000u64) match { .ok(r) => r, .err(_) => { return 7; } };
    if hist.undo_len() != 2 || r4.rev <= r3.rev { return 8; }

    // Undo #1: 80 -> 50, ModelRev MUST monotonically INCREASE!
    let r_undo1 = hist.undo(g~) match { .ok(r) => r, .err(_) => { return 9; } };
    if r_undo1.rev <= r4.rev { return 10; }
    if (g.get_i64(slider) match { .ok(v) => v, .err(_) => -1 }) != 50 { return 11; }

    // Undo #2: 50 -> 0 (entire coalesced drag reverted in one undo!), ModelRev increases again!
    let r_undo2 = hist.undo(g~) match { .ok(r) => r, .err(_) => { return 12; } };
    if r_undo2.rev <= r_undo1.rev { return 13; }
    if (g.get_i64(slider) match { .ok(v) => v, .err(_) => -1 }) != 0 { return 14; }

    // Redo #1: 0 -> 50, ModelRev increases again!
    let r_redo1 = hist.redo(g~) match { .ok(r) => r, .err(_) => { return 15; } };
    if r_redo1.rev <= r_undo2.rev { return 16; }
    if (g.get_i64(slider) match { .ok(v) => v, .err(_) => -1 }) != 50 { return 17; }
    return 0;
}

// ---- Test 11: Failed projection preserves committed ModelRev & previous ProjectionRev ----

pub fn test_projection_staged_failure_preserves_model_and_published() -> i32 {
    var g = zui_core.ReactiveGraph.new(8u64);
    let sig = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 1; } };
    var proj = zui_core.ProjectionCoordinator.new();
    let root_id = zui_abi.RootId.new(1u64, 1u64);
    let b1 = zui_abi.BindingId.new(root_id, 0u32, 1u64, 1u64);
    let b2 = zui_abi.BindingId.new(root_id, 1u32, 1u64, 2u64);

    // Stage & publish initial projection R1 for M1.
    let m1 = g.model_rev();
    proj.begin_stage(m1, 1u64) match { .ok(_) => {}, .err(_) => { return 2; } };
    proj.stage_node(zui_core.ProjectedNode { binding: b1, widget_kind: 1u32, val_i64: 10, val_bool: false, val_rev: m1.rev }) match { .ok(_) => {}, .err(_) => { return 3; } };
    proj.stage_node(zui_core.ProjectedNode { binding: b2, widget_kind: 2u32, val_i64: 20, val_bool: true, val_rev: m1.rev }) match { .ok(_) => {}, .err(_) => { return 4; } };
    let r1 = proj.publish_stage() match { .ok(r) => r, .err(_) => { return 5; } };
    let f1 = proj.record_output();
    if r1.rev != 1u64 || r1.model_rev != m1.rev || f1.seq != 1u64 { return 6; }

    // Advance model to M2 (committed!).
    let _ = g.set_i64(sig, 99) match { .ok(b) => b, .err(_) => { return 7; } };
    let m2 = g.model_rev();
    if m2.rev <= m1.rev { return 8; }

    // Begin staging R2, add partial node, then FAIL candidate!
    proj.begin_stage(m2, 2u64) match { .ok(_) => {}, .err(_) => { return 9; } };
    proj.stage_node(zui_core.ProjectedNode { binding: b1, widget_kind: 1u32, val_i64: 99, val_bool: false, val_rev: m2.rev }) match { .ok(_) => {}, .err(_) => { return 10; } };
    proj.fail_stage(zui_core.RetryReason.EvalError);

    // Hard invariants:
    // 1. Published projection is STILL R1 with ALL 2 original nodes (no partial tree!).
    if proj.published_rev().rev != r1.rev || proj.published_rev().model_rev != m1.rev { return 11; }
    if proj.published_node_count() != 2 { return 12; }
    let n0 = proj.published_node_at(0) match { .ok(n) => n, .err(_) => { return 13; } };
    if n0.val_i64 != 10 { return 14; }
    // 2. Retry reason & failed_attempts recorded.
    if proj.failed_attempts() != 1u64 { return 15; }
    proj.last_retry_reason() match {
        zui_core.RetryReason.EvalError => {}
        _ => { return 16; }
    };
    // 3. Committed ModelRev M2 & signal value 99 are NEVER rolled back!
    if g.model_rev().rev != m2.rev { return 17; }
    if (g.get_i64(sig) match { .ok(v) => v, .err(_) => -1 }) != 99 { return 18; }

    // Retry stage & atomic publish succeeds.
    proj.begin_stage(m2, 3u64) match { .ok(_) => {}, .err(_) => { return 19; } };
    proj.stage_node(zui_core.ProjectedNode { binding: b1, widget_kind: 1u32, val_i64: 99, val_bool: true, val_rev: m2.rev }) match { .ok(_) => {}, .err(_) => { return 20; } };
    let r2 = proj.publish_stage() match { .ok(r) => r, .err(_) => { return 21; } };
    let f2 = proj.record_output();
    if r2.rev != 2u64 || r2.model_rev != m2.rev || f2.seq != 2u64 || proj.published_node_count() != 1 {
        return 22;
    }
    return 0;
}

// ---- Test 12: Optimistic 2-state toggle/set tracking, ordered receipt, reject & rebind discard ----

pub fn test_optimistic_tracker_ordered_confirm_reject_rebind() -> i32 {
    var opt = zui_core.OptimisticTracker.new();
    let root_id = zui_abi.RootId.new(1u64, 1u64);
    let b1 = zui_abi.BindingId.new(root_id, 0u32, 1u64, 1u64);
    let b2 = zui_abi.BindingId.new(root_id, 1u32, 1u64, 2u64);

    // Three rapid toggles on b1 (committed = false): true (op1, sent), false (op2), true (op3)
    let op1 = opt.enqueue_toggle(b1, false);
    let _ = opt.mark_sent(op1);
    let op2 = opt.enqueue_toggle(b1, false);
    let op3 = opt.enqueue_toggle(b1, false);
    if !opt.effective_bool(b1, false) { return 1; }

    // Out-of-order confirm of op2 MUST fail!
    opt.confirm_receipt(b1, op2) match {
        .ok(_) => { return 2; }
        .err(e) => {
            e match {
                zui_core.ProjectionError.OutOfOrderReceipt => {}
                _ => { return 3; }
            };
        }
    };

    // Ordered confirm of op1 succeeds (committed becomes true).
    opt.confirm_receipt(b1, op1) match { .ok(_) => {}, .err(_) => { return 4; } };
    if opt.pending_count_for(b1) != 2 { return 5; }

    // Rejecting op2 discards op2 AND dependent unsent op3!
    let discarded = opt.reject_receipt(b1, op2);
    if discarded != 2 || opt.pending_count_for(b1) != 0 { return 6; }
    if !opt.effective_bool(b1, true) { return 7; }

    // Rebind discards all pending ops for b2.
    let _ = opt.enqueue_set_i64(b2, 10);
    let _ = opt.enqueue_set_i64(b2, 20);
    if opt.effective_i64(b2, 0) != 20 { return 8; }
    let d_rebind = opt.on_rebind(b2);
    if d_rebind != 2 || opt.pending_count_for(b2) != 0 { return 9; }
    let _ = op3;
    return 0;
}

// ---- Test 13: Host-driven scheduler step (idle => needs_frame == false, budget, deadlines, phase guard) ----

pub fn test_scheduler_idle_budget_deadlines_and_phase_guard() -> i32 {
    var sched = zui_core.Scheduler.new();

    // Idle scheduler MUST return needs_frame == false!
    let r_idle = sched.step(1000u64, 10) match { .ok(r) => r, .err(_) => { return 1; } };
    if r_idle.needs_frame || r_idle.steps_executed != 0 { return 2; }

    // Future deadline at t=5000 does NOT request continuous frames at t=1000.
    sched.schedule_deadline(1u64, 5000u64, 42u64, zui_core.wake_paint());
    let r_wait = sched.step(1000u64, 10) match { .ok(r) => r, .err(_) => { return 3; } };
    if r_wait.needs_frame { return 4; }
    r_wait.next_deadline_ns match {
        Option.Some(ns) => { if ns != 5000u64 { return 5; } }
        Option.None() => { return 6; }
    };

    // At t=5000 deadline fires and completes in one step -> idle again (needs_frame == false).
    let r_fire = sched.step(5000u64, 10) match { .ok(r) => r, .err(_) => { return 7; } };
    if r_fire.fired_deadlines != 1 || r_fire.processed_targets != 1 || r_fire.needs_frame {
        return 8;
    }

    // Bounded budget: 3 distinct dirty targets with budget=2 -> 2 processed, needs_frame=true, budget_exhausted=true.
    sched.mark_target_dirty(10u64, zui_core.wake_layout());
    sched.mark_target_dirty(10u64, zui_core.wake_paint()); // coalesces onto target 10!
    sched.mark_target_dirty(20u64, zui_core.wake_layout());
    sched.mark_target_dirty(30u64, zui_core.wake_paint());
    if sched.dirty_target_count() != 3 { return 9; }

    let r_b1 = sched.step(6000u64, 2) match { .ok(r) => r, .err(_) => { return 10; } };
    if r_b1.processed_targets != 2 || !r_b1.needs_frame || !r_b1.budget_exhausted {
        return 11;
    }
    let r_b2 = sched.step(6016u64, 10) match { .ok(r) => r, .err(_) => { return 12; } };
    if r_b2.processed_targets != 1 || r_b2.needs_frame || r_b2.budget_exhausted {
        return 13;
    }

    // Re-entrancy phase guard: callback inside step_with cannot begin_commit or re-enter step!
    sched.mark_target_dirty(99u64, zui_core.wake_model());
    var saw_reentrant_commit = false;
    var saw_reentrant_step = false;
    let r_cb = sched.step_with(7000u64, 5, (s: zui_core.Scheduler~, _dt: zui_core.DirtyTarget) => {
        s.begin_commit() match {
            .ok(_) => {}
            .err(e) => {
                e match {
                    zui_core.SchedulerError.ReentrantCommit => { saw_reentrant_commit = true; }
                    _ => {}
                };
            }
        };
        s.step(7001u64, 1) match {
            .ok(_) => {}
            .err(e) => {
                e match {
                    zui_core.SchedulerError.ReentrantStep => { saw_reentrant_step = true; }
                    _ => {}
                };
            }
        };
        return ();
    });
    r_cb match {
        .ok(res) => { if res.needs_frame { return 14; } }
        .err(_) => { return 15; }
    };
    if !saw_reentrant_commit || !saw_reentrant_step { return 16; }

    // Dispatch guard rejects re-entrant commit while dispatching.
    sched.begin_dispatch() match { .ok(_) => {}, .err(_) => { return 17; } };
    sched.begin_commit() match {
        .ok(_) => { return 18; }
        .err(e) => {
            e match {
                zui_core.SchedulerError.ReentrantCommit => {}
                _ => { return 19; }
            };
        }
    };
    sched.end_dispatch() match { .ok(_) => {}, .err(_) => { return 20; } };
    return 0;
}

// ---- Test 14: Dynamic conditional Calc read-set swap & unrelated signal skip ----

fn calc_branch_select(g: zui_core.ReactiveGraph~, me: zui_core.CalcHandle) -> zui_core.SigVal!zui_core.ReactiveError {
    let s_flag = g.calc_input_sig(me, 0)!;
    let s_x = g.calc_input_sig(me, 1)!;
    let s_y = g.calc_input_sig(me, 2)!;
    let flag = g.track_sig_bool(me, s_flag)!;
    if flag {
        let x = g.track_sig_i64(me, s_x)!;
        return zui_core.SigVal.I64(x);
    }
    let y = g.track_sig_i64(me, s_y)!;
    return zui_core.SigVal.I64(y);
}

pub fn test_calc_dynamic_read_set_and_unrelated_signal_skip() -> i32 {
    var g = zui_core.ReactiveGraph.new(9u64);
    let s_flag = g.create_sig_bool(true) match { .ok(h) => h, .err(_) => { return 1; } };
    let s_x = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 2; } };
    let s_y = g.create_sig_i64(20) match { .ok(h) => h, .err(_) => { return 3; } };

    var ins: Vec<zui_core.DepTarget> = Vec.new();
    ins.push(zui_core.DepTarget.Sig(s_flag));
    ins.push(zui_core.DepTarget.Sig(s_x));
    ins.push(zui_core.DepTarget.Sig(s_y));
    let cb = g.create_calc(calc_branch_select, ins, 99) match { .ok(h) => h, .err(_) => { return 4; } };
    g.watch_calc(cb) match { .ok(_) => {}, .err(_) => { return 5; } };

    // Initial pull takes true branch -> reads flag & x only (y has 0 readers).
    let v1 = g.eval_calc_i64(cb) match { .ok(v) => v, .err(_) => { return 6; } };
    if v1 != 10 { return 7; }
    if (g.sig_reader_count(s_x) match { .ok(c) => c, .err(_) => -1 }) != 1 { return 8; }
    if (g.sig_reader_count(s_y) match { .ok(c) => c, .err(_) => -1 }) != 0 { return 9; }

    // Mutating inactive branch y MUST NOT recompute cb!
    let _ = g.set_i64(s_y, 30) match { .ok(b) => b, .err(_) => { return 10; } };
    let v2 = g.eval_calc_i64(cb) match { .ok(v) => v, .err(_) => { return 11; } };
    if v2 != 10 { return 12; }
    if (g.calc_eval_count(cb) match { .ok(c) => c, .err(_) => 99u64 }) != 1u64 { return 13; }

    // Flip flag -> false -> candidate read-set swaps atomically to [flag, y], detaching x!
    let _ = g.set_bool(s_flag, false) match { .ok(b) => b, .err(_) => { return 14; } };
    let v3 = g.eval_calc_i64(cb) match { .ok(v) => v, .err(_) => { return 15; } };
    if v3 != 30 { return 16; }
    if (g.calc_eval_count(cb) match { .ok(c) => c, .err(_) => 99u64 }) != 2u64 { return 17; }
    if (g.sig_reader_count(s_x) match { .ok(c) => c, .err(_) => -1 }) != 0 { return 18; }
    if (g.sig_reader_count(s_y) match { .ok(c) => c, .err(_) => -1 }) != 1 { return 19; }

    // Now mutating x MUST NOT recompute cb!
    let _ = g.set_i64(s_x, 999) match { .ok(b) => b, .err(_) => { return 20; } };
    let v4 = g.eval_calc_i64(cb) match { .ok(v) => v, .err(_) => { return 21; } };
    if v4 != 30 { return 22; }
    if (g.calc_eval_count(cb) match { .ok(c) => c, .err(_) => 99u64 }) != 2u64 { return 23; }
    return 0;
}

// ---- Test 15: Explicit ReuseKey.by_key, single revoke_instance, and revoke_root ----

pub fn test_scope_explicit_key_reuse_and_revoke_root() -> i32 {
    var root = zui_core.Root.new(12u64, 1u64);
    let rs = root.root_scope();
    let k1 = zui_core.ReuseKey.by_key(rs, 1001u64, 5u32);
    let k2 = zui_core.ReuseKey.by_key(rs, 1002u64, 5u32);

    let m1 = root.mount_or_reuse_instance(k1) match { .ok(m) => m, .err(_) => { return 1; } };
    let m1_again = root.mount_or_reuse_instance(k1) match { .ok(m) => m, .err(_) => { return 2; } };
    if !m1_again.reused || !m1_again.binding.eq(m1.binding) { return 3; }

    let m2 = root.mount_or_reuse_instance(k2) match { .ok(m) => m, .err(_) => { return 4; } };
    if m2.reused || m2.binding.eq(m1.binding) { return 5; }

    // Single instance revoke immediately invalidates m1 without harming m2.
    root.revoke_instance(m1.instance) match { .ok(_) => {}, .err(_) => { return 6; } };
    if root.is_binding_alive(m1.binding) || !root.is_binding_alive(m2.binding) { return 7; }

    // Revoking root invalidates root itself and all remaining live instances.
    let revoked_all = root.revoke_root();
    if revoked_all < 2 || root.is_alive() || root.is_binding_alive(m2.binding) { return 8; }
    return 0;
}

// ---- Test 16: Automatic Committed Dirty-Signal Log (W1) ----

fn batch_contains_sig(batch: zui_core.DirtySignalBatch^, target: zui_core.SigHandle) -> bool {
    var i: i64 = 0;
    while i < batch.signals.len() {
        if batch.signals.at(i).*.eq(target) {
            return true;
        }
        i += 1;
    }
    return false;
}

pub fn test_reactive_dirty_signal_log_coalescing_draft_undo_redo_and_multi_cursor() -> i32 {
    var g = zui_core.ReactiveGraph.new(42u64);
    let s1 = g.create_sig_i64(10) match { .ok(h) => h, .err(_) => { return 1; } };
    let s2 = g.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let s3 = g.create_sig_i64(100) match { .ok(h) => h, .err(_) => { return 3; } };

    // Initial cursor is 0; creating signals does not emit dirty changes.
    var cur_a = g.dirty_log_cursor();
    var cur_b = g.dirty_log_cursor();
    if cur_a != 0u64 { return 4; }

    // 1. No-op same-value write records 0 dirty entries!
    let ch0 = g.set_i64(s1, 10) match { .ok(b) => b, .err(_) => { return 5; } };
    if ch0 || g.dirty_log_cursor() != 0u64 { return 6; }
    let b_noop = g.collect_dirty_signals_since(cur_a);
    if b_noop.full_resync_required || b_noop.signals.len() != 0 || b_noop.next_cursor != 0u64 { return 7; }

    // 2. Immediate set_* records exactly 1 dirty entry.
    let ch1 = g.set_i64(s1, 20) match { .ok(b) => b, .err(_) => { return 8; } };
    if !ch1 || g.dirty_log_cursor() != 1u64 { return 9; }
    let b1 = g.collect_dirty_signals_since(cur_a);
    if b1.full_resync_required || b1.signals.len() != 1 || !batch_contains_sig(b1^, s1) { return 10; }
    cur_a = b1.next_cursor;

    // 3. begin_batch / end_batch coalescing: multiple writes to same signal -> 1 dirty entry,
    //    and cursor stays frozen until end_batch commits!
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 11; } };
    let _ = g.set_i64(s1, 21) match { .ok(b) => b, .err(_) => { return 12; } };
    let _ = g.set_i64(s1, 22) match { .ok(b) => b, .err(_) => { return 13; } };
    let _ = g.set_i64(s1, 23) match { .ok(b) => b, .err(_) => { return 14; } };
    let _ = g.set_bool(s2, true) match { .ok(b) => b, .err(_) => { return 15; } };
    let _ = g.set_i64(s3, 100) match { .ok(b) => b, .err(_) => { return 16; } }; // no-op!
    if g.dirty_log_cursor() != cur_a { return 17; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 18; } };
    // Exactly 2 entries added (s1 coalesced to 1, s2 = 1, s3 = 0).
    if g.dirty_log_cursor() != cur_a + 2u64 { return 19; }
    let b_batch = g.collect_dirty_signals_since(cur_a);
    if b_batch.full_resync_required
        || b_batch.signals.len() != 2
        || !batch_contains_sig(b_batch^, s1)
        || !batch_contains_sig(b_batch^, s2)
        || batch_contains_sig(b_batch^, s3)
    {
        return 20;
    }
    cur_a = b_batch.next_cursor;

    // 4. Aborted tx records 0 dirty entries!
    g.begin_tx(77u64) match { .ok(_) => {}, .err(_) => { return 21; } };
    let _ = g.set_i64(s3, 999) match { .ok(b) => b, .err(_) => { return 22; } };
    g.abort_tx(77u64) match { .ok(_) => {}, .err(_) => { return 23; } };
    if g.dirty_log_cursor() != cur_a { return 24; }

    // 5. Draft.confirm commits atomically and records ONLY mutated signals (conflict records 0).
    var draft = zui_core.Draft.begin(g^, 1u64);
    draft.write_i64(g^, s3, 250) match { .ok(_) => {}, .err(_) => { return 25; } };
    draft.write_bool(g^, s2, true) match { .ok(_) => {}, .err(_) => { return 26; } }; // same value -> no-op!
    let _ = draft.confirm(g~) match { .ok(r) => r, .err(_) => { return 27; } };
    let b_draft = g.collect_dirty_signals_since(cur_a);
    if b_draft.full_resync_required
        || b_draft.signals.len() != 1
        || !batch_contains_sig(b_draft^, s3)
        || batch_contains_sig(b_draft^, s2)
    {
        return 28;
    }
    cur_a = b_draft.next_cursor;

    // Conflicting Draft.confirm records 0 dirty entries!
    var draft_conflict = zui_core.Draft.begin(g^, 2u64);
    let _ = draft_conflict.read_i64(g^, s3) match { .ok(v) => v, .err(_) => { return 29; } };
    draft_conflict.write_i64(g^, s3, 300) match { .ok(_) => {}, .err(_) => { return 30; } };
    let _ = g.set_i64(s3, 260) match { .ok(b) => b, .err(_) => { return 31; } };
    let cur_before_conflict = g.dirty_log_cursor();
    draft_conflict.confirm(g~) match {
        .ok(_) => { return 32; }
        .err(_) => {}
    };
    if g.dirty_log_cursor() != cur_before_conflict { return 33; }
    cur_a = cur_before_conflict;

    // 6. CmdHistory.execute_set_i64, undo, and redo automatically populate the dirty log!
    var hist = zui_core.CmdHistory.new(0u64, 32);
    let _ = hist.execute_set_i64(g~, s1, 500, 0u64, 100u64) match { .ok(r) => r, .err(_) => { return 34; } };
    let b_exec = g.collect_dirty_signals_since(cur_a);
    if b_exec.full_resync_required || b_exec.signals.len() != 1 || !batch_contains_sig(b_exec^, s1) { return 35; }
    cur_a = b_exec.next_cursor;

    let _ = hist.undo(g~) match { .ok(r) => r, .err(_) => { return 36; } };
    let b_undo = g.collect_dirty_signals_since(cur_a);
    if b_undo.full_resync_required || b_undo.signals.len() != 1 || !batch_contains_sig(b_undo^, s1) { return 37; }
    if (g.get_i64(s1) match { .ok(v) => v, .err(_) => -1 }) != 23 { return 38; }
    cur_a = b_undo.next_cursor;

    let _ = hist.redo(g~) match { .ok(r) => r, .err(_) => { return 39; } };
    let b_redo = g.collect_dirty_signals_since(cur_a);
    if b_redo.full_resync_required || b_redo.signals.len() != 1 || !batch_contains_sig(b_redo^, s1) { return 40; }
    if (g.get_i64(s1) match { .ok(v) => v, .err(_) => -1 }) != 500 { return 41; }
    cur_a = b_redo.next_cursor;

    // 7. Second independent consumer (`cur_b` still at 0) collects ALL 3 deduplicated dirty signals
    //    without interfering with `cur_a` (which sees 0 new signals)!
    let b_consumer_b = g.collect_dirty_signals_since(cur_b);
    if b_consumer_b.full_resync_required
        || b_consumer_b.signals.len() != 3
        || !batch_contains_sig(b_consumer_b^, s1)
        || !batch_contains_sig(b_consumer_b^, s2)
        || !batch_contains_sig(b_consumer_b^, s3)
        || b_consumer_b.next_cursor != cur_a
    {
        return 42;
    }
    cur_b = b_consumer_b.next_cursor;
    let b_consumer_a_idle = g.collect_dirty_signals_since(cur_a);
    if b_consumer_a_idle.full_resync_required || b_consumer_a_idle.signals.len() != 0 { return 43; }

    // 8. Bounded log compaction fallback: when log evicts past an old cursor,
    //    evicted cursor gets `full_resync_required == true`, while fresh cursor still uses incremental path!
    let stale_cur = cur_a;
    g.set_dirty_log_capacity(3);
    let _ = g.set_i64(s1, 501) match { .ok(b) => b, .err(_) => { return 44; } };
    let _ = g.set_i64(s1, 502) match { .ok(b) => b, .err(_) => { return 45; } };
    let _ = g.set_i64(s1, 503) match { .ok(b) => b, .err(_) => { return 46; } };
    let fresh_cur = g.dirty_log_cursor();
    let _ = g.set_bool(s2, false) match { .ok(b) => b, .err(_) => { return 47; } };

    let b_stale = g.collect_dirty_signals_since(stale_cur);
    if !b_stale.full_resync_required || b_stale.next_cursor != g.dirty_log_cursor() { return 48; }

    let b_fresh = g.collect_dirty_signals_since(fresh_cur);
    if b_fresh.full_resync_required || b_fresh.signals.len() != 1 || !batch_contains_sig(b_fresh^, s2) {
        return 49;
    }
    return 0;
}

// ---- Test 17: O(K) dirty-log deduplication, O(1) batch/tx coalescing (K=512), rollback cleanup & slot-gen distinction ----

pub fn test_dirty_log_o_k_dedup_and_batch_coalescing_512() -> i32 {
    var g = zui_core.ReactiveGraph.new(77u64);
    var sigs: Vec<zui_core.SigHandle> = Vec.new();
    var i: i64 = 0;
    while i < 512 {
        let h = g.create_sig_i64(i) match { .ok(sh) => sh, .err(_) => { return 1; } };
        sigs.push(h);
        i += 1;
    }

    // 1. Batch write 512 distinct signals TWICE (1024 writes) -> coalesced in O(1)/write to 512 dirty entries!
    let cur0 = g.dirty_log_cursor();
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 2; } };
    i = 0;
    while i < 512 {
        let _ = g.set_i64(sigs.at(i).*, i + 1000) match { .ok(b) => b, .err(_) => { return 3; } };
        i += 1;
    }
    i = 0;
    while i < 512 {
        let _ = g.set_i64(sigs.at(i).*, i + 2000) match { .ok(b) => b, .err(_) => { return 4; } };
        i += 1;
    }
    if g.dirty_log_cursor() != cur0 { return 5; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 6; } };
    if g.dirty_log_cursor() != cur0 + 512u64 { return 7; }

    let b1 = g.collect_dirty_signals_since(cur0);
    if b1.full_resync_required || b1.signals.len() != 512 { return 8; }
    i = 0;
    while i < 512 {
        if !b1.signals.at(i).*.eq(sigs.at(i).*) { return 9; }
        i += 1;
    }
    let cur1 = b1.next_cursor;

    // 2. Unbatched duplicate writes: mutate all 512 signals TWICE (1024 log entries) -> O(K) hash dedup returns exact 512!
    i = 0;
    while i < 512 {
        let _ = g.set_i64(sigs.at(i).*, i + 3000) match { .ok(b) => b, .err(_) => { return 10; } };
        i += 1;
    }
    i = 0;
    while i < 512 {
        let _ = g.set_i64(sigs.at(i).*, i + 4000) match { .ok(b) => b, .err(_) => { return 11; } };
        i += 1;
    }
    if g.dirty_log_cursor() != cur1 + 1024u64 { return 12; }
    let b2 = g.collect_dirty_signals_since(cur1);
    if b2.full_resync_required || b2.signals.len() != 512 { return 13; }
    i = 0;
    while i < 512 {
        if !b2.signals.at(i).*.eq(sigs.at(i).*) { return 14; }
        i += 1;
    }
    let cur2 = b2.next_cursor;

    // 3. Aborted transaction clears both `in_tx_journal` and `queued_in_batch` cleanly!
    g.begin_tx(901u64) match { .ok(_) => {}, .err(_) => { return 15; } };
    i = 0;
    while i < 64 {
        let _ = g.set_i64(sigs.at(i).*, i + 9000) match { .ok(b) => b, .err(_) => { return 16; } };
        let _ = g.set_i64(sigs.at(i).*, i + 9500) match { .ok(b) => b, .err(_) => { return 17; } };
        i += 1;
    }
    g.abort_tx(901u64) match { .ok(_) => {}, .err(_) => { return 18; } };
    if g.dirty_log_cursor() != cur2 { return 19; }
    // Verify values rolled back and subsequent batch still queues all 64 signals!
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 20; } };
    i = 0;
    while i < 64 {
        let cur_v = g.get_i64(sigs.at(i).*) match { .ok(v) => v, .err(_) => { return 21; } };
        if cur_v != i + 4000 { return 22; }
        let _ = g.set_i64(sigs.at(i).*, i + 5000) match { .ok(b) => b, .err(_) => { return 23; } };
        i += 1;
    }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 24; } };
    let b3 = g.collect_dirty_signals_since(cur2);
    if b3.full_resync_required || b3.signals.len() != 64 { return 25; }
    let cur3 = b3.next_cursor;

    // 4. Slot reuse with bumped generation: dedup distinguishes (slot, old_gen) vs (slot, new_gen)!
    let s0_old = sigs.at(0).*;
    g.revoke_sig(s0_old) match { .ok(_) => {}, .err(_) => { return 26; } };
    let s0_new = g.create_sig_i64(1) match { .ok(sh) => sh, .err(_) => { return 27; } };
    let _ = g.set_i64(s0_new, 2) match { .ok(b) => b, .err(_) => { return 28; } };
    let _ = g.set_i64(s0_new, 3) match { .ok(b) => b, .err(_) => { return 29; } };
    let b4 = g.collect_dirty_signals_since(cur3);
    if b4.full_resync_required || b4.signals.len() != 2 { return 30; }
    if !b4.signals.at(0).*.eq(s0_old) || !b4.signals.at(1).*.eq(s0_new) { return 31; }
    return 0;
}

// ---- Test 18: Outer batch survives inner tx abort (disjoint, overlapping, post-abort write, standalone, nested, commit, interleaved) ----

pub fn test_outer_batch_survives_inner_tx_abort_disjoint_and_overlapping() -> i32 {
    var g = zui_core.ReactiveGraph.new(78u64);
    let sig_a = g.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 1; } };
    let sig_b = g.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 2; } };
    let sig_c = g.create_sig_bool(false) match { .ok(h) => h, .err(_) => { return 3; } };
    let sig_x = g.create_sig_i64(0) match { .ok(h) => h, .err(_) => { return 4; } };
    let sig_y = g.create_sig_i64(0) match { .ok(h) => h, .err(_) => { return 5; } };

    // Case 1 (disjoint): begin_batch -> A=true -> begin_tx(33) -> B=true -> abort_tx(33) -> end_batch
    let cur0 = g.dirty_log_cursor();
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 10; } };
    let _ = g.set_bool(sig_a, true) match { .ok(b) => b, .err(_) => { return 11; } };
    g.begin_tx(33u64) match { .ok(_) => {}, .err(_) => { return 12; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 13; } };
    g.abort_tx(33u64) match { .ok(_) => {}, .err(_) => { return 14; } };
    if g.dirty_log_cursor() != cur0 { return 15; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 16; } };

    let a1 = g.get_bool(sig_a) match { .ok(v) => v, .err(_) => { return 17; } };
    let b1 = g.get_bool(sig_b) match { .ok(v) => v, .err(_) => { return 18; } };
    if !a1 || b1 { return 19; }
    if g.dirty_log_cursor() != cur0 + 1u64 { return 20; }
    if (g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => 99u64 }) != 1u64 { return 21; }
    if (g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => 99u64 }) != 0u64 { return 22; }
    let batch1 = g.collect_dirty_signals_since(cur0);
    if batch1.full_resync_required
        || batch1.signals.len() != 1
        || !batch_contains_sig(batch1^, sig_a)
        || batch_contains_sig(batch1^, sig_b)
    {
        return 23;
    }
    let cur1 = batch1.next_cursor;

    // Verify B's queued_in_batch flag was cleared cleanly by mutating B in a fresh batch
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 24; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 25; } };
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 26; } };
    let batch1b = g.collect_dirty_signals_since(cur1);
    if batch1b.full_resync_required || batch1b.signals.len() != 1 || !batch_contains_sig(batch1b^, sig_b) {
        return 27;
    }
    if (g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => 99u64 }) != 1u64 { return 28; }
    // Reset B back to false for subsequent cases
    let _ = g.set_bool(sig_b, false) match { .ok(b) => b, .err(_) => { return 29; } };
    let cur2 = g.dirty_log_cursor();
    let a_notifies_before_2 = g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => { return 30; } };

    // Case 2 (overlapping same signal A):
    // begin_batch -> A=false -> begin_tx(34) -> A=true -> abort_tx(34) -> end_batch
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 31; } };
    let _ = g.set_bool(sig_a, false) match { .ok(b) => b, .err(_) => { return 32; } };
    g.begin_tx(34u64) match { .ok(_) => {}, .err(_) => { return 33; } };
    let _ = g.set_bool(sig_a, true) match { .ok(b) => b, .err(_) => { return 34; } };
    g.abort_tx(34u64) match { .ok(_) => {}, .err(_) => { return 35; } };
    if g.dirty_log_cursor() != cur2 { return 36; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 37; } };

    let a2 = g.get_bool(sig_a) match { .ok(v) => v, .err(_) => { return 38; } };
    if a2 { return 39; }
    if g.dirty_log_cursor() != cur2 + 1u64 { return 40; }
    if (g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => 99u64 }) != a_notifies_before_2 + 1u64 { return 41; }
    let batch2 = g.collect_dirty_signals_since(cur2);
    if batch2.full_resync_required || batch2.signals.len() != 1 || !batch_contains_sig(batch2^, sig_a) {
        return 42;
    }
    let cur3 = batch2.next_cursor;

    // Case 3 (overlapping same signal written again AFTER abort_tx before end_batch -> ZERO duplicate publish!):
    // begin_batch -> X=10 -> begin_tx(35) -> X=99 -> abort_tx(35) -> X=20 -> end_batch
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 43; } };
    let _ = g.set_i64(sig_x, 10) match { .ok(b) => b, .err(_) => { return 44; } };
    g.begin_tx(35u64) match { .ok(_) => {}, .err(_) => { return 45; } };
    let _ = g.set_i64(sig_x, 99) match { .ok(b) => b, .err(_) => { return 46; } };
    g.abort_tx(35u64) match { .ok(_) => {}, .err(_) => { return 47; } };
    if (g.get_i64(sig_x) match { .ok(v) => v, .err(_) => -1 }) != 10 { return 48; }
    let _ = g.set_i64(sig_x, 20) match { .ok(b) => b, .err(_) => { return 49; } };
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 50; } };

    if (g.get_i64(sig_x) match { .ok(v) => v, .err(_) => -1 }) != 20 { return 51; }
    if g.dirty_log_cursor() != cur3 + 1u64 { return 52; }
    if (g.sig_notify_count(sig_x) match { .ok(n) => n, .err(_) => 99u64 }) != 1u64 { return 53; }
    let batch3 = g.collect_dirty_signals_since(cur3);
    if batch3.full_resync_required || batch3.signals.len() != 1 || !batch_contains_sig(batch3^, sig_x) {
        return 54;
    }
    let cur4 = batch3.next_cursor;

    // Case 4 (standalone begin_tx -> B=true -> abort_tx with NO outer batch):
    let b_notifies_before_4 = g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => { return 55; } };
    g.begin_tx(36u64) match { .ok(_) => {}, .err(_) => { return 56; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 57; } };
    g.abort_tx(36u64) match { .ok(_) => {}, .err(_) => { return 58; } };
    if (g.get_bool(sig_b) match { .ok(v) => v, .err(_) => true }) { return 59; }
    if g.dirty_log_cursor() != cur4 { return 60; }
    if (g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => 99u64 }) != b_notifies_before_4 { return 61; }
    // Verify B has zero stale queued_in_batch flag after standalone tx abort
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 62; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 63; } };
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 64; } };
    if g.dirty_log_cursor() != cur4 + 1u64 { return 65; }
    let _ = g.set_bool(sig_b, false) match { .ok(b) => b, .err(_) => { return 66; } };
    let cur5 = g.dirty_log_cursor();

    // Case 5 (nested tx abort poisons outer tx while preserving outer batch):
    // begin_batch -> A=true -> begin_tx(37) -> B=true -> begin_tx(37) -> C=true -> abort_tx(37) -> commit_tx(37) [Err] -> end_batch
    let a_notifies_before_5 = g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => { return 67; } };
    let b_notifies_before_5 = g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => { return 68; } };
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 69; } };
    let _ = g.set_bool(sig_a, true) match { .ok(b) => b, .err(_) => { return 70; } };
    g.begin_tx(37u64) match { .ok(_) => {}, .err(_) => { return 71; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 72; } };
    g.begin_tx(37u64) match { .ok(_) => {}, .err(_) => { return 73; } };
    let _ = g.set_bool(sig_c, true) match { .ok(b) => b, .err(_) => { return 74; } };
    g.abort_tx(37u64) match { .ok(_) => {}, .err(_) => { return 75; } };
    g.commit_tx(37u64) match {
        .ok(_) => { return 76; }
        .err(_) => {}
    };
    if g.dirty_log_cursor() != cur5 { return 77; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 78; } };

    if !(g.get_bool(sig_a) match { .ok(v) => v, .err(_) => false }) { return 79; }
    if (g.get_bool(sig_b) match { .ok(v) => v, .err(_) => true }) { return 80; }
    if (g.get_bool(sig_c) match { .ok(v) => v, .err(_) => true }) { return 81; }
    if g.dirty_log_cursor() != cur5 + 1u64 { return 82; }
    if (g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => 99u64 }) != a_notifies_before_5 + 1u64 { return 83; }
    if (g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => 99u64 }) != b_notifies_before_5 { return 84; }
    if (g.sig_notify_count(sig_c) match { .ok(n) => n, .err(_) => 99u64 }) != 0u64 { return 85; }
    let batch5 = g.collect_dirty_signals_since(cur5);
    if batch5.full_resync_required || batch5.signals.len() != 1 || !batch_contains_sig(batch5^, sig_a) {
        return 86;
    }
    let cur6 = batch5.next_cursor;

    // Case 6 (outer writes A=false, inner tx commits B=true, outer end_batch -> BOTH publish ONCE each!):
    let a_notifies_before_6 = g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => { return 87; } };
    let b_notifies_before_6 = g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => { return 88; } };
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 89; } };
    let _ = g.set_bool(sig_a, false) match { .ok(b) => b, .err(_) => { return 90; } };
    g.begin_tx(38u64) match { .ok(_) => {}, .err(_) => { return 91; } };
    let _ = g.set_bool(sig_b, true) match { .ok(b) => b, .err(_) => { return 92; } };
    let _ = g.commit_tx(38u64) match { .ok(r) => r, .err(_) => { return 93; } };
    // Outer batch is still open, so nothing published yet
    if g.dirty_log_cursor() != cur6 { return 94; }
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 95; } };

    if (g.get_bool(sig_a) match { .ok(v) => v, .err(_) => true }) { return 96; }
    if !(g.get_bool(sig_b) match { .ok(v) => v, .err(_) => false }) { return 97; }
    if g.dirty_log_cursor() != cur6 + 2u64 { return 98; }
    if (g.sig_notify_count(sig_a) match { .ok(n) => n, .err(_) => 99u64 }) != a_notifies_before_6 + 1u64 { return 99; }
    if (g.sig_notify_count(sig_b) match { .ok(n) => n, .err(_) => 99u64 }) != b_notifies_before_6 + 1u64 { return 100; }
    let batch6 = g.collect_dirty_signals_since(cur6);
    if batch6.full_resync_required
        || batch6.signals.len() != 2
        || !batch_contains_sig(batch6^, sig_a)
        || !batch_contains_sig(batch6^, sig_b)
    {
        return 101;
    }
    let cur7 = batch6.next_cursor;

    // Case 7 (interleaved: begin_batch -> X=30 -> begin_tx(39) -> Y=40 -> end_batch -> abort_tx(39)):
    // Outer batch ended before tx aborted; abort_tx must flush outer X=30 (not strand it) and roll back Y=0!
    let x_notifies_before_7 = g.sig_notify_count(sig_x) match { .ok(n) => n, .err(_) => { return 102; } };
    g.begin_batch() match { .ok(_) => {}, .err(_) => { return 103; } };
    let _ = g.set_i64(sig_x, 30) match { .ok(b) => b, .err(_) => { return 104; } };
    g.begin_tx(39u64) match { .ok(_) => {}, .err(_) => { return 105; } };
    let _ = g.set_i64(sig_y, 40) match { .ok(b) => b, .err(_) => { return 106; } };
    g.end_batch() match { .ok(_) => {}, .err(_) => { return 107; } };
    if g.dirty_log_cursor() != cur7 { return 108; }
    g.abort_tx(39u64) match { .ok(_) => {}, .err(_) => { return 109; } };

    if (g.get_i64(sig_x) match { .ok(v) => v, .err(_) => -1 }) != 30 { return 110; }
    if (g.get_i64(sig_y) match { .ok(v) => v, .err(_) => -1 }) != 0 { return 111; }
    if g.dirty_log_cursor() != cur7 + 1u64 { return 112; }
    if (g.sig_notify_count(sig_x) match { .ok(n) => n, .err(_) => 99u64 }) != x_notifies_before_7 + 1u64 { return 113; }
    if (g.sig_notify_count(sig_y) match { .ok(n) => n, .err(_) => 99u64 }) != 0u64 { return 114; }
    let batch7 = g.collect_dirty_signals_since(cur7);
    if batch7.full_resync_required
        || batch7.signals.len() != 1
        || !batch_contains_sig(batch7^, sig_x)
        || batch_contains_sig(batch7^, sig_y)
    {
        return 115;
    }
    return 0;
}
