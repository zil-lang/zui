// ZUI Native Component Gallery — Thin Windows x64 Entrypoint (`apps/gallery/main.zil`).
// ZERO Win32 boilerplate: delegates HWND creation, WndProc, StretchDIBits, HiDPI, IME, and
// WaitMessage cleanly to `zui_win32_desktop.win32_hwnd_runner`, and wires native Windows GDI32
// system fonts via `zui_win32_font.gdi32_win_bindings`.

import std.env;
import std.io;
import zui_abi;
import zui_win32_desktop as desktop;
import zui_win32_desktop.win32_hwnd_runner as win32_runner;
import zui_win32_font.gdi32_win_bindings as win32_gdi_fonts;
import gallery_page;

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

fn on_gallery_event(page: gallery_page.GalleryPage~, ev: desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome {
    return page.handle_desktop_event(ev);
}

fn on_gallery_render(page: gallery_page.GalleryPage~, w: i64, h: i64, scale: f64) -> desktop.DesktopRenderOutput {
    return page.render_frame(w, h, scale);
}

fn on_gallery_smoke(page: gallery_page.GalleryPage~, stats: desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction> {
    return page.next_smoke_action(stats);
}

pub fn main() -> i32 {
    var cfg = desktop.DesktopWindowConfig.default_desktop(gallery_page.gallery_title_text());
    cfg.set_class_name("ZUI.ComponentGallery.v1");

    let argc = env.arg_count();
    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--help") || bytes_eq(s, "-h") {
                    let _ = io.println("Usage: zui_gallery [--smoke-hwnd] [--out-ppm PATH] [--dpi-test-scale 1.0|1.25|1.5]");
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
                }
            }
            Option.None() => {}
        };
        i += 1;
    }

    let native_fonts = win32_gdi_fonts.create_native_win32_gdi_font_registry();
    var page = gallery_page.GalleryPage.new_with_fonts(native_fonts);

    let (rc, stats) = win32_runner.run_win32_desktop_app(
        cfg^,
        page~,
        on_gallery_event,
        on_gallery_render,
        on_gallery_smoke,
    );
    if rc != 0 {
        return rc;
    }

    if cfg.smoke_hwnd {
        if !stats.clean_shutdown || stats.frames_presented < 2u64 || !page.smoke_checks.all_passed() {
            let sc = page.smoke_checks^;
            let _ = io.print("ZUI_GALLERY_HWND_SMOKE_FAIL stage=");
            let _ = io.print_i64(i64(sc.stage));
            let _ = io.print(" sf="); let _ = io.print_i64(if sc.sidebar_filtered { 1 } else { 0 });
            let _ = io.print(" sc="); let _ = io.print_i64(if sc.sidebar_cleared { 1 } else { 0 });
            let _ = io.print(" dt="); let _ = io.print_i64(if sc.demo_search_typed { 1 } else { 0 });
            let _ = io.print(" dp="); let _ = io.print_i64(if sc.demo_placeholder_updated { 1 } else { 0 });
            let _ = io.print(" dc="); let _ = io.print_i64(if sc.demo_search_cleared { 1 } else { 0 });
            let _ = io.print(" sw="); let _ = io.print_i64(if sc.switched_to_controlled_switch { 1 } else { 0 });
            let _ = io.print(" sa="); let _ = io.print_i64(if sc.switch_accepted { 1 } else { 0 });
            let _ = io.print(" sr="); let _ = io.print_i64(if sc.switch_rejected { 1 } else { 0 });
            let _ = io.print(" th="); let _ = io.println_i64(if sc.theme_toggled { 1 } else { 0 });
            return 81;
        }
        let _ = io.print("ZUI_GALLERY_HWND_SMOKE_PASS frames=");
        let _ = io.print_i64(i64(stats.frames_presented));
        let _ = io.print(" layout_runs=");
        let _ = io.print_i64(i64(stats.layout_runs));
        let _ = io.print(" gdi32_fonts=");
        let _ = io.print_i64(if page.fonts.has_system_glyph_backend() { 1 } else { 0 });
        let _ = io.print(" dpi_scale=");
        print_scale_2dp(stats.last_dpi_scale);
        let _ = io.print(" selected=");
        let _ = io.println(page.selected_example_title_bytes());
    }
    return 0;
}
