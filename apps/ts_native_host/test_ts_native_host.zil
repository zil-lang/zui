import main as host_app;
import zui_ts_host_core as host_core;
import std.fs;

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

pub fn test_native_host_mount_render_click_lock_and_cjk_input() -> i32 {
    var host = host_app.new_linux_host(600.0, 400.0);

    // 1. Mount batch matching portable SettingsCard subset
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":0,\"next_rev\":1,\"handler_gen\":1,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":1,\"tag\":\"Section\",\"file_id\":1,\"line\":1,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"settings_root\",\"file_id\":1,\"line\":2,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"Panel col p-16 gap-10\",\"file_id\":1,\"line\":3,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":560.0,\"file_id\":1,\"line\":4,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":5,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":2,\"tag\":\"Span\",\"file_id\":1,\"line\":6,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"title\",\"file_id\":1,\"line\":7,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"渲染与语言设置\",\"file_id\":1,\"line\":8,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"tx-ink fs-16 lh-22\",\"file_id\":1,\"line\":9,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":520.0,\"file_id\":1,\"line\":10,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":28.0,\"file_id\":1,\"line\":11,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":3,\"tag\":\"Switch\",\"file_id\":1,\"line\":12,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"high_refresh_switch\",\"file_id\":1,\"line\":13,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"高刷新率 (120Hz)\",\"file_id\":1,\"line\":14,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"高刷新率 (120Hz): 关闭\",\"file_id\":1,\"line\":15,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Checked\",\"kind\":\"Bool\",\"b\":false,\"file_id\":1,\"line\":16,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Disabled\",\"kind\":\"Bool\",\"b\":false,\"file_id\":1,\"line\":17,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":18,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":32.0,\"file_id\":1,\"line\":19,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":3,\"event\":\"Click\",\"handler_id\":101}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":20,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":21,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"搜索关键字\",\"file_id\":1,\"line\":22,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"\",\"file_id\":1,\"line\":23,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":24,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":25,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":102}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[2,3,4]}");
    let (_, commit_resp) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(commit_resp.as_slice(), "\"status\":\"Committed\"") { return 1; }

    // 2. Render PPM & verify real FreeType glyphs + non-empty PPM
    let ppm_a = "/tmp/zui_w5_test_a.ppm";
    let _ = fs.remove_file(ppm_a);
    let (_, render_a) = host.handle_line("{\"cmd\":\"RENDER\",\"ppm\":\"/tmp/zui_w5_test_a.ppm\"}");
    if !bytes_contains(render_a.as_slice(), "\"ppm_written\":true") { return 2; }
    if !bytes_contains(render_a.as_slice(), "\"freetype\":true") { return 3; }
    if !bytes_contains(render_a.as_slice(), "\"system_glyph_backend\":false") { return 20; }
    if !bytes_contains(render_a.as_slice(), "\"system_glyphs\":true") { return 21; }
    if !fs.exists(ppm_a) { return 4; }

    // 3. Real coordinate hit-test click on switch node 3 (center of its native computed rect)
    let sw_idx = host.tree.find_index_by_node_id(3u64);
    if sw_idx < 0 { return 5; }
    let sw_rect = host.tree.nodes.as_slice()[sw_idx].rect;
    if sw_rect.w <= 0.0 || sw_rect.h <= 0.0 { return 6; }

    let hit_idx = host.tree.find_index_by_node_id(3u64);
    if hit_idx < 0 { return 7; }
    // Click inside switch rect (x = 40, y = 70 is inside root p-16 + title 28 + gap 10 = y 54..86)
    let (_, click_ok) = host.handle_line("{\"cmd\":\"POINTER_CLICK_XY\",\"x\":40.0,\"y\":70.0}");
    if !bytes_contains(click_ok.as_slice(), "\"accepted\":true") { return 8; }
    if !bytes_contains(click_ok.as_slice(), "\"handler_id\":101") { return 9; }

    // 4. UTF-8 Chinese text input ("渲染") routed via ControlledSearchInput
    let (_, inp_ok) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp_ok.as_slice(), "\"accepted\":true") { return 10; }
    if !bytes_contains(inp_ok.as_slice(), "\"value\":\"渲染\"") { return 11; }

    // 5. Commit update batch: check switch 3, disable switch 3, set filter_input value "渲染"
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Checked\",\"kind\":\"Bool\",\"b\":true,\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Disabled\",\"kind\":\"Bool\",\"b\":true,\"file_id\":1,\"line\":31,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":32,\"col\":1}");
    let (_, commit2) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(commit2.as_slice(), "\"status\":\"Committed\"") { return 12; }

    // 6. Click on disabled switch 3 MUST BE REJECTED at native boundary!
    let (_, click_dis) = host.handle_line("{\"cmd\":\"POINTER_CLICK_XY\",\"x\":40.0,\"y\":70.0}");
    if !bytes_contains(click_dis.as_slice(), "\"accepted\":false") { return 13; }
    if !bytes_contains(click_dis.as_slice(), "\"reason\":\"disabled\"") { return 14; }

    // 7. Unsupported WebOnly prop (`DomInnerHtml`) MUST BE REJECTED atomically without advancing rev!
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":2,\"next_rev\":3,\"handler_gen\":3,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":2,\"prop\":\"DomInnerHtml\",\"kind\":\"Utf8\",\"s\":\"<b>x</b>\",\"file_id\":9,\"line\":42,\"col\":7}");
    let (_, bad_resp) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(bad_resp.as_slice(), "\"status\":\"RejectedUnsupportedProp\"") { return 15; }
    if !bytes_contains(bad_resp.as_slice(), "\"prop_code\":900") { return 16; }
    if host.bridge.published_rev != 2u64 { return 17; }

    // 8. Verify SNAPSHOT contains SemanticsTree Chinese labels & values
    let (_, snap) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap.as_slice(), "\"渲染与语言设置\"") { return 18; }
    if !bytes_contains(snap.as_slice(), "\"filter_input\":\"渲染\"") { return 19; }

    let _ = fs.remove_file(ppm_a);
    return 0;
}

pub fn test_native_host_preserves_focus_and_caret_on_unrelated_update_and_revokes_on_disable() -> i32 {
    var host = host_app.new_linux_host(600.0, 400.0);

    // 1. Initial mount with switch (3), filter_input (4), and stepper_bar (5)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":0,\"next_rev\":1,\"handler_gen\":1,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":1,\"tag\":\"Section\",\"file_id\":1,\"line\":1,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"settings_root\",\"file_id\":1,\"line\":2,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"Panel col p-16 gap-10\",\"file_id\":1,\"line\":3,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":560.0,\"file_id\":1,\"line\":4,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":5,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":3,\"tag\":\"Switch\",\"file_id\":1,\"line\":6,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"high_refresh_switch\",\"file_id\":1,\"line\":7,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"高刷新率 (120Hz): 关闭\",\"file_id\":1,\"line\":8,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Checked\",\"kind\":\"Bool\",\"b\":false,\"file_id\":1,\"line\":9,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":10,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":32.0,\"file_id\":1,\"line\":11,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":3,\"event\":\"Click\",\"handler_id\":201}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":12,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":13,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"搜索关键字\",\"file_id\":1,\"line\":14,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"\",\"file_id\":1,\"line\":15,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":16,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":17,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":202}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":5,\"tag\":\"Span\",\"file_id\":1,\"line\":18,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"stepper_bar\",\"file_id\":1,\"line\":19,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"200px\",\"file_id\":1,\"line\":20,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":200.0,\"file_id\":1,\"line\":21,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":24.0,\"file_id\":1,\"line\":22,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[3,4,5]}");
    let (_, c1) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c1.as_slice(), "\"status\":\"Committed\"") { return 1; }
    if host.tree_rebuilds != 1u64 || host.incremental_updates != 0u64 { return 2; }

    // 2. Focus filter_input & type Chinese "渲染" (6 UTF-8 bytes)
    let (_, f_resp) = host.handle_line("{\"cmd\":\"FOCUS\",\"key\":\"filter_input\"}");
    if !bytes_contains(f_resp.as_slice(), "\"accepted\":true") { return 3; }
    if host.focus.focused_node_id != 4u64 { return 4; }

    let (_, inp_resp) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp_resp.as_slice(), "\"accepted\":true") { return 5; }

    // Commit controlled Value="渲染" back from TS (matching seq 2 returned by TEXT_INPUT)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":2,\"file_id\":1,\"line\":31,\"col\":1}");
    let (_, c2) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c2.as_slice(), "\"status\":\"Committed\"") { return 6; }
    if host.tree_rebuilds != 1u64 || host.incremental_updates != 1u64 { return 7; }

    // Move caret to byte 3 (between "渲" and "染", char index 1)
    let (_, sel_resp) = host.handle_line("{\"cmd\":\"SET_SELECTION\",\"key\":\"filter_input\",\"start_byte\":3,\"end_byte\":3}");
    if !bytes_contains(sel_resp.as_slice(), "\"accepted\":true") { return 8; }
    if !bytes_contains(sel_resp.as_slice(), "\"char_start\":1") { return 9; }

    // 3. Perform an UNRELATED prop-only update (toggle switch + grow stepper_bar 200 -> 220)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":2,\"next_rev\":3,\"handler_gen\":3,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"Checked\",\"kind\":\"Bool\",\"b\":true,\"file_id\":1,\"line\":40,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":3,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"高刷新率 (120Hz): 开启\",\"file_id\":1,\"line\":41,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":220.0,\"file_id\":1,\"line\":42,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":5,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"220px\",\"file_id\":1,\"line\":43,\"col\":1}");
    let (_, c3) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c3.as_slice(), "\"status\":\"Committed\"") { return 10; }

    // CRITICAL ASSERTIONS: ZERO destructive tree rebuild, focus & caret byte 3 COMPLETELY INTACT!
    if host.tree_rebuilds != 1u64 { return 11; }
    if host.incremental_updates != 2u64 { return 12; }
    if host.focus.focused_node_id != 4u64 { return 13; }
    let in_idx = host.tree.find_index_by_node_id(4u64);
    if in_idx < 0 { return 14; }
    let in_nd = host.tree.nodes.as_slice()[in_idx]^;
    if !in_nd.focused || !in_nd.has_caret { return 15; }
    if in_nd.sel_start_byte != 3 || in_nd.sel_end_byte != 3 { return 16; }

    let bar_idx = host.tree.find_index_by_node_id(5u64);
    if bar_idx < 0 { return 17; }
    let bar_w = host.tree.nodes.as_slice()[bar_idx].rect.w;
    if bar_w < 219.5 || bar_w > 220.5 { return 18; }

    let (_, snap_mid) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_mid.as_slice(), "\"focused_key\":\"filter_input\"") { return 19; }
    if !bytes_contains(snap_mid.as_slice(), "\"start_byte\":3,\"end_byte\":3,\"char_start\":1,\"char_end\":1") { return 20; }
    if !bytes_contains(snap_mid.as_slice(), "\"tree_rebuilds\":1") { return 21; }

    // 4. Toggle "节能锁定" ON (disabling filter_input) -> focus MUST be cleanly revoked & input rejected!
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":3,\"next_rev\":4,\"handler_gen\":4,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Disabled\",\"kind\":\"Bool\",\"b\":true,\"file_id\":1,\"line\":50,\"col\":1}");
    let (_, c4) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c4.as_slice(), "\"status\":\"Committed\"") { return 22; }
    if host.tree_rebuilds != 1u64 || host.incremental_updates != 3u64 { return 23; }
    if host.focus.focused_node_id != 0u64 { return 24; }
    let in_nd_after = host.tree.nodes.as_slice()[in_idx]^;
    if in_nd_after.focused || in_nd_after.has_caret { return 25; }

    let (_, dis_focus) = host.handle_line("{\"cmd\":\"FOCUS\",\"key\":\"filter_input\"}");
    if !bytes_contains(dis_focus.as_slice(), "\"accepted\":false") { return 26; }
    let (_, dis_inp) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"非法修改\"}");
    if !bytes_contains(dis_inp.as_slice(), "\"accepted\":false") { return 27; }
    if !bytes_contains(dis_inp.as_slice(), "\"reason\":\"disabled\"") { return 28; }

    return 0;
}

fn mount_single_input_host() -> host_core.TsNativeHost {
    var host = host_app.new_linux_host(600.0, 400.0);
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":0,\"next_rev\":1,\"handler_gen\":1,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":1,\"tag\":\"Section\",\"file_id\":1,\"line\":1,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"settings_root\",\"file_id\":1,\"line\":2,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"Panel col p-16 gap-10\",\"file_id\":1,\"line\":3,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":560.0,\"file_id\":1,\"line\":4,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":5,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":12,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":13,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"搜索关键字\",\"file_id\":1,\"line\":14,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"\",\"file_id\":1,\"line\":15,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":16,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":17,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":301}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    let _ = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    return host;
}

// Regression Case 1 (GPT-6 Round-16 Bug 1):
// "渲染" -> ack seq 2 -> SET_SELECTION(3, 3) -> TEXT_INPUT("新") -> seq 3 MUST produce "渲新染" with caret byte 6 (char 2)!
pub fn test_native_host_caret_move_and_mid_string_cjk_insert() -> i32 {
    var host = mount_single_input_host();

    let (_, inp1) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp1.as_slice(), "\"accepted\":true") { return 1; }
    if !bytes_contains(inp1.as_slice(), "\"edit_seq\":2") { return 2; }
    if !bytes_contains(inp1.as_slice(), "\"value\":\"渲染\"") { return 3; }
    if !bytes_contains(inp1.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":2,\"char_end\":2") { return 4; }

    // Ack seq 2 from TS
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":20,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":2,\"file_id\":1,\"line\":21,\"col\":1}");
    let (_, c2) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c2.as_slice(), "\"status\":\"Committed\"") { return 5; }

    // Move caret between "渲" and "染" (byte 3, char 1)
    let (_, sel) = host.handle_line("{\"cmd\":\"SET_SELECTION\",\"key\":\"filter_input\",\"start_byte\":3,\"end_byte\":3}");
    if !bytes_contains(sel.as_slice(), "\"accepted\":true") { return 6; }
    if !bytes_contains(sel.as_slice(), "\"start_byte\":3,\"end_byte\":3,\"char_start\":1,\"char_end\":1") { return 7; }

    // Insert "新" at caret byte 3 -> MUST produce "渲新染" (NOT "渲染新"!) at edit_seq 3, caret byte 6 (char 2)!
    let (_, inp2) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"新\"}");
    if !bytes_contains(inp2.as_slice(), "\"accepted\":true") { return 8; }
    if !bytes_contains(inp2.as_slice(), "\"edit_seq\":3") { return 9; }
    if !bytes_contains(inp2.as_slice(), "\"value\":\"渲新染\"") { return 10; }
    if !bytes_contains(inp2.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":2,\"char_end\":2") { return 11; }

    // Ack seq 3 from TS and verify SNAPSHOT + ControlTree + zero rebuilds
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":2,\"next_rev\":3,\"handler_gen\":3,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲新染\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":3,\"file_id\":1,\"line\":31,\"col\":1}");
    let (_, c3) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c3.as_slice(), "\"status\":\"Committed\"") { return 12; }
    if host.tree_rebuilds != 1u64 { return 13; }

    let (_, snap) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap.as_slice(), "\"filter_input\":\"渲新染\"") { return 14; }
    if !bytes_contains(snap.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":2,\"char_end\":2") { return 15; }
    return 0;
}

// Regression Case 2 (GPT-6 Round-16 Bug 2):
// Rapid "渲染" (seq 2) + "新" (seq 3, "渲染新") -> delayed stale ack (Value="渲染", EditSeqAck=2) MUST be rejected!
// ControlTree, SemanticsTree, and SNAPSHOT MUST continue showing "渲染新" until fresh ack (>= 3) arrives!
pub fn test_native_host_stale_controlled_ack_does_not_overwrite_newer_local_edit() -> i32 {
    var host = mount_single_input_host();

    let (_, inp1) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp1.as_slice(), "\"edit_seq\":2") { return 1; }
    if !bytes_contains(inp1.as_slice(), "\"value\":\"渲染\"") { return 2; }

    // Rapid second edit BEFORE TS acks seq 2!
    let (_, inp2) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"新\"}");
    if !bytes_contains(inp2.as_slice(), "\"edit_seq\":3") { return 3; }
    if !bytes_contains(inp2.as_slice(), "\"value\":\"渲染新\"") { return 4; }

    // Delayed stale controlled ack carrying old Value="渲染" with EditSeqAck=2 arrives!
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":20,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":2,\"file_id\":1,\"line\":21,\"col\":1}");
    let (_, c_stale) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c_stale.as_slice(), "\"status\":\"Committed\"") { return 5; }
    if host.stale_acks_ignored != 1u64 { return 6; }

    // Verify ControlTree + SemanticsTree + SNAPSHOT STILL display "渲染新" (caret byte 9, char 3)!
    let tidx = host.tree.find_index_by_node_id(4u64);
    if tidx < 0 { return 7; }
    let tnd = host.tree.nodes.as_slice()[tidx]^;
    if !bytes_contains(tnd.text.as_slice(), "渲染新") || tnd.text.len() != 9 { return 8; }
    if tnd.sel_start_byte != 9 || tnd.sel_end_byte != 9 { return 9; }

    let (_, snap_after_stale) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_after_stale.as_slice(), "\"filter_input\":\"渲染新\"") { return 10; }
    if !bytes_contains(snap_after_stale.as_slice(), "\"start_byte\":9,\"end_byte\":9,\"char_start\":3,\"char_end\":3") { return 11; }

    // Unacknowledged Value="渲染" without EditSeqAck while seq 3 is in-flight MUST ALSO be ignored!
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":2,\"next_rev\":3,\"handler_gen\":3,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":25,\"col\":1}");
    let (_, c_unacked) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c_unacked.as_slice(), "\"status\":\"Committed\"") { return 12; }
    if host.stale_acks_ignored != 2u64 { return 13; }
    let (_, snap_after_unacked) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_after_unacked.as_slice(), "\"filter_input\":\"渲染新\"") { return 14; }

    // Fresh ack arrives for seq 3 with "渲染新" -> accepted cleanly!
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":3,\"next_rev\":4,\"handler_gen\":4,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染新\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":3,\"file_id\":1,\"line\":31,\"col\":1}");
    let (_, c_fresh) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c_fresh.as_slice(), "\"status\":\"Committed\"") { return 15; }
    if host.stale_acks_ignored != 2u64 { return 16; }

    let (_, snap_fresh) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_fresh.as_slice(), "\"filter_input\":\"渲染新\"") { return 17; }
    if !bytes_contains(snap_fresh.as_slice(), "\"start_byte\":9,\"end_byte\":9,\"char_start\":3,\"char_end\":3") { return 18; }
    return 0;
}

// Regression Case 3 (GPT-6 Round-16 Bug 3):
// "渲染" caret at byte 3 (char 1) -> accepted controlled rewrite to "A渲染" (bytes: 0:'A', 1..4:'渲', 4..7:'染').
// Selection offset MUST remain a valid UTF-8 boundary (byte 1 / char 1, NEVER byte 3 inside '渲'!),
// and subsequent typing at the remapped caret MUST cleanly produce "AB渲染"!
pub fn test_native_host_controlled_rewrite_guarantees_valid_utf8_selection_boundary() -> i32 {
    var host = mount_single_input_host();

    let (_, inp1) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp1.as_slice(), "\"edit_seq\":2") { return 1; }

    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":20,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":2,\"file_id\":1,\"line\":21,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");

    // Caret at byte 3 (char 1, between '渲' and '染')
    let (_, sel1) = host.handle_line("{\"cmd\":\"SET_SELECTION\",\"key\":\"filter_input\",\"start_byte\":3,\"end_byte\":3}");
    if !bytes_contains(sel1.as_slice(), "\"start_byte\":3,\"end_byte\":3,\"char_start\":1,\"char_end\":1") { return 2; }

    // Accepted controlled rewrite changes "渲染" -> "A渲染" (byte 3 is now a UTF-8 continuation byte 0xB2 inside '渲'!)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":2,\"next_rev\":3,\"handler_gen\":3,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"A渲染\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":2,\"file_id\":1,\"line\":31,\"col\":1}");
    let (_, c_rewrite) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c_rewrite.as_slice(), "\"status\":\"Committed\"") { return 3; }

    let tidx = host.tree.find_index_by_node_id(4u64);
    if tidx < 0 { return 4; }
    let tnd = host.tree.nodes.as_slice()[tidx]^;
    let txt = tnd.text.as_slice();
    if txt.len() != 7 || !bytes_contains(txt, "A渲染") { return 5; }
    // Defense-in-depth UTF-8 boundary check: NEVER continuation byte (0x80..0xBF), NEVER byte 3!
    if tnd.sel_start_byte < 0 || tnd.sel_start_byte > txt.len() { return 6; }
    if tnd.sel_start_byte < txt.len() && (txt[tnd.sel_start_byte] & 0xC0u8) == 0x80u8 { return 7; }
    if tnd.sel_end_byte < txt.len() && (txt[tnd.sel_end_byte] & 0xC0u8) == 0x80u8 { return 8; }
    // Exact char-offset preservation policy: char 1 -> byte 1 ("A|渲染")
    if tnd.sel_start_byte != 1 || tnd.sel_end_byte != 1 { return 9; }

    let (_, snap_rw) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_rw.as_slice(), "\"filter_input\":\"A渲染\"") { return 10; }
    if !bytes_contains(snap_rw.as_slice(), "\"start_byte\":1,\"end_byte\":1,\"char_start\":1,\"char_end\":1") { return 11; }

    // Defense-in-depth: requesting SET_SELECTION(3, 3) mid-codepoint inside '渲' snaps cleanly to byte 1!
    let (_, sel_mid) = host.handle_line("{\"cmd\":\"SET_SELECTION\",\"key\":\"filter_input\",\"start_byte\":3,\"end_byte\":3}");
    if !bytes_contains(sel_mid.as_slice(), "\"start_byte\":1,\"end_byte\":1,\"char_start\":1,\"char_end\":1") { return 12; }

    // Typing "B" at the remapped valid UTF-8 boundary cleanly produces "AB渲染" with caret at byte 2 (char 2)!
    let (_, inp_after) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"B\"}");
    if !bytes_contains(inp_after.as_slice(), "\"accepted\":true") { return 13; }
    if !bytes_contains(inp_after.as_slice(), "\"value\":\"AB渲染\"") { return 14; }
    if !bytes_contains(inp_after.as_slice(), "\"start_byte\":2,\"end_byte\":2,\"char_start\":2,\"char_end\":2") { return 15; }
    return 0;
}

fn push_u64_ascii(dst: Vec<u8>~, v: u64) {
    if v == 0u64 {
        dst.push(48u8);
        return;
    }
    var digits: Vec<u8> = Vec.new();
    var cur = v;
    while cur > 0u64 {
        digits.push(48u8 + u8(cur % 10u64));
        cur = cur / 10u64;
    }
    var i = digits.len() - 1;
    while i >= 0 {
        dst.push(digits.as_slice()[i]);
        i -= 1;
    }
}

fn append_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn make_begin_batch_cmd(base_rev: u64, next_rev: u64, handler_gen: u64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    append_bytes(out~, "{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":");
    push_u64_ascii(out~, base_rev);
    append_bytes(out~, ",\"next_rev\":");
    push_u64_ascii(out~, next_rev);
    append_bytes(out~, ",\"handler_gen\":");
    push_u64_ascii(out~, handler_gen);
    append_bytes(out~, ",\"root_node_id\":1}");
    return out;
}

fn run_replace_input_case(reuse_same_node_id: bool) -> i32 {
    var host = host_app.new_linux_host(600.0, 400.0);

    // Batch 1: mount root (1) + field A (node_id=4, key="filter_input", Value="", handler_id=202)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":0,\"next_rev\":1,\"handler_gen\":1,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":1,\"tag\":\"Section\",\"file_id\":1,\"line\":1,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"settings_root\",\"file_id\":1,\"line\":2,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"ClassZss\",\"kind\":\"ZssTokens\",\"s\":\"Panel col p-16 gap-10\",\"file_id\":1,\"line\":3,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":560.0,\"file_id\":1,\"line\":4,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":1,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":360.0,\"file_id\":1,\"line\":5,\"col\":1}");

    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":10,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":11,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"搜索关键字\",\"file_id\":1,\"line\":12,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"\",\"file_id\":1,\"line\":13,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":14,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":15,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":202}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    let (_, c1) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c1.as_slice(), "\"status\":\"Committed\"") { return 1; }
    if host.live_input_session_count() != 1 || host.input_session_capacity() != 1 { return 2; }

    // Focus "filter_input" and type unacked "渲染" (edit_seq = 2)
    let (_, f1) = host.handle_line("{\"cmd\":\"FOCUS\",\"key\":\"filter_input\"}");
    if !bytes_contains(f1.as_slice(), "\"accepted\":true") { return 3; }
    if host.focus.focused_node_id != 4u64 { return 4; }

    let (_, inp_a) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"渲染\"}");
    if !bytes_contains(inp_a.as_slice(), "\"accepted\":true") { return 5; }
    if !bytes_contains(inp_a.as_slice(), "\"handler_id\":202") { return 6; }
    if !bytes_contains(inp_a.as_slice(), "\"edit_seq\":2") { return 7; }
    if !bytes_contains(inp_a.as_slice(), "\"value\":\"渲染\"") { return 8; }

    // Batch 2: RemoveNode(4) + CreateNode(4 or 6, Input, key="field_B", Value="乙", handler=303)
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"RemoveNode\",\"node_id\":4}");
    if reuse_same_node_id {
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":20,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"field_B\",\"file_id\":1,\"line\":21,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"字段乙\",\"file_id\":1,\"line\":22,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"乙\",\"file_id\":1,\"line\":23,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":24,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":25,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":303}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    } else {
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":6,\"tag\":\"Input\",\"file_id\":1,\"line\":20,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":6,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"field_B\",\"file_id\":1,\"line\":21,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":6,\"prop\":\"AriaLabel\",\"kind\":\"Utf8\",\"s\":\"字段乙\",\"file_id\":1,\"line\":22,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":6,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"乙\",\"file_id\":1,\"line\":23,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":6,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":24,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":6,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":25,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":6,\"event\":\"Input\",\"handler_id\":303}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[6]}");
    }
    let (_, c2) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c2.as_slice(), "\"status\":\"Committed\"") { return 9; }

    // Old session MUST be revoked & reclaimed, and old focus MUST be revoked!
    if host.live_input_session_count() != 1 || host.input_session_capacity() != 1 { return 10; }
    if host.focus.focused_node_id != 0u64 { return 11; }
    if host.stale_acks_ignored != 0u64 { return 12; }

    // SNAPSHOT MUST display "乙" (NEVER inherited "渲染"!) and revoked focus ("")
    let (_, snap_b) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_b.as_slice(), "\"field_B\":\"乙\"") { return 13; }
    if bytes_contains(snap_b.as_slice(), "渲染") { return 14; }
    if !bytes_contains(snap_b.as_slice(), "\"focused_key\":\"\"") { return 15; }
    if !bytes_contains(snap_b.as_slice(), "\"focused_has_caret\":false") { return 16; }

    // Typing "新" on "field_B" MUST emit "乙新", edit_seq=2, handler_id=303 (identical for node_id=4 and node_id=6!)
    let (_, inp_b) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"field_B\",\"text\":\"新\"}");
    if !bytes_contains(inp_b.as_slice(), "\"accepted\":true") { return 17; }
    if !bytes_contains(inp_b.as_slice(), "\"handler_id\":303") { return 18; }
    if !bytes_contains(inp_b.as_slice(), "\"edit_seq\":2") { return 19; }
    if !bytes_contains(inp_b.as_slice(), "\"value\":\"乙新\"") { return 20; }
    if !bytes_contains(inp_b.as_slice(), "\"start_byte\":6,\"end_byte\":6,\"char_start\":2,\"char_end\":2") { return 21; }

    let (_, snap_b2) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
    if !bytes_contains(snap_b2.as_slice(), "\"field_B\":\"乙新\"") { return 22; }
    if bytes_contains(snap_b2.as_slice(), "渲染") { return 23; }
    if !bytes_contains(snap_b2.as_slice(), "\"focused_key\":\"field_B\"") { return 24; }
    return 0;
}

// Regression Case 4 (GPT-6 Round-17 Finding):
// Removing an Input node with unacked local text ("渲染") and creating a new Input node ("field_B", "乙")
// in the same batch MUST isolate sessions by BindingId — producing identical results whether node_id=4 is
// reused or a fresh node_id=6 is allocated — while revoking old focus and reclaiming/reusing slots cleanly.
pub fn test_native_host_binding_id_isolates_reused_node_id_and_reclaims_revoked_slots() -> i32 {
    // Case A: Reused node_id = 4
    let rc_reused = run_replace_input_case(true);
    if rc_reused != 0 {
        return 100 + rc_reused;
    }

    // Case B: Control with distinct node_id = 6
    let rc_fresh = run_replace_input_case(false);
    if rc_fresh != 0 {
        return 200 + rc_fresh;
    }

    // Case C: 20 repeated mount/unmount cycles with unacked text -> bounded slot reuse & zero text leak!
    var host = mount_single_input_host();
    var rev: u64 = 1u64;
    var cycle: u64 = 0u64;
    while cycle < 20u64 {
        let (_, inp) = host.handle_line("{\"cmd\":\"TEXT_INPUT\",\"key\":\"filter_input\",\"text\":\"泄露测试\"}");
        if !bytes_contains(inp.as_slice(), "\"accepted\":true") { return 301; }

        let begin_cmd = make_begin_batch_cmd(rev, rev + 1u64, rev + 1u64);
        let _ = host.handle_line(begin_cmd.as_slice());
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"RemoveNode\",\"node_id\":4}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Input\",\"file_id\":1,\"line\":40,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"filter_input\",\"file_id\":1,\"line\":41,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"乙\",\"file_id\":1,\"line\":42,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"WidthPx\",\"kind\":\"F64\",\"f\":380.0,\"file_id\":1,\"line\":43,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"HeightPx\",\"kind\":\"F64\",\"f\":34.0,\"file_id\":1,\"line\":44,\"col\":1}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"BindHandler\",\"node_id\":4,\"event\":\"Input\",\"handler_id\":301}");
        let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
        let (_, c_rep) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
        if !bytes_contains(c_rep.as_slice(), "\"status\":\"Committed\"") { return 302; }
        rev += 1u64;

        // Strictly 1 live session and 1 total slot (zero unbounded growth across 20 cycles!)
        if host.live_input_session_count() != 1 { return 303; }
        if host.input_session_capacity() != 1 { return 304; }
        if host.focus.focused_node_id != 0u64 { return 305; }

        // Verify zero retained bytes from previous unmounted field in ANY slot
        var si: i64 = 0;
        while si < host.input_sessions.len() {
            if bytes_contains(host.input_sessions.as_slice()[si].session.visible_committed_bytes(), "泄露测试") {
                return 306;
            }
            if bytes_contains(host.input_sessions.as_slice()[si].session.ts_confirmed_value.as_slice(), "泄露测试") {
                return 307;
            }
            si += 1;
        }

        let (_, snap) = host.handle_line("{\"cmd\":\"SNAPSHOT\"}");
        if !bytes_contains(snap.as_slice(), "\"filter_input\":\"乙\"") { return 308; }
        if bytes_contains(snap.as_slice(), "泄露测试") { return 309; }

        cycle += 1u64;
    }

    // Also verify replacing Input node_id=4 with non-Input Span node_id=4 revokes & reclaims slot to 0!
    let begin_span = make_begin_batch_cmd(rev, rev + 1u64, rev + 1u64);
    let _ = host.handle_line(begin_span.as_slice());
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"RemoveNode\",\"node_id\":4}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"CreateNode\",\"node_id\":4,\"tag\":\"Span\",\"file_id\":1,\"line\":50,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"NodeKey\",\"kind\":\"Utf8\",\"s\":\"static_label\",\"file_id\":1,\"line\":51,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"TextContent\",\"kind\":\"Utf8\",\"s\":\"静态文本\",\"file_id\":1,\"line\":52,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetChildren\",\"node_id\":1,\"children\":[4]}");
    let (_, c_span) = host.handle_line("{\"cmd\":\"COMMIT_BATCH\"}");
    if !bytes_contains(c_span.as_slice(), "\"status\":\"Committed\"") { return 310; }
    if host.live_input_session_count() != 0 { return 311; }
    if host.input_session_capacity() != 0 { return 312; }

    return 0;
}

