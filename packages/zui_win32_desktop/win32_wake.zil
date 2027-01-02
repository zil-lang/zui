// ZUI Thread-Safe Coalesced Win32 Wake Handle (`packages/zui_win32_desktop/win32_wake.zil`).
// 100% cross-platform linkable on BOTH Linux and Windows:
//   - ZERO direct Win32 `extern "C"` imports (post transport is injected by `win32_hwnd_runner.zil`
//     or by mock transports in unit tests).
//   - ZERO `dlopen` / `dlsym` / `dlclose`.
//
// Concurrency & Lifetime Guarantees (JL-04):
//   1. Coalescing: atomic `wake_pending` CAS (0 -> 1) guarantees at most ONE pending `WM_APP_WAKE`
//      in the Win32 message queue at a time; repeated concurrent `wake()` calls coalesce without
//      flooding the message queue and increment `coalesced_count`.
//   2. Post-Destroy Safety: `invalidate()` atomically clears `alive = 0`, `hwnd_raw = 0`, and
//      drains `in_flight_posts` to 0 BEFORE `DestroyWindow(hwnd)` executes. Background threads
//      calling `wake()` concurrently with or after destroy observe `alive == 0` and return `false`
//      without EVER calling `PostMessageW` on an invalid or recycled HWND.
//   3. Lost-Wakeup Freedom: the UI thread calls `on_wake_dequeued()` (clearing `wake_pending = 0`)
//      BEFORE invoking the app's `DesktopInputEvent.Wake` handler so any background work completing
//      during event handling reliably posts a fresh wake message.

// Default private Win32 message ID for background-to-UI wakeups (`WM_APP + 6`, distinct from
// `WM_APP_CLOSE` = 32770 / `WM_APP + 2`).
pub fn wm_app_wake_default() -> i32 {
    return 32774;
}

// Default no-op transport used before an HWND is attached.
pub fn noop_wake_post_fn(_hwnd: i64, _msg: i32, _wparam: i64, _lparam: i64, _ctx: i64) -> i32 {
    return 0;
}

pub struct WakeStats {
    pub alive: bool,
    pub destroyed: bool,
    pub wake_pending: bool,
    pub posted_count: i64,
    pub coalesced_count: i64,
    pub dropped_after_destroy_count: i64,
    pub post_failed_count: i64,
    pub dequeued_count: i64,
}

// Shared atomic wake state owned by the host window scope (or test scope) and referenced by
// one or more cloneable `WakeHandle<@a>` handles across background worker threads/tasks.
pub struct WakeState {
    // Lifecycle state: 0 = Detached (not yet attached), 1 = Alive (HWND bound), 2 = Destroyed.
    lifecycle: AtomicI32,
    in_flight_posts: AtomicI32,
    hwnd_raw: AtomicI64,
    wake_msg: AtomicI32,
    wake_pending: AtomicI32,
    posted_count: AtomicI64,
    coalesced_count: AtomicI64,
    dropped_after_destroy_count: AtomicI64,
    post_failed_count: AtomicI64,
    dequeued_count: AtomicI64,
    transport_ctx: AtomicI64,
    post_fn: AtomicI64,
}

fn encode_post_fn(f: fn(i64, i32, i64, i64, i64) -> i32) -> i64 {
    let f_copy = f;
    trust {
        return (f_copy.^&.cast.<i64>()).*;
    }
}

fn invoke_post_fn(fn_raw: i64, hwnd: i64, msg: i32, wp: i64, lp: i64, ctx: i64) -> i32 {
    if fn_raw == 0i64 {
        return 0;
    }
    let f_copy = fn_raw;
    trust {
        let f = (f_copy.^&.cast.<fn(i64, i32, i64, i64, i64) -> i32>()).*;
        return f(hwnd, msg, wp, lp, ctx);
    }
}

impl WakeState {
    // Create a detached `WakeState` (safe to share handles before HWND creation; `wake()` returns
    // `false` until `attach_hwnd()` binds a live HWND and transport).
    pub fn new() -> WakeState {
        return WakeState {
            lifecycle: AtomicI32.new(0),
            in_flight_posts: AtomicI32.new(0),
            hwnd_raw: AtomicI64.new(0i64),
            wake_msg: AtomicI32.new(wm_app_wake_default()),
            wake_pending: AtomicI32.new(0),
            posted_count: AtomicI64.new(0i64),
            coalesced_count: AtomicI64.new(0i64),
            dropped_after_destroy_count: AtomicI64.new(0i64),
            post_failed_count: AtomicI64.new(0i64),
            dequeued_count: AtomicI64.new(0i64),
            transport_ctx: AtomicI64.new(0i64),
            post_fn: AtomicI64.new(encode_post_fn(noop_wake_post_fn)),
        };
    }

    // Create an already-attached `WakeState` with an explicit HWND/transport (ideal for tests
    // and hosts that construct `WakeState` after window creation).
    pub fn new_attached(
        hwnd_raw: i64,
        wake_msg: i32,
        post_fn: fn(i64, i32, i64, i64, i64) -> i32,
        transport_ctx: i64,
    ) -> WakeState {
        let st = WakeState.new();
        let _ = st.attach_hwnd(hwnd_raw, wake_msg, post_fn, transport_ctx);
        return st;
    }

    // Bind a live HWND and post transport. Transitions `Detached (0) -> Alive (1)`.
    // Refuses to attach if `hwnd_raw == 0` or if this state was already destroyed (`2`).
    pub fn attach_hwnd(
        self^,
        hwnd_raw: i64,
        wake_msg: i32,
        post_fn: fn(i64, i32, i64, i64, i64) -> i32,
        transport_ctx: i64,
    ) -> bool {
        if hwnd_raw == 0i64 {
            return false;
        }
        let cur = atomic_load_ordered(self.lifecycle^, MemoryOrder.Acquire);
        if cur != 0 {
            return false;
        }
        let eff_msg = if wake_msg != 0 { wake_msg } else { wm_app_wake_default() };
        atomic_store_ordered(self.hwnd_raw^, hwnd_raw, MemoryOrder.Release);
        atomic_store_ordered(self.wake_msg^, eff_msg, MemoryOrder.Release);
        atomic_store_ordered(self.transport_ctx^, transport_ctx, MemoryOrder.Release);
        atomic_store_ordered(self.post_fn^, encode_post_fn(post_fn), MemoryOrder.Release);
        atomic_store_ordered(self.wake_pending^, 0, MemoryOrder.Release);
        let (_, won) = atomic_compare_exchange_ordered(
            self.lifecycle^,
            0,
            1,
            MemoryOrder.SeqCst,
            MemoryOrder.Acquire,
        );
        if !won {
            atomic_store_ordered(self.hwnd_raw^, 0i64, MemoryOrder.Release);
            return false;
        }
        return true;
    }

    // Borrow a cloneable, thread-safe `WakeHandle<@a>` bound to this `WakeState`'s lifetime.
    pub fn handle<@a>(self^a) -> WakeHandle<@a> {
        return WakeHandle { state: self };
    }

    pub fn is_alive(self^) -> bool {
        return atomic_load_ordered(self.lifecycle^, MemoryOrder.Acquire) == 1;
    }

    pub fn is_destroyed(self^) -> bool {
        return atomic_load_ordered(self.lifecycle^, MemoryOrder.Acquire) == 2;
    }

    pub fn is_pending(self^) -> bool {
        return atomic_load_ordered(self.wake_pending^, MemoryOrder.Acquire) != 0;
    }

    pub fn stats(self^) -> WakeStats {
        let lc = atomic_load_ordered(self.lifecycle^, MemoryOrder.Acquire);
        return WakeStats {
            alive: lc == 1,
            destroyed: lc == 2,
            wake_pending: atomic_load_ordered(self.wake_pending^, MemoryOrder.Acquire) != 0,
            posted_count: atomic_load_ordered(self.posted_count^, MemoryOrder.Acquire),
            coalesced_count: atomic_load_ordered(self.coalesced_count^, MemoryOrder.Acquire),
            dropped_after_destroy_count: atomic_load_ordered(
                self.dropped_after_destroy_count^,
                MemoryOrder.Acquire,
            ),
            post_failed_count: atomic_load_ordered(self.post_failed_count^, MemoryOrder.Acquire),
            dequeued_count: atomic_load_ordered(self.dequeued_count^, MemoryOrder.Acquire),
        };
    }

    // Thread-safe coalesced wake request:
    // - Returns `false` if detached or destroyed (NEVER invokes `post_fn` after `invalidate()`).
    // - Coalesces concurrent/repeated wakes into a single pending `PostMessageW` (returns `true`
    //   and increments `coalesced_count` when a wake is already pending).
    // - If `post_fn` fails (returns `0`), resets `wake_pending = 0` so a subsequent wake can retry
    //   and returns `false`.
    pub fn wake(self^) -> bool {
        if atomic_load_ordered(self.lifecycle^, MemoryOrder.Acquire) != 1 {
            let _ = atomic_fetch_add_ordered(
                self.dropped_after_destroy_count^,
                1i64,
                MemoryOrder.Relaxed,
            );
            return false;
        }

        // Dekker-ordered in-flight guard against concurrent `invalidate()` before `DestroyWindow`.
        let _ = atomic_fetch_add_ordered(self.in_flight_posts^, 1, MemoryOrder.SeqCst);

        if atomic_load_ordered(self.lifecycle^, MemoryOrder.SeqCst) != 1 {
            let _ = atomic_fetch_add_ordered(self.in_flight_posts^, -1, MemoryOrder.Release);
            let _ = atomic_fetch_add_ordered(
                self.dropped_after_destroy_count^,
                1i64,
                MemoryOrder.Relaxed,
            );
            return false;
        }

        let hwnd = atomic_load_ordered(self.hwnd_raw^, MemoryOrder.Acquire);
        if hwnd == 0i64 {
            let _ = atomic_fetch_add_ordered(self.in_flight_posts^, -1, MemoryOrder.Release);
            let _ = atomic_fetch_add_ordered(
                self.dropped_after_destroy_count^,
                1i64,
                MemoryOrder.Relaxed,
            );
            return false;
        }

        // Coalescing CAS: only the thread winning `0 -> 1` posts a Win32 message!
        let (_, won) = atomic_compare_exchange_ordered(
            self.wake_pending^,
            0,
            1,
            MemoryOrder.AcqRel,
            MemoryOrder.Acquire,
        );
        if !won {
            let _ = atomic_fetch_add_ordered(self.coalesced_count^, 1i64, MemoryOrder.Relaxed);
            let _ = atomic_fetch_add_ordered(self.in_flight_posts^, -1, MemoryOrder.Release);
            return true;
        }

        let msg = atomic_load_ordered(self.wake_msg^, MemoryOrder.Acquire);
        let ctx = atomic_load_ordered(self.transport_ctx^, MemoryOrder.Acquire);
        let fn_raw = atomic_load_ordered(self.post_fn^, MemoryOrder.Acquire);
        let posted = invoke_post_fn(fn_raw, hwnd, msg, 0i64, 0i64, ctx);

        if posted != 0 {
            let _ = atomic_fetch_add_ordered(self.posted_count^, 1i64, MemoryOrder.Relaxed);
            let _ = atomic_fetch_add_ordered(self.in_flight_posts^, -1, MemoryOrder.Release);
            return true;
        }

        // Post failed (e.g. Win32 queue full): clear pending flag so future wakes can retry.
        atomic_store_ordered(self.wake_pending^, 0, MemoryOrder.Release);
        let _ = atomic_fetch_add_ordered(self.post_failed_count^, 1i64, MemoryOrder.Relaxed);
        let _ = atomic_fetch_add_ordered(self.in_flight_posts^, -1, MemoryOrder.Release);
        return false;
    }

    // Called on the UI thread immediately upon dequeuing `WM_APP_WAKE` and BEFORE invoking the
    // app's `DesktopInputEvent.Wake` callback, preventing lost wakeups.
    pub fn on_wake_dequeued(self^) {
        atomic_store_ordered(self.wake_pending^, 0, MemoryOrder.SeqCst);
        let _ = atomic_fetch_add_ordered(self.dequeued_count^, 1i64, MemoryOrder.Relaxed);
    }

    // Atomically invalidate the wake state on window destroy / runner teardown:
    // sets `lifecycle = 2 (Destroyed)`, clears `hwnd_raw = 0` & `wake_pending = 0`, and waits
    // synchronously until every in-flight non-blocking `PostMessageW` finishes so NO post can
    // ever touch a destroyed or recycled HWND (100% `Drop`-safe and `WndProc`-safe).
    pub fn invalidate(self^) {
        atomic_store_ordered(self.lifecycle^, 2, MemoryOrder.SeqCst);
        atomic_store_ordered(self.hwnd_raw^, 0i64, MemoryOrder.SeqCst);
        atomic_store_ordered(self.wake_pending^, 0, MemoryOrder.SeqCst);

        // Drain any concurrent in-flight `post_fn` calls (PostMessageW is strictly non-blocking).
        while atomic_load_ordered(self.in_flight_posts^, MemoryOrder.SeqCst) > 0 {
        }
    }
}

// Lightweight, thread-safe, cloneable wake handle passed to background workers.
pub struct WakeHandle<@a> {
    state: WakeState^a,
}

impl<@a> WakeHandle<@a> {
    pub fn clone(self^) -> WakeHandle<@a> {
        return WakeHandle { state: self.state };
    }

    pub fn wake(self^) -> bool {
        return self.state.wake();
    }

    pub fn is_alive(self^) -> bool {
        return self.state.is_alive();
    }

    pub fn is_destroyed(self^) -> bool {
        return self.state.is_destroyed();
    }

    pub fn is_pending(self^) -> bool {
        return self.state.is_pending();
    }

    pub fn stats(self^) -> WakeStats {
        return self.state.stats();
    }
}
