// Comprehensive Cross-Platform Unit & Concurrency Tests for JL-04 (WakeHandle) & JL-01
// (Win32 CF_UNICODETEXT Clipboard, 152-byte OPENFILENAMEW File Dialog, WM_GETMINMAXINFO,
// and WM_DROPFILES) in `packages/zui_win32_desktop/test_win32_services.zil`.
// Runs cleanly on BOTH Linux and Windows hosts (ZERO OS DLL linking required!).

import std.task;
import lib as desktop;
import win32_wake;
import win32_platform_services as services;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn alloc_zeros(n: i64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(n);
    var i: i64 = 0;
    while i < n {
        out.push(0u8);
        i += 1;
    }
    return out;
}

// ============================================================================
// Mock Transport for JL-04 WakeHandle Tests
// ============================================================================

struct MockWakeSink {
    posts: AtomicI64,
    last_hwnd: AtomicI64,
    last_msg: AtomicI32,
    should_fail: AtomicI32,
    destroyed_flag: AtomicI32,
    posts_after_destroy: AtomicI64,
}

impl MockWakeSink {
    fn new() -> MockWakeSink {
        return MockWakeSink {
            posts: AtomicI64.new(0i64),
            last_hwnd: AtomicI64.new(0i64),
            last_msg: AtomicI32.new(0),
            should_fail: AtomicI32.new(0),
            destroyed_flag: AtomicI32.new(0),
            posts_after_destroy: AtomicI64.new(0i64),
        };
    }
}

fn mock_wake_post_fn(hwnd: i64, msg: i32, _wp: i64, _lp: i64, ctx: i64) -> i32 {
    if ctx == 0i64 {
        return 0;
    }
    let c = ctx;
    trust {
        let sink = (c.^&.cast.<MockWakeSink^&>()).*;
        if atomic_load_ordered(sink.*.destroyed_flag^, MemoryOrder.SeqCst) != 0 {
            let _ = atomic_fetch_add_ordered(sink.*.posts_after_destroy^, 1i64, MemoryOrder.SeqCst);
        }
        if atomic_load_ordered(sink.*.should_fail^, MemoryOrder.Acquire) != 0 {
            return 0;
        }
        atomic_store_ordered(sink.*.last_hwnd^, hwnd, MemoryOrder.Release);
        atomic_store_ordered(sink.*.last_msg^, msg, MemoryOrder.Release);
        let _ = atomic_fetch_add_ordered(sink.*.posts^, 1i64, MemoryOrder.SeqCst);
        return 1;
    }
}

fn wake_worker_burst<@a>(h: win32_wake.WakeHandle<@a>, count: i64) -> i64 {
    var ok_count: i64 = 0;
    var i: i64 = 0;
    while i < count {
        if h.wake() {
            ok_count += 1;
        }
        if (i % 5) == 0 {
            task.sleep_ms(1u64);
        }
        i += 1;
    }
    return ok_count;
}

// Test 1 (JL-04): Coalescing (10 wakes -> 1 post, coalesced_count == 9), dequeue reset, and failure retry.
pub fn test_jl04_wake_handle_coalescing_and_failure_retry() -> i32 {
    if desktop.wm_app_wake() == desktop.wm_app_close() { return 1; }
    if desktop.wm_app_wake() != 32774 { return 2; }

    let sink = MockWakeSink.new();
    var sink_ctx: i64 = 0i64;
    trust {
        let p = sink.^&;
        sink_ctx = (p.^&.cast.<i64>()).*;
    }

    let state = win32_wake.WakeState.new_attached(
        0x123456i64,
        desktop.wm_app_wake(),
        mock_wake_post_fn,
        sink_ctx,
    );
    let h = state.handle();
    let h2 = h.clone();

    if !h.is_alive() || h.is_destroyed() || h.is_pending() { return 3; }

    // Fire 10 consecutive wakes -> MUST coalesce into exactly 1 posted Win32 message!
    var i: i64 = 0;
    while i < 10 {
        let ok = if (i % 2) == 0 { h.wake() } else { h2.wake() };
        if !ok { return 4; }
        i += 1;
    }

    let st1 = h.stats();
    if !st1.alive || !st1.wake_pending { return 5; }
    if st1.posted_count != 1i64 || st1.coalesced_count != 9i64 { return 6; }
    if atomic_load_ordered(sink.posts^, MemoryOrder.Acquire) != 1i64 { return 7; }
    if atomic_load_ordered(sink.last_hwnd^, MemoryOrder.Acquire) != 0x123456i64 { return 8; }
    if atomic_load_ordered(sink.last_msg^, MemoryOrder.Acquire) != desktop.wm_app_wake() { return 9; }

    // Simulate UI thread dequeuing WM_APP_WAKE: resets wake_pending so next wake posts again.
    state.on_wake_dequeued();
    if h.is_pending() { return 10; }

    var j: i64 = 0;
    while j < 5 {
        if !h2.wake() { return 11; }
        j += 1;
    }
    let st2 = state.stats();
    if st2.posted_count != 2i64 || st2.coalesced_count != 13i64 || st2.dequeued_count != 1i64 {
        return 12;
    }

    // Simulate PostMessageW failure: wake() returns false AND clears wake_pending so retry works!
    state.on_wake_dequeued();
    atomic_store_ordered(sink.should_fail^, 1, MemoryOrder.Release);
    if h.wake() { return 13; }
    if h.is_pending() { return 14; }
    if state.stats().post_failed_count != 1i64 { return 15; }

    atomic_store_ordered(sink.should_fail^, 0, MemoryOrder.Release);
    if !h.wake() { return 16; }
    if state.stats().posted_count != 3i64 || !h.is_pending() { return 17; }
    return 0;
}

// Test 2 (JL-04): Detached state & Post-Destroy invalidation (wake after destroy -> false, 0 posts).
pub fn test_jl04_wake_handle_post_destroy_safety() -> i32 {
    let sink = MockWakeSink.new();
    var sink_ctx: i64 = 0i64;
    trust {
        let p = sink.^&;
        sink_ctx = (p.^&.cast.<i64>()).*;
    }

    let state = desktop.new_wake_state();
    let h = state.handle();

    // Before attach_hwnd: wake() must safely return false without posting.
    if h.is_alive() || h.wake() { return 1; }
    if atomic_load_ordered(sink.posts^, MemoryOrder.Acquire) != 0i64 { return 2; }

    // Attach to live HWND, verify wake works once.
    if !state.attach_hwnd(0xABCD01i64, desktop.wm_app_wake(), mock_wake_post_fn, sink_ctx) {
        return 3;
    }
    if !h.wake() { return 4; }
    if atomic_load_ordered(sink.posts^, MemoryOrder.Acquire) != 1i64 { return 5; }

    // Destroy window -> invalidate WakeState!
    state.invalidate();
    atomic_store_ordered(sink.destroyed_flag^, 1, MemoryOrder.SeqCst);

    if h.is_alive() || !h.is_destroyed() || h.is_pending() { return 6; }

    // Subsequent wakes MUST return false and NEVER invoke PostMessageW!
    var k: i64 = 0;
    while k < 10 {
        if h.wake() { return 7; }
        k += 1;
    }
    if atomic_load_ordered(sink.posts^, MemoryOrder.Acquire) != 1i64 { return 8; }
    if atomic_load_ordered(sink.posts_after_destroy^, MemoryOrder.Acquire) != 0i64 { return 9; }

    // Destroyed WakeState MUST reject re-attachment!
    if state.attach_hwnd(0x999999i64, desktop.wm_app_wake(), mock_wake_post_fn, sink_ctx) {
        return 10;
    }
    let st = h.stats();
    if st.dropped_after_destroy_count != 11i64 { return 11; } // 1 before attach + 10 after destroy
    return 0;
}

// Test 3 (JL-04): Multi-threaded / concurrent `go@scope` wake stress + mid-flight invalidate safety.
pub fn test_jl04_wake_handle_multithreaded_concurrent_coalescing_and_destroy() -> i32 {
    let sink = MockWakeSink.new();
    var sink_ctx: i64 = 0i64;
    trust {
        let p = sink.^&;
        sink_ctx = (p.^&.cast.<i64>()).*;
    }

    let state = win32_wake.WakeState.new_attached(
        0x777777i64,
        desktop.wm_app_wake(),
        mock_wake_post_fn,
        sink_ctx,
    );

    w_s: {
        let t1 = go@w_s wake_worker_burst(state.handle(), 25);
        let t2 = go@w_s wake_worker_burst(state.handle(), 25);
        let t3 = go@w_s wake_worker_burst(state.handle(), 25);
        let t4 = go@w_s wake_worker_burst(state.handle(), 25);

        // Simulate a few UI message-pump dequeues while workers run, then destroy mid-flight.
        var d: i64 = 0;
        while d < 3 {
            task.sleep_ms(1u64);
            state.on_wake_dequeued();
            d += 1;
        }
        state.invalidate();
        atomic_store_ordered(sink.destroyed_flag^, 1, MemoryOrder.SeqCst);

        let _ = t1.wait();
        let _ = t2.wait();
        let _ = t3.wait();
        let _ = t4.wait();
    }

    let st = state.stats();
    let total = st.posted_count + st.coalesced_count + st.dropped_after_destroy_count;
    if total != 100i64 { return 1; }
    if st.posted_count < 1i64 { return 2; }
    if st.posted_count >= 100i64 { return 3; } // Must have coalesced or dropped after destroy
    if atomic_load_ordered(sink.posts^, MemoryOrder.Acquire) != st.posted_count { return 4; }
    if atomic_load_ordered(sink.posts_after_destroy^, MemoryOrder.Acquire) != 0i64 { return 5; }
    return 0;
}

// ============================================================================
// Mock Win32 Clipboard State Machine for JL-01 Tests
// ============================================================================

struct MockWin32Clipboard {
    is_open: bool,
    open_calls: i64,
    close_calls: i64,
    empty_calls: i64,
    alloc_calls: i64,
    lock_calls: i64,
    unlock_calls: i64,
    free_calls: i64,
    set_data_calls: i64,
    fail_open: bool,
    fail_empty: bool,
    fail_alloc: bool,
    fail_lock: bool,
    fail_set_data: bool,
    has_unicode: bool,
    // Committed clipboard buffer (owned by OS once SetClipboardData succeeds)
    committed_buf: Vec<u8>,
    // Staging HGLOBAL buffer (allocated by GlobalAlloc, owned by caller until SetClipboardData succeeds)
    staging_alive: bool,
    staging_buf: Vec<u8>,
}

impl MockWin32Clipboard {
    fn new() -> MockWin32Clipboard {
        return MockWin32Clipboard {
            is_open: false,
            open_calls: 0,
            close_calls: 0,
            empty_calls: 0,
            alloc_calls: 0,
            lock_calls: 0,
            unlock_calls: 0,
            free_calls: 0,
            set_data_calls: 0,
            fail_open: false,
            fail_empty: false,
            fail_alloc: false,
            fail_lock: false,
            fail_set_data: false,
            has_unicode: false,
            committed_buf: Vec.new(),
            staging_alive: false,
            staging_buf: Vec.new(),
        };
    }
}

fn mock_hmem_staging() -> c_handle {
    let tag: u64 = 0x1001u64;
    trust { return (tag.^&.cast.<c_handle>()).*; }
}

fn mock_hmem_committed() -> c_handle {
    let tag: u64 = 0x2002u64;
    trust { return (tag.^&.cast.<c_handle>()).*; }
}

fn mock_clip_open(ctx: c_handle, _hwnd: c_handle) -> i32 {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.open_calls += 1;
        if m.*.fail_open || m.*.is_open {
            return 0;
        }
        m.*.is_open = true;
        return 1;
    }
}

fn mock_clip_close(ctx: c_handle) -> i32 {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.close_calls += 1;
        m.*.is_open = false;
        return 1;
    }
}

fn mock_clip_empty(ctx: c_handle) -> i32 {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.empty_calls += 1;
        if !m.*.is_open || m.*.fail_empty {
            return 0;
        }
        m.*.has_unicode = false;
        m.*.committed_buf.clear();
        return 1;
    }
}

fn mock_clip_is_avail(ctx: c_handle, fmt: u32) -> i32 {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        if fmt == services.cf_unicodetext() && m.*.has_unicode {
            return 1;
        }
        return 0;
    }
}

fn mock_clip_get_data(ctx: c_handle, fmt: u32) -> c_handle {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        if !m.*.is_open || fmt != services.cf_unicodetext() || !m.*.has_unicode {
            return c_null();
        }
        return mock_hmem_committed();
    }
}

fn mock_clip_set_data(ctx: c_handle, fmt: u32, hmem: c_handle) -> c_handle {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.set_data_calls += 1;
        if !m.*.is_open || fmt != services.cf_unicodetext() || m.*.fail_set_data || hmem != mock_hmem_staging() {
            return c_null();
        }
        // Transfer ownership of staging buffer into OS clipboard!
        m.*.committed_buf = Vec.new();
        let src = m.*.staging_buf.as_slice();
        var i: i64 = 0;
        while i < src.len() {
            m.*.committed_buf.push(src[i]);
            i += 1;
        }
        m.*.staging_alive = false;
        m.*.has_unicode = true;
        return mock_hmem_committed();
    }
}

fn mock_global_alloc(ctx: c_handle, _flags: u32, bytes: usize) -> c_handle {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.alloc_calls += 1;
        if m.*.fail_alloc || bytes == 0usize {
            return c_null();
        }
        m.*.staging_buf = alloc_zeros(i64(bytes));
        m.*.staging_alive = true;
        return mock_hmem_staging();
    }
}

fn mock_global_lock(ctx: c_handle, hmem: c_handle) -> c_handle {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.lock_calls += 1;
        if m.*.fail_lock {
            return c_null();
        }
        if hmem == mock_hmem_staging() && m.*.staging_buf.len() > 0 {
            let p = m.*.staging_buf.as_mut_slice()[0].~&;
            return (p.^&.cast.<c_handle>()).*;
        }
        if hmem == mock_hmem_committed() && m.*.committed_buf.len() > 0 {
            let p = m.*.committed_buf.as_mut_slice()[0].~&;
            return (p.^&.cast.<c_handle>()).*;
        }
        return c_null();
    }
}

fn mock_global_unlock(ctx: c_handle, _hmem: c_handle) -> i32 {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.unlock_calls += 1;
        return 1;
    }
}

fn mock_global_free(ctx: c_handle, hmem: c_handle) -> c_handle {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        m.*.free_calls += 1;
        if hmem == mock_hmem_staging() {
            m.*.staging_alive = false;
            m.*.staging_buf.clear();
        }
        return c_null();
    }
}

fn mock_global_size(ctx: c_handle, hmem: c_handle) -> usize {
    var c = ctx;
    trust {
        let m = (c.^&.cast.<MockWin32Clipboard~&>()).*;
        if hmem == mock_hmem_committed() {
            return usize(m.*.committed_buf.len());
        }
        if hmem == mock_hmem_staging() {
            return usize(m.*.staging_buf.len());
        }
        return 0usize;
    }
}

fn make_mock_clipboard_ops(mock: MockWin32Clipboard~) -> services.Win32ClipboardOps {
    var ctx_h = c_null();
    trust {
        let p = mock.*.~&;
        ctx_h = (p.^&.cast.<c_handle>()).*;
    }
    return services.Win32ClipboardOps {
        ctx: ctx_h,
        open_clipboard: mock_clip_open,
        close_clipboard: mock_clip_close,
        empty_clipboard: mock_clip_empty,
        is_format_available: mock_clip_is_avail,
        get_clipboard_data: mock_clip_get_data,
        set_clipboard_data: mock_clip_set_data,
        global_alloc: mock_global_alloc,
        global_lock: mock_global_lock,
        global_unlock: mock_global_unlock,
        global_free: mock_global_free,
        global_size: mock_global_size,
    };
}

fn clip_code(st: services.ClipboardStatus) -> i32 {
    return st.code();
}

fn ofn_code(st: services.OpenFileStatus) -> i32 {
    return st.code();
}

// Test 4 (JL-01): Clipboard UTF-8/UTF-16 CJK+emoji roundtrip, over-1-MiB rejection BEFORE
// OpenClipboard/EmptyClipboard, empty/NUL handling, and error-path handle cleanup!
pub fn test_jl01_clipboard_roundtrip_budget_and_leak_safety() -> i32 {
    var mock = MockWin32Clipboard.new();
    let ops = make_mock_clipboard_ops(mock~);

    // 1. Initial empty clipboard returns NoTextFormat and closes cleanly.
    let r0 = services.win32_clipboard_read_utf8_with_ops(ops^, c_null());
    if r0.status.code() != clip_code(services.ClipboardStatus.NoTextFormat) { return 1; }
    if mock.open_calls != 1 || mock.close_calls != 1 || mock.is_open { return 2; }

    // 2. Write ASCII + CJK + supplementary emoji (surrogate pairs!) and read back.
    let sample = "Hello 中文 🚀🧪 Win32 CF_UNICODETEXT!";
    let w1 = services.win32_clipboard_write_utf8_with_ops(ops^, c_null(), sample);
    if !w1.is_ok() || w1.utf8_bytes != sample.len() { return 3; }
    if mock.open_calls != 2 || mock.close_calls != 2 || mock.empty_calls != 1 { return 4; }
    if mock.alloc_calls != 1 || mock.free_calls != 0 || mock.staging_alive { return 5; }

    let r1 = services.win32_clipboard_read_utf8_with_ops(ops^, c_null());
    if !r1.is_ok() || !bytes_eq(r1.text_utf8.as_slice(), sample) { return 6; }
    if mock.open_calls != 3 || mock.close_calls != 3 { return 7; }

    // 3. CRITICAL: Over-1-MiB write (1 MiB + 1 B = 1,048,577 B) MUST be rejected BEFORE
    //    calling OpenClipboard / EmptyClipboard so previous clipboard data is NEVER wiped!
    var huge = alloc_zeros(services.clipboard_max_utf8_bytes() + 1);
    let hs = huge.as_mut_slice();
    var hi: i64 = 0;
    while hi < hs.len() {
        hs[hi] = 65u8; // 'A'
        hi += 1;
    }
    let open_before = mock.open_calls;
    let empty_before = mock.empty_calls;
    let w_huge = services.win32_clipboard_write_utf8_with_ops(ops^, c_null(), huge.as_slice());
    if w_huge.status.code() != clip_code(services.ClipboardStatus.TooLarge) { return 8; }
    if mock.open_calls != open_before || mock.empty_calls != empty_before { return 9; }

    // Verify existing clipboard contents survived untouched!
    let r_after_huge = services.win32_clipboard_read_utf8_with_ops(ops^, c_null());
    if !r_after_huge.is_ok() || !bytes_eq(r_after_huge.text_utf8.as_slice(), sample) { return 10; }

    // 4. Error-path cleanup: GlobalLock failure -> frees HGLOBAL, closes clipboard, preserves data!
    mock.fail_lock = true;
    let free_before = mock.free_calls;
    let w_lock_fail = services.win32_clipboard_write_utf8_with_ops(ops^, c_null(), "lock-fail");
    mock.fail_lock = false;
    if w_lock_fail.status.code() != clip_code(services.ClipboardStatus.LockFailed) { return 11; }
    if mock.free_calls != free_before + 1 || mock.staging_alive || mock.is_open { return 12; }
    let r_after_lock = services.win32_clipboard_read_utf8_with_ops(ops^, c_null());
    if !r_after_lock.is_ok() || !bytes_eq(r_after_lock.text_utf8.as_slice(), sample) { return 13; }

    // 5. Error-path cleanup: SetClipboardData failure -> frees HGLOBAL & closes clipboard (no leak!).
    mock.fail_set_data = true;
    let free_before2 = mock.free_calls;
    let w_set_fail = services.win32_clipboard_write_utf8_with_ops(ops^, c_null(), "set-fail");
    mock.fail_set_data = false;
    if w_set_fail.status.code() != clip_code(services.ClipboardStatus.SetDataFailed) { return 14; }
    if mock.free_calls != free_before2 + 1 || mock.staging_alive || mock.is_open { return 15; }

    // 6. Empty string write & embedded NUL decode termination.
    let w_empty = services.win32_clipboard_write_utf8_with_ops(ops^, c_null(), "");
    if !w_empty.is_ok() || w_empty.utf16_bytes != 2 { return 16; }
    let r_empty = services.win32_clipboard_read_utf8_with_ops(ops^, c_null());
    if !r_empty.is_ok() || r_empty.text_utf8.len() != 0 { return 17; }

    let nul_u16: [u8; 10] = [65u8, 0u8, 66u8, 0u8, 0u8, 0u8, 67u8, 0u8, 0u8, 0u8];
    let (nst, ndec) = services.win32_clipboard_decode_utf16_bounded(nul_u16[0..10]^);
    if !nst.is_ok() || !bytes_eq(ndec.as_slice(), "AB") { return 18; }

    // 7. Portable DesktopClipboard in-memory mode + 1 MiB protection.
    var mem_clip = desktop.new_in_memory_clipboard();
    if !mem_clip.write_utf8("便携剪贴板🚀").is_ok() { return 19; }
    let mem_over = mem_clip.write_utf8(huge.as_slice());
    if mem_over.status.code() != clip_code(services.ClipboardStatus.TooLarge) { return 20; }
    let mem_rd = mem_clip.read_utf8();
    if !mem_rd.is_ok() || !bytes_eq(mem_rd.text_utf8.as_slice(), "便携剪贴板🚀") { return 21; }

    return 0;
}

// ============================================================================
// Mock Win64 OPENFILENAMEW Dialog for JL-01 Tests
// ============================================================================

struct MockFileDialogState {
    mode: i32, // 0 = select path, 1 = cancel, 2 = commdlg error
    commdlg_err: u32,
    observed_struct_size: u32,
    observed_flags: u32,
    observed_max_file: u32,
    observed_filter_index: u32,
    observed_has_title: bool,
    observed_has_filter: bool,
    selected_utf16: Vec<u8>,
}

fn mock_get_open_file_name_w(ctx: c_handle, ofn_ptr: c_handle) -> i32 {
    var c = ctx;
    var p = ofn_ptr;
    trust {
        let st = (c.^&.cast.<MockFileDialogState~&>()).*;
        let raw = (p.^&.cast.<u8^&>()).*;
        var copy_ofn = alloc_zeros(152);
        let dst = copy_ofn.as_mut_slice();
        var i: i64 = 0;
        while i < 152 {
            dst[i] = raw.add(usize(i)).*;
            i += 1;
        }
        let s = copy_ofn.as_slice();
        st.*.observed_struct_size = services.read_u32_le(s, services.ofn_off_struct_size());
        st.*.observed_flags = services.read_u32_le(s, services.ofn_off_flags());
        st.*.observed_max_file = services.read_u32_le(s, services.ofn_off_max_file());
        st.*.observed_filter_index = services.read_u32_le(s, services.ofn_off_filter_index());
        st.*.observed_has_title = services.read_u64_le(s, services.ofn_off_title()) != 0u64;
        st.*.observed_has_filter = services.read_u64_le(s, services.ofn_off_filter()) != 0u64;

        if st.*.mode != 0 {
            return 0;
        }
        let file_addr = services.read_u64_le(s, services.ofn_off_file());
        if file_addr == 0u64 {
            return 0;
        }
        let f_out = (file_addr.^&.cast.<u8~&>()).*;
        let src = st.*.selected_utf16.as_slice();
        let max_bytes = i64(st.*.observed_max_file) * 2;
        let copy_n = if src.len() <= max_bytes { src.len() } else { max_bytes };
        var k: i64 = 0;
        while k < copy_n {
            f_out.add(usize(k)).* = src[k];
            k += 1;
        }
        return 1;
    }
}

fn mock_comm_dlg_extended_error(ctx: c_handle) -> u32 {
    var c = ctx;
    trust {
        let st = (c.^&.cast.<MockFileDialogState^&>()).*;
        if st.*.mode == 1 {
            return 0u32;
        }
        return st.*.commdlg_err;
    }
}

// Test 5 (JL-01): OPENFILENAMEW 152-byte Win64 struct layout, double-NUL filter encoding,
// UTF-16 selected path decoding, and cancel vs error handling!
pub fn test_jl01_openfilenamew_152byte_layout_filters_and_dialog_flow() -> i32 {
    // 1. Verify exact 152-byte Win64 ABI layout & field offsets!
    if services.openfilenamew_win64_size() != 152 { return 1; }
    if services.ofn_off_struct_size() != 0 || services.ofn_off_hwnd_owner() != 8 { return 2; }
    if services.ofn_off_filter() != 24 || services.ofn_off_filter_index() != 44 { return 3; }
    if services.ofn_off_file() != 48 || services.ofn_off_max_file() != 56 { return 4; }
    if services.ofn_off_initial_dir() != 80 || services.ofn_off_title() != 88 { return 5; }
    if services.ofn_off_flags() != 96 || services.ofn_off_def_ext() != 104 { return 6; }
    if services.ofn_off_flags_ex() != 148 { return 7; }

    let raw_ofn = services.build_openfilenamew_win64_bytes(
        0x1122334455667788u64,
        0x10002000u64,
        2u32,
        0x30004000u64,
        4096u32,
        0x50006000u64,
        0x70008000u64,
        services.ofn_default_open_flags(),
        0x9000A000u64,
    );
    let os = raw_ofn.as_slice();
    if os.len() != 152 { return 8; }
    if services.read_u32_le(os, 0) != 152u32 { return 9; }
    if services.read_u64_le(os, 8) != 0x1122334455667788u64 { return 10; }
    if services.read_u64_le(os, 24) != 0x10002000u64 { return 11; }
    if services.read_u32_le(os, 44) != 2u32 { return 12; }
    if services.read_u64_le(os, 48) != 0x30004000u64 { return 13; }
    if services.read_u32_le(os, 56) != 4096u32 { return 14; }
    if services.read_u64_le(os, 80) != 0x50006000u64 { return 15; }
    if services.read_u64_le(os, 88) != 0x70008000u64 { return 16; }
    if services.read_u32_le(os, 96) != services.ofn_default_open_flags() { return 17; }
    if services.read_u64_le(os, 104) != 0x9000A000u64 { return 18; }

    // 2. Verify UTF-16LE filter double-NUL termination!
    var req = desktop.new_open_file_request("打开 JSONL 日志");
    req.add_filter("JSONL (*.jsonl)", "*.jsonl");
    req.add_filter("All Files (*.*)", "*.*");
    req.set_default_ext("jsonl");

    let enc_f = services.encode_file_dialog_filters_utf16_le(req.filters.as_slice());
    let fs = enc_f.as_slice();
    // Must end with DOUBLE NUL (4 zero bytes = two UTF-16 0x0000 code units).
    if fs.len() < 8 { return 19; }
    let n = fs.len();
    if fs[n - 4] != 0u8 || fs[n - 3] != 0u8 || fs[n - 2] != 0u8 || fs[n - 1] != 0u8 { return 20; }
    // First segment before NUL must decode to "JSONL (*.jsonl)".
    if !bytes_eq(services.decode_openfilenamew_selected_path(fs).as_slice(), "JSONL (*.jsonl)") {
        return 21;
    }

    // 3. Full mock GetOpenFileNameW flow: Selected (CJK + emoji path), Cancelled, DialogError.
    var mock_dlg = MockFileDialogState {
        mode: 0,
        commdlg_err: 0u32,
        observed_struct_size: 0u32,
        observed_flags: 0u32,
        observed_max_file: 0u32,
        observed_filter_index: 0u32,
        observed_has_title: false,
        observed_has_filter: false,
        selected_utf16: services.encode_utf16_le_nul_service("C:\\工作目录\\trace_🚀.jsonl"),
    };
    var dlg_ctx = c_null();
    trust {
        let p = mock_dlg.~&;
        dlg_ctx = (p.^&.cast.<c_handle>()).*;
    }
    let dlg_ops = services.Win32FileDialogOps {
        ctx: dlg_ctx,
        get_open_file_name_w: mock_get_open_file_name_w,
        comm_dlg_extended_error: mock_comm_dlg_extended_error,
    };

    let sel = services.open_file_dialog_with_ops(dlg_ops^, c_null(), req^);
    if !sel.status.is_selected() || sel.commdlg_error != 0u32 { return 22; }
    if !bytes_eq(sel.path_utf8.as_slice(), "C:\\工作目录\\trace_🚀.jsonl") { return 23; }
    if mock_dlg.observed_struct_size != 152u32 || mock_dlg.observed_max_file != 4096u32 { return 24; }
    if !mock_dlg.observed_has_title || !mock_dlg.observed_has_filter { return 25; }

    // Cancel path
    mock_dlg.mode = 1;
    let can = services.open_file_dialog_with_ops(dlg_ops^, c_null(), req^);
    if !can.status.is_cancelled() || can.commdlg_error != 0u32 || can.path_utf8.len() != 0 {
        return 26;
    }

    // CommDlgExtendedError path (0x3003 = FNERR_BUFFERTOOSMALL)
    mock_dlg.mode = 2;
    mock_dlg.commdlg_err = 0x3003u32;
    let derr = services.open_file_dialog_with_ops(dlg_ops^, c_null(), req^);
    if derr.status.code() != ofn_code(services.OpenFileStatus.DialogError) || derr.commdlg_error != 0x3003u32 {
        return 27;
    }
    return 0;
}

// Test 6 (JL-01): WM_GETMINMAXINFO logical-to-physical DPI min-size clamping at 100%/125%/150%/200%.
pub fn test_jl01_wm_getminmaxinfo_dpi_min_size_clamping() -> i32 {
    if desktop.wm_getminmaxinfo() != 36 { return 1; }

    // Verify DesktopWindowConfig non-breaking defaults (0 = unconstrained) + setters.
    var cfg = desktop.DesktopWindowConfig.default_desktop("MinSize Test");
    if cfg.min_logical_width != 0 || cfg.min_logical_height != 0 || cfg.accept_drop_files {
        return 2;
    }
    cfg.set_min_logical_size(640, 420);
    cfg.set_accept_drop_files(true);
    if cfg.min_logical_width != 640 || cfg.min_logical_height != 420 || !cfg.accept_drop_files {
        return 3;
    }

    // Unconstrained (0, 0) must not mutate MINMAXINFO buffer.
    var mmi0 = alloc_zeros(services.minmaxinfo_win64_size());
    if services.apply_minmaxinfo_bytes(mmi0.as_mut_slice(), 0, 0, 96u32, 16, 39) { return 4; }

    // 100% DPI (96): 640x420 logical + (16, 39) non-client -> 656x459 physical
    var mmi100 = alloc_zeros(40);
    if !services.apply_minmaxinfo_bytes(mmi100.as_mut_slice(), 640, 420, 96u32, 16, 39) { return 5; }
    if services.read_i32_le(mmi100.as_slice(), 24) != 656 || services.read_i32_le(mmi100.as_slice(), 28) != 459 {
        return 6;
    }

    // 125% DPI (120): 640*1.25=800, 420*1.25=525 + (16, 39) -> 816x564 physical
    var mmi125 = alloc_zeros(40);
    if !services.apply_minmaxinfo_bytes(mmi125.as_mut_slice(), 640, 420, 120u32, 16, 39) { return 7; }
    if services.read_i32_le(mmi125.as_slice(), 24) != 816 || services.read_i32_le(mmi125.as_slice(), 28) != 564 {
        return 8;
    }

    // 150% DPI (144): 640*1.5=960, 420*1.5=630 + (16, 39) -> 976x669 physical
    var mmi150 = alloc_zeros(40);
    if !services.apply_minmaxinfo_bytes(mmi150.as_mut_slice(), 640, 420, 144u32, 16, 39) { return 9; }
    if services.read_i32_le(mmi150.as_slice(), 24) != 976 || services.read_i32_le(mmi150.as_slice(), 28) != 669 {
        return 10;
    }

    // 200% DPI (192) with 0 non-client pad via lib.zil re-export: 1280x840 physical
    let (w200, h200) = desktop.compute_min_track_size_px(640, 420, 192u32, 0, 0);
    if w200 != 1280 || h200 != 840 { return 11; }
    return 0;
}

// ============================================================================
// Mock Shell32 HDROP for JL-01 WM_DROPFILES Tests
// ============================================================================

struct MockShellDropState {
    files_utf16: Vec<Vec<u8>>,
    finish_calls: i64,
}

fn mock_drag_query_file_w(
    ctx: c_handle,
    _hdrop: c_handle,
    index: u32,
    buf: c_handle,
    cch: u32,
) -> u32 {
    var c = ctx;
    trust {
        let st = (c.^&.cast.<MockShellDropState^&>()).*;
        let fs = st.*.files_utf16.as_slice();
        if index == services.drag_query_file_count_index() {
            return u32(fs.len());
        }
        let idx = i64(index);
        if idx < 0 || idx >= fs.len() {
            return 0u32;
        }
        let item = fs[idx].as_slice();
        // Exclude trailing NUL code unit in length report, matching Win32 DragQueryFileW semantics!
        let chars_no_nul = if item.len() >= 2 { (item.len() - 2) / 2 } else { 0 };
        if buf == c_null() || cch == 0u32 {
            return u32(chars_no_nul);
        }
        var b = buf;
        let dst = (b.^&.cast.<u8~&>()).*;
        let max_copy_bytes = i64(cch) * 2;
        let copy_bytes = if item.len() <= max_copy_bytes { item.len() } else { max_copy_bytes };
        var k: i64 = 0;
        while k < copy_bytes {
            dst.add(usize(k)).* = item[k];
            k += 1;
        }
        return u32(chars_no_nul);
    }
}

fn mock_drag_finish(ctx: c_handle, _hdrop: c_handle) {
    var c = ctx;
    trust {
        let st = (c.^&.cast.<MockShellDropState~&>()).*;
        st.*.finish_calls += 1;
    }
}

// Test 7 (JL-01): WM_DROPFILES UTF-16LE CJK+emoji decoding, FIFO queue, DragFinish cleanup,
// and DesktopInputEvent.Wake / DropFile tags!
pub fn test_jl01_wm_dropfiles_decode_queue_and_event_tags() -> i32 {
    if desktop.wm_dropfiles() != 563 || desktop.wm_app_dropfiles() != 32775 { return 1; }

    var files: Vec<Vec<u8>> = Vec.new();
    files.push(services.encode_utf16_le_nul_service("D:\\日志\\session_1.jsonl"));
    files.push(services.encode_utf16_le_nul_service("D:\\logs\\🚀_run2.jsonl"));

    var mock_drop = MockShellDropState {
        files_utf16: files,
        finish_calls: 0,
    };
    var ctx_h = c_null();
    var fake_hdrop = c_null();
    let tag: u64 = 0x5555u64;
    trust {
        let p = mock_drop.~&;
        ctx_h = (p.^&.cast.<c_handle>()).*;
        fake_hdrop = (tag.^&.cast.<c_handle>()).*;
    }
    let ops = services.Win32ShellDropOps {
        ctx: ctx_h,
        drag_query_file_w: mock_drag_query_file_w,
        drag_finish: mock_drag_finish,
    };

    var q = services.Win32DropFileQueue.new();
    let added = services.extract_dropped_files_with_ops(ops^, fake_hdrop, q~);
    if added != 2 || q.len() != 2 || mock_drop.finish_calls != 1 { return 2; }

    let drained = q.drain_all();
    if !q.is_empty() || drained.len() != 2 { return 3; }
    let ds = drained.as_slice();
    if !bytes_eq(ds[0].as_slice(), "D:\\日志\\session_1.jsonl") { return 4; }
    if !bytes_eq(ds[1].as_slice(), "D:\\logs\\🚀_run2.jsonl") { return 5; }

    // 0-file drop MUST still invoke DragFinish(hdrop)!
    mock_drop.files_utf16.clear();
    let added0 = services.extract_dropped_files_with_ops(ops^, fake_hdrop, q~);
    if added0 != 0 || mock_drop.finish_calls != 2 { return 6; }

    // Verify re-exported decode helper and new DesktopInputEvent tags (Wake=13, DropFile=14).
    let direct = desktop.decode_dropped_file_utf16(
        services.encode_utf16_le_nul_service("E:\\中文路径\\a.jsonl").as_slice(),
    );
    if !bytes_eq(direct.as_slice(), "E:\\中文路径\\a.jsonl") { return 7; }

    let ev_wake = desktop.DesktopInputEvent.Wake;
    let ev_drop = desktop.DesktopInputEvent.DropFile(direct);
    if desktop.desktop_input_event_tag(ev_wake^) != 13 { return 8; }
    if desktop.desktop_input_event_tag(ev_drop^) != 14 { return 9; }
    return 0;
}
