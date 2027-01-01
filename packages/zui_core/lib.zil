// ZUI Core Runtime (v0.6.2 architecture) — Canonical single-module export (`import zui_core;`).
//
// Sections:
//   1. Non-wrapping Generational Slot Store (§2.1, ZIL #311-safe Vec-backed tables)
//   2. Root, Scope, and Instance Lifecycle (§2.1, structural ReuseKey, revoke-before-reclaim)
//   3. Reactive Graph (§2.2: Sig, TypedSigStore<T>, Calc, ASig, KeySel, derived-eval phase guard)
//   4. Four Write Commitments (§2.3: batch, tx, tent/Draft, Cmd Undo/Redo History)
//   5. Separate Commit Points & Staged Projection (§2.4: ModelRev/ProjectionRev/OutputSeq, OptimisticTracker)
//   6. Host-Driven Scheduler (§2.5: step(now_ns, budget_steps), deadlines, idle-zero-frame, phase guard)

import zui_abi;
import std.string;

pub fn core_version() -> u32 {
    return 602u32;
}

// ============================================================================
// SECTION 1: Non-Wrapping Generational Slot Store (v0.6.2 §2.1)
// ============================================================================

pub enum StoreError {
    InvalidHandle,
    WrongStore,
    Revoked,
    OutOfBounds,
    CapacityExhausted,
    InvalidGeneration,
}

pub enum SlotState {
    Occupied,
    Vacant,
    Retired,
}

struct SlotEntry<T> {
    gen: u64,
    occupied: bool,
    retired: bool,
    value: Option<T>,
}

pub struct SlotStore<T> {
    tag: zui_abi.StoreTag,
    slots: Vec<SlotEntry<T>>,
    free_list: Vec<u32>,
    live_count: i64,
    retired_count: i64,
}

impl<T> SlotStore<T> {
    pub fn new(store_id: u64, store_gen: u64) -> SlotStore<T> {
        let sid = if store_id == 0u64 { 1u64 } else { store_id };
        let sgen = if store_gen == 0u64 { 1u64 } else { store_gen };
        return SlotStore.<T> {
            tag: zui_abi.StoreTag.new(sid, sgen),
            slots: Vec.new(),
            free_list: Vec.new(),
            live_count: 0,
            retired_count: 0,
        };
    }

    pub fn from_tag(tag: zui_abi.StoreTag) -> SlotStore<T> {
        return SlotStore.<T>.new(tag.store_id, tag.store_gen);
    }

    pub fn tag(self^) -> zui_abi.StoreTag {
        return self.tag;
    }

    pub fn live_count(self^) -> i64 {
        return self.live_count;
    }

    pub fn retired_count(self^) -> i64 {
        return self.retired_count;
    }

    pub fn slot_count(self^) -> i64 {
        return self.slots.len();
    }

    pub fn free_count(self^) -> i64 {
        return self.free_list.len();
    }

    pub fn slot_state(self^, slot: u32) -> SlotState {
        let idx = slot:>i64;
        if idx < 0 || idx >= self.slots.len() {
            return SlotState.Vacant;
        }
        let entry = self.slots.at(idx);
        if entry.retired {
            return SlotState.Retired;
        }
        if entry.occupied {
            return SlotState.Occupied;
        }
        return SlotState.Vacant;
    }

    pub fn slot_gen(self^, slot: u32) -> Option<u64> {
        let idx = slot:>i64;
        if idx < 0 || idx >= self.slots.len() {
            return Option.None();
        }
        return Option.Some(self.slots.at(idx).gen);
    }

    pub fn validate(self^, handle: zui_abi.SlotHandle) -> i64!StoreError {
        if !handle.is_valid() {
            return .err(StoreError.InvalidHandle);
        }
        if !handle.store.eq(self.tag) {
            return .err(StoreError.WrongStore);
        }
        let idx = handle.slot:>i64;
        if idx < 0 || idx >= self.slots.len() {
            return .err(StoreError.OutOfBounds);
        }
        let entry = self.slots.at(idx);
        if entry.retired || !entry.occupied || entry.gen != handle.gen {
            return .err(StoreError.Revoked);
        }
        return idx;
    }

    pub fn contains(self^, handle: zui_abi.SlotHandle) -> bool {
        self.validate(handle) match {
            .ok(_) => { return true; }
            .err(_) => { return false; }
        };
    }

    pub fn alloc(self~, value: T) -> zui_abi.SlotHandle!StoreError {
        while self.free_list.len() > 0 {
            self.free_list.pop() match {
                Option.None() => { break; }
                Option.Some(slot_u32) => {
                    let idx = slot_u32:>i64;
                    if idx >= 0 && idx < self.slots.len() {
                        let entry = self.slots.at_mut(idx);
                        if !entry.retired && !entry.occupied {
                            let _ = replace(entry.value, Option.Some(value));
                            entry.occupied = true;
                            self.live_count += 1;
                            return zui_abi.SlotHandle.new(self.tag, slot_u32, entry.gen);
                        }
                    }
                }
            };
        }

        let next_idx = self.slots.len();
        if next_idx >= 4294967295 {
            return .err(StoreError.CapacityExhausted);
        }
        let entry = SlotEntry.<T> {
            gen: 1u64,
            occupied: true,
            retired: false,
            value: Option.Some(value),
        };
        self.slots.push(entry);
        self.live_count += 1;
        return zui_abi.SlotHandle.new(self.tag, next_idx:>u32, 1u64);
    }

    pub fn get<@s>(self^s, handle: zui_abi.SlotHandle) -> (T^s)!StoreError {
        let idx = self.validate(handle)!;
        let entry = self.slots.at(idx);
        entry.value^ match {
            Option.Some(v^)^ => { return v; }
            Option.None()^ => { return .err(StoreError.Revoked); }
        };
    }

    pub fn get_mut<@s>(self~s, handle: zui_abi.SlotHandle) -> (T~s)!StoreError {
        let idx = self.validate(handle)!;
        let entry = self.slots.at_mut(idx);
        entry.value~ match {
            Option.Some(v~)~ => { return v; }
            Option.None()~ => { return .err(StoreError.Revoked); }
        };
    }

    // Monotonically advances a live slot's generation (up to gen_max()),
    // immediately revoking the previous handle and returning the new handle.
    pub fn advance_slot_gen_to(self~, handle: zui_abi.SlotHandle, target_gen: u64) -> zui_abi.SlotHandle!StoreError {
        let idx = self.validate(handle)!;
        let entry = self.slots.at_mut(idx);
        if target_gen <= entry.gen || target_gen > zui_abi.gen_max() {
            return .err(StoreError.InvalidGeneration);
        }
        entry.gen = target_gen;
        return zui_abi.SlotHandle.new(self.tag, handle.slot, entry.gen);
    }

    // Removes a live slot, advancing generation or permanently retiring at gen_max().
    pub fn remove(self~, handle: zui_abi.SlotHandle) -> T!StoreError {
        let idx = self.validate(handle)!;
        let entry = self.slots.at_mut(idx);
        let removed = replace(entry.value, Option.None());
        entry.occupied = false;
        self.live_count -= 1;

        zui_abi.next_gen(entry.gen) match {
            Option.Some(ng) => {
                entry.gen = ng;
                self.free_list.push(handle.slot);
            }
            Option.None() => {
                // Generation exhausted: permanently retire slot; NEVER wrap and NEVER reuse.
                entry.retired = true;
                self.retired_count += 1;
            }
        };

        removed match {
            Option.Some(v) => { return v; }
            Option.None() => { return .err(StoreError.Revoked); }
        };
    }

    pub fn clear_all(self~) {
        var i: i64 = 0;
        let n = self.slots.len();
        while i < n {
            let entry = self.slots.at_mut(i);
            if entry.occupied {
                let _ = replace(entry.value, Option.None());
                entry.occupied = false;
                self.live_count -= 1;
                zui_abi.next_gen(entry.gen) match {
                    Option.Some(ng) => {
                        entry.gen = ng;
                        self.free_list.push(i:>u32);
                    }
                    Option.None() => {
                        entry.retired = true;
                        self.retired_count += 1;
                    }
                };
            }
            i += 1;
        }
    }

    pub fn live_handles(self^) -> Vec<zui_abi.SlotHandle> {
        var out: Vec<zui_abi.SlotHandle> = Vec.new();
        var i: i64 = 0;
        let n = self.slots.len();
        while i < n {
            let entry = self.slots.at(i);
            if entry.occupied && !entry.retired {
                out.push(zui_abi.SlotHandle.new(self.tag, i:>u32, entry.gen));
            }
            i += 1;
        }
        return out;
    }
}

// ============================================================================
// SECTION 2: Root, Scope, and Instance Lifecycle (v0.6.2 §2.1)
// ============================================================================

pub enum ScopeError {
    Revoked,
    WrongRoot,
    InvalidHandle,
    GenerationExhausted,
    CannotRevokeRootScope,
    CapacityExhausted,
}

pub struct ScopeHandle {
    pub handle: zui_abi.SlotHandle,
}

impl ScopeHandle {
    pub fn invalid() -> ScopeHandle {
        return ScopeHandle { handle: zui_abi.SlotHandle.invalid() };
    }
    pub fn from_slot(handle: zui_abi.SlotHandle) -> ScopeHandle {
        return ScopeHandle { handle: handle };
    }
    pub fn is_valid(self^) -> bool {
        return self.handle.is_valid();
    }
    pub fn eq(self^, other: ScopeHandle) -> bool {
        return self.handle.eq(other.handle);
    }
}

pub struct InstanceHandle {
    pub handle: zui_abi.SlotHandle,
}

impl InstanceHandle {
    pub fn invalid() -> InstanceHandle {
        return InstanceHandle { handle: zui_abi.SlotHandle.invalid() };
    }
    pub fn from_slot(handle: zui_abi.SlotHandle) -> InstanceHandle {
        return InstanceHandle { handle: handle };
    }
    pub fn is_valid(self^) -> bool {
        return self.handle.is_valid();
    }
    pub fn eq(self^, other: InstanceHandle) -> bool {
        return self.handle.eq(other.handle);
    }
}

// Structural reuse key: (parent_scope, local_pos_or_key, widget_kind).
pub struct ReuseKey {
    pub parent_scope: ScopeHandle,
    pub local_pos: u32,
    pub has_explicit_key: bool,
    pub explicit_key: u64,
    pub widget_kind: u32,
}

impl ReuseKey {
    pub fn by_pos(parent_scope: ScopeHandle, local_pos: u32, widget_kind: u32) -> ReuseKey {
        return ReuseKey {
            parent_scope: parent_scope,
            local_pos: local_pos,
            has_explicit_key: false,
            explicit_key: 0u64,
            widget_kind: widget_kind,
        };
    }

    pub fn by_key(parent_scope: ScopeHandle, explicit_key: u64, widget_kind: u32) -> ReuseKey {
        return ReuseKey {
            parent_scope: parent_scope,
            local_pos: 0u32,
            has_explicit_key: true,
            explicit_key: explicit_key,
            widget_kind: widget_kind,
        };
    }

    pub fn eq(self^, other: ReuseKey) -> bool {
        if !self.parent_scope.eq(other.parent_scope) { return false; }
        if self.widget_kind != other.widget_kind { return false; }
        if self.has_explicit_key != other.has_explicit_key { return false; }
        if self.has_explicit_key {
            return self.explicit_key == other.explicit_key;
        }
        return self.local_pos == other.local_pos;
    }
}

pub struct ActiveEdge {
    pub edge_kind: u32,
    pub target: zui_abi.SlotHandle,
}

pub struct ScopeNode {
    pub parent: Option<ScopeHandle>,
    pub children: Vec<ScopeHandle>,
    pub instances: Vec<InstanceHandle>,
    pub depth: u32,
}

pub struct InstanceNode {
    pub reuse_key: ReuseKey,
    pub binding_id: zui_abi.BindingId,
    pub action_binding_id: zui_abi.ActionBindingId,
    pub active_edges: Vec<ActiveEdge>,
    pub rebind_count: u64,
}

pub enum TeardownKind {
    Scope,
    Instance,
    Rebind,
}

pub struct TeardownRecord {
    pub kind: TeardownKind,
    pub root: zui_abi.RootId,
    pub slot: zui_abi.SlotHandle,
    pub old_binding: zui_abi.BindingId,
    pub old_action: zui_abi.ActionBindingId,
    pub detached_edges: i64,
}

pub struct MountOutcome {
    pub instance: InstanceHandle,
    pub binding: zui_abi.BindingId,
    pub action_binding: zui_abi.ActionBindingId,
    pub reused: bool,
}

fn map_store_to_scope_err(err: StoreError) -> ScopeError {
    err match {
        StoreError.InvalidHandle => { return ScopeError.InvalidHandle; }
        StoreError.WrongStore => { return ScopeError.WrongRoot; }
        StoreError.Revoked => { return ScopeError.Revoked; }
        StoreError.OutOfBounds => { return ScopeError.Revoked; }
        StoreError.CapacityExhausted => { return ScopeError.CapacityExhausted; }
        StoreError.InvalidGeneration => { return ScopeError.GenerationExhausted; }
    };
}

pub struct Root {
    root_id: zui_abi.RootId,
    alive: bool,
    scopes: SlotStore<ScopeNode>,
    instances: SlotStore<InstanceNode>,
    root_scope: ScopeHandle,
    next_binding_gen: u64,
    next_action_gen: u64,
    teardown_queue: Vec<TeardownRecord>,
}

impl Root {
    pub fn new(id: u64, gen: u64) -> Root {
        let rid = if id == 0u64 { 1u64 } else { id };
        let rgen = if gen == 0u64 { 1u64 } else { gen };
        let root_id = zui_abi.RootId.new(rid, rgen);
        var scopes = SlotStore.<ScopeNode>.new(rid *% 2u64 +% 1u64, rgen);
        let instances = SlotStore.<InstanceNode>.new(rid *% 2u64 +% 2u64, rgen);
        let root_node = ScopeNode {
            parent: Option.None(),
            children: Vec.new(),
            instances: Vec.new(),
            depth: 0u32,
        };
        let rs_slot = scopes.alloc(root_node) match {
            .ok(h) => h,
            .err(_) => zui_abi.SlotHandle.invalid(),
        };
        return Root {
            root_id: root_id,
            alive: true,
            scopes: scopes,
            instances: instances,
            root_scope: ScopeHandle.from_slot(rs_slot),
            next_binding_gen: 1u64,
            next_action_gen: 1u64,
            teardown_queue: Vec.new(),
        };
    }

    pub fn root_id(self^) -> zui_abi.RootId { return self.root_id; }
    pub fn is_alive(self^) -> bool { return self.alive; }
    pub fn root_scope(self^) -> ScopeHandle { return self.root_scope; }
    pub fn live_scope_count(self^) -> i64 { return self.scopes.live_count(); }
    pub fn live_instance_count(self^) -> i64 { return self.instances.live_count(); }
    pub fn pending_teardown_count(self^) -> i64 { return self.teardown_queue.len(); }

    fn alloc_binding_gen(self~) -> u64!ScopeError {
        let cur = self.next_binding_gen;
        zui_abi.next_gen(cur) match {
            Option.Some(ng) => {
                self.next_binding_gen = ng;
                return cur;
            }
            Option.None() => { return .err(ScopeError.GenerationExhausted); }
        };
    }

    fn alloc_action_gen(self~) -> u64!ScopeError {
        let cur = self.next_action_gen;
        zui_abi.next_gen(cur) match {
            Option.Some(ng) => {
                self.next_action_gen = ng;
                return cur;
            }
            Option.None() => { return .err(ScopeError.GenerationExhausted); }
        };
    }

    pub fn is_scope_alive(self^, scope: ScopeHandle) -> bool {
        if !self.alive { return false; }
        return self.scopes.contains(scope.handle);
    }

    pub fn is_instance_alive(self^, inst: InstanceHandle) -> bool {
        if !self.alive { return false; }
        return self.instances.contains(inst.handle);
    }

    pub fn create_scope(self~, parent: ScopeHandle) -> ScopeHandle!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        let parent_depth = self.scopes.get(parent.handle) match {
            .ok(p) => p.depth,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let node = ScopeNode {
            parent: Option.Some(parent),
            children: Vec.new(),
            instances: Vec.new(),
            depth: parent_depth + 1u32,
        };
        let child_slot = self.scopes.alloc(node) match {
            .ok(h) => h,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let child = ScopeHandle.from_slot(child_slot);
        self.scopes.get_mut(parent.handle) match {
            .ok(p) => { p.children.push(child); }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        return child;
    }

    pub fn mount_or_reuse_instance(self~, key: ReuseKey) -> MountOutcome!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        var existing: Option<InstanceHandle> = Option.None();
        self.scopes.get(key.parent_scope.handle) match {
            .ok(parent) => {
                var i: i64 = 0;
                let n = parent.instances.len();
                while i < n {
                    let cand = parent.instances.at(i).*;
                    self.instances.get(cand.handle) match {
                        .ok(inst_node) => {
                            if inst_node.reuse_key.eq(key) {
                                existing = Option.Some(cand);
                                break;
                            }
                        }
                        .err(_) => {}
                    };
                    i += 1;
                }
            }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };

        existing match {
            Option.Some(found) => {
                let node = self.instances.get(found.handle) match {
                    .ok(n) => n,
                    .err(e) => { return .err(map_store_to_scope_err(e)); }
                };
                return MountOutcome {
                    instance: found,
                    binding: node.binding_id,
                    action_binding: node.action_binding_id,
                    reused: true,
                };
            }
            Option.None() => {}
        };

        let bgen = self.alloc_binding_gen()!;
        let agen = self.alloc_action_gen()!;
        let placeholder = InstanceNode {
            reuse_key: key,
            binding_id: zui_abi.BindingId.invalid(),
            action_binding_id: zui_abi.ActionBindingId.invalid(),
            active_edges: Vec.new(),
            rebind_count: 0u64,
        };
        let slot_h = self.instances.alloc(placeholder) match {
            .ok(h) => h,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let bid = zui_abi.BindingId.new(self.root_id, slot_h.slot, slot_h.gen, bgen);
        let aid = zui_abi.ActionBindingId.new(bid, agen);
        self.instances.get_mut(slot_h) match {
            .ok(n) => {
                n.binding_id = bid;
                n.action_binding_id = aid;
            }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let ih = InstanceHandle.from_slot(slot_h);
        self.scopes.get_mut(key.parent_scope.handle) match {
            .ok(p) => { p.instances.push(ih); }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        return MountOutcome {
            instance: ih,
            binding: bid,
            action_binding: aid,
            reused: false,
        };
    }

    pub fn get_binding(self^, inst: InstanceHandle) -> zui_abi.BindingId!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        self.instances.get(inst.handle) match {
            .ok(n) => { return n.binding_id; }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
    }

    pub fn get_action_binding(self^, inst: InstanceHandle) -> zui_abi.ActionBindingId!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        self.instances.get(inst.handle) match {
            .ok(n) => { return n.action_binding_id; }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
    }

    pub fn is_binding_alive(self^, bid: zui_abi.BindingId) -> bool {
        if !self.alive || !bid.is_valid() || !bid.root.eq(self.root_id) {
            return false;
        }
        let h = zui_abi.SlotHandle.new(self.instances.tag(), bid.node_slot, bid.node_gen);
        self.instances.get(h) match {
            .ok(n) => { return n.binding_id.eq(bid); }
            .err(_) => { return false; }
        };
    }

    pub fn is_action_alive(self^, aid: zui_abi.ActionBindingId) -> bool {
        if !self.alive || !aid.is_valid() || !aid.binding.root.eq(self.root_id) {
            return false;
        }
        let h = zui_abi.SlotHandle.new(self.instances.tag(), aid.binding.node_slot, aid.binding.node_gen);
        self.instances.get(h) match {
            .ok(n) => { return n.action_binding_id.eq(aid); }
            .err(_) => { return false; }
        };
    }

    pub fn attach_edge(self~, inst: InstanceHandle, edge_kind: u32, target: zui_abi.SlotHandle) -> ()!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        self.instances.get_mut(inst.handle) match {
            .ok(n) => {
                n.active_edges.push(ActiveEdge { edge_kind: edge_kind, target: target });
                return ();
            }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
    }

    pub fn active_edge_count(self^, inst: InstanceHandle) -> i64!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        self.instances.get(inst.handle) match {
            .ok(n) => { return n.active_edges.len(); }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
    }

    // Revoke-before-reclaim on rebind: IMMEDIATELY invalidates old BindingId & ActionBindingId,
    // detaches active edges, and enqueues deferred teardown before returning the new BindingId.
    pub fn rebind_instance(self~, inst: InstanceHandle) -> zui_abi.BindingId!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        let new_bgen = self.alloc_binding_gen()!;
        let new_agen = self.alloc_action_gen()!;
        let old_bid = self.instances.get(inst.handle) match {
            .ok(n) => n.binding_id,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let old_aid = self.instances.get(inst.handle) match {
            .ok(n) => n.action_binding_id,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let new_bid = zui_abi.BindingId.new(self.root_id, inst.handle.slot, inst.handle.gen, new_bgen);
        let new_aid = zui_abi.ActionBindingId.new(new_bid, new_agen);

        var detached: i64 = 0;
        self.instances.get_mut(inst.handle) match {
            .ok(n) => {
                let old_edges = replace(n.active_edges, Vec.new());
                detached = old_edges.len();
                n.binding_id = new_bid;
                n.action_binding_id = new_aid;
                n.rebind_count += 1u64;
            }
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };

        self.teardown_queue.push(TeardownRecord {
            kind: TeardownKind.Rebind,
            root: self.root_id,
            slot: inst.handle,
            old_binding: old_bid,
            old_action: old_aid,
            detached_edges: detached,
        });
        return new_bid;
    }

    fn detach_instance_from_parent(self~, parent_scope: ScopeHandle, inst: InstanceHandle) {
        self.scopes.get_mut(parent_scope.handle) match {
            .ok(p) => {
                var kept: Vec<InstanceHandle> = Vec.new();
                var i: i64 = 0;
                let n = p.instances.len();
                while i < n {
                    let cur = p.instances.at(i).*;
                    if !cur.eq(inst) { kept.push(cur); }
                    i += 1;
                }
                p.instances = kept;
            }
            .err(_) => {}
        };
    }

    fn detach_child_from_parent(self~, parent_scope: ScopeHandle, child: ScopeHandle) {
        self.scopes.get_mut(parent_scope.handle) match {
            .ok(p) => {
                var kept: Vec<ScopeHandle> = Vec.new();
                var i: i64 = 0;
                let n = p.children.len();
                while i < n {
                    let cur = p.children.at(i).*;
                    if !cur.eq(child) { kept.push(cur); }
                    i += 1;
                }
                p.children = kept;
            }
            .err(_) => {}
        };
    }

    pub fn revoke_instance(self~, inst: InstanceHandle) -> ()!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        let removed = self.instances.remove(inst.handle) match {
            .ok(n) => n,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        let detached = removed.active_edges.len();
        self.detach_instance_from_parent(removed.reuse_key.parent_scope, inst);
        self.teardown_queue.push(TeardownRecord {
            kind: TeardownKind.Instance,
            root: self.root_id,
            slot: inst.handle,
            old_binding: removed.binding_id,
            old_action: removed.action_binding_id,
            detached_edges: detached,
        });
        return ();
    }

    fn revoke_scope_recursive(self~, scope: ScopeHandle) -> i64 {
        let removed_scope = self.scopes.remove(scope.handle) match {
            .ok(s) => s,
            .err(_) => { return 0; }
        };
        var count: i64 = 1;

        var ci: i64 = 0;
        let cn = removed_scope.children.len();
        while ci < cn {
            let child = removed_scope.children.at(ci).*;
            count += self.revoke_scope_recursive(child);
            ci += 1;
        }

        var ii: i64 = 0;
        let in_len = removed_scope.instances.len();
        while ii < in_len {
            let inst = removed_scope.instances.at(ii).*;
            self.instances.remove(inst.handle) match {
                .ok(inst_node) => {
                    self.teardown_queue.push(TeardownRecord {
                        kind: TeardownKind.Instance,
                        root: self.root_id,
                        slot: inst.handle,
                        old_binding: inst_node.binding_id,
                        old_action: inst_node.action_binding_id,
                        detached_edges: inst_node.active_edges.len(),
                    });
                    count += 1;
                }
                .err(_) => {}
            };
            ii += 1;
        }

        self.teardown_queue.push(TeardownRecord {
            kind: TeardownKind.Scope,
            root: self.root_id,
            slot: scope.handle,
            old_binding: zui_abi.BindingId.invalid(),
            old_action: zui_abi.ActionBindingId.invalid(),
            detached_edges: 0,
        });
        return count;
    }

    pub fn revoke_scope(self~, scope: ScopeHandle) -> i64!ScopeError {
        if !self.alive { return .err(ScopeError.Revoked); }
        if scope.eq(self.root_scope) {
            return .err(ScopeError.CannotRevokeRootScope);
        }
        let parent_opt = self.scopes.get(scope.handle) match {
            .ok(s) => s.parent,
            .err(e) => { return .err(map_store_to_scope_err(e)); }
        };
        parent_opt match {
            Option.Some(p) => { self.detach_child_from_parent(p, scope); }
            Option.None() => {}
        };
        return self.revoke_scope_recursive(scope);
    }

    pub fn revoke_root(self~) -> i64 {
        if !self.alive { return 0; }
        let count = self.revoke_scope_recursive(self.root_scope);
        self.alive = false;
        return count;
    }

    pub fn drain_teardown_queue(self~) -> Vec<TeardownRecord> {
        return replace(self.teardown_queue, Vec.new());
    }
}

// ============================================================================
// SECTION 3: Reactive Graph (v0.6.2 §2.2) + Integrated Batch & Tx (§2.3)
// ============================================================================

pub enum ReactiveError {
    Revoked,
    WrongStore,
    TypeMismatch,
    CycleDetected,
    WriteDuringDerive,
    InvalidHandle,
    NotEvaluated,
    CapacityExhausted,
    EvalFailed,
    InputOutOfRange,
    TxWrongOwner,
    TxNotActive,
    TxPoisoned,
    BatchNotActive,
}

pub enum SigVal {
    Bool(bool),
    I64(i64),
    F64(f64),
    Str(string.String),
}

pub fn clone_string_safe(s: string.String^) -> string.String {
    string.clone(s, 1073741824) match {
        .ok(c) => { return c; }
        .err(_) => { return string.empty(); }
    };
}

pub fn str_from_bytes_safe(bytes: [u8]^) -> string.String {
    string.from_utf8(bytes, 1073741824) match {
        .ok(s) => { return s; }
        .err(_) => { return string.empty(); }
    };
}

pub fn clone_sig_val(v: SigVal^) -> SigVal {
    v match {
        SigVal.Bool(b)^ => { return SigVal.Bool(b); }
        SigVal.I64(n)^ => { return SigVal.I64(n); }
        SigVal.F64(f)^ => { return SigVal.F64(f); }
        SigVal.Str(s^)^ => { return SigVal.Str(clone_string_safe(s)); }
    };
}

pub fn sig_val_eq(a: SigVal^, b: SigVal^) -> bool {
    a match {
        SigVal.Bool(x)^ => {
            b match {
                SigVal.Bool(y)^ => { return x == y; }
                _ => { return false; }
            };
        }
        SigVal.I64(x)^ => {
            b match {
                SigVal.I64(y)^ => { return x == y; }
                _ => { return false; }
            };
        }
        SigVal.F64(x)^ => {
            b match {
                SigVal.F64(y)^ => {
                    if x != x && y != y { return true; }
                    return x == y;
                }
                _ => { return false; }
            };
        }
        SigVal.Str(x^)^ => {
            b match {
                SigVal.Str(y^)^ => { return string.compare(x, y) == 0; }
                _ => { return false; }
            };
        }
    };
}

pub struct SigHandle {
    pub handle: zui_abi.SlotHandle,
}

impl SigHandle {
    pub fn invalid() -> SigHandle { return SigHandle { handle: zui_abi.SlotHandle.invalid() }; }
    pub fn from_slot(h: zui_abi.SlotHandle) -> SigHandle { return SigHandle { handle: h }; }
    pub fn is_valid(self^) -> bool { return self.handle.is_valid(); }
    pub fn eq(self^, other: SigHandle) -> bool { return self.handle.eq(other.handle); }
}

pub struct CalcHandle {
    pub handle: zui_abi.SlotHandle,
}

impl CalcHandle {
    pub fn invalid() -> CalcHandle { return CalcHandle { handle: zui_abi.SlotHandle.invalid() }; }
    pub fn from_slot(h: zui_abi.SlotHandle) -> CalcHandle { return CalcHandle { handle: h }; }
    pub fn is_valid(self^) -> bool { return self.handle.is_valid(); }
    pub fn eq(self^, other: CalcHandle) -> bool { return self.handle.eq(other.handle); }
}

pub struct ASigHandle {
    pub handle: zui_abi.SlotHandle,
}

impl ASigHandle {
    pub fn invalid() -> ASigHandle { return ASigHandle { handle: zui_abi.SlotHandle.invalid() }; }
    pub fn from_slot(h: zui_abi.SlotHandle) -> ASigHandle { return ASigHandle { handle: h }; }
    pub fn is_valid(self^) -> bool { return self.handle.is_valid(); }
    pub fn eq(self^, other: ASigHandle) -> bool { return self.handle.eq(other.handle); }
}

// Generic typed signal store for arbitrary user value types T (committed value, revision,
// direct reader edges, equality cutoff, and non-wrapping generational revoke).
struct TypedSigEntry<T> {
    value: T,
    rev: u64,
    readers: Vec<u64>,
}

pub struct TypedSigStore<T> {
    slots: SlotStore<TypedSigEntry<T>>,
    rev_counter: u64,
}

impl<T> TypedSigStore<T> {
    pub fn new(store_id: u64, store_gen: u64) -> TypedSigStore<T> {
        return TypedSigStore.<T> {
            slots: SlotStore.<TypedSigEntry<T>>.new(store_id, store_gen),
            rev_counter: 1u64,
        };
    }

    pub fn create(self~, initial: T) -> SigHandle!ReactiveError {
        let rev = self.rev_counter;
        let entry = TypedSigEntry.<T> {
            value: initial,
            rev: rev,
            readers: Vec.new(),
        };
        self.slots.alloc(entry) match {
            .ok(h) => { return SigHandle.from_slot(h); }
            .err(_) => { return .err(ReactiveError.CapacityExhausted); }
        };
    }

    pub fn get<@s>(self^s, sig: SigHandle) -> (T^s)!ReactiveError {
        self.slots.get(sig.handle) match {
            .ok(entry) => { return entry.value^; }
            .err(e) => {
                e match {
                    StoreError.WrongStore => { return .err(ReactiveError.WrongStore); }
                    StoreError.InvalidHandle => { return .err(ReactiveError.InvalidHandle); }
                    _ => { return .err(ReactiveError.Revoked); }
                };
            }
        };
    }

    pub fn rev(self^, sig: SigHandle) -> u64!ReactiveError {
        self.slots.get(sig.handle) match {
            .ok(entry) => { return entry.rev; }
            .err(_) => { return .err(ReactiveError.Revoked); }
        };
    }

    // Equality-cutoff set using direct comparator function (avoids ZIL #317).
    pub fn set_with_eq(self~, sig: SigHandle, new_value: T, eq_fn: fn(T^, T^) -> bool) -> bool!ReactiveError {
        let entry = self.slots.get_mut(sig.handle) match {
            .ok(e) => e,
            .err(err) => {
                err match {
                    StoreError.WrongStore => { return .err(ReactiveError.WrongStore); }
                    StoreError.InvalidHandle => { return .err(ReactiveError.InvalidHandle); }
                    _ => { return .err(ReactiveError.Revoked); }
                };
            }
        };
        if eq_fn(entry.value^, new_value^) {
            return false;
        }
        entry.value = new_value;
        self.rev_counter += 1u64;
        entry.rev = self.rev_counter;
        return true;
    }

    pub fn add_reader(self~, sig: SigHandle, reader_id: u64) -> ()!ReactiveError {
        let entry = self.slots.get_mut(sig.handle) match {
            .ok(e) => e,
            .err(_) => { return .err(ReactiveError.Revoked); }
        };
        var i: i64 = 0;
        while i < entry.readers.len() {
            if entry.readers.at(i).* == reader_id { return (); }
            i += 1;
        }
        entry.readers.push(reader_id);
        return ();
    }

    pub fn reader_count(self^, sig: SigHandle) -> i64!ReactiveError {
        self.slots.get(sig.handle) match {
            .ok(e) => { return e.readers.len(); }
            .err(_) => { return .err(ReactiveError.Revoked); }
        };
    }

    pub fn revoke(self~, sig: SigHandle) -> ()!ReactiveError {
        self.slots.remove(sig.handle) match {
            .ok(_) => { return (); }
            .err(_) => { return .err(ReactiveError.Revoked); }
        };
    }
}

pub enum DepTarget {
    Sig(SigHandle),
    Calc(CalcHandle),
    ASig(ASigHandle),
}

fn dep_target_eq(a: DepTarget, b: DepTarget) -> bool {
    a match {
        DepTarget.Sig(sa) => {
            b match {
                DepTarget.Sig(sb) => { return sa.eq(sb); }
                _ => { return false; }
            };
        }
        DepTarget.Calc(ca) => {
            b match {
                DepTarget.Calc(cb) => { return ca.eq(cb); }
                _ => { return false; }
            };
        }
        DepTarget.ASig(aa) => {
            b match {
                DepTarget.ASig(ab) => { return aa.eq(ab); }
                _ => { return false; }
            };
        }
    };
}

struct DepRecord {
    target: DepTarget,
    observed_rev: u64,
}

pub enum CalcState {
    Clean,
    MaybeDirty,
    Dirty,
    Evaluating,
}

struct SigNode {
    value: SigVal,
    rev: u64,
    readers: Vec<CalcHandle>,
    notify_count: u64,
    queued_in_batch: bool,
    in_tx_journal: bool,
}

struct CalcNode {
    eval_fn: fn(ReactiveGraph~, CalcHandle) -> SigVal!ReactiveError,
    inputs: Vec<DepTarget>,
    user_tag: i64,
    state: CalcState,
    cached: Option<SigVal>,
    value_rev: u64,
    checked_rev: u64,
    eval_count: u64,
    deps: Vec<DepRecord>,
    downstream_calcs: Vec<CalcHandle>,
    mounted_observers: i64,
    is_cold: bool,
}

pub enum ASigState {
    Pending(u64),
    Ready(SigVal),
    Refreshing(SigVal, u64),
    Failed(Option<SigVal>, i32),
}

pub fn clone_asig_state(st: ASigState^) -> ASigState {
    st match {
        ASigState.Pending(seq)^ => { return ASigState.Pending(seq); }
        ASigState.Ready(v^)^ => { return ASigState.Ready(clone_sig_val(v)); }
        ASigState.Refreshing(v^, seq)^ => { return ASigState.Refreshing(clone_sig_val(v), seq); }
        ASigState.Failed(opt^, code)^ => {
            opt match {
                Option.Some(v^)^ => { return ASigState.Failed(Option.Some(clone_sig_val(v)), code); }
                Option.None()^ => { return ASigState.Failed(Option.None(), code); }
            };
        }
    };
}

struct ASigNode {
    state: ASigState,
    rev: u64,
    next_req_seq: u64,
    live_ticket: Option<zui_abi.AsyncReqTicket>,
    readers: Vec<CalcHandle>,
}

struct TxUndoEntry {
    sig: SigHandle,
    old_val: SigVal,
    old_rev: u64,
}

struct CandidateFrame {
    owner: CalcHandle,
    deps: Vec<DepRecord>,
}

fn map_store_to_reactive_err(e: StoreError) -> ReactiveError {
    e match {
        StoreError.InvalidHandle => { return ReactiveError.InvalidHandle; }
        StoreError.WrongStore => { return ReactiveError.WrongStore; }
        StoreError.Revoked => { return ReactiveError.Revoked; }
        StoreError.OutOfBounds => { return ReactiveError.Revoked; }
        StoreError.CapacityExhausted => { return ReactiveError.CapacityExhausted; }
        StoreError.InvalidGeneration => { return ReactiveError.Revoked; }
    };
}

fn push_unique_calc(list: Vec<CalcHandle>~, item: CalcHandle) {
    var i: i64 = 0;
    let n = list.len();
    while i < n {
        if list.at(i).*.eq(item) { return; }
        i += 1;
    }
    list.push(item);
}

fn remove_calc_from_vec(list: Vec<CalcHandle>~, target: CalcHandle) {
    var kept: Vec<CalcHandle> = Vec.new();
    var i: i64 = 0;
    let n = list.len();
    while i < n {
        let cur = list.at(i).*;
        if !cur.eq(target) { kept.push(cur); }
        i += 1;
    }
    list.* = kept;
}

fn hash_sig_handle(sig: SigHandle) -> u64 {
    var h: u64 = 14695981039346656037u64;
    h = (h |^ sig.handle.store.store_id) *% 1099511628211u64;
    h = (h |^ sig.handle.store.store_gen) *% 1099511628211u64;
    h = (h |^ u64(sig.handle.slot)) *% 1099511628211u64;
    h = (h |^ sig.handle.gen) *% 1099511628211u64;
    h = h |^ (h >> 30u64);
    h = h *% 13787848793156543929u64;
    h = h |^ (h >> 27u64);
    return h;
}

fn next_pow2_i64(min_cap: i64) -> i64 {
    var cap: i64 = 16;
    while cap < min_cap {
        cap = cap * 2;
    }
    return cap;
}

pub struct DirtySignalChange {
    pub sig: SigHandle,
    pub rev: u64,
}

pub struct DirtySignalBatch {
    pub next_cursor: u64,
    pub full_resync_required: bool,
    pub signals: Vec<SigHandle>,
}

pub struct ReactiveGraph {
    sigs: SlotStore<SigNode>,
    calcs: SlotStore<CalcNode>,
    asigs: SlotStore<ASigNode>,
    model_rev: u64,
    calc_change_seq: u64,
    eval_depth: i64,
    candidate_stack: Vec<CandidateFrame>,
    // Coalescing batch & atomic tx state (v0.6.2 §2.3)
    batch_depth: i64,
    tx_depth: i64,
    tx_owner: u64,
    tx_poisoned: bool,
    tx_saved_model_rev: u64,
    tx_saved_deferred_len: i64,
    tx_journal: Vec<TxUndoEntry>,
    deferred_dirty_sigs: Vec<SigHandle>,
    total_notifications_flushed: u64,
    // Bounded monotonic committed dirty-signal change log for multi-consumer O(dirty) sync (W1)
    dirty_log: Vec<DirtySignalChange>,
    dirty_log_base_cursor: u64,
    dirty_log_max_entries: i64,
}

impl ReactiveGraph {
    pub fn new(graph_id: u64) -> ReactiveGraph {
        let gid = if graph_id == 0u64 { 1u64 } else { graph_id };
        return ReactiveGraph {
            sigs: SlotStore.<SigNode>.new(gid *% 10u64 +% 1u64, 1u64),
            calcs: SlotStore.<CalcNode>.new(gid *% 10u64 +% 2u64, 1u64),
            asigs: SlotStore.<ASigNode>.new(gid *% 10u64 +% 3u64, 1u64),
            model_rev: 1u64,
            calc_change_seq: 1u64,
            eval_depth: 0,
            candidate_stack: Vec.new(),
            batch_depth: 0,
            tx_depth: 0,
            tx_owner: 0u64,
            tx_poisoned: false,
            tx_saved_model_rev: 1u64,
            tx_saved_deferred_len: 0,
            tx_journal: Vec.new(),
            deferred_dirty_sigs: Vec.new(),
            total_notifications_flushed: 0u64,
            dirty_log: Vec.new(),
            dirty_log_base_cursor: 0u64,
            dirty_log_max_entries: 4096,
        };
    }

    pub fn graph_tag(self^) -> zui_abi.StoreTag {
        return self.sigs.tag();
    }

    pub fn model_rev(self^) -> zui_abi.ModelRev {
        return zui_abi.ModelRev.new(self.model_rev);
    }

    pub fn is_deriving(self^) -> bool {
        return self.eval_depth > 0;
    }

    pub fn is_in_tx(self^) -> bool {
        return self.tx_depth > 0;
    }

    pub fn is_in_batch(self^) -> bool {
        return self.batch_depth > 0;
    }

    pub fn notifications_flushed(self^) -> u64 {
        return self.total_notifications_flushed;
    }

    // Current monotonic dirty-signal sequence cursor (advances ONLY on committed signal value changes).
    pub fn dirty_log_cursor(self^) -> u64 {
        return self.dirty_log_base_cursor + u64(self.dirty_log.len());
    }

    pub fn dirty_log_base_cursor(self^) -> u64 {
        return self.dirty_log_base_cursor;
    }

    pub fn dirty_log_len(self^) -> i64 {
        return self.dirty_log.len();
    }

    fn compact_dirty_log_if_needed(self~) {
        if self.dirty_log.len() <= self.dirty_log_max_entries {
            return;
        }
        let keep = if self.dirty_log_max_entries <= 1 {
            1
        } else if self.dirty_log_max_entries <= 16 {
            self.dirty_log_max_entries
        } else {
            self.dirty_log_max_entries / 2
        };
        let drop_count = self.dirty_log.len() - keep;
        if drop_count <= 0 {
            return;
        }
        var compacted: Vec<DirtySignalChange> = Vec.new();
        let _ = compacted.reserve(keep);
        var i = drop_count;
        let n = self.dirty_log.len();
        while i < n {
            compacted.push(self.dirty_log.at(i).*);
            i += 1;
        }
        self.dirty_log = compacted;
        self.dirty_log_base_cursor += u64(drop_count);
    }

    pub fn set_dirty_log_capacity(self~, max_entries: i64) {
        self.dirty_log_max_entries = if max_entries <= 0 { 1 } else { max_entries };
        self.compact_dirty_log_if_needed();
    }

    fn record_committed_dirty_sig(self~, sig: SigHandle, rev: u64) {
        self.dirty_log.push(DirtySignalChange {
            sig: sig,
            rev: rev,
        });
        self.compact_dirty_log_if_needed();
    }

    // Collect deduplicated dirty signals committed strictly after `last_cursor` in strict O(K) time & O(K) memory.
    // Zero extra allocations when unchanged; supports multiple independent consumers with separate cursors;
    // sets `full_resync_required = true` if the bounded log compacted past `last_cursor`.
    pub fn collect_dirty_signals_since(self^, last_cursor: u64) -> DirtySignalBatch {
        let cur = self.dirty_log_cursor();
        if last_cursor == cur {
            return DirtySignalBatch {
                next_cursor: cur,
                full_resync_required: false,
                signals: Vec.new(),
            };
        }
        if last_cursor > cur || last_cursor < self.dirty_log_base_cursor {
            return DirtySignalBatch {
                next_cursor: cur,
                full_resync_required: true,
                signals: Vec.new(),
            };
        }
        let start = i64(last_cursor - self.dirty_log_base_cursor);
        let n = self.dirty_log.len();
        let window_len = n - start;
        var out: Vec<SigHandle> = Vec.new();
        if window_len == 1 {
            out.push(self.dirty_log.at(start).sig);
            return DirtySignalBatch {
                next_cursor: cur,
                full_resync_required: false,
                signals: out,
            };
        }
        if window_len == 2 {
            let s0 = self.dirty_log.at(start).sig;
            let s1 = self.dirty_log.at(start + 1).sig;
            out.push(s0);
            if !s0.eq(s1) {
                out.push(s1);
            }
            return DirtySignalBatch {
                next_cursor: cur,
                full_resync_required: false,
                signals: out,
            };
        }
        // O(K) open-addressed power-of-2 hash table keyed by full SigHandle (store, slot, gen).
        // Load factor <= 0.5 guarantees O(1) expected probes per entry and O(K) total time & memory.
        let cap = next_pow2_i64(window_len * 2);
        let mask = u64(cap - 1);
        var table: Vec<i64> = Vec.new();
        let _ = table.reserve(cap);
        var ti: i64 = 0;
        while ti < cap {
            table.push(-1);
            ti += 1;
        }
        let _ = out.reserve(window_len);
        var i = start;
        while i < n {
            let sig = self.dirty_log.at(i).sig;
            var idx = i64(hash_sig_handle(sig) & mask);
            while true {
                let entry = table.as_slice()[idx];
                if entry < 0 {
                    let out_idx = out.len();
                    out.push(sig);
                    table.as_mut_slice()[idx] = out_idx;
                    break;
                }
                if out.as_slice()[entry].eq(sig) {
                    break;
                }
                idx = i64(u64(idx + 1) & mask);
            }
            i += 1;
        }
        return DirtySignalBatch {
            next_cursor: cur,
            full_resync_required: false,
            signals: out,
        };
    }

    fn guard_write(self^) -> ()!ReactiveError {
        if self.eval_depth > 0 {
            return .err(ReactiveError.WriteDuringDerive);
        }
        if self.tx_poisoned {
            return .err(ReactiveError.TxPoisoned);
        }
        return ();
    }

    // ---- Sig<T> creation & reading ----

    pub fn create_sig_val(self~, initial: SigVal) -> SigHandle!ReactiveError {
        self.guard_write()!;
        let node = SigNode {
            value: initial,
            rev: self.model_rev,
            readers: Vec.new(),
            notify_count: 0u64,
            queued_in_batch: false,
            in_tx_journal: false,
        };
        self.sigs.alloc(node) match {
            .ok(h) => { return SigHandle.from_slot(h); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn create_sig_bool(self~, initial: bool) -> SigHandle!ReactiveError {
        return self.create_sig_val(SigVal.Bool(initial));
    }

    pub fn create_sig_i64(self~, initial: i64) -> SigHandle!ReactiveError {
        return self.create_sig_val(SigVal.I64(initial));
    }

    pub fn create_sig_f64(self~, initial: f64) -> SigHandle!ReactiveError {
        return self.create_sig_val(SigVal.F64(initial));
    }

    pub fn create_sig_str(self~, initial: string.String) -> SigHandle!ReactiveError {
        return self.create_sig_val(SigVal.Str(initial));
    }

    pub fn sig_rev(self^, sig: SigHandle) -> u64!ReactiveError {
        self.sigs.get(sig.handle) match {
            .ok(n) => { return n.rev; }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn sig_reader_count(self^, sig: SigHandle) -> i64!ReactiveError {
        self.sigs.get(sig.handle) match {
            .ok(n) => { return n.readers.len(); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn sig_notify_count(self^, sig: SigHandle) -> u64!ReactiveError {
        self.sigs.get(sig.handle) match {
            .ok(n) => { return n.notify_count; }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn is_sig_alive(self^, sig: SigHandle) -> bool {
        return self.sigs.contains(sig.handle);
    }

    pub fn get_sig_val(self^, sig: SigHandle) -> SigVal!ReactiveError {
        self.sigs.get(sig.handle) match {
            .ok(n) => { return clone_sig_val(n.value^); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn get_bool(self^, sig: SigHandle) -> bool!ReactiveError {
        let v = self.get_sig_val(sig)!;
        v match {
            SigVal.Bool(b) => { return b; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn get_i64(self^, sig: SigHandle) -> i64!ReactiveError {
        let v = self.get_sig_val(sig)!;
        v match {
            SigVal.I64(n) => { return n; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn get_f64(self^, sig: SigHandle) -> f64!ReactiveError {
        let v = self.get_sig_val(sig)!;
        v match {
            SigVal.F64(f) => { return f; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn get_str(self^, sig: SigHandle) -> string.String!ReactiveError {
        let v = self.get_sig_val(sig)!;
        v match {
            SigVal.Str(s) => { return s; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    // ---- Dirty propagation helpers ----

    fn mark_calc_maybe_dirty_downstream(self~, start: CalcHandle) {
        var queue: Vec<CalcHandle> = Vec.new();
        self.calcs.get(start.handle) match {
            .ok(c) => {
                var i: i64 = 0;
                while i < c.downstream_calcs.len() {
                    queue.push(c.downstream_calcs.at(i).*);
                    i += 1;
                }
            }
            .err(_) => { return; }
        };

        var head: i64 = 0;
        while head < queue.len() {
            let cur = queue.at(head).*;
            head += 1;
            var should_traverse = false;
            self.calcs.get_mut(cur.handle) match {
                .ok(node) => {
                    node.state match {
                        CalcState.Clean => {
                            node.state = CalcState.MaybeDirty;
                            should_traverse = true;
                        }
                        _ => {}
                    };
                }
                .err(_) => {}
            };
            if should_traverse {
                self.calcs.get(cur.handle) match {
                    .ok(node) => {
                        var j: i64 = 0;
                        while j < node.downstream_calcs.len() {
                            queue.push(node.downstream_calcs.at(j).*);
                            j += 1;
                        }
                    }
                    .err(_) => {}
                };
            }
        }
    }

    fn push_dirty_from_readers(self~, readers: Vec<CalcHandle>^) {
        var i: i64 = 0;
        let n = readers.len();
        while i < n {
            let ch = readers.at(i).*;
            self.calcs.get_mut(ch.handle) match {
                .ok(c) => {
                    c.state match {
                        CalcState.Evaluating => {}
                        _ => { c.state = CalcState.Dirty; }
                    };
                }
                .err(_) => {}
            };
            self.mark_calc_maybe_dirty_downstream(ch);
            i += 1;
        }
    }

    fn notify_sig_now(self~, sig: SigHandle) {
        var readers_copy: Vec<CalcHandle> = Vec.new();
        var committed_rev: u64 = self.model_rev;
        self.sigs.get_mut(sig.handle) match {
            .ok(node) => {
                node.notify_count += 1u64;
                committed_rev = node.rev;
                var i: i64 = 0;
                while i < node.readers.len() {
                    readers_copy.push(node.readers.at(i).*);
                    i += 1;
                }
            }
            .err(_) => { return; }
        };
        self.record_committed_dirty_sig(sig, committed_rev);
        self.total_notifications_flushed += 1u64;
        self.push_dirty_from_readers(readers_copy^);
    }

    fn flush_deferred_notifications(self~) {
        let pending = replace(self.deferred_dirty_sigs, Vec.new());
        var i: i64 = 0;
        let n = pending.len();
        while i < n {
            let sh = pending.at(i).*;
            self.sigs.get_mut(sh.handle) match {
                .ok(node) => { node.queued_in_batch = false; }
                .err(_) => {}
            };
            self.notify_sig_now(sh);
            i += 1;
        }
    }

    fn record_tx_undo_if_needed(self~, sig: SigHandle, old_val: SigVal^, old_rev: u64) {
        if self.tx_depth <= 0 { return; }
        var should_push = false;
        self.sigs.get_mut(sig.handle) match {
            .ok(node) => {
                if !node.in_tx_journal {
                    node.in_tx_journal = true;
                    should_push = true;
                }
            }
            .err(_) => {}
        };
        if should_push {
            self.tx_journal.push(TxUndoEntry {
                sig: sig,
                old_val: clone_sig_val(old_val),
                old_rev: old_rev,
            });
        }
    }

    // ---- Sig<T> writing (equality cutoff + phase guard + batch/tx) ----

    pub fn set_sig_val(self~, sig: SigHandle, new_val: SigVal) -> bool!ReactiveError {
        self.guard_write()!;
        var old_val_copy = SigVal.Bool(false);
        var old_rev: u64 = 0u64;
        var changed = false;
        let need_tx_undo = self.tx_depth > 0;
        var already_in_tx = false;

        self.sigs.get(sig.handle) match {
            .ok(node) => {
                if sig_val_eq(node.value^, new_val^) {
                    return false;
                }
                already_in_tx = node.in_tx_journal;
                if need_tx_undo && !already_in_tx {
                    old_val_copy = clone_sig_val(node.value^);
                    old_rev = node.rev;
                }
                changed = true;
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        if !changed { return false; }

        if need_tx_undo && !already_in_tx {
            self.record_tx_undo_if_needed(sig, old_val_copy^, old_rev);
        }

        // Advance model_rev immediately if unbatched/outside tx, or use pending rev inside tx/batch.
        let is_deferred = self.tx_depth > 0 || self.batch_depth > 0;
        let target_rev = if is_deferred {
            self.model_rev + 1u64
        } else {
            self.model_rev += 1u64;
            self.model_rev
        };

        var should_push_deferred = false;
        self.sigs.get_mut(sig.handle) match {
            .ok(node) => {
                node.value = new_val;
                node.rev = target_rev;
                if is_deferred && !node.queued_in_batch {
                    node.queued_in_batch = true;
                    should_push_deferred = true;
                }
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        if is_deferred {
            if should_push_deferred {
                self.deferred_dirty_sigs.push(sig);
            }
        } else {
            self.notify_sig_now(sig);
        }
        return true;
    }

    pub fn set_bool(self~, sig: SigHandle, val: bool) -> bool!ReactiveError {
        return self.set_sig_val(sig, SigVal.Bool(val));
    }

    pub fn set_i64(self~, sig: SigHandle, val: i64) -> bool!ReactiveError {
        return self.set_sig_val(sig, SigVal.I64(val));
    }

    pub fn set_f64(self~, sig: SigHandle, val: f64) -> bool!ReactiveError {
        return self.set_sig_val(sig, SigVal.F64(val));
    }

    pub fn set_str(self~, sig: SigHandle, val: string.String) -> bool!ReactiveError {
        return self.set_sig_val(sig, SigVal.Str(val));
    }

    // Revoke-before-reclaim for a Signal: immediately invalidates handle (old reads return Revoked).
    pub fn revoke_sig(self~, sig: SigHandle) -> ()!ReactiveError {
        self.guard_write()!;
        let removed = self.sigs.remove(sig.handle) match {
            .ok(n) => n,
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        self.model_rev += 1u64;
        self.record_committed_dirty_sig(sig, self.model_rev);
        self.push_dirty_from_readers(removed.readers^);
        return ();
    }

    // ---- Batch & Atomic Tx (v0.6.2 §2.3) ----

    pub fn begin_batch(self~) -> ()!ReactiveError {
        self.guard_write()!;
        self.batch_depth += 1;
        return ();
    }

    pub fn end_batch(self~) -> ()!ReactiveError {
        if self.batch_depth <= 0 {
            return .err(ReactiveError.BatchNotActive);
        }
        self.batch_depth -= 1;
        if self.batch_depth == 0 && self.tx_depth == 0 {
            if self.deferred_dirty_sigs.len() > 0 {
                self.model_rev += 1u64;
                // Stamp all dirty signals with the single coalesced committed model_rev.
                var i: i64 = 0;
                while i < self.deferred_dirty_sigs.len() {
                    let sh = self.deferred_dirty_sigs.at(i).*;
                    self.sigs.get_mut(sh.handle) match {
                        .ok(node) => { node.rev = self.model_rev; }
                        .err(_) => {}
                    };
                    i += 1;
                }
                self.flush_deferred_notifications();
            }
        }
        return ();
    }

    fn clear_tx_journal_flags(self~) {
        var i: i64 = 0;
        let n = self.tx_journal.len();
        while i < n {
            let sh = self.tx_journal.at(i).sig;
            self.sigs.get_mut(sh.handle) match {
                .ok(node) => { node.in_tx_journal = false; }
                .err(_) => {}
            };
            i += 1;
        }
        self.tx_journal.truncate(0);
    }

    // Atomic short transaction within one owner; nested tx joins outer.
    pub fn begin_tx(self~, owner_id: u64) -> ()!ReactiveError {
        if self.eval_depth > 0 { return .err(ReactiveError.WriteDuringDerive); }
        if self.tx_depth == 0 {
            self.tx_owner = owner_id;
            self.tx_depth = 1;
            self.tx_poisoned = false;
            self.tx_saved_model_rev = self.model_rev;
            self.tx_saved_deferred_len = self.deferred_dirty_sigs.len();
            self.clear_tx_journal_flags();
            return ();
        }
        if self.tx_owner != owner_id {
            return .err(ReactiveError.TxWrongOwner);
        }
        if self.tx_poisoned {
            return .err(ReactiveError.TxPoisoned);
        }
        self.tx_depth += 1;
        return ();
    }

    fn rollback_tx_internal(self~) {
        let journal = replace(self.tx_journal, Vec.new());
        var i: i64 = journal.len();
        while i > 0 {
            i -= 1;
            let entry = journal.at(i);
            self.sigs.get_mut(entry.sig.handle) match {
                .ok(node) => {
                    node.value = clone_sig_val(entry.old_val^);
                    node.rev = entry.old_rev;
                    node.in_tx_journal = false;
                }
                .err(_) => {}
            };
        }
        self.model_rev = self.tx_saved_model_rev;
        let saved_len = if self.tx_saved_deferred_len < 0 {
            0
        } else if self.tx_saved_deferred_len > self.deferred_dirty_sigs.len() {
            self.deferred_dirty_sigs.len()
        } else {
            self.tx_saved_deferred_len
        };
        var di: i64 = saved_len;
        while di < self.deferred_dirty_sigs.len() {
            let sh = self.deferred_dirty_sigs.at(di).*;
            self.sigs.get_mut(sh.handle) match {
                .ok(node) => { node.queued_in_batch = false; }
                .err(_) => {}
            };
            di += 1;
        }
        self.deferred_dirty_sigs.truncate(saved_len);
        self.tx_saved_deferred_len = 0;
        self.tx_depth = 0;
        self.tx_owner = 0u64;
        self.tx_poisoned = false;
        if self.batch_depth == 0 && self.deferred_dirty_sigs.len() > 0 {
            self.model_rev += 1u64;
            var fi: i64 = 0;
            while fi < self.deferred_dirty_sigs.len() {
                let sh = self.deferred_dirty_sigs.at(fi).*;
                self.sigs.get_mut(sh.handle) match {
                    .ok(node) => { node.rev = self.model_rev; }
                    .err(_) => {}
                };
                fi += 1;
            }
            self.flush_deferred_notifications();
        }
    }

    // Inner or outer failure rolls back the entire transaction atomically.
    pub fn abort_tx(self~, owner_id: u64) -> ()!ReactiveError {
        if self.tx_depth <= 0 {
            return .err(ReactiveError.TxNotActive);
        }
        if self.tx_owner != owner_id {
            return .err(ReactiveError.TxWrongOwner);
        }
        if self.tx_depth == 1 {
            self.rollback_tx_internal();
            return ();
        }
        // Nested abort poisons the entire outer transaction and decrements nested depth.
        self.tx_poisoned = true;
        self.tx_depth -= 1;
        return ();
    }

    // Force immediate rollback regardless of nesting depth.
    pub fn rollback_tx_all(self~, owner_id: u64) -> ()!ReactiveError {
        if self.tx_depth <= 0 {
            return .err(ReactiveError.TxNotActive);
        }
        if self.tx_owner != owner_id {
            return .err(ReactiveError.TxWrongOwner);
        }
        self.rollback_tx_internal();
        return ();
    }

    pub fn commit_tx(self~, owner_id: u64) -> zui_abi.ModelRev!ReactiveError {
        if self.tx_depth <= 0 {
            return .err(ReactiveError.TxNotActive);
        }
        if self.tx_owner != owner_id {
            return .err(ReactiveError.TxWrongOwner);
        }
        if self.tx_poisoned {
            self.tx_depth -= 1;
            if self.tx_depth == 0 {
                self.rollback_tx_internal();
            }
            return .err(ReactiveError.TxPoisoned);
        }
        self.tx_depth -= 1;
        if self.tx_depth == 0 {
            self.clear_tx_journal_flags();
            self.tx_saved_deferred_len = 0;
            self.tx_owner = 0u64;
            if self.batch_depth == 0 && self.deferred_dirty_sigs.len() > 0 {
                self.model_rev += 1u64;
                var i: i64 = 0;
                while i < self.deferred_dirty_sigs.len() {
                    let sh = self.deferred_dirty_sigs.at(i).*;
                    self.sigs.get_mut(sh.handle) match {
                        .ok(node) => { node.rev = self.model_rev; }
                        .err(_) => {}
                    };
                    i += 1;
                }
                self.flush_deferred_notifications();
            }
        }
        return zui_abi.ModelRev.new(self.model_rev);
    }

    // ---- Calc<T>: Push-dirty / pull-eval, diamond glitch-freedom, cycle detection, cold disconnect ----

    pub fn create_calc(
        self~,
        eval_fn: fn(ReactiveGraph~, CalcHandle) -> SigVal!ReactiveError,
        inputs: Vec<DepTarget>,
        user_tag: i64,
    ) -> CalcHandle!ReactiveError {
        self.guard_write()!;
        let node = CalcNode {
            eval_fn: eval_fn,
            inputs: inputs,
            user_tag: user_tag,
            state: CalcState.Dirty,
            cached: Option.None(),
            value_rev: 0u64,
            checked_rev: 0u64,
            eval_count: 0u64,
            deps: Vec.new(),
            downstream_calcs: Vec.new(),
            mounted_observers: 0,
            is_cold: true,
        };
        self.calcs.alloc(node) match {
            .ok(h) => { return CalcHandle.from_slot(h); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn set_calc_inputs(self~, calc: CalcHandle, inputs: Vec<DepTarget>) -> ()!ReactiveError {
        self.guard_write()!;
        self.calcs.get_mut(calc.handle) match {
            .ok(c) => {
                c.inputs = inputs;
                c.state = CalcState.Dirty;
                return ();
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_tag(self^, calc: CalcHandle) -> i64!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => { return c.user_tag; }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_input_sig(self^, calc: CalcHandle, index: i64) -> SigHandle!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => {
                if index < 0 || index >= c.inputs.len() {
                    return .err(ReactiveError.InputOutOfRange);
                }
                c.inputs.at(index).* match {
                    DepTarget.Sig(s) => { return s; }
                    _ => { return .err(ReactiveError.TypeMismatch); }
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_input_calc(self^, calc: CalcHandle, index: i64) -> CalcHandle!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => {
                if index < 0 || index >= c.inputs.len() {
                    return .err(ReactiveError.InputOutOfRange);
                }
                c.inputs.at(index).* match {
                    DepTarget.Calc(ch) => { return ch; }
                    _ => { return .err(ReactiveError.TypeMismatch); }
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_input_asig(self^, calc: CalcHandle, index: i64) -> ASigHandle!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => {
                if index < 0 || index >= c.inputs.len() {
                    return .err(ReactiveError.InputOutOfRange);
                }
                c.inputs.at(index).* match {
                    DepTarget.ASig(ah) => { return ah; }
                    _ => { return .err(ReactiveError.TypeMismatch); }
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    fn record_candidate_dep(self~, owner: CalcHandle, target: DepTarget, observed_rev: u64) {
        let len = self.candidate_stack.len();
        if len <= 0 { return; }
        let frame = self.candidate_stack.at_mut(len - 1);
        if !frame.owner.eq(owner) { return; }
        var i: i64 = 0;
        while i < frame.deps.len() {
            if dep_target_eq(frame.deps.at(i).target, target) {
                frame.deps.at_mut(i).observed_rev = observed_rev;
                return;
            }
            i += 1;
        }
        frame.deps.push(DepRecord { target: target, observed_rev: observed_rev });
    }

    // Tracked reads inside Calc evaluators: record into candidate read-set!
    pub fn track_sig_val(self~, calc: CalcHandle, sig: SigHandle) -> SigVal!ReactiveError {
        let rev = self.sig_rev(sig)!;
        let val = self.get_sig_val(sig)!;
        self.record_candidate_dep(calc, DepTarget.Sig(sig), rev);
        return val;
    }

    pub fn track_sig_i64(self~, calc: CalcHandle, sig: SigHandle) -> i64!ReactiveError {
        let v = self.track_sig_val(calc, sig)!;
        v match {
            SigVal.I64(n) => { return n; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn track_sig_bool(self~, calc: CalcHandle, sig: SigHandle) -> bool!ReactiveError {
        let v = self.track_sig_val(calc, sig)!;
        v match {
            SigVal.Bool(b) => { return b; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn track_sig_f64(self~, calc: CalcHandle, sig: SigHandle) -> f64!ReactiveError {
        let v = self.track_sig_val(calc, sig)!;
        v match {
            SigVal.F64(f) => { return f; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn track_calc_val(self~, calc: CalcHandle, upstream: CalcHandle) -> SigVal!ReactiveError {
        let val = self.eval_calc(upstream)!;
        let rev = self.calcs.get(upstream.handle) match {
            .ok(u) => u.value_rev,
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        self.record_candidate_dep(calc, DepTarget.Calc(upstream), rev);
        return val;
    }

    pub fn track_calc_i64(self~, calc: CalcHandle, upstream: CalcHandle) -> i64!ReactiveError {
        let v = self.track_calc_val(calc, upstream)!;
        v match {
            SigVal.I64(n) => { return n; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn track_calc_bool(self~, calc: CalcHandle, upstream: CalcHandle) -> bool!ReactiveError {
        let v = self.track_calc_val(calc, upstream)!;
        v match {
            SigVal.Bool(b) => { return b; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn track_asig_state(self~, calc: CalcHandle, asig: ASigHandle) -> ASigState!ReactiveError {
        let st = self.asig_state(asig)!;
        let rev = self.asigs.get(asig.handle) match {
            .ok(a) => a.rev,
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        self.record_candidate_dep(calc, DepTarget.ASig(asig), rev);
        return st;
    }

    fn detach_calc_from_dep(self~, calc: CalcHandle, target: DepTarget) {
        target match {
            DepTarget.Sig(s) => {
                self.sigs.get_mut(s.handle) match {
                    .ok(sn) => { remove_calc_from_vec(sn.readers~, calc); }
                    .err(_) => {}
                };
            }
            DepTarget.Calc(uc) => {
                var became_cold = false;
                self.calcs.get_mut(uc.handle) match {
                    .ok(un) => {
                        remove_calc_from_vec(un.downstream_calcs~, calc);
                        if un.downstream_calcs.len() == 0 && un.mounted_observers == 0 && !un.is_cold {
                            became_cold = true;
                        }
                    }
                    .err(_) => {}
                };
                if became_cold {
                    self.disconnect_calc_cold(uc);
                }
            }
            DepTarget.ASig(a) => {
                self.asigs.get_mut(a.handle) match {
                    .ok(an) => { remove_calc_from_vec(an.readers~, calc); }
                    .err(_) => {}
                };
            }
        };
    }

    fn attach_calc_to_dep(self~, calc: CalcHandle, target: DepTarget) {
        target match {
            DepTarget.Sig(s) => {
                self.sigs.get_mut(s.handle) match {
                    .ok(sn) => { push_unique_calc(sn.readers~, calc); }
                    .err(_) => {}
                };
            }
            DepTarget.Calc(uc) => {
                self.calcs.get_mut(uc.handle) match {
                    .ok(un) => {
                        un.is_cold = false;
                        push_unique_calc(un.downstream_calcs~, calc);
                    }
                    .err(_) => {}
                };
            }
            DepTarget.ASig(a) => {
                self.asigs.get_mut(a.handle) match {
                    .ok(an) => { push_unique_calc(an.readers~, calc); }
                    .err(_) => {}
                };
            }
        };
    }

    fn disconnect_calc_cold(self~, calc: CalcHandle) {
        var old_deps: Vec<DepRecord> = Vec.new();
        self.calcs.get_mut(calc.handle) match {
            .ok(c) => {
                if c.is_cold && c.deps.len() == 0 { return; }
                old_deps = replace(c.deps, Vec.new());
                c.is_cold = true;
                c.state = CalcState.Dirty;
            }
            .err(_) => { return; }
        };
        var i: i64 = 0;
        while i < old_deps.len() {
            self.detach_calc_from_dep(calc, old_deps.at(i).target);
            i += 1;
        }
    }

    pub fn watch_calc(self~, calc: CalcHandle) -> ()!ReactiveError {
        self.guard_write()!;
        self.calcs.get_mut(calc.handle) match {
            .ok(c) => {
                c.mounted_observers += 1;
                return ();
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    // Cold disconnection when last downstream leaves (v0.6.2 §2.2).
    pub fn unwatch_calc(self~, calc: CalcHandle) -> ()!ReactiveError {
        self.guard_write()!;
        var should_disconnect = false;
        self.calcs.get_mut(calc.handle) match {
            .ok(c) => {
                if c.mounted_observers > 0 {
                    c.mounted_observers -= 1;
                }
                if c.mounted_observers == 0 && c.downstream_calcs.len() == 0 {
                    should_disconnect = true;
                }
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        if should_disconnect {
            self.disconnect_calc_cold(calc);
        }
        return ();
    }

    pub fn calc_is_cold(self^, calc: CalcHandle) -> bool!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => { return c.is_cold; }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_eval_count(self^, calc: CalcHandle) -> u64!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => { return c.eval_count; }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn calc_dep_count(self^, calc: CalcHandle) -> i64!ReactiveError {
        self.calcs.get(calc.handle) match {
            .ok(c) => { return c.deps.len(); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn revoke_calc(self~, calc: CalcHandle) -> ()!ReactiveError {
        self.guard_write()!;
        self.disconnect_calc_cold(calc);
        let removed = self.calcs.remove(calc.handle) match {
            .ok(c) => c,
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        self.push_dirty_from_readers(removed.downstream_calcs^);
        return ();
    }

    // Pull-evaluate Calc with diamond glitch-freedom, cycle detection, and equality cutoff.
    pub fn eval_calc(self~, calc: CalcHandle) -> SigVal!ReactiveError {
        var cur_state = CalcState.Dirty;
        var cur_cold = true;
        var cur_checked_rev: u64 = 0u64;
        var has_cached = false;

        self.calcs.get(calc.handle) match {
            .ok(c) => {
                cur_state = c.state;
                cur_cold = c.is_cold;
                cur_checked_rev = c.checked_rev;
                c.cached^ match {
                    Option.Some(_)^ => { has_cached = true; }
                    Option.None()^ => { has_cached = false; }
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        cur_state match {
            CalcState.Evaluating => { return .err(ReactiveError.CycleDetected); }
            CalcState.Clean => {
                let no_pending_batch = self.deferred_dirty_sigs.len() == 0;
                if !cur_cold && has_cached && (no_pending_batch || cur_checked_rev == self.model_rev) {
                    self.calcs.get(calc.handle) match {
                        .ok(c) => {
                            c.cached^ match {
                                Option.Some(v^)^ => { return clone_sig_val(v); }
                                Option.None()^ => {}
                            };
                        }
                        .err(e) => { return .err(map_store_to_reactive_err(e)); }
                    };
                }
            }
            CalcState.MaybeDirty => {
                if !cur_cold && has_cached {
                    // Verify previous deps in order against single candidate model_rev.
                    var deps_snapshot: Vec<DepRecord> = Vec.new();
                    self.calcs.get(calc.handle) match {
                        .ok(c) => {
                            var di: i64 = 0;
                            while di < c.deps.len() {
                                deps_snapshot.push(c.deps.at(di).*);
                                di += 1;
                            }
                        }
                        .err(e) => { return .err(map_store_to_reactive_err(e)); }
                    };

                    var any_changed = false;
                    var di: i64 = 0;
                    while di < deps_snapshot.len() && !any_changed {
                        let dep = deps_snapshot.at(di).*;
                        dep.target match {
                            DepTarget.Sig(sh) => {
                                self.sig_rev(sh) match {
                                    .ok(r) => {
                                        if r != dep.observed_rev { any_changed = true; }
                                    }
                                    .err(_) => { any_changed = true; }
                                };
                            }
                            DepTarget.Calc(ch) => {
                                let _ = self.eval_calc(ch)!;
                                self.calcs.get(ch.handle) match {
                                    .ok(u) => {
                                        if u.value_rev != dep.observed_rev { any_changed = true; }
                                    }
                                    .err(_) => { any_changed = true; }
                                };
                            }
                            DepTarget.ASig(ah) => {
                                self.asigs.get(ah.handle) match {
                                    .ok(a) => {
                                        if a.rev != dep.observed_rev { any_changed = true; }
                                    }
                                    .err(_) => { any_changed = true; }
                                };
                            }
                        };
                        di += 1;
                    }

                    if !any_changed {
                        self.calcs.get_mut(calc.handle) match {
                            .ok(c) => {
                                c.state = CalcState.Clean;
                                c.checked_rev = self.model_rev;
                            }
                            .err(e) => { return .err(map_store_to_reactive_err(e)); }
                        };
                        self.calcs.get(calc.handle) match {
                            .ok(c) => {
                                c.cached^ match {
                                    Option.Some(v^)^ => { return clone_sig_val(v); }
                                    Option.None()^ => {}
                                };
                            }
                            .err(e) => { return .err(map_store_to_reactive_err(e)); }
                        };
                    }
                }
            }
            CalcState.Dirty => {}
        };

        // Recompute against single candidate version.
        let eval_fn = self.calcs.get_mut(calc.handle) match {
            .ok(c) => {
                c.state = CalcState.Evaluating;
                c.eval_fn
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        self.eval_depth += 1;
        self.candidate_stack.push(CandidateFrame { owner: calc, deps: Vec.new() });

        let res = eval_fn(self, calc);

        let popped_frame = self.candidate_stack.pop() match {
            Option.Some(f) => f,
            Option.None() => CandidateFrame { owner: calc, deps: Vec.new() },
        };
        self.eval_depth -= 1;

        res match {
            .err(err) => {
                self.calcs.get_mut(calc.handle) match {
                    .ok(c) => { c.state = CalcState.Dirty; }
                    .err(_) => {}
                };
                return .err(err);
            }
            .ok(new_val) => {
                let ret_val = clone_sig_val(new_val^);
                var old_deps: Vec<DepRecord> = Vec.new();
                var new_deps: Vec<DepRecord> = Vec.new();
                var ci: i64 = 0;
                while ci < popped_frame.deps.len() {
                    new_deps.push(popped_frame.deps.at(ci).*);
                    ci += 1;
                }
                var value_changed = true;
                self.calcs.get(calc.handle) match {
                    .ok(c) => {
                        c.cached^ match {
                            Option.Some(prev^)^ => {
                                if sig_val_eq(prev, new_val^) {
                                    value_changed = false;
                                }
                            }
                            Option.None()^ => {}
                        };
                    }
                    .err(e) => { return .err(map_store_to_reactive_err(e)); }
                };
                let next_vrev = if value_changed {
                    self.calc_change_seq += 1u64;
                    self.calc_change_seq
                } else {
                    0u64
                };

                self.calcs.get_mut(calc.handle) match {
                    .ok(c) => {
                        c.eval_count += 1u64;
                        if value_changed {
                            c.cached = Option.Some(new_val);
                            c.value_rev = next_vrev;
                        }
                        c.checked_rev = self.model_rev;
                        c.state = CalcState.Clean;
                        old_deps = replace(c.deps, new_deps);
                        c.is_cold = false;
                    }
                    .err(e) => { return .err(map_store_to_reactive_err(e)); }
                };

                // Detach old edges and attach new candidate edges atomically.
                var oi: i64 = 0;
                while oi < old_deps.len() {
                    self.detach_calc_from_dep(calc, old_deps.at(oi).target);
                    oi += 1;
                }
                var ni: i64 = 0;
                while ni < popped_frame.deps.len() {
                    self.attach_calc_to_dep(calc, popped_frame.deps.at(ni).target);
                    ni += 1;
                }
                return ret_val;
            }
        };
    }

    pub fn eval_calc_i64(self~, calc: CalcHandle) -> i64!ReactiveError {
        let v = self.eval_calc(calc)!;
        v match {
            SigVal.I64(n) => { return n; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    pub fn eval_calc_bool(self~, calc: CalcHandle) -> bool!ReactiveError {
        let v = self.eval_calc(calc)!;
        v match {
            SigVal.Bool(b) => { return b; }
            _ => { return .err(ReactiveError.TypeMismatch); }
        };
    }

    // ---- ASig<T>: Resource view with latest-wins request gating & explicit cancellation ----

    pub fn create_asig_pending(self~) -> ASigHandle!ReactiveError {
        self.guard_write()!;
        let node = ASigNode {
            state: ASigState.Pending(0u64),
            rev: self.model_rev,
            next_req_seq: 1u64,
            live_ticket: Option.None(),
            readers: Vec.new(),
        };
        self.asigs.alloc(node) match {
            .ok(h) => { return ASigHandle.from_slot(h); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn create_asig_ready(self~, initial: SigVal) -> ASigHandle!ReactiveError {
        self.guard_write()!;
        let node = ASigNode {
            state: ASigState.Ready(initial),
            rev: self.model_rev,
            next_req_seq: 1u64,
            live_ticket: Option.None(),
            readers: Vec.new(),
        };
        self.asigs.alloc(node) match {
            .ok(h) => { return ASigHandle.from_slot(h); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    pub fn asig_state(self^, asig: ASigHandle) -> ASigState!ReactiveError {
        self.asigs.get(asig.handle) match {
            .ok(a) => { return clone_asig_state(a.state^); }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
    }

    fn asig_extract_stale(st: ASigState^) -> Option<SigVal> {
        st match {
            ASigState.Ready(v^)^ => { return Option.Some(clone_sig_val(v)); }
            ASigState.Refreshing(v^, _)^ => { return Option.Some(clone_sig_val(v)); }
            ASigState.Failed(opt^, _)^ => {
                opt match {
                    Option.Some(v^)^ => { return Option.Some(clone_sig_val(v)); }
                    Option.None()^ => { return Option.None(); }
                };
            }
            ASigState.Pending(_)^ => { return Option.None(); }
        };
    }

    pub fn asig_begin_request(
        self~,
        asig: ASigHandle,
        root: zui_abi.RootId,
        owner_gen: u64,
    ) -> zui_abi.AsyncReqTicket!ReactiveError {
        self.guard_write()!;
        var readers_copy: Vec<CalcHandle> = Vec.new();
        var ticket = zui_abi.AsyncReqTicket.invalid();

        self.asigs.get_mut(asig.handle) match {
            .ok(a) => {
                let seq = a.next_req_seq;
                a.next_req_seq += 1u64;
                ticket = zui_abi.AsyncReqTicket.new(root, owner_gen, asig.handle.slot, asig.handle.gen, seq);
                a.live_ticket = Option.Some(ticket);
                let stale = ReactiveGraph.asig_extract_stale(a.state^);
                stale match {
                    Option.Some(sv) => { a.state = ASigState.Refreshing(sv, seq); }
                    Option.None() => { a.state = ASigState.Pending(seq); }
                };
                self.model_rev += 1u64;
                a.rev = self.model_rev;
                var i: i64 = 0;
                while i < a.readers.len() {
                    readers_copy.push(a.readers.at(i).*);
                    i += 1;
                }
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        self.push_dirty_from_readers(readers_copy^);
        return ticket;
    }

    // Latest-wins resolution: stale or cancelled tickets are silently discarded (returns false).
    pub fn asig_resolve(
        self~,
        asig: ASigHandle,
        ticket: zui_abi.AsyncReqTicket,
        value: SigVal,
    ) -> bool!ReactiveError {
        self.guard_write()!;
        var readers_copy: Vec<CalcHandle> = Vec.new();
        var accepted = false;

        self.asigs.get_mut(asig.handle) match {
            .ok(a) => {
                a.live_ticket match {
                    Option.Some(cur) => {
                        if cur.eq(ticket) {
                            a.state = ASigState.Ready(value);
                            a.live_ticket = Option.None();
                            self.model_rev += 1u64;
                            a.rev = self.model_rev;
                            accepted = true;
                            var i: i64 = 0;
                            while i < a.readers.len() {
                                readers_copy.push(a.readers.at(i).*);
                                i += 1;
                            }
                        }
                    }
                    Option.None() => {}
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        if accepted {
            self.push_dirty_from_readers(readers_copy^);
        }
        return accepted;
    }

    // Latest-wins failure: preserves stale value if present; discards stale/cancelled tickets.
    pub fn asig_fail(
        self~,
        asig: ASigHandle,
        ticket: zui_abi.AsyncReqTicket,
        err_code: i32,
    ) -> bool!ReactiveError {
        self.guard_write()!;
        var readers_copy: Vec<CalcHandle> = Vec.new();
        var accepted = false;

        self.asigs.get_mut(asig.handle) match {
            .ok(a) => {
                a.live_ticket match {
                    Option.Some(cur) => {
                        if cur.eq(ticket) {
                            let stale = ReactiveGraph.asig_extract_stale(a.state^);
                            a.state = ASigState.Failed(stale, err_code);
                            a.live_ticket = Option.None();
                            self.model_rev += 1u64;
                            a.rev = self.model_rev;
                            accepted = true;
                            var i: i64 = 0;
                            while i < a.readers.len() {
                                readers_copy.push(a.readers.at(i).*);
                                i += 1;
                            }
                        }
                    }
                    Option.None() => {}
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        if accepted {
            self.push_dirty_from_readers(readers_copy^);
        }
        return accepted;
    }

    // Explicit cancellation immediately revokes the live receipt so late responses are discarded.
    pub fn asig_cancel(self~, asig: ASigHandle) -> bool!ReactiveError {
        self.guard_write()!;
        var readers_copy: Vec<CalcHandle> = Vec.new();
        var cancelled = false;

        self.asigs.get_mut(asig.handle) match {
            .ok(a) => {
                a.live_ticket match {
                    Option.Some(_) => {
                        a.live_ticket = Option.None();
                        a.next_req_seq += 1u64;
                        let stale = ReactiveGraph.asig_extract_stale(a.state^);
                        stale match {
                            Option.Some(sv) => { a.state = ASigState.Ready(sv); }
                            Option.None() => { a.state = ASigState.Pending(0u64); }
                        };
                        self.model_rev += 1u64;
                        a.rev = self.model_rev;
                        cancelled = true;
                        var i: i64 = 0;
                        while i < a.readers.len() {
                            readers_copy.push(a.readers.at(i).*);
                            i += 1;
                        }
                    }
                    Option.None() => {}
                };
            }
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };

        if cancelled {
            self.push_dirty_from_readers(readers_copy^);
        }
        return cancelled;
    }

    pub fn revoke_asig(self~, asig: ASigHandle) -> ()!ReactiveError {
        self.guard_write()!;
        let removed = self.asigs.remove(asig.handle) match {
            .ok(a) => a,
            .err(e) => { return .err(map_store_to_reactive_err(e)); }
        };
        self.model_rev += 1u64;
        self.push_dirty_from_readers(removed.readers^);
        return ();
    }
}

// ---- KeySel: Business-key ItemKey-indexed selection observer (v0.6.2 §2.2) ----

struct KeySelBucket {
    key: zui_abi.ItemKey,
    observers: Vec<u64>,
    notify_count: u64,
}

pub struct KeySel {
    selected: Vec<zui_abi.ItemKey>,
    buckets: Vec<KeySelBucket>,
}

impl KeySel {
    pub fn new() -> KeySel {
        return KeySel {
            selected: Vec.new(),
            buckets: Vec.new(),
        };
    }

    fn find_bucket(self^, key: zui_abi.ItemKey) -> i64 {
        var i: i64 = 0;
        let n = self.buckets.len();
        while i < n {
            if self.buckets.at(i).key.eq(key) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn is_selected(self^, key: zui_abi.ItemKey) -> bool {
        var i: i64 = 0;
        let n = self.selected.len();
        while i < n {
            if self.selected.at(i).*.eq(key) { return true; }
            i += 1;
        }
        return false;
    }

    pub fn selected_count(self^) -> i64 {
        return self.selected.len();
    }

    pub fn bucket_count(self^) -> i64 {
        return self.buckets.len();
    }

    pub fn observer_count(self^, key: zui_abi.ItemKey) -> i64 {
        let idx = self.find_bucket(key);
        if idx < 0 { return 0; }
        return self.buckets.at(idx).observers.len();
    }

    pub fn bucket_notify_count(self^, key: zui_abi.ItemKey) -> u64 {
        let idx = self.find_bucket(key);
        if idx < 0 { return 0u64; }
        return self.buckets.at(idx).notify_count;
    }

    pub fn subscribe(self~, key: zui_abi.ItemKey, observer_id: u64) -> bool {
        let idx = self.find_bucket(key);
        if idx >= 0 {
            let bucket = self.buckets.at_mut(idx);
            var i: i64 = 0;
            while i < bucket.observers.len() {
                if bucket.observers.at(i).* == observer_id {
                    return self.is_selected(key);
                }
                i += 1;
            }
            bucket.observers.push(observer_id);
        } else {
            var obs: Vec<u64> = Vec.new();
            obs.push(observer_id);
            self.buckets.push(KeySelBucket {
                key: key,
                observers: obs,
                notify_count: 0u64,
            });
        }
        return self.is_selected(key);
    }

    // Deletes empty bucket immediately when last reader leaves!
    pub fn unsubscribe(self~, key: zui_abi.ItemKey, observer_id: u64) -> bool {
        let idx = self.find_bucket(key);
        if idx < 0 { return false; }

        var found = false;
        var empty_now = false;
        {
            let bucket = self.buckets.at_mut(idx);
            var kept: Vec<u64> = Vec.new();
            var i: i64 = 0;
            while i < bucket.observers.len() {
                let cur = bucket.observers.at(i).*;
                if cur == observer_id {
                    found = true;
                } else {
                    kept.push(cur);
                }
                i += 1;
            }
            bucket.observers = kept;
            empty_now = bucket.observers.len() == 0;
        };

        if empty_now {
            // Remove bucket at idx (preserving all other buckets).
            var suffix: Vec<KeySelBucket> = Vec.new();
            while self.buckets.len() > idx + 1 {
                self.buckets.pop() match {
                    Option.Some(b) => { suffix.push(b); }
                    Option.None() => { break; }
                };
            }
            let _ = self.buckets.pop();
            while suffix.len() > 0 {
                suffix.pop() match {
                    Option.Some(b) => { self.buckets.push(b); }
                    Option.None() => { break; }
                };
            }
        }
        return found;
    }

    fn wake_bucket(self~, key: zui_abi.ItemKey, woken: Vec<u64>~) {
        let idx = self.find_bucket(key);
        if idx < 0 { return; }
        let bucket = self.buckets.at_mut(idx);
        bucket.notify_count += 1u64;
        var i: i64 = 0;
        while i < bucket.observers.len() {
            let obs = bucket.observers.at(i).*;
            var dup = false;
            var j: i64 = 0;
            while j < woken.len() {
                if woken.at(j).* == obs { dup = true; break; }
                j += 1;
            }
            if !dup { woken.push(obs); }
            i += 1;
        }
    }

    // Selection A -> B wakes ONLY mounted observers in A's bucket and B's bucket.
    pub fn select_single(self~, new_key: zui_abi.ItemKey) -> Vec<u64> {
        var woken: Vec<u64> = Vec.new();
        if self.selected.len() == 1 && self.selected.at(0).*.eq(new_key) {
            return woken;
        }
        let prev = replace(self.selected, Vec.new());
        self.selected.push(new_key);

        var i: i64 = 0;
        while i < prev.len() {
            let pk = prev.at(i).*;
            if !pk.eq(new_key) {
                self.wake_bucket(pk, woken~);
            }
            i += 1;
        }
        var was_selected = false;
        var j: i64 = 0;
        while j < prev.len() {
            if prev.at(j).*.eq(new_key) { was_selected = true; break; }
            j += 1;
        }
        if !was_selected {
            self.wake_bucket(new_key, woken~);
        }
        return woken;
    }

    pub fn clear_selection(self~) -> Vec<u64> {
        var woken: Vec<u64> = Vec.new();
        let prev = replace(self.selected, Vec.new());
        var i: i64 = 0;
        while i < prev.len() {
            self.wake_bucket(prev.at(i).*, woken~);
            i += 1;
        }
        return woken;
    }

    pub fn toggle(self~, key: zui_abi.ItemKey) -> Vec<u64> {
        var woken: Vec<u64> = Vec.new();
        var kept: Vec<zui_abi.ItemKey> = Vec.new();
        var existed = false;
        var i: i64 = 0;
        while i < self.selected.len() {
            let cur = self.selected.at(i).*;
            if cur.eq(key) {
                existed = true;
            } else {
                kept.push(cur);
            }
            i += 1;
        }
        if !existed {
            kept.push(key);
        }
        self.selected = kept;
        self.wake_bucket(key, woken~);
        return woken;
    }
}

// ============================================================================
// SECTION 4: Tentative Draft (`tent`) & Cmd Undo/Redo History (v0.6.2 §2.3)
// ============================================================================

pub enum TxError {
    Conflict,
    Revoked,
    DraftInactive,
    TypeMismatch,
    WriteDuringDerive,
    EmptyUndo,
    EmptyRedo,
    ReactiveErr,
}

struct DraftRead {
    sig: SigHandle,
    observed_rev: u64,
}

struct DraftWrite {
    sig: SigHandle,
    value: SigVal,
}

// Explicit tentative draft (`tent`) carrying base revision + read-set revision checks.
// Confirm revalidates & commits atomically, or rejects whole draft while PRESERVING
// the editable draft on conflict! Cancel discards overlay cleanly.
pub struct Draft {
    draft_id: u64,
    base_model_rev: zui_abi.ModelRev,
    read_set: Vec<DraftRead>,
    overlay: Vec<DraftWrite>,
    active: bool,
    conflict_count: u64,
}

impl Draft {
    pub fn begin(graph: ReactiveGraph^, draft_id: u64) -> Draft {
        return Draft {
            draft_id: draft_id,
            base_model_rev: graph.model_rev(),
            read_set: Vec.new(),
            overlay: Vec.new(),
            active: true,
            conflict_count: 0u64,
        };
    }

    pub fn draft_id(self^) -> u64 { return self.draft_id; }
    pub fn base_model_rev(self^) -> zui_abi.ModelRev { return self.base_model_rev; }
    pub fn is_active(self^) -> bool { return self.active; }
    pub fn overlay_len(self^) -> i64 { return self.overlay.len(); }
    pub fn read_set_len(self^) -> i64 { return self.read_set.len(); }
    pub fn conflict_count(self^) -> u64 { return self.conflict_count; }

    fn record_read(self~, sig: SigHandle, observed_rev: u64) {
        var i: i64 = 0;
        while i < self.read_set.len() {
            if self.read_set.at(i).sig.eq(sig) { return; }
            i += 1;
        }
        self.read_set.push(DraftRead { sig: sig, observed_rev: observed_rev });
    }

    fn find_overlay(self^, sig: SigHandle) -> i64 {
        var i: i64 = 0;
        while i < self.overlay.len() {
            if self.overlay.at(i).sig.eq(sig) { return i; }
            i += 1;
        }
        return -1;
    }

    pub fn read_val(self~, graph: ReactiveGraph^, sig: SigHandle) -> SigVal!TxError {
        if !self.active { return .err(TxError.DraftInactive); }
        let idx = self.find_overlay(sig);
        if idx >= 0 {
            return clone_sig_val(self.overlay.at(idx).value^);
        }
        let rev = graph.sig_rev(sig) match {
            .ok(r) => r,
            .err(_) => { return .err(TxError.Revoked); }
        };
        let val = graph.get_sig_val(sig) match {
            .ok(v) => v,
            .err(_) => { return .err(TxError.Revoked); }
        };
        self.record_read(sig, rev);
        return val;
    }

    pub fn read_i64(self~, graph: ReactiveGraph^, sig: SigHandle) -> i64!TxError {
        let v = self.read_val(graph, sig)!;
        v match {
            SigVal.I64(n) => { return n; }
            _ => { return .err(TxError.TypeMismatch); }
        };
    }

    pub fn read_bool(self~, graph: ReactiveGraph^, sig: SigHandle) -> bool!TxError {
        let v = self.read_val(graph, sig)!;
        v match {
            SigVal.Bool(b) => { return b; }
            _ => { return .err(TxError.TypeMismatch); }
        };
    }

    pub fn read_str(self~, graph: ReactiveGraph^, sig: SigHandle) -> string.String!TxError {
        let v = self.read_val(graph, sig)!;
        v match {
            SigVal.Str(s) => { return s; }
            _ => { return .err(TxError.TypeMismatch); }
        };
    }

    pub fn write_val(self~, graph: ReactiveGraph^, sig: SigHandle, value: SigVal) -> ()!TxError {
        if !self.active { return .err(TxError.DraftInactive); }
        // Record base revision of target signal so concurrent external edits are caught on confirm.
        let rev = graph.sig_rev(sig) match {
            .ok(r) => r,
            .err(_) => { return .err(TxError.Revoked); }
        };
        self.record_read(sig, rev);

        let idx = self.find_overlay(sig);
        if idx >= 0 {
            self.overlay.at_mut(idx).value = value;
        } else {
            self.overlay.push(DraftWrite { sig: sig, value: value });
        }
        return ();
    }

    pub fn write_i64(self~, graph: ReactiveGraph^, sig: SigHandle, val: i64) -> ()!TxError {
        return self.write_val(graph, sig, SigVal.I64(val));
    }

    pub fn write_bool(self~, graph: ReactiveGraph^, sig: SigHandle, val: bool) -> ()!TxError {
        return self.write_val(graph, sig, SigVal.Bool(val));
    }

    pub fn write_f64(self~, graph: ReactiveGraph^, sig: SigHandle, val: f64) -> ()!TxError {
        return self.write_val(graph, sig, SigVal.F64(val));
    }

    pub fn write_str(self~, graph: ReactiveGraph^, sig: SigHandle, val: string.String) -> ()!TxError {
        return self.write_val(graph, sig, SigVal.Str(val));
    }

    // Revalidates read-set against committed graph. On conflict or revoke, rejects the whole
    // draft WITHOUT touching graph and PRESERVES the editable draft overlay intact!
    pub fn confirm(self~, graph: ReactiveGraph~) -> zui_abi.ModelRev!TxError {
        if !self.active { return .err(TxError.DraftInactive); }
        if graph.is_deriving() { return .err(TxError.WriteDuringDerive); }

        var ri: i64 = 0;
        while ri < self.read_set.len() {
            let entry = self.read_set.at(ri).*;
            graph.sig_rev(entry.sig) match {
                .ok(cur_rev) => {
                    if cur_rev != entry.observed_rev {
                        self.conflict_count += 1u64;
                        return .err(TxError.Conflict);
                    }
                }
                .err(_) => {
                    return .err(TxError.Revoked);
                }
            };
            ri += 1;
        }

        // Apply overlay atomically inside a single transaction.
        let owner = 9000000000u64 +% self.draft_id;
        graph.begin_tx(owner) match {
            .ok(_) => {}
            .err(_) => { return .err(TxError.ReactiveErr); }
        };
        var wi: i64 = 0;
        while wi < self.overlay.len() {
            let item = self.overlay.at(wi);
            graph.set_sig_val(item.sig, clone_sig_val(item.value^)) match {
                .ok(_) => {}
                .err(_) => {
                    let _ = graph.rollback_tx_all(owner);
                    return .err(TxError.Revoked);
                }
            };
            wi += 1;
        }
        let rev = graph.commit_tx(owner) match {
            .ok(r) => r,
            .err(_) => {
                let _ = graph.rollback_tx_all(owner);
                return .err(TxError.ReactiveErr);
            }
        };

        self.overlay.truncate(0);
        self.read_set.truncate(0);
        self.active = false;
        return rev;
    }

    // Refreshes base revisions to current committed values while preserving user's overlay edits.
    pub fn rebase(self~, graph: ReactiveGraph^) -> ()!TxError {
        if !self.active { return .err(TxError.DraftInactive); }
        var i: i64 = 0;
        while i < self.read_set.len() {
            let sh = self.read_set.at(i).sig;
            let cur_rev = graph.sig_rev(sh) match {
                .ok(r) => r,
                .err(_) => { return .err(TxError.Revoked); }
            };
            self.read_set.at_mut(i).observed_rev = cur_rev;
            i += 1;
        }
        self.base_model_rev = graph.model_rev();
        return ();
    }

    pub fn cancel(self~) {
        self.overlay.truncate(0);
        self.read_set.truncate(0);
        self.active = false;
    }
}

// ---- Cmd Undo/Redo History (v0.6.2 §2.3) ----

pub struct CmdDelta {
    pub sig: SigHandle,
    pub before: SigVal,
    pub after: SigVal,
}

pub struct CmdEntry {
    pub cmd_id: u64,
    pub merge_key: u64,
    pub timestamp_ns: u64,
    pub deltas: Vec<CmdDelta>,
    pub committed_rev: zui_abi.ModelRev,
}

pub struct CmdHistory {
    undo_stack: Vec<CmdEntry>,
    redo_stack: Vec<CmdEntry>,
    coalesce_window_ns: u64,
    max_entries: i64,
    next_cmd_id: u64,
    group_active: bool,
    group_merge_key: u64,
}

impl CmdHistory {
    pub fn new(coalesce_window_ns: u64, max_entries: i64) -> CmdHistory {
        let cap = if max_entries <= 0 { 256 } else { max_entries };
        return CmdHistory {
            undo_stack: Vec.new(),
            redo_stack: Vec.new(),
            coalesce_window_ns: coalesce_window_ns,
            max_entries: cap,
            next_cmd_id: 1u64,
            group_active: false,
            group_merge_key: 0u64,
        };
    }

    pub fn can_undo(self^) -> bool { return self.undo_stack.len() > 0; }
    pub fn can_redo(self^) -> bool { return self.redo_stack.len() > 0; }
    pub fn undo_len(self^) -> i64 { return self.undo_stack.len(); }
    pub fn redo_len(self^) -> i64 { return self.redo_stack.len(); }

    pub fn begin_coalesce_group(self~, merge_key: u64) {
        self.group_active = true;
        self.group_merge_key = if merge_key == 0u64 { 1u64 } else { merge_key };
    }

    pub fn end_coalesce_group(self~) {
        self.group_active = false;
        self.group_merge_key = 0u64;
    }

    fn trim_undo_cap(self~) {
        if self.undo_stack.len() <= self.max_entries { return; }
        let drop_count = self.undo_stack.len() - self.max_entries;
        var kept: Vec<CmdEntry> = Vec.new();
        var old = replace(self.undo_stack, Vec.new());
        var reversed: Vec<CmdEntry> = Vec.new();
        while old.len() > drop_count {
            old.pop() match {
                Option.Some(e) => { reversed.push(e); }
                Option.None() => { break; }
            };
        }
        while reversed.len() > 0 {
            reversed.pop() match {
                Option.Some(e) => { kept.push(e); }
                Option.None() => { break; }
            };
        }
        self.undo_stack = kept;
    }

    // Executes an explicit forward/inverse delta list atomically, clearing redo_stack
    // and coalescing with top undo entry when merge_key & interval/group match.
    pub fn execute_deltas(
        self~,
        graph: ReactiveGraph~,
        deltas: Vec<CmdDelta>,
        merge_key: u64,
        timestamp_ns: u64,
    ) -> zui_abi.ModelRev!TxError {
        if graph.is_deriving() { return .err(TxError.WriteDuringDerive); }
        let owner = 8000000000u64 +% self.next_cmd_id;
        graph.begin_tx(owner) match {
            .ok(_) => {}
            .err(_) => { return .err(TxError.ReactiveErr); }
        };
        var i: i64 = 0;
        while i < deltas.len() {
            let d = deltas.at(i);
            graph.set_sig_val(d.sig, clone_sig_val(d.after^)) match {
                .ok(_) => {}
                .err(_) => {
                    let _ = graph.rollback_tx_all(owner);
                    return .err(TxError.Revoked);
                }
            };
            i += 1;
        }
        let committed_rev = graph.commit_tx(owner) match {
            .ok(r) => r,
            .err(_) => {
                let _ = graph.rollback_tx_all(owner);
                return .err(TxError.ReactiveErr);
            }
        };

        self.redo_stack.truncate(0);
        let eff_key = if self.group_active { self.group_merge_key } else { merge_key };

        var can_merge = false;
        if eff_key != 0u64 && self.undo_stack.len() > 0 {
            let top = self.undo_stack.at(self.undo_stack.len() - 1);
            if top.merge_key == eff_key {
                if self.group_active {
                    can_merge = true;
                } else if timestamp_ns >= top.timestamp_ns
                    && (timestamp_ns - top.timestamp_ns) <= self.coalesce_window_ns
                {
                    can_merge = true;
                }
            }
        }

        if can_merge {
            self.undo_stack.pop() match {
                Option.Some(top_entry) => {
                    var top = top_entry;
                    var di: i64 = 0;
                    while di < deltas.len() {
                        let nd = deltas.at(di);
                        var merged = false;
                        var ti: i64 = 0;
                        while ti < top.deltas.len() {
                            if top.deltas.at(ti).sig.eq(nd.sig) {
                                // Preserve original `before`, update `after` to newest value!
                                top.deltas.at_mut(ti).after = clone_sig_val(nd.after^);
                                merged = true;
                                break;
                            }
                            ti += 1;
                        }
                        if !merged {
                            top.deltas.push(CmdDelta {
                                sig: nd.sig,
                                before: clone_sig_val(nd.before^),
                                after: clone_sig_val(nd.after^),
                            });
                        }
                        di += 1;
                    }
                    top.timestamp_ns = timestamp_ns;
                    top.committed_rev = committed_rev;
                    self.undo_stack.push(top);
                }
                Option.None() => {}
            };
        } else {
            let cid = self.next_cmd_id;
            self.next_cmd_id += 1u64;
            self.undo_stack.push(CmdEntry {
                cmd_id: cid,
                merge_key: eff_key,
                timestamp_ns: timestamp_ns,
                deltas: deltas,
                committed_rev: committed_rev,
            });
            self.trim_undo_cap();
        }
        return committed_rev;
    }

    pub fn execute_set_i64(
        self~,
        graph: ReactiveGraph~,
        sig: SigHandle,
        new_val: i64,
        merge_key: u64,
        timestamp_ns: u64,
    ) -> zui_abi.ModelRev!TxError {
        let before = graph.get_sig_val(sig) match {
            .ok(v) => v,
            .err(_) => { return .err(TxError.Revoked); }
        };
        var deltas: Vec<CmdDelta> = Vec.new();
        deltas.push(CmdDelta {
            sig: sig,
            before: before,
            after: SigVal.I64(new_val),
        });
        return self.execute_deltas(graph, deltas, merge_key, timestamp_ns);
    }

    pub fn execute_set_str(
        self~,
        graph: ReactiveGraph~,
        sig: SigHandle,
        new_val: string.String,
        merge_key: u64,
        timestamp_ns: u64,
    ) -> zui_abi.ModelRev!TxError {
        let before = graph.get_sig_val(sig) match {
            .ok(v) => v,
            .err(_) => { return .err(TxError.Revoked); }
        };
        var deltas: Vec<CmdDelta> = Vec.new();
        deltas.push(CmdDelta {
            sig: sig,
            before: before,
            after: SigVal.Str(new_val),
        });
        return self.execute_deltas(graph, deltas, merge_key, timestamp_ns);
    }

    // Undo applies inverse deltas and ALWAYS creates a NEW monotonically increasing ModelRev!
    pub fn undo(self~, graph: ReactiveGraph~) -> zui_abi.ModelRev!TxError {
        if graph.is_deriving() { return .err(TxError.WriteDuringDerive); }
        let entry = self.undo_stack.pop() match {
            Option.Some(e) => e,
            Option.None() => { return .err(TxError.EmptyUndo); }
        };
        let owner = 8100000000u64 +% entry.cmd_id;
        graph.begin_tx(owner) match {
            .ok(_) => {}
            .err(_) => {
                self.undo_stack.push(entry);
                return .err(TxError.ReactiveErr);
            }
        };
        var i: i64 = entry.deltas.len();
        while i > 0 {
            i -= 1;
            let d = entry.deltas.at(i);
            graph.set_sig_val(d.sig, clone_sig_val(d.before^)) match {
                .ok(_) => {}
                .err(_) => {
                    let _ = graph.rollback_tx_all(owner);
                    self.undo_stack.push(entry);
                    return .err(TxError.Revoked);
                }
            };
        }
        let rev = graph.commit_tx(owner) match {
            .ok(r) => r,
            .err(_) => {
                let _ = graph.rollback_tx_all(owner);
                self.undo_stack.push(entry);
                return .err(TxError.ReactiveErr);
            }
        };
        self.redo_stack.push(entry);
        return rev;
    }

    // Redo applies forward deltas and ALWAYS creates a NEW monotonically increasing ModelRev!
    pub fn redo(self~, graph: ReactiveGraph~) -> zui_abi.ModelRev!TxError {
        if graph.is_deriving() { return .err(TxError.WriteDuringDerive); }
        let entry = self.redo_stack.pop() match {
            Option.Some(e) => e,
            Option.None() => { return .err(TxError.EmptyRedo); }
        };
        let owner = 8200000000u64 +% entry.cmd_id;
        graph.begin_tx(owner) match {
            .ok(_) => {}
            .err(_) => {
                self.redo_stack.push(entry);
                return .err(TxError.ReactiveErr);
            }
        };
        var i: i64 = 0;
        while i < entry.deltas.len() {
            let d = entry.deltas.at(i);
            graph.set_sig_val(d.sig, clone_sig_val(d.after^)) match {
                .ok(_) => {}
                .err(_) => {
                    let _ = graph.rollback_tx_all(owner);
                    self.redo_stack.push(entry);
                    return .err(TxError.Revoked);
                }
            };
            i += 1;
        }
        let rev = graph.commit_tx(owner) match {
            .ok(r) => r,
            .err(_) => {
                let _ = graph.rollback_tx_all(owner);
                self.redo_stack.push(entry);
                return .err(TxError.ReactiveErr);
            }
        };
        self.undo_stack.push(entry);
        return rev;
    }
}

// ============================================================================
// SECTION 5: Separate Commit Points & Staged Projection (v0.6.2 §2.4)
// ============================================================================

pub enum ProjectionError {
    AlreadyStaging,
    NoStagedCandidate,
    CandidateFailed,
    OutOfOrderReceipt,
    UnknownOpSeq,
    IndexOutOfRange,
}

pub enum RetryReason {
    None,
    ModelConflict,
    EvalError,
    RevokedBinding,
    BudgetExceeded,
    Custom(i32),
}

pub struct ProjectedNode {
    pub binding: zui_abi.BindingId,
    pub widget_kind: u32,
    pub val_i64: i64,
    pub val_bool: bool,
    pub val_rev: u64,
}

pub struct PublishedProjection {
    pub rev: zui_abi.ProjectionRev,
    pub nodes: Vec<ProjectedNode>,
}

struct StagedProjection {
    candidate_rev: zui_abi.ProjectionRev,
    nodes: Vec<ProjectedNode>,
    failed: bool,
    retry_reason: RetryReason,
}

// Separates ModelRev, ProjectionRev, and OutputSeq.
// Two-phase staged projection preparation & atomic publish:
//   - Failed candidate NEVER mutates visible `published` tree and NEVER rolls back `ModelRev`.
//   - Keeps previous published `ProjectionRev` + records `RetryReason`.
pub struct ProjectionCoordinator {
    published: PublishedProjection,
    staged: Option<StagedProjection>,
    last_retry_reason: RetryReason,
    failed_attempts: u64,
    output_seq: zui_abi.OutputSeq,
}

impl ProjectionCoordinator {
    pub fn new() -> ProjectionCoordinator {
        return ProjectionCoordinator {
            published: PublishedProjection {
                rev: zui_abi.ProjectionRev.zero(),
                nodes: Vec.new(),
            },
            staged: Option.None(),
            last_retry_reason: RetryReason.None,
            failed_attempts: 0u64,
            output_seq: zui_abi.OutputSeq { seq: 0u64 },
        };
    }

    pub fn published_rev(self^) -> zui_abi.ProjectionRev {
        return self.published.rev;
    }

    pub fn published_node_count(self^) -> i64 {
        return self.published.nodes.len();
    }

    pub fn published_node_at(self^, index: i64) -> ProjectedNode!ProjectionError {
        if index < 0 || index >= self.published.nodes.len() {
            return .err(ProjectionError.IndexOutOfRange);
        }
        return self.published.nodes.at(index).*;
    }

    pub fn output_seq(self^) -> zui_abi.OutputSeq {
        return self.output_seq;
    }

    pub fn failed_attempts(self^) -> u64 {
        return self.failed_attempts;
    }

    pub fn last_retry_reason(self^) -> RetryReason {
        return self.last_retry_reason;
    }

    pub fn is_staging(self^) -> bool {
        self.staged^ match {
            Option.Some(_)^ => { return true; }
            Option.None()^ => { return false; }
        };
    }

    pub fn begin_stage(self~, model_rev: zui_abi.ModelRev, local_rev: u64) -> ()!ProjectionError {
        if self.is_staging() {
            return .err(ProjectionError.AlreadyStaging);
        }
        let next_rev = zui_abi.ProjectionRev {
            rev: self.published.rev.rev + 1u64,
            model_rev: model_rev.rev,
            local_rev: local_rev,
        };
        self.staged = Option.Some(StagedProjection {
            candidate_rev: next_rev,
            nodes: Vec.new(),
            failed: false,
            retry_reason: RetryReason.None,
        });
        return ();
    }

    pub fn stage_node(self~, node: ProjectedNode) -> ()!ProjectionError {
        self.staged~ match {
            Option.Some(st~)~ => {
                if st.failed { return .err(ProjectionError.CandidateFailed); }
                st.nodes.push(node);
                return ();
            }
            Option.None()~ => { return .err(ProjectionError.NoStagedCandidate); }
        };
    }

    // Discards the candidate projection, preserving previous published ProjectionRev & visible tree.
    pub fn fail_stage(self~, reason: RetryReason) {
        self.staged = Option.None();
        self.last_retry_reason = reason;
        self.failed_attempts += 1u64;
    }

    // Atomically publishes the staged projection as the new visible ProjectionRev.
    pub fn publish_stage(self~) -> zui_abi.ProjectionRev!ProjectionError {
        let taken = replace(self.staged, Option.None());
        taken match {
            Option.None() => { return .err(ProjectionError.NoStagedCandidate); }
            Option.Some(st) => {
                if st.failed {
                    self.last_retry_reason = st.retry_reason;
                    self.failed_attempts += 1u64;
                    return .err(ProjectionError.CandidateFailed);
                }
                let new_rev = st.candidate_rev;
                self.published = PublishedProjection {
                    rev: new_rev,
                    nodes: st.nodes,
                };
                self.last_retry_reason = RetryReason.None;
                return new_rev;
            }
        };
    }

    pub fn record_output(self~) -> zui_abi.OutputSeq {
        self.output_seq.seq += 1u64;
        return self.output_seq;
    }
}

// Optimistic 2-state toggle/set tracking per BindingId with op_seq, ordered receipt confirmation,
// and discard of dependent unsent/subsequent ops on reject or rebind.

pub enum OptimisticVal {
    Bool(bool),
    I64(i64),
}

pub struct OptimisticOp {
    pub op_seq: u64,
    pub binding: zui_abi.BindingId,
    pub desired: OptimisticVal,
    pub sent: bool,
}

pub struct OptimisticTracker {
    next_op_seq: u64,
    ops: Vec<OptimisticOp>,
}

impl OptimisticTracker {
    pub fn new() -> OptimisticTracker {
        return OptimisticTracker {
            next_op_seq: 1u64,
            ops: Vec.new(),
        };
    }

    pub fn total_pending(self^) -> i64 {
        return self.ops.len();
    }

    pub fn pending_count_for(self^, binding: zui_abi.BindingId) -> i64 {
        var count: i64 = 0;
        var i: i64 = 0;
        while i < self.ops.len() {
            if self.ops.at(i).binding.eq(binding) {
                count += 1;
            }
            i += 1;
        }
        return count;
    }

    pub fn effective_bool(self^, binding: zui_abi.BindingId, committed: bool) -> bool {
        var eff = committed;
        var i: i64 = 0;
        while i < self.ops.len() {
            let op = self.ops.at(i);
            if op.binding.eq(binding) {
                op.desired match {
                    OptimisticVal.Bool(b) => { eff = b; }
                    _ => {}
                };
            }
            i += 1;
        }
        return eff;
    }

    pub fn effective_i64(self^, binding: zui_abi.BindingId, committed: i64) -> i64 {
        var eff = committed;
        var i: i64 = 0;
        while i < self.ops.len() {
            let op = self.ops.at(i);
            if op.binding.eq(binding) {
                op.desired match {
                    OptimisticVal.I64(n) => { eff = n; }
                    _ => {}
                };
            }
            i += 1;
        }
        return eff;
    }

    pub fn enqueue_toggle(self~, binding: zui_abi.BindingId, committed_bool: bool) -> u64 {
        let cur = self.effective_bool(binding, committed_bool);
        let seq = self.next_op_seq;
        self.next_op_seq += 1u64;
        self.ops.push(OptimisticOp {
            op_seq: seq,
            binding: binding,
            desired: OptimisticVal.Bool(!cur),
            sent: false,
        });
        return seq;
    }

    pub fn enqueue_set_bool(self~, binding: zui_abi.BindingId, desired: bool) -> u64 {
        let seq = self.next_op_seq;
        self.next_op_seq += 1u64;
        self.ops.push(OptimisticOp {
            op_seq: seq,
            binding: binding,
            desired: OptimisticVal.Bool(desired),
            sent: false,
        });
        return seq;
    }

    pub fn enqueue_set_i64(self~, binding: zui_abi.BindingId, desired: i64) -> u64 {
        let seq = self.next_op_seq;
        self.next_op_seq += 1u64;
        self.ops.push(OptimisticOp {
            op_seq: seq,
            binding: binding,
            desired: OptimisticVal.I64(desired),
            sent: false,
        });
        return seq;
    }

    pub fn mark_sent(self~, op_seq: u64) -> bool {
        var i: i64 = 0;
        while i < self.ops.len() {
            if self.ops.at(i).op_seq == op_seq {
                self.ops.at_mut(i).sent = true;
                return true;
            }
            i += 1;
        }
        return false;
    }

    // Strict ordered receipt confirmation per BindingId (FIFO).
    pub fn confirm_receipt(self~, binding: zui_abi.BindingId, op_seq: u64) -> ()!ProjectionError {
        var earliest_idx: i64 = -1;
        var i: i64 = 0;
        while i < self.ops.len() {
            if self.ops.at(i).binding.eq(binding) {
                earliest_idx = i;
                break;
            }
            i += 1;
        }
        if earliest_idx < 0 {
            return .err(ProjectionError.UnknownOpSeq);
        }
        if self.ops.at(earliest_idx).op_seq != op_seq {
            return .err(ProjectionError.OutOfOrderReceipt);
        }

        var kept: Vec<OptimisticOp> = Vec.new();
        var j: i64 = 0;
        while j < self.ops.len() {
            if j != earliest_idx {
                kept.push(self.ops.at(j).*);
            }
            j += 1;
        }
        self.ops = kept;
        return ();
    }

    // Rejects `op_seq` and discards all dependent unsent/subsequent ops for the same BindingId.
    pub fn reject_receipt(self~, binding: zui_abi.BindingId, op_seq: u64) -> i64 {
        var kept: Vec<OptimisticOp> = Vec.new();
        var discarded: i64 = 0;
        var found_rejected = false;
        var i: i64 = 0;
        while i < self.ops.len() {
            let op = self.ops.at(i).*;
            if op.binding.eq(binding) {
                if op.op_seq == op_seq {
                    found_rejected = true;
                    discarded += 1;
                } else if found_rejected || !op.sent {
                    // Discard all subsequent or dependent unsent ops for this binding.
                    if op.op_seq >= op_seq {
                        discarded += 1;
                    } else {
                        kept.push(op);
                    }
                } else {
                    kept.push(op);
                }
            } else {
                kept.push(op);
            }
            i += 1;
        }
        self.ops = kept;
        return discarded;
    }

    // Discards ALL pending ops for a revoked or rebound BindingId.
    pub fn on_rebind(self~, old_binding: zui_abi.BindingId) -> i64 {
        var kept: Vec<OptimisticOp> = Vec.new();
        var discarded: i64 = 0;
        var i: i64 = 0;
        while i < self.ops.len() {
            let op = self.ops.at(i).*;
            if op.binding.eq(old_binding) {
                discarded += 1;
            } else {
                kept.push(op);
            }
            i += 1;
        }
        self.ops = kept;
        return discarded;
    }
}

// ============================================================================
// SECTION 6: Host-Driven Scheduler (v0.6.2 §2.5)
// ============================================================================

pub fn wake_model() -> u32 { return 1u32; }
pub fn wake_projection() -> u32 { return 2u32; }
pub fn wake_layout() -> u32 { return 4u32; }
pub fn wake_paint() -> u32 { return 8u32; }
pub fn wake_timer() -> u32 { return 16u32; }
pub fn wake_async() -> u32 { return 32u32; }
pub fn wake_teardown() -> u32 { return 64u32; }

pub enum SchedulerPhase {
    Idle,
    Stepping,
    Dispatching,
    Committing,
}

pub enum SchedulerError {
    ReentrantStep,
    ReentrantDispatch,
    ReentrantCommit,
    InvalidBudget,
    PhaseMismatch,
    CallbackFailed,
}

pub struct DeadlineEntry {
    pub id: u64,
    pub due_ns: u64,
    pub target_id: u64,
    pub mask: u32,
}

pub struct DirtyTarget {
    pub target_id: u64,
    pub mask: u32,
}

pub struct StepResult {
    pub steps_executed: i64,
    pub fired_deadlines: i64,
    pub processed_targets: i64,
    pub processed_flags: u32,
    pub needs_frame: bool,
    pub next_deadline_ns: Option<u64>,
    pub budget_exhausted: bool,
}

pub struct Scheduler {
    wakeup_flags: u32,
    deadlines: Vec<DeadlineEntry>,
    dirty_targets: Vec<DirtyTarget>,
    last_processed: Vec<DirtyTarget>,
    phase: SchedulerPhase,
    total_steps: u64,
}

impl Scheduler {
    pub fn new() -> Scheduler {
        return Scheduler {
            wakeup_flags: 0u32,
            deadlines: Vec.new(),
            dirty_targets: Vec.new(),
            last_processed: Vec.new(),
            phase: SchedulerPhase.Idle,
            total_steps: 0u64,
        };
    }

    pub fn phase(self^) -> SchedulerPhase { return self.phase; }
    pub fn wakeup_flags(self^) -> u32 { return self.wakeup_flags; }
    pub fn dirty_target_count(self^) -> i64 { return self.dirty_targets.len(); }
    pub fn deadline_count(self^) -> i64 { return self.deadlines.len(); }
    pub fn total_steps(self^) -> u64 { return self.total_steps; }
    pub fn last_processed_count(self^) -> i64 { return self.last_processed.len(); }

    pub fn request_wakeup(self~, mask: u32) {
        self.wakeup_flags = self.wakeup_flags | mask;
    }

    // Coalesces multiple dirty marks for the same target_id into one entry.
    pub fn mark_target_dirty(self~, target_id: u64, mask: u32) {
        var i: i64 = 0;
        while i < self.dirty_targets.len() {
            if self.dirty_targets.at(i).target_id == target_id {
                let cur = self.dirty_targets.at(i).mask;
                self.dirty_targets.at_mut(i).mask = cur | mask;
                self.wakeup_flags = self.wakeup_flags | mask;
                return;
            }
            i += 1;
        }
        self.dirty_targets.push(DirtyTarget { target_id: target_id, mask: mask });
        self.wakeup_flags = self.wakeup_flags | mask;
    }

    // Coalesces same deadline id by taking the earlier deadline.
    pub fn schedule_deadline(self~, id: u64, due_ns: u64, target_id: u64, mask: u32) {
        var i: i64 = 0;
        while i < self.deadlines.len() {
            if self.deadlines.at(i).id == id {
                let cur = self.deadlines.at_mut(i);
                if due_ns < cur.due_ns { cur.due_ns = due_ns; }
                cur.target_id = target_id;
                cur.mask = cur.mask | mask;
                return;
            }
            i += 1;
        }
        self.deadlines.push(DeadlineEntry {
            id: id,
            due_ns: due_ns,
            target_id: target_id,
            mask: mask,
        });
    }

    pub fn cancel_deadline(self~, id: u64) -> bool {
        var kept: Vec<DeadlineEntry> = Vec.new();
        var removed = false;
        var i: i64 = 0;
        while i < self.deadlines.len() {
            let d = self.deadlines.at(i).*;
            if d.id == id {
                removed = true;
            } else {
                kept.push(d);
            }
            i += 1;
        }
        self.deadlines = kept;
        return removed;
    }

    pub fn earliest_deadline_ns(self^) -> Option<u64> {
        if self.deadlines.len() == 0 {
            return Option.None();
        }
        var best = self.deadlines.at(0).due_ns;
        var i: i64 = 1;
        while i < self.deadlines.len() {
            let d = self.deadlines.at(i).due_ns;
            if d < best { best = d; }
            i += 1;
        }
        return Option.Some(best);
    }

    fn has_due_deadline(self^, now_ns: u64) -> bool {
        self.earliest_deadline_ns() match {
            Option.Some(due) => { return due <= now_ns; }
            Option.None() => { return false; }
        };
    }

    pub fn is_idle(self^, now_ns: u64) -> bool {
        return self.wakeup_flags == 0u32
            && self.dirty_targets.len() == 0
            && !self.has_due_deadline(now_ns);
    }

    // ---- Phase guards preventing re-entrant dispatch/commit from callbacks ----

    pub fn begin_dispatch(self~) -> ()!SchedulerError {
        self.phase match {
            SchedulerPhase.Idle => {
                self.phase = SchedulerPhase.Dispatching;
                return ();
            }
            _ => { return .err(SchedulerError.ReentrantDispatch); }
        };
    }

    pub fn end_dispatch(self~) -> ()!SchedulerError {
        self.phase match {
            SchedulerPhase.Dispatching => {
                self.phase = SchedulerPhase.Idle;
                return ();
            }
            _ => { return .err(SchedulerError.PhaseMismatch); }
        };
    }

    pub fn begin_commit(self~) -> ()!SchedulerError {
        self.phase match {
            SchedulerPhase.Idle => {
                self.phase = SchedulerPhase.Committing;
                return ();
            }
            _ => { return .err(SchedulerError.ReentrantCommit); }
        };
    }

    pub fn end_commit(self~) -> ()!SchedulerError {
        self.phase match {
            SchedulerPhase.Committing => {
                self.phase = SchedulerPhase.Idle;
                return ();
            }
            _ => { return .err(SchedulerError.PhaseMismatch); }
        };
    }

    fn fire_due_deadlines(self~, now_ns: u64) -> i64 {
        var remaining: Vec<DeadlineEntry> = Vec.new();
        var fired: i64 = 0;
        var i: i64 = 0;
        while i < self.deadlines.len() {
            let d = self.deadlines.at(i).*;
            if d.due_ns <= now_ns {
                fired += 1;
                if d.target_id != 0u64 {
                    self.mark_target_dirty(d.target_id, d.mask | wake_timer());
                } else {
                    self.request_wakeup(d.mask | wake_timer());
                }
            } else {
                remaining.push(d);
            }
            i += 1;
        }
        self.deadlines = remaining;
        return fired;
    }

    fn pop_front_dirty_target(self~) -> Option<DirtyTarget> {
        if self.dirty_targets.len() == 0 {
            return Option.None();
        }
        let first = self.dirty_targets.at(0).*;
        var rest: Vec<DirtyTarget> = Vec.new();
        var i: i64 = 1;
        while i < self.dirty_targets.len() {
            rest.push(self.dirty_targets.at(i).*);
            i += 1;
        }
        self.dirty_targets = rest;
        return Option.Some(first);
    }

    // Host-driven bounded step(now_ns, budget_steps):
    // - Never requests continuous frames when idle (needs_frame == false).
    // - Respects bounded work budget and phase guard.
    pub fn step(self~, now_ns: u64, budget_steps: i64) -> StepResult!SchedulerError {
        if budget_steps <= 0 {
            return .err(SchedulerError.InvalidBudget);
        }
        self.phase match {
            SchedulerPhase.Idle => {}
            _ => { return .err(SchedulerError.ReentrantStep); }
        };

        self.phase = SchedulerPhase.Stepping;
        self.last_processed.truncate(0);

        let fired = self.fire_due_deadlines(now_ns);
        var executed: i64 = 0;
        var processed_targets: i64 = 0;
        var processed_flags: u32 = 0u32;

        while executed < budget_steps && self.dirty_targets.len() > 0 {
            self.pop_front_dirty_target() match {
                Option.Some(dt) => {
                    self.last_processed.push(dt);
                    processed_targets += 1;
                    processed_flags = processed_flags | dt.mask;
                    executed += 1;
                    self.total_steps += 1u64;
                }
                Option.None() => { break; }
            };
        }

        // If all dirty targets are drained and wakeup flags remain, process coalesced flags within budget.
        if self.dirty_targets.len() == 0 && self.wakeup_flags != 0u32 && executed < budget_steps {
            processed_flags = processed_flags | self.wakeup_flags;
            self.wakeup_flags = 0u32;
            executed += 1;
            self.total_steps += 1u64;
        }

        let remaining_work = (self.dirty_targets.len() > 0)
            || (self.wakeup_flags != 0u32)
            || self.has_due_deadline(now_ns);

        let next_dl = self.earliest_deadline_ns();
        self.phase = SchedulerPhase.Idle;

        return StepResult {
            steps_executed: executed,
            fired_deadlines: fired,
            processed_targets: processed_targets,
            processed_flags: processed_flags,
            needs_frame: remaining_work,
            next_deadline_ns: next_dl,
            budget_exhausted: remaining_work && (executed >= budget_steps),
        };
    }

    // Host-driven step with direct positional callback (avoids ZIL #317), enforcing phase guard
    // so callbacks cannot re-entrantly commit or re-enter step/dispatch.
    pub fn step_with<F: Fn~(Scheduler~, DirtyTarget) -> ()!SchedulerError>(
        self~,
        now_ns: u64,
        budget_steps: i64,
        on_target: F,
    ) -> StepResult!SchedulerError {
        if budget_steps <= 0 {
            return .err(SchedulerError.InvalidBudget);
        }
        self.phase match {
            SchedulerPhase.Idle => {}
            _ => { return .err(SchedulerError.ReentrantStep); }
        };

        self.phase = SchedulerPhase.Stepping;
        self.last_processed.truncate(0);
        var cb = on_target;

        let fired = self.fire_due_deadlines(now_ns);
        var executed: i64 = 0;
        var processed_targets: i64 = 0;
        var processed_flags: u32 = 0u32;

        while executed < budget_steps && self.dirty_targets.len() > 0 {
            self.pop_front_dirty_target() match {
                Option.Some(dt) => {
                    cb(self, dt) match {
                        .ok(_) => {}
                        .err(e) => {
                            self.phase = SchedulerPhase.Idle;
                            return .err(e);
                        }
                    };
                    self.last_processed.push(dt);
                    processed_targets += 1;
                    processed_flags = processed_flags | dt.mask;
                    executed += 1;
                    self.total_steps += 1u64;
                }
                Option.None() => { break; }
            };
        }

        if self.dirty_targets.len() == 0 && self.wakeup_flags != 0u32 && executed < budget_steps {
            processed_flags = processed_flags | self.wakeup_flags;
            self.wakeup_flags = 0u32;
            executed += 1;
            self.total_steps += 1u64;
        }

        let remaining_work = (self.dirty_targets.len() > 0)
            || (self.wakeup_flags != 0u32)
            || self.has_due_deadline(now_ns);

        let next_dl = self.earliest_deadline_ns();
        self.phase = SchedulerPhase.Idle;

        return StepResult {
            steps_executed: executed,
            fired_deadlines: fired,
            processed_targets: processed_targets,
            processed_flags: processed_flags,
            needs_frame: remaining_work,
            next_deadline_ns: next_dl,
            budget_exhausted: remaining_work && (executed >= budget_steps),
        };
    }
}
