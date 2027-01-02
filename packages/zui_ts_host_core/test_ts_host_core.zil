// Platform-neutral unit tests for `packages/zui_ts_host_core`:
// - Dynamic `system_glyph_backend` & `system_glyphs` reporting (ZERO hardcoded values!)
// - Real desktop text editing parity: mid-string CJK selection replacement, Home/End/Delete/Backspace
// - IME preedit -> cancel -> commit lifecycle
// - Cross-binding / reused-node_id isolation with active IME preedit & unacked edits

import lib as host_core;
import zui_text;

fn bytes_contains(hay: [u8]^, needle: [u8]^) -> bool {
    if needle.len() == 0 { return true; }
    if hay.len() < needle.len() { return false; }
    var i: i64 = 0;
    while i + needle.len() <= hay.len() {
        var eq = true;
        var k: i64 = 0;
        while k < needle.len() {
            if hay[i + k] != needle[k] {
                eq = false;
                break;
            }
            k += 1;
        }
        if eq { return true; }
        i += 1;
    }
    return false;
}

fn mock_sys_has_glyph(ctx: c_handle, face_slot: u32, cp: u32) -> i32 {
    let _ = ctx;
    if face_slot == 0u32 && cp >= 0x0020u32 {
        return 1;
    }
    return 0;
}

fn mock_sys_measure_and_rasterize(
    ctx: c_handle,
    face_slot: u32,
    cp: u32,
    px_size: u32,
    out_metrics_h: c_handle,
    out_alpha_h: c_handle,
    out_alpha_cap: i64,
) -> i32 {
    let _ = ctx;
    if face_slot != 0u32 || cp < 0x0020u32 || out_metrics_h == c_null() {
        return zui_text.system_glyph_not_found();
    }
    let w: u32 = if px_size > 12u32 { 8u32 } else { 6u32 };
    let h: u32 = if px_size > 12u32 { 10u32 } else { 8u32 };
    let needed = i64(w) * i64(h);
    var m = zui_text.SystemGlyphMetrics.zero();
    m.valid = 1u32;
    m.width = w;
    m.height = h;
    m.bearing_x = 1;
    m.bearing_y = i32(h) - 1;
    m.advance_px_q6 = i32(w + 2u32) * 64;
    m.ascent_px_q6 = i32(h) * 64;
    m.descent_px_q6 = 128;
    m.line_height_px_q6 = i32(h + 3u32) * 64;
    m.needed_bytes = needed;
    trust {
        var mh = out_metrics_h;
        let mp = (mh.^&.cast.<zui_text.SystemGlyphMetrics~&>()).*;
        mp.* = m;
    }
    if out_alpha_h == c_null() || out_alpha_cap <= 0 {
        return zui_text.system_glyph_ok();
    }
    if out_alpha_cap < needed {
        return zui_text.system_glyph_buffer_too_small();
    }
    trust {
        var ah = out_alpha_h;
        let ptr = (ah.^&.cast.<u8~&>()).*;
        var k: i64 = 0;
        while k < needed {
            ptr.add(usize(k)).* = 220u8;
            k += 1;
        }
    }
    return zui_text.system_glyph_ok();
}

fn mount_input_host(fonts: zui_text.FontRegistry, initial_val: [u8]^) -> host_core.TsNativeHost {
    var host = host_core.TsNativeHost.new_with_fonts(600.0, 400.0, fonts);
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":0,\"next_rev\":1,\"handler_gen\":1,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":1,\"tag\":\"Section\",\"file_id\":1,\"line\":1,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"settings_root\",\"file_id\":1,\"line\":2,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"Panel col p-16 gap-10\",\"file_id\":1,\"line\":3,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":560.0,\"file_id\":1,\"line\":4,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":5,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":10,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":11,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"搜索关键字\",\"file_id\":1,\"line\":12,\"col\":1}");
    var val_cmd: Vec<u8> = Vec.new();
    host_core.push_bytes(val_cmd~, "{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"");
    host_core.push_bytes(val_cmd~, initial_val);
    host_core.push_bytes(val_cmd~, "\",\"file_id\":1,\"line\":13,\"col\":1}");
    let _ = host.handle_line(val_cmd.as_slice());
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":14,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":15,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":501}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    let _ = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    return host;
}

#[test]
pub fn test_ts_host_core_dynamic_system_glyph_backend_reporting() -> i32 {
    // 1. Procedural fallback FontRegistry MUST report system_glyph_backend=false & system_glyphs=false
    var host_proc = mount_input_host(zui_text.FontRegistry.with_procedural_fallback(), "渲染ABC");
    let (_, r_proc) = host_proc.handle_line("{\"cmd\":\"RENDER\"}");
    if !bytes_contains(r_proc.as_slice(), "\"freetype\":false") { return 1; }
    if !bytes_contains(r_proc.as_slice(), "\"system_glyph_backend\":false") { return 2; }
    if !bytes_contains(r_proc.as_slice(), "\"system_glyphs\":false") { return 3; }

    // 2. Registered external SystemGlyphBackend (Win32 GDI32 interface) MUST dynamically report true!
    var reg_sys = zui_text.FontRegistry.new(true);
    let backend = trust {
        zui_text.SystemGlyphBackend.new(
            c_null(),
            c_callback(mock_sys_measure_and_rasterize),
            c_callback(mock_sys_has_glyph),
            Option.<extern "C" fn(c_handle) -> ()>.None(),
        )
    };
    reg_sys.set_system_glyph_backend(backend);
    let f0 = reg_sys.register_external_system_font("Segoe UI", 400u16, false, 0u32);
    reg_sys.add_fallback(f0);

    var host_sys = mount_input_host(reg_sys, "渲染ABC");
    let (_, r_sys) = host_sys.handle_line("{\"cmd\":\"RENDER\"}");
    if !bytes_contains(r_sys.as_slice(), "\"freetype\":false") { return 4; }
    if !bytes_contains(r_sys.as_slice(), "\"system_glyph_backend\":true") { return 5; }
    if !bytes_contains(r_sys.as_slice(), "\"system_glyphs\":true") { return 6; }
    return 0;
}

#[test]
pub fn test_ts_host_core_cjk_selection_replace_home_end_delete_backspace() -> i32 {
    var host = mount_input_host(zui_text.FontRegistry.with_procedural_fallback(), "渲新染");

    // End -> byte 9 (char 3)
    let (_, k_end1) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"End\",\"shift\":false}");
    if !bytes_contains(k_end1.as_slice(), "\"accepted\":true") { return 1; }
    if !bytes_contains(k_end1.as_slice(), "\"mutated\":false") { return 2; }
    if !bytes_contains(k_end1.as_slice(), "\"start_byte\":9,\"end_byte\":9,\"char_start\":3,\"char_end\":3") { return 3; }

    // 2x Shift+ArrowLeft selects "新染" (bytes 3..9, chars 1..3 normalized!)
    let (_, k_sl1) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"ArrowLeft\",\"shift\":true}");
    if !bytes_contains(k_sl1.as_slice(), "\"start_byte\":6,\"end_byte\":9,\"char_start\":2,\"char_end\":3") { return 4; }
    let (_, k_sl2) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"ArrowLeft\",\"shift\":true}");
    if !bytes_contains(k_sl2.as_slice(), "\"start_byte\":3,\"end_byte\":9,\"char_start\":1,\"char_end\":3") { return 5; }

    // Replace selected Chinese range "新染" with "引擎" -> "渲引擎", caret byte 9 (char 3)
    let (_, rep) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"引擎\"}");
    if !bytes_contains(rep.as_slice(), "\"value\":\"渲引擎\"") { return 6; }
    if !bytes_contains(rep.as_slice(), "\"start_byte\":9,\"end_byte\":9,\"char_start\":3,\"char_end\":3") { return 7; }

    // Home -> byte 0 (char 0), insert ASCII prefix "Z2-" -> "Z2-渲引擎", caret byte 3 (char 3)
    let (_, k_home) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"Home\",\"shift\":false}");
    if !bytes_contains(k_home.as_slice(), "\"start_byte\":0,\"end_byte\":0,\"char_start\":0,\"char_end\":0") { return 8; }
    let (_, ins) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"Z2-\"}");
    if !bytes_contains(ins.as_slice(), "\"value\":\"Z2-渲引擎\"") { return 9; }
    if !bytes_contains(ins.as_slice(), "\"start_byte\":3,\"end_byte\":3,\"char_start\":3,\"char_end\":3") { return 10; }

    // Forward Delete at byte 3 deletes full 3-byte UTF-8 '渲' -> "Z2-引擎", caret stays byte 3 (char 3)
    let (_, k_del) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"Delete\",\"shift\":false}");
    if !bytes_contains(k_del.as_slice(), "\"mutated\":true") { return 11; }
    if !bytes_contains(k_del.as_slice(), "\"value\":\"Z2-引擎\"") { return 12; }
    if !bytes_contains(k_del.as_slice(), "\"start_byte\":3,\"end_byte\":3,\"char_start\":3,\"char_end\":3") { return 13; }

    // End -> byte 9 (char 5), Backspace deletes full 3-byte UTF-8 '擎' -> "Z2-引", caret byte 6 (char 4)
    let (_, k_end2) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"End\",\"shift\":false}");
    if !bytes_contains(k_end2.as_slice(), "\"start_byte\":9,\"end_byte\":9,\"char_start\":5,\"char_end\":5") { return 14; }
    let (_, k_bs) = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"Backspace\",\"shift\":false}");
    if !bytes_contains(k_bs.as_slice(), "\"mutated\":true") { return 15; }
    if !bytes_contains(k_bs.as_slice(), "\"value\":\"Z2-引\"") { return 16; }
    if !bytes_contains(k_bs.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":4,\"char_end\":4") { return 17; }

    if host.tree_rebuilds != 1u64 { return 18; }
    return 0;
}

#[test]
pub fn test_ts_host_core_ime_preedit_cancel_commit_and_binding_isolation() -> i32 {
    var host = mount_input_host(zui_text.FontRegistry.with_procedural_fallback(), "Z2-引");
    let _ = host.handle_line("{\"cmd\":\"KEY_EDIT\",\"key\":\"filter_input\",\"edit_key\":\"End\",\"shift\":false}");

    // 1. IME Preedit -> leaves committed value untouched, exposes active preedit in SNAPSHOT
    let (_, pre1) = host.handle_line("{\"cmd\":\"IME_PREEDIT\",\"key\":\"filter_input\",\"text\":\"ceshi\"}");
    if !bytes_contains(pre1.as_slice(), "\"accepted\":true") { return 1; }
    if !bytes_contains(pre1.as_slice(), "\"preedit_active\":true") { return 2; }
    if !bytes_contains(pre1.as_slice(), "\"preedit\":\"ceshi\"") { return 3; }
    if !bytes_contains(pre1.as_slice(), "\"value\":\"Z2-引\"") { return 4; }

    let (_, snap1) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap1.as_slice(), "\"filter_input\":\"Z2-引\"") { return 5; }
    if !bytes_contains(snap1.as_slice(), "\"preedits\":{\"filter_input\":{\"active\":true,\"text\":\"ceshi\"}}") { return 6; }

    // 2. IME Cancel -> clears preedit, preserves original value & caret (6..6, char 4..4), zero phantom unacked edits!
    let (_, can1) = host.handle_line("{\"cmd\":\"IME_CANCEL\",\"key\":\"filter_input\"}");
    if !bytes_contains(can1.as_slice(), "\"accepted\":true") { return 7; }
    if !bytes_contains(can1.as_slice(), "\"preedit_active\":false") { return 8; }
    if !bytes_contains(can1.as_slice(), "\"value\":\"Z2-引\"") { return 9; }
    if !bytes_contains(can1.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":4,\"char_end\":4") { return 10; }

    // 3. IME Preedit -> Commit inserts cleanly at caret (byte 6 -> byte 12, char 6)
    let (_, pre2) = host.handle_line("{\"cmd\":\"IME_PREEDIT\",\"key\":\"filter_input\",\"text\":\"hexin\"}");
    if !bytes_contains(pre2.as_slice(), "\"preedit\":\"hexin\"") { return 11; }
    let (_, com2) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"核心\"}");
    if !bytes_contains(com2.as_slice(), "\"value\":\"Z2-引核心\"") { return 12; }
    if !bytes_contains(com2.as_slice(), "\"start_byte\":12,\"end_byte\":12,\"char_start\":6,\"char_end\":6") { return 13; }

    let (_, snap2) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap2.as_slice(), "\"preedits\":{\"filter_input\":{\"active\":false,\"text\":\"\"}}") { return 14; }

    // 4. Cross-binding isolation: start uncommitted IME preedit on node 4, then RemoveNode(4)+CreateNode(4)
    //    MUST revoke old session/preedit and mount fresh field cleanly!
    let _ = host.handle_line("{\"cmd\":\"IME_PREEDIT\",\"key\":\"filter_input\",\"text\":\"leaked_preedit\"}");
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"RemoveNode\",\"node_id\":4}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"fresh_input\",\"file_id\":1,\"line\":31,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"新字段\",\"file_id\":1,\"line\":32,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":33,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":34,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":502}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    let (_, c2) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c2.as_slice(), "\"status\":\"Committed\"") { return 15; }
    if host.live_input_session_count() != 1 || host.input_session_capacity() != 1 { return 16; }

    let (_, snap3) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap3.as_slice(), "\"fresh_input\":\"新字段\"") { return 17; }
    if bytes_contains(snap3.as_slice(), "leaked_preedit") { return 18; }
    if bytes_contains(snap3.as_slice(), "Z2-引核心") { return 19; }
    if !bytes_contains(snap3.as_slice(), "\"preedits\":{\"fresh_input\":{\"active\":false,\"text\":\"\"}}") { return 20; }
    return 0;
}
