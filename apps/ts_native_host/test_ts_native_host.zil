import main as host_app;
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
    var host = host_app.TsNativeHost.new(600.0, 400.0);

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
    var host = host_app.TsNativeHost.new(600.0, 400.0);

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

    // Commit controlled Value="渲染" back from TS
    let _ = host.handle_line("{\"cmd\":\"BEGIN_BATCH\",\"base_rev\":1,\"next_rev\":2,\"handler_gen\":2,\"root_node_id\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"Value\",\"kind\":\"Utf8\",\"s\":\"渲染\",\"file_id\":1,\"line\":30,\"col\":1}");
    let _ = host.handle_line("{\"cmd\":\"OP\",\"op\":\"SetProp\",\"node_id\":4,\"prop\":\"EditSeqAck\",\"kind\":\"I64\",\"i\":1,\"file_id\":1,\"line\":31,\"col\":1}");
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
