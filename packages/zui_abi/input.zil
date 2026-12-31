// ZUI Shared ABI: Platform-normalized pointer, wheel, keyboard intent events,
// and GM Rule #2 user-gesture token & async service liveness ticket (v0.6.2 §2.5, §5.1).

import geom;
import identity;

pub enum PointerSource {
    Mouse,
    Touch,
    Pen,
    Unknown,
}

pub enum PointerPhase {
    Down,
    Move,
    Up,
    Cancel,
    HoverEnter,
    HoverLeave,
}

pub struct Modifiers {
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
}

impl Modifiers {
    pub fn none() -> Modifiers { return Modifiers { shift: false, ctrl: false, alt: false, meta: false }; }
    pub fn new(shift: bool, ctrl: bool, alt: bool, meta: bool) -> Modifiers {
        return Modifiers { shift: shift, ctrl: ctrl, alt: alt, meta: meta };
    }
}

pub struct PointerEvent {
    pub source: PointerSource,
    pub device_id: u64,
    pub pointer_id: u64,
    pub seq_gen: u64,
    pub phase: PointerPhase,
    pub timestamp_ns: u64,
    pub pos: geom.PointF,
    pub env_rev: u64,
    pub button_bits: u32,
    pub modifiers: Modifiers,
    pub can_hover: bool,
    pub pressure: f32,
    pub tilt_x: f32,
    pub tilt_y: f32,
}

impl PointerEvent {
    pub fn mouse(phase: PointerPhase, pos: geom.PointF, env_rev: u64, seq_gen: u64, timestamp_ns: u64, buttons: u32) -> PointerEvent {
        return PointerEvent {
            source: PointerSource.Mouse,
            device_id: 1u64,
            pointer_id: 1u64,
            seq_gen: seq_gen,
            phase: phase,
            timestamp_ns: timestamp_ns,
            pos: pos,
            env_rev: env_rev,
            button_bits: buttons,
            modifiers: Modifiers.none(),
            can_hover: true,
            pressure: if buttons != 0u32 { 0.5f32 } else { 0.0f32 },
            tilt_x: 0.0f32,
            tilt_y: 0.0f32,
        };
    }

    pub fn touch(pointer_id: u64, phase: PointerPhase, pos: geom.PointF, env_rev: u64, seq_gen: u64, timestamp_ns: u64) -> PointerEvent {
        return PointerEvent {
            source: PointerSource.Touch,
            device_id: 2u64,
            pointer_id: pointer_id,
            seq_gen: seq_gen,
            phase: phase,
            timestamp_ns: timestamp_ns,
            pos: pos,
            env_rev: env_rev,
            button_bits: if phase match { PointerPhase.Down => true, PointerPhase.Move => true, _ => false } { 1u32 } else { 0u32 },
            modifiers: Modifiers.none(),
            can_hover: false,
            pressure: 1.0f32,
            tilt_x: 0.0f32,
            tilt_y: 0.0f32,
        };
    }
}

pub enum WheelUnit {
    Pixel,
    Line,
    Page,
}

pub enum WheelPhase {
    Discrete,
    Start,
    Active,
    Inertia,
    End,
}

pub struct WheelEvent {
    pub delta_x: f64,
    pub delta_y: f64,
    pub unit: WheelUnit,
    pub phase: WheelPhase,
    pub pos: geom.PointF,
    pub env_rev: u64,
    pub timestamp_ns: u64,
    pub modifiers: Modifiers,
}

// Platform-mappable keyboard command intents (v0.6.2 §1.2, §5.1).
// Text input NEVER synthesizes a second text stream from KeyEvent.
pub enum KeyIntent {
    None,
    Find,
    Copy,
    Cut,
    Paste,
    SelectAll,
    Undo,
    Redo,
    Confirm,
    Cancel,
    TabNext,
    TabPrev,
    ArrowUp,
    ArrowDown,
    ArrowLeft,
    ArrowRight,
    PageUp,
    PageDown,
    Home,
    End,
    Backspace,
    Delete,
    Space,
}

pub struct KeyEvent {
    pub intent: KeyIntent,
    pub physical_key: u32,
    pub pressed: bool,
    pub repeat: bool,
    pub modifiers: Modifiers,
    pub timestamp_ns: u64,
}

// GM Rule #2: User gesture proof & async liveness ticket for clipboard/DnD/file picker.
// Shared layers MUST initiate these via async requests, never blocking reads.
pub struct GestureToken {
    pub root: identity.RootId,
    pub host_view: identity.HostViewId,
    pub gesture_seq: u64,
    pub timestamp_ns: u64,
    pub active: bool,
}

impl GestureToken {
    pub fn none() -> GestureToken {
        return GestureToken {
            root: identity.RootId.invalid(),
            host_view: identity.HostViewId.invalid(),
            gesture_seq: 0u64,
            timestamp_ns: 0u64,
            active: false,
        };
    }
    pub fn new(root: identity.RootId, host_view: identity.HostViewId, gesture_seq: u64, timestamp_ns: u64) -> GestureToken {
        return GestureToken {
            root: root,
            host_view: host_view,
            gesture_seq: gesture_seq,
            timestamp_ns: timestamp_ns,
            active: root.is_valid() && gesture_seq != 0u64,
        };
    }
    pub fn is_valid(self^) -> bool {
        return self.active && self.root.is_valid() && self.gesture_seq != 0u64;
    }
}

pub struct AsyncReqTicket {
    pub root: identity.RootId,
    pub owner_gen: u64,
    pub slot: u32,
    pub slot_gen: u64,
    pub req_seq: u64,
}

impl AsyncReqTicket {
    pub fn invalid() -> AsyncReqTicket {
        return AsyncReqTicket {
            root: identity.RootId.invalid(),
            owner_gen: 0u64,
            slot: 0u32,
            slot_gen: 0u64,
            req_seq: 0u64,
        };
    }
    pub fn new(root: identity.RootId, owner_gen: u64, slot: u32, slot_gen: u64, req_seq: u64) -> AsyncReqTicket {
        return AsyncReqTicket {
            root: root,
            owner_gen: owner_gen,
            slot: slot,
            slot_gen: slot_gen,
            req_seq: req_seq,
        };
    }
    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.slot_gen != 0u64 && self.req_seq != 0u64;
    }
    pub fn eq(self^, other: AsyncReqTicket) -> bool {
        return self.root.eq(other.root)
            && self.owner_gen == other.owner_gen
            && self.slot == other.slot
            && self.slot_gen == other.slot_gen
            && self.req_seq == other.req_seq;
    }
}
