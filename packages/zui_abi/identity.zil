// ZUI Shared ABI: Non-wrapping generational identities, five independent lifecycles,
// weak slot handles, revisions, and business/instance keys (v0.6.2 §2.1, §2.4, §3.2, §6.5).

pub fn gen_max() -> u64 { return 18446744073709551614u64; }

// Non-wrapping generation advancement: returns None when exhausted so a retired slot never wraps.
pub fn next_gen(current: u64) -> Option<u64> {
    if current == 0u64 || current >= gen_max() {
        return Option.None();
    }
    return Option.Some(current + 1u64);
}

// Five independent lifecycle identities: Root / HostView / Surface / Device / InputSession.
pub struct RootId {
    pub id: u64,
    pub gen: u64,
}

impl RootId {
    pub fn invalid() -> RootId { return RootId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> RootId { return RootId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: RootId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct HostViewId {
    pub id: u64,
    pub gen: u64,
}

impl HostViewId {
    pub fn invalid() -> HostViewId { return HostViewId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> HostViewId { return HostViewId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: HostViewId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct SurfaceId {
    pub id: u64,
    pub gen: u64,
}

impl SurfaceId {
    pub fn invalid() -> SurfaceId { return SurfaceId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> SurfaceId { return SurfaceId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: SurfaceId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct DeviceId {
    pub id: u64,
    pub gen: u64,
}

impl DeviceId {
    pub fn invalid() -> DeviceId { return DeviceId { id: 0u64, gen: 0u64 }; }
    pub fn new(id: u64, gen: u64) -> DeviceId { return DeviceId { id: id, gen: gen }; }
    pub fn is_valid(self^) -> bool { return self.id != 0u64 && self.gen != 0u64; }
    pub fn eq(self^, other: DeviceId) -> bool { return self.id == other.id && self.gen == other.gen; }
}

pub struct SessionId {
    pub root: RootId,
    pub host_view: HostViewId,
    pub slot: u32,
    pub gen: u64,
}

impl SessionId {
    pub fn invalid() -> SessionId {
        return SessionId { root: RootId.invalid(), host_view: HostViewId.invalid(), slot: 0u32, gen: 0u64 };
    }
    pub fn new(root: RootId, host_view: HostViewId, slot: u32, gen: u64) -> SessionId {
        return SessionId { root: root, host_view: host_view, slot: slot, gen: gen };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.gen != 0u64;
    }
    pub fn eq(self^, other: SessionId) -> bool {
        return self.root.eq(other.root)
            && self.host_view.eq(other.host_view)
            && self.slot == other.slot
            && self.gen == other.gen;
    }
}

// Lightweight weak handle identity (v0.6.2 §2.1): distinguishes two gen-1 stores by store_id.
pub struct StoreTag {
    pub store_id: u64,
    pub store_gen: u64,
}

impl StoreTag {
    pub fn invalid() -> StoreTag { return StoreTag { store_id: 0u64, store_gen: 0u64 }; }
    pub fn new(store_id: u64, store_gen: u64) -> StoreTag {
        return StoreTag { store_id: store_id, store_gen: store_gen };
    }
    pub fn is_valid(self^) -> bool { return self.store_id != 0u64 && self.store_gen != 0u64; }
    pub fn eq(self^, other: StoreTag) -> bool {
        return self.store_id == other.store_id && self.store_gen == other.store_gen;
    }
}

pub struct SlotHandle {
    pub store: StoreTag,
    pub slot: u32,
    pub gen: u64,
}

impl SlotHandle {
    pub fn invalid() -> SlotHandle {
        return SlotHandle { store: StoreTag.invalid(), slot: 0u32, gen: 0u64 };
    }
    pub fn new(store: StoreTag, slot: u32, gen: u64) -> SlotHandle {
        return SlotHandle { store: store, slot: slot, gen: gen };
    }
    pub fn is_valid(self^) -> bool { return self.store.is_valid() && self.gen != 0u64; }
    pub fn eq(self^, other: SlotHandle) -> bool {
        return self.store.eq(other.store) && self.slot == other.slot && self.gen == other.gen;
    }
}

// Event & focus liveness identity (v0.6.2 §2.1): root_gen + node_slot/gen + binding_gen.
pub struct BindingId {
    pub root: RootId,
    pub node_slot: u32,
    pub node_gen: u64,
    pub binding_gen: u64,
}

impl BindingId {
    pub fn invalid() -> BindingId {
        return BindingId { root: RootId.invalid(), node_slot: 0u32, node_gen: 0u64, binding_gen: 0u64 };
    }
    pub fn new(root: RootId, node_slot: u32, node_gen: u64, binding_gen: u64) -> BindingId {
        return BindingId { root: root, node_slot: node_slot, node_gen: node_gen, binding_gen: binding_gen };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.node_gen != 0u64 && self.binding_gen != 0u64;
    }
    pub fn eq(self^, other: BindingId) -> bool {
        return self.root.eq(other.root)
            && self.node_slot == other.node_slot
            && self.node_gen == other.node_gen
            && self.binding_gen == other.binding_gen;
    }
}

pub struct ActionBindingId {
    pub binding: BindingId,
    pub action_gen: u64,
}

impl ActionBindingId {
    pub fn invalid() -> ActionBindingId {
        return ActionBindingId { binding: BindingId.invalid(), action_gen: 0u64 };
    }
    pub fn new(binding: BindingId, action_gen: u64) -> ActionBindingId {
        return ActionBindingId { binding: binding, action_gen: action_gen };
    }
    pub fn is_valid(self^) -> bool { return self.binding.is_valid() && self.action_gen != 0u64; }
    pub fn eq(self^, other: ActionBindingId) -> bool {
        return self.binding.eq(other.binding) && self.action_gen == other.action_gen;
    }
}

// Separate commit points: ModelRev M, RootProjectionRev R, OutputSeq F (v0.6.2 §2.4).
pub struct ModelRev { pub rev: u64, }
pub struct ProjectionRev { pub rev: u64, pub model_rev: u64, pub local_rev: u64, }
pub struct LayoutRev { pub rev: u64, }
pub struct OutputSeq { pub seq: u64, }

impl ModelRev {
    pub fn zero() -> ModelRev { return ModelRev { rev: 0u64 }; }
    pub fn new(rev: u64) -> ModelRev { return ModelRev { rev: rev }; }
}

impl ProjectionRev {
    pub fn zero() -> ProjectionRev { return ProjectionRev { rev: 0u64, model_rev: 0u64, local_rev: 0u64 }; }
}

// Business & projection instance keys (v0.6.2 §3.2).
pub struct ItemKey {
    pub source_id: u64,
    pub source_gen: u64,
    pub item_id: u64,
    pub item_gen: u64,
}

impl ItemKey {
    pub fn invalid() -> ItemKey {
        return ItemKey { source_id: 0u64, source_gen: 0u64, item_id: 0u64, item_gen: 0u64 };
    }
    pub fn new(source_id: u64, source_gen: u64, item_id: u64, item_gen: u64) -> ItemKey {
        return ItemKey { source_id: source_id, source_gen: source_gen, item_id: item_id, item_gen: item_gen };
    }
    pub fn is_valid(self^) -> bool { return self.source_id != 0u64 && self.item_gen != 0u64; }
    pub fn eq(self^, other: ItemKey) -> bool {
        return self.source_id == other.source_id
            && self.source_gen == other.source_gen
            && self.item_id == other.item_id
            && self.item_gen == other.item_gen;
    }
    pub fn hash_u64(self^) -> u64 {
        var h: u64 = 14695981039346656037u64;
        h = (h |^ self.source_id) *% 1099511628211u64;
        h = (h |^ self.source_gen) *% 1099511628211u64;
        h = (h |^ self.item_id) *% 1099511628211u64;
        h = (h |^ self.item_gen) *% 1099511628211u64;
        return h;
    }
}

pub struct InstanceKey {
    pub list_slot: u32,
    pub projection_id: u64,
    pub item: ItemKey,
    pub occurrence: u32,
}

impl InstanceKey {
    pub fn new(list_slot: u32, projection_id: u64, item: ItemKey, occurrence: u32) -> InstanceKey {
        return InstanceKey {
            list_slot: list_slot,
            projection_id: projection_id,
            item: item,
            occurrence: occurrence,
        };
    }
    pub fn eq(self^, other: InstanceKey) -> bool {
        return self.list_slot == other.list_slot
            && self.projection_id == other.projection_id
            && self.item.eq(other.item)
            && self.occurrence == other.occurrence;
    }
}
