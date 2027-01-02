// ZUI Independent Windows x64 2D Desktop Starter App — Thin Entrypoint (`apps/win_starter_app/main.zil`).
// ZERO Win32 boilerplate: delegates HWND creation, WndProc, StretchDIBits, HiDPI, and WaitMessage
// completely to reusable `zui_win32_desktop.win32_hwnd_runner`.

import std.env;
import std.io;
import zui_abi;
import zui_win32_desktop as desktop;
import zui_win32_desktop.win32_hwnd_runner as win32_runner;
import zui_win32_font.gdi32_win_bindings as win32_gdi_fonts;
import app_page;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn print_scale_2dp(scale: f64) {
    let pct = i64(zui_abi.f64_round(scale * 100.0));
    let whole = pct / 100;
    let frac = pct - whole * 100;
    let _ = io.print_i64(whole);
    let _ = io.print(".");
    if frac < 10 {
        let _ = io.print("0");
    }
    let _ = io.print_i64(frac);
}

fn on_app_event(page: app_page.StarterAppPage~, ev: desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome {
    return page.handle_desktop_event(ev);
}

fn on_app_render(page: app_page.StarterAppPage~, w: i64, h: i64, scale: f64) -> desktop.DesktopRenderOutput {
    return page.render_frame(w, h, scale);
}

fn on_app_smoke(page: app_page.StarterAppPage~, stats: desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction> {
    return page.next_smoke_action(stats);
}

fn clone_bytes(src: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        out.push(src[i]);
        i += 1;
    }
    return out;
}

pub fn main() -> i32 {
    var cfg = desktop.DesktopWindowConfig.default_desktop(app_page.app_title_text());
    cfg.set_class_name("ZUI.WinStarterApp.v1");
    var data_file_path: Vec<u8> = Vec.new();
    var verify_data_file = false;

    let argc = env.arg_count();
    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--help") || bytes_eq(s, "-h") {
                    let _ = io.println("Usage: win_starter_app [--smoke-hwnd] [--out-ppm PATH] [--dpi-test-scale 1.0|1.25|1.5] [--data-file PATH] [--verify-data-file PATH]");
                    return 0;
                } else if bytes_eq(s, "--smoke-hwnd") {
                    cfg.set_smoke_hwnd(true);
                } else if bytes_eq(s, "--out-ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(p) => { cfg.set_out_ppm_path(p.as_slice()); }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--dpi-test-scale") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => {
                            let sc = desktop.parse_dpi_test_scale_arg(v.as_slice());
                            if sc > 0.0 {
                                cfg.set_dpi_scale_override(sc);
                            }
                        }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--data-file") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(p) => { data_file_path = clone_bytes(p.as_slice()); }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--verify-data-file") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(p) => {
                            data_file_path = clone_bytes(p.as_slice());
                            verify_data_file = true;
                        }
                        Option.None() => {}
                    };
                }
            }
            Option.None() => {}
        };
        i += 1;
    }

    // Native Windows GDI32 system fonts (Segoe UI + Microsoft YaHei UI + SimSun + Consolas)
    // wired cleanly into BOTH default in-memory mode AND `--data-file` disk mode!
    let native_fonts = win32_gdi_fonts.create_native_win32_gdi_font_registry();
    var page = app_page.StarterAppPage.new_with_fonts_and_data_file(
        native_fonts,
        data_file_path.as_slice(),
    );

    if verify_data_file {
        if !page.loaded_from_disk || page.persistence_load_error || page.tasks.len() == 0 {
            let _ = io.println("ZUI_WIN_STARTER_DATA_FILE_VERIFY_FAIL");
            return 82;
        }
        var t105_completed: i64 = -1;
        var ti: i64 = 0;
        let ts = page.tasks.as_slice();
        while ti < ts.len() {
            if ts[ti].id == 105 {
                t105_completed = if ts[ti].completed { 1 } else { 0 };
                break;
            }
            ti += 1;
        }
        let _ = io.print("ZUI_WIN_STARTER_DATA_FILE_VERIFY_PASS tasks=");
        let _ = io.print_i64(page.tasks.len());
        let _ = io.print(" loaded_from_disk=1 t105_completed=");
        let _ = io.print_i64(t105_completed);
        let _ = io.print(" first_title=");
        let _ = io.println(ts[0].title.as_slice());
        return 0;
    }

    let (rc, stats) = win32_runner.run_win32_desktop_app(
        cfg^,
        page~,
        on_app_event,
        on_app_render,
        on_app_smoke,
    );
    if rc != 0 {
        return rc;
    }

    if cfg.smoke_hwnd {
        if !stats.clean_shutdown || stats.frames_presented < 2u64 || !page.smoke_checks.all_passed() {
            let _ = io.println("ZUI_WIN_STARTER_HWND_SMOKE_FAIL");
            return 81;
        }
        let _ = io.print("ZUI_WIN_STARTER_HWND_SMOKE_PASS frames=");
        let _ = io.print_i64(i64(stats.frames_presented));
        let _ = io.print(" layout_runs=");
        let _ = io.print_i64(i64(stats.layout_runs));
        let _ = io.print(" saves=");
        let _ = io.print_i64(i64(page.save_count));
        let _ = io.print(" idle_waits=");
        let _ = io.print_i64(i64(stats.idle_waits));
        let _ = io.print(" dark_theme=");
        let _ = io.print_i64(if page.dark_theme { 1 } else { 0 });
        let _ = io.print(" gdi32_fonts=");
        let _ = io.print_i64(if page.fonts.has_system_glyph_backend() { 1 } else { 0 });
        let _ = io.print(" disk_mode=");
        let _ = io.print_i64(if page.is_disk_persistence_enabled() { 1 } else { 0 });
        let _ = io.print(" loaded_from_disk=");
        let _ = io.print_i64(if page.loaded_from_disk { 1 } else { 0 });
        let _ = io.print(" phys_w=");
        let _ = io.print_i64(stats.width_px);
        let _ = io.print(" phys_h=");
        let _ = io.print_i64(stats.height_px);
        let _ = io.print(" dpi_scale=");
        print_scale_2dp(stats.last_dpi_scale);
        let _ = io.print(" app_title=");
        let _ = io.println(page.current_app_title_bytes());
    }
    return 0;
}
