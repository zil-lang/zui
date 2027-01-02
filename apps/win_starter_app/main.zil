// ZUI Independent Windows x64 2D Desktop Starter App — Thin Entrypoint (`apps/win_starter_app/main.zil`).
// ZERO Win32 boilerplate: delegates HWND creation, WndProc, StretchDIBits, HiDPI, and WaitMessage
// completely to reusable `zui_win32_desktop.win32_hwnd_runner`.

import std.env;
import std.io;
import zui_win32_desktop as desktop;
import zui_win32_desktop.win32_hwnd_runner as win32_runner;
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

fn on_app_event(page: app_page.StarterAppPage~, ev: desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome {
    return page.handle_desktop_event(ev);
}

fn on_app_render(page: app_page.StarterAppPage~, w: i64, h: i64, scale: f64) -> desktop.DesktopRenderOutput {
    return page.render_frame(w, h, scale);
}

fn on_app_smoke(page: app_page.StarterAppPage~, stats: desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction> {
    return page.next_smoke_action(stats);
}

pub fn main() -> i32 {
    var cfg = desktop.DesktopWindowConfig.default_desktop("ZUI 任务工作台 · Windows x64 Starter");
    cfg.set_class_name("ZUI.WinStarterApp.v1");

    let argc = env.arg_count();
    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--help") || bytes_eq(s, "-h") {
                    let _ = io.println("Usage: win_starter_app [--smoke-hwnd] [--out-ppm PATH]");
                    return 0;
                } else if bytes_eq(s, "--smoke-hwnd") {
                    cfg.set_smoke_hwnd(true);
                } else if bytes_eq(s, "--out-ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(p) => { cfg.set_out_ppm_path(p.as_slice()); }
                        Option.None() => {}
                    };
                }
            }
            Option.None() => {}
        };
        i += 1;
    }

    var page = app_page.StarterAppPage.new();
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
        let _ = io.println_i64(if page.dark_theme { 1 } else { 0 });
    }
    return 0;
}
