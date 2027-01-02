// Cross-platform unit tests for `packages/zui_win32_desktop` (runs on Linux AND Windows!).
// Verifies DesktopWindowConfig, DesktopInputEvent, DesktopFrameStats, BGRA32 top-down DIB
// packing, DPI coordinate transforms, UTF-16 surrogate pair decoding, VK key translation,
// and the reusable SmokeScriptRunner.

import lib as desktop;
import zui_abi;
import zui_2d;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

// Test 1: DesktopWindowConfig defaults, min-size clamping, and smoke/PPM setters.
pub fn test_desktop_window_config_and_clamping() -> i32 {
    var cfg = desktop.DesktopWindowConfig.default_desktop("ZUI 桌面应用");
    if cfg.initial_width != 1024 || cfg.initial_height != 680 { return 1; }
    if cfg.min_width != 640 || cfg.min_height != 420 { return 2; }
    if cfg.smoke_hwnd { return 3; }
    if cfg.out_ppm_path.len() != 0 { return 4; }
    if cfg.clamped_width(400) != 640 || cfg.clamped_width(1280) != 1280 { return 5; }
    if cfg.clamped_height(200) != 420 || cfg.clamped_height(800) != 800 { return 6; }

    cfg.set_min_size(500, 320);
    cfg.set_smoke_hwnd(true);
    cfg.set_out_ppm_path("out/frame.ppm");
    cfg.set_dpi_scale_override(1.5);
    if cfg.min_width != 500 || cfg.min_height != 320 { return 7; }
    if !cfg.smoke_hwnd { return 8; }
    if !bytes_eq(cfg.out_ppm_path.as_slice(), "out/frame.ppm") { return 9; }
    if cfg.dpi_scale_override != 1.5 { return 10; }
    if desktop.parse_dpi_test_scale_arg("1.0") != 1.0 { return 11; }
    if desktop.parse_dpi_test_scale_arg("125%") != 1.25 { return 12; }
    if desktop.parse_dpi_test_scale_arg("1.5") != 1.5 { return 13; }
    if desktop.parse_dpi_test_scale_arg("150") != 1.5 { return 14; }
    if desktop.parse_dpi_test_scale_arg("bad") != 0.0 { return 15; }
    return 0;
}

// Test 2: SoftwareSurface -> top-down BGRA32 DIB packing (bi_height < 0, exact byte order).
pub fn test_pack_surface_to_win32_bgra32() -> i32 {
    var surf = zui_2d.SoftwareSurface.new(4, 3, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    // Fill with pure sRGB red (R=255, G=0, B=0, A=255) -> BGRA must be [0, 0, 255, 255]!
    let red_lin = zui_abi.LinearRgba.from_straight(1.0f32, 0.0f32, 0.0f32, 1.0f32);
    surf.clear(red_lin);

    // Paint pixel (1, 0) pure sRGB blue (R=0, G=0, B=255, A=255) -> BGRA [255, 0, 0, 255].
    let blue_lin = zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 1.0f32, 1.0f32);
    surf.set_linear(1, 0, blue_lin);

    let dib = desktop.pack_surface_to_win32_bgra32(surf^);
    if !dib.is_valid_top_down() { return 1; }
    if dib.bi_width != 4 || dib.bi_height != -3 { return 2; }
    if dib.bi_bit_count != 32u16 || dib.bi_compression != 0u32 { return 3; }
    if dib.bgra_bytes.len() != 48 { return 4; }
    if dib.checksum == 0u64 { return 5; }

    let b = dib.bgra_bytes.as_slice();
    // Pixel (0, 0): red -> B=0, G=0, R=255, A=255
    if b[0] != 0u8 || b[1] != 0u8 || b[2] != 255u8 || b[3] != 255u8 { return 6; }
    // Pixel (1, 0): blue -> B=255, G=0, R=0, A=255
    if b[4] != 255u8 || b[5] != 0u8 || b[6] != 0u8 || b[7] != 255u8 { return 7; }
    return 0;
}

// Test 3: DPI scale & client_px_to_logical / logical_to_client_px round-trips (96, 120, 144, 192 DPI).
pub fn test_dpi_and_coordinate_transforms() -> i32 {
    if desktop.dpi_to_scale(96u32) != 1.0 { return 1; }
    if desktop.dpi_to_scale(120u32) != 1.25 { return 2; }
    if desktop.dpi_to_scale(144u32) != 1.5 { return 3; }
    if desktop.dpi_to_scale(192u32) != 2.0 { return 4; }
    if desktop.dpi_to_scale(0u32) != 1.0 { return 5; }

    let p = desktop.client_px_to_logical(150, 300, 1.5);
    if p.x != 100.0 || p.y != 200.0 { return 6; }

    let (px, py) = desktop.logical_to_client_px(100.0, 200.0, 1.25);
    if px != 125 || py != 250 { return 7; }

    let sz = desktop.client_size_to_logical(1920, 1080, 1.5);
    if sz.w != 1280.0 || sz.h != 720.0 { return 8; }

    // Signed lparam unpack handles negative coordinates during mouse drag outside client rect.
    let lp = desktop.pack_lparam_xy(-12, 45);
    let (ux, uy) = desktop.unpack_lparam_signed_xy(lp);
    if ux != -12 || uy != 45 { return 9; }
    return 0;
}

// Test 4: UTF-16LE encoder & UTF-16 surrogate-pair WM_CHAR decoder (ASCII + CJK + supplementary emoji).
pub fn test_utf16_surrogate_decoder_and_encoder() -> i32 {
    var dec = desktop.Utf16SurrogateDecoder.new();

    // Control char ignored
    dec.feed_utf16_unit(13u32) match {
        Option.None() => {}
        Option.Some(_) => { return 1; }
    };

    // ASCII 'Z' (0x005A)
    dec.feed_utf16_unit(90u32) match {
        Option.Some(b) => { if !bytes_eq(b.as_slice(), "Z") { return 2; } }
        Option.None() => { return 3; }
    };

    // CJK '中' (U+4E2D = 20013)
    dec.feed_utf16_unit(20013u32) match {
        Option.Some(b) => { if !bytes_eq(b.as_slice(), "中") { return 4; } }
        Option.None() => { return 5; }
    };

    // Supplementary U+1F680 '🚀' -> UTF-16 surrogate pair 0xD83D (55357), 0xDE80 (56960)
    dec.feed_utf16_unit(55357u32) match {
        Option.None() => {}
        Option.Some(_) => { return 6; }
    };
    dec.feed_utf16_unit(56960u32) match {
        Option.Some(b) => {
            let s = b.as_slice();
            // UTF-8 for U+1F680 is F0 9F 9A 80 (240, 159, 154, 128)
            if s.len() != 4 || s[0] != 240u8 || s[1] != 159u8 || s[2] != 154u8 || s[3] != 128u8 {
                return 7;
            }
        }
        Option.None() => { return 8; }
    };

    // Unpaired low surrogate safely ignored
    dec.feed_utf16_unit(56960u32) match {
        Option.None() => {}
        Option.Some(_) => { return 9; }
    };

    // UTF-16LE encoding of "中A" -> 2D 4E 41 00 00 00 (6 bytes)
    let w = desktop.encode_utf16_le_nul("中A");
    let ws = w.as_slice();
    if ws.len() != 6 { return 10; }
    if ws[0] != 45u8 || ws[1] != 78u8 || ws[2] != 65u8 || ws[3] != 0u8 || ws[4] != 0u8 || ws[5] != 0u8 {
        return 11;
    }
    return 0;
}

// Test 5: Win32 VK translation, DesktopInputEvent tags, DesktopFrameStats, and SmokeScriptRunner.
pub fn test_key_translation_stats_and_smoke_runner() -> i32 {
    let mods = zui_abi.Modifiers.none();
    let (ke_esc, _) = desktop.translate_vk_to_key_event(27, 1, true, mods, 100u64);
    let is_cancel = ke_esc.intent match { zui_abi.KeyIntent.Cancel => true, _ => false };
    if !is_cancel || !ke_esc.pressed { return 1; }

    let (ke_down, _) = desktop.translate_vk_to_key_event(40, 1, true, mods, 200u64);
    let is_down = ke_down.intent match { zui_abi.KeyIntent.ArrowDown => true, _ => false };
    if !is_down { return 2; }

    let ev_close = desktop.DesktopInputEvent.CloseRequested;
    if desktop.desktop_input_event_tag(ev_close^) != 8 { return 3; }

    var stats = desktop.DesktopFrameStats.new(1024, 680, 1.25);
    stats.record_present(1024, 680, 1.25, 2u64, 5u64);
    stats.record_idle_wait();
    stats.mark_clean_shutdown();
    if stats.frames_presented != 1u64 || stats.layout_runs != 2u64 || stats.style_evals != 5u64 { return 4; }
    if stats.idle_waits != 1u64 || !stats.clean_shutdown { return 5; }

    var runner = desktop.SmokeScriptRunner.new();
    runner.push(desktop.SmokeStep.click(1u64, "select_item", 180.0, 210.0));
    runner.push(desktop.SmokeStep.press_vk(2u64, "esc_modal", 27));
    runner.push(desktop.SmokeStep.close(3u64, "close_hwnd"));
    if runner.total_steps() != 3 || runner.is_complete() { return 6; }
    if runner.has_due_step(0u64) { return 7; }
    if !runner.has_due_step(1u64) { return 8; }

    runner.peek_due_action(1u64) match {
        Option.Some(desktop.SmokeAction.ClickLogical(x, y)) => {
            if x != 180.0 || y != 210.0 { return 9; }
        }
        _ => { return 10; }
    };
    runner.advance();
    runner.advance();
    runner.advance();
    if !runner.is_complete() || runner.dispatched_count != 3 { return 11; }
    return 0;
}

// Test 6: Win32 IME UTF-16LE buffer decoder, GCS_CURSORPOS mapping, event tags, and IME caret metadata.
pub fn test_ime_utf16_decoding_cursor_mapping_and_events() -> i32 {
    // Encode "中文A🚀" to UTF-16LE (with NUL) and decode back -> must round-trip losslessly!
    let utf16 = desktop.encode_utf16_le_nul("中文A🚀");
    let decoded = desktop.decode_utf16_le_bytes(utf16.as_slice());
    if !bytes_eq(decoded.as_slice(), "中文A🚀") { return 1; }

    // GCS_CURSORPOS mapping:
    //   unit 0 -> byte 0
    //   unit 1 ('中') -> byte 3
    //   unit 2 ('文') -> byte 6
    //   unit 3 ('A') -> byte 7
    //   unit 5 ('🚀', 2 UTF-16 units) -> byte 11
    if desktop.utf16_units_to_utf8_byte_offset(utf16.as_slice(), 0) != 0 { return 2; }
    if desktop.utf16_units_to_utf8_byte_offset(utf16.as_slice(), 1) != 3 { return 3; }
    if desktop.utf16_units_to_utf8_byte_offset(utf16.as_slice(), 2) != 6 { return 4; }
    if desktop.utf16_units_to_utf8_byte_offset(utf16.as_slice(), 3) != 7 { return 5; }
    if desktop.utf16_units_to_utf8_byte_offset(utf16.as_slice(), 5) != 11 { return 6; }

    let ev_pre = desktop.DesktopInputEvent.ImePreedit(desktop.decode_utf16_le_bytes(utf16.as_slice()), 6);
    let ev_com = desktop.DesktopInputEvent.ImeCommit(desktop.decode_utf16_le_bytes(utf16.as_slice()));
    let ev_can = desktop.DesktopInputEvent.ImeCancel;
    if desktop.desktop_input_event_tag(ev_pre^) != 10 { return 7; }
    if desktop.desktop_input_event_tag(ev_com^) != 11 { return 8; }
    if desktop.desktop_input_event_tag(ev_can^) != 12 { return 9; }

    // Verify Win32 IME constants
    if desktop.wm_ime_startcomposition() != 269 || desktop.wm_ime_endcomposition() != 270 || desktop.wm_ime_composition() != 271 {
        return 10;
    }
    if desktop.gcs_compstr() != 8u32 || desktop.gcs_cursorpos() != 128u32 || desktop.gcs_resultstr() != 2048u32 {
        return 11;
    }
    if desktop.cfs_point() != 2u32 || desktop.gwlp_userdata() != -21 {
        return 12;
    }

    var surf = zui_2d.SoftwareSurface.new(8, 8, 1.0, zui_abi.SurfaceId.new(1u64, 1u64));
    var rout = desktop.DesktopRenderOutput.new(surf, 1u64, 1u64);
    if rout.ime_caret_active { return 13; }
    rout.set_ime_caret(true, 142.5, 88.0);
    if !rout.ime_caret_active || rout.ime_caret_x != 142.5 || rout.ime_caret_y != 88.0 { return 14; }
    return 0;
}

// Test 7: Ordered FIFO Win32ImeEventQueue preserves burst commits and >1024B UTF-16LE strings without truncation.
pub fn test_ime_fifo_queue_burst_and_large_utf16_no_truncation() -> i32 {
    var q = desktop.Win32ImeEventQueue.new();
    if !q.is_empty() || q.len() != 0 { return 1; }

    // 1. Rapid back-to-back commits + preedit + cancel BEFORE message pump drains -> strict FIFO order!
    let c1 = desktop.encode_utf16_le_nul("第一段中文");
    let c2 = desktop.encode_utf16_le_nul("第二段中文");
    let p1 = desktop.encode_utf16_le_nul("pinyin");
    if !q.push_commit_utf16(c1.as_slice()[0..(c1.len() - 2)]^) { return 2; }
    if !q.push_commit_utf16(c2.as_slice()[0..(c2.len() - 2)]^) { return 3; }
    if !q.push_preedit_utf16(p1.as_slice()[0..(p1.len() - 2)]^, 3) { return 4; }
    q.push_cancel();
    if q.len() != 4 { return 5; }

    let drained = q.drain_all();
    if !q.is_empty() || drained.len() != 4 { return 6; }

    let ds = drained.as_slice();
    if ds[0].kind != 0 || !bytes_eq(ds[0].text_utf8.as_slice(), "第一段中文") { return 7; }
    if ds[1].kind != 0 || !bytes_eq(ds[1].text_utf8.as_slice(), "第二段中文") { return 8; }
    if ds[2].kind != 1 || !bytes_eq(ds[2].text_utf8.as_slice(), "pinyin") || ds[2].cursor_byte != 3 { return 9; }
    if ds[3].kind != 2 { return 10; }
    let ev0 = ds[0].to_desktop_event();
    let ev2 = ds[2].to_desktop_event();
    let ev3 = ds[3].to_desktop_event();
    if desktop.desktop_input_event_tag(ev0^) != 11 { return 11; }
    if desktop.desktop_input_event_tag(ev2^) != 10 { return 12; }
    if desktop.desktop_input_event_tag(ev3^) != 12 { return 13; }

    // 2. Large >1024-byte UTF-16LE commit (800 Chinese characters = 1600 UTF-16LE bytes = 2400 UTF-8 bytes)
    var big_utf8: Vec<u8> = Vec.new();
    var rep: i64 = 0;
    while rep < 200 {
        let chunk = "中文字体"; // 4 CJK chars = 12 UTF-8 bytes = 8 UTF-16LE bytes
        var ci: i64 = 0;
        while ci < chunk.len() {
            big_utf8.push(chunk[ci]);
            ci += 1;
        }
        rep += 1;
    }
    let big_u16 = desktop.encode_utf16_le_nul(big_utf8.as_slice());
    let big_u16_len = big_u16.len() - 2; // 1600 bytes (> 1024!)
    if big_u16_len != 1600 { return 14; }
    if !q.push_commit_utf16(big_u16.as_slice()[0..big_u16_len]^) { return 15; }

    let drained2 = q.drain_all();
    if drained2.len() != 1 { return 16; }
    if drained2.as_slice()[0].kind != 0 || !bytes_eq(drained2.as_slice()[0].text_utf8.as_slice(), big_utf8.as_slice()) {
        return 17;
    }
    return 0;
}

