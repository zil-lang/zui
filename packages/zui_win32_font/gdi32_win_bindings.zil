// Windows-only thin GDI32 FFI binding module (`packages/zui_win32_font/gdi32_win_bindings.zil`).
//
// IMPORTANT:
//   - Import ONLY from Windows targets (e.g., `apps/win_starter_app`, `apps/inspector_win32_live`,
//     or Win64 COFF smoke tests). NEVER import from Linux tests!
//   - Declares standard `gdi32.dll` `extern "C"` imports (linked automatically via `-lgdi32` by ZIL
//     on `--target x86_64-pc-windows-msvc` / `--target win64`).
//   - ZERO `dlopen` / `dlsym` / `dlclose`, ZERO third-party DLLs.

import zui_text;
import lib as win_font;

// Standard Windows `gdi32.dll` exports
extern "C" fn CreateCompatibleDC(hdc: c_handle) -> c_handle;
extern "C" fn DeleteDC(hdc: c_handle) -> i32;
extern "C" fn CreateFontIndirectW(lplf: c_handle) -> c_handle;
extern "C" fn SelectObject(hdc: c_handle, h: c_handle) -> c_handle;
extern "C" fn DeleteObject(ho: c_handle) -> i32;
extern "C" fn GetTextMetricsW(hdc: c_handle, lptm: c_handle) -> i32;
extern "C" fn GetGlyphOutlineW(
    hdc: c_handle,
    u_char: u32,
    fu_format: u32,
    lpgm: c_handle,
    cj_buffer: u32,
    pv_buffer: c_handle,
    lpmat2: c_handle,
) -> u32;
extern "C" fn GetGlyphIndicesW(
    hdc: c_handle,
    lpstr: c_handle,
    c: i32,
    pgi: c_handle,
    fl: u32,
) -> u32;
extern "C" fn GetTextFaceW(hdc: c_handle, c: i32, lp_name: c_handle) -> i32;

fn gdi_create_compatible_dc_thunk(hdc: c_handle) -> c_handle {
    trust { return CreateCompatibleDC(hdc); }
}

fn gdi_delete_dc_thunk(hdc: c_handle) -> i32 {
    trust { return DeleteDC(hdc); }
}

fn gdi_create_font_indirect_w_thunk(lplf: c_handle) -> c_handle {
    trust { return CreateFontIndirectW(lplf); }
}

fn gdi_select_object_thunk(hdc: c_handle, h: c_handle) -> c_handle {
    trust { return SelectObject(hdc, h); }
}

fn gdi_delete_object_thunk(ho: c_handle) -> i32 {
    trust { return DeleteObject(ho); }
}

fn gdi_get_text_metrics_w_thunk(hdc: c_handle, lptm: c_handle) -> i32 {
    trust { return GetTextMetricsW(hdc, lptm); }
}

fn gdi_get_glyph_outline_w_thunk(
    hdc: c_handle,
    u_char: u32,
    fu_format: u32,
    lpgm: c_handle,
    cj_buffer: u32,
    pv_buffer: c_handle,
    lpmat2: c_handle,
) -> u32 {
    trust {
        return GetGlyphOutlineW(hdc, u_char, fu_format, lpgm, cj_buffer, pv_buffer, lpmat2);
    }
}

fn gdi_get_glyph_indices_w_thunk(
    hdc: c_handle,
    lpstr: c_handle,
    c: i32,
    pgi: c_handle,
    fl: u32,
) -> u32 {
    trust { return GetGlyphIndicesW(hdc, lpstr, c, pgi, fl); }
}

// Query the actual realized GDI32 font face name currently selected into `hdc` via `GetTextFaceW`.
// Used to detect silent Windows font mapper substitution when a requested font is absent on the machine.
pub fn native_get_text_face_utf8(hdc: c_handle) -> Vec<u8> {
    if hdc == c_null() {
        return Vec.new();
    }
    var buf: [u16; 64] = [0u16; 64];
    var copied: i32 = 0;
    trust {
        var bp = buf[0].~&;
        let bh = (bp.^&.cast.<c_handle>()).*;
        copied = GetTextFaceW(hdc, 64, bh);
    }
    if copied <= 0 {
        return Vec.new();
    }
    let lim = if i64(copied) < 64 { i64(copied) } else { 64 };
    return win_font.utf16le_to_utf8(buf[0..64]^, lim);
}

// Build the live Windows `Gdi32FunctionTable` bound directly to `gdi32.dll`.
pub fn native_win32_gdi32_table() -> win_font.Gdi32FunctionTable {
    return trust {
        win_font.Gdi32FunctionTable {
            create_compatible_dc: c_callback(gdi_create_compatible_dc_thunk),
            delete_dc: c_callback(gdi_delete_dc_thunk),
            create_font_indirect_w: c_callback(gdi_create_font_indirect_w_thunk),
            select_object: c_callback(gdi_select_object_thunk),
            delete_object: c_callback(gdi_delete_object_thunk),
            get_text_metrics_w: c_callback(gdi_get_text_metrics_w_thunk),
            get_glyph_outline_w: c_callback(gdi_get_glyph_outline_w_thunk),
            get_glyph_indices_w: c_callback(gdi_get_glyph_indices_w_thunk),
        }
    };
}

// One-call factory for real Windows desktop apps (`win_starter_app`, `inspector_win32_live`):
// returns a `zui_text.FontRegistry` rendering real Segoe UI + Microsoft YaHei UI + SimSun (`Ui`)
// and Consolas + Cascadia Mono + Courier New (`Mono`) system glyphs directly via native Windows `gdi32.dll`.
pub fn create_native_win32_gdi_font_registry() -> zui_text.FontRegistry {
    return win_font.create_win32_gdi_font_registry(native_win32_gdi32_table());
}
