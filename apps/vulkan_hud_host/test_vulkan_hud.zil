// Integration test for `apps/vulkan_hud_host` runnable binary:
// Runs both Mode 1 and Mode 2 live on Vulkan 1.3, writes P6 PPM artifacts to /tmp,
// verifies headers & sizes, and cleans up temporary test files.

import main as app;
import std.fs as fs;

pub fn test_vulkan_hud_host_runs_both_modes_and_exports_ppm() -> i32 {
    let p1 = "/tmp/zui_w2_test_batch.ppm";
    let p2 = "/tmp/zui_w2_test_hud.ppm";
    let _ = fs.remove_file(p1);
    let _ = fs.remove_file(p2);

    let rc = app.run_all_modes("", p1, p2);
    if rc != 0 {
        let _ = fs.remove_file(p1);
        let _ = fs.remove_file(p2);
        return rc;
    }

    let b1 = fs.read_to_bytes(p1) match {
        .ok(b) => { b }
        .err(_) => { return 90; }
    };
    let b2 = fs.read_to_bytes(p2) match {
        .ok(b) => { b }
        .err(_) => { return 91; }
    };
    let _ = fs.remove_file(p1);
    let _ = fs.remove_file(p2);

    // P6 header + 480 * 320 * 3 = 460800 RGB bytes
    if b1.len() < 460810 || b2.len() < 460810 {
        return 92;
    }
    let s1 = b1.as_slice();
    let s2 = b2.as_slice();
    if s1[0] != 80u8 || s1[1] != 54u8 || s2[0] != 80u8 || s2[1] != 54u8 {
        return 93;
    }
    return 0;
}
