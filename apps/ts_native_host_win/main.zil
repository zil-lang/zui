// ZUI Native Desktop Host for Same-Source TypeScript Components — Windows x64 Entrypoint (`apps/ts_native_host_win`).
//
// Thin Windows x64 OS entrypoint sharing the EXACT SAME platform-neutral `zui_ts_host_core.TsNativeHost`
// as Linux (`apps/ts_native_host`), wired to:
//   - Real native Windows `gdi32.dll` system fonts (`zui_win32_font.gdi32_win_bindings.create_native_win32_gdi_font_registry()`)
//     for Segoe UI + Microsoft YaHei UI + SimSun + Consolas Latin/CJK glyph rasterization
//   - Direct `kernel32.dll` `GetStdHandle` / `ReadFile` / `WriteFile` binary stdin/stdout JSON-Lines IPC
//   - ZERO `dlopen` / `dlsym` / `dlclose`, ZERO POSIX FFI, ZERO third-party DLLs!

import std.env;
import std.fs;
import std.io;
import zui_text;
import zui_ts_host_core as host_core;
import zui_win32_font.gdi32_win_bindings as win32_gdi_fonts;

// Standard Windows `kernel32.dll` pipe/file I/O exports (binary, zero CRLF translation).
extern "C" fn GetStdHandle(n_std_handle: u32) -> i64;
extern "C" fn ReadFile(
    file: i64,
    buffer: u8~&,
    num_bytes: u32,
    bytes_read: u32~&,
    overlapped: c_handle,
) -> i32;
extern "C" fn WriteFile(
    file: i64,
    buffer: u8^&,
    num_bytes: u32,
    written: u32~&,
    overlapped: c_handle,
) -> i32;

fn win_std_input_handle() -> u32 { return 4294967286u32; }  // (DWORD)-10 = STD_INPUT_HANDLE
fn win_std_output_handle() -> u32 { return 4294967285u32; } // (DWORD)-11 = STD_OUTPUT_HANDLE

// Native Windows GDI32 system font backend (Segoe UI + Microsoft YaHei UI + SimSun + Consolas).
fn create_win32_host_fonts() -> zui_text.FontRegistry {
    return win32_gdi_fonts.create_native_win32_gdi_font_registry();
}

fn write_line_stdout(stdout_handle: i64, data: [u8]^) {
    if stdout_handle == 0 || stdout_handle == -1 {
        return;
    }
    var buf: Vec<u8> = Vec.new();
    host_core.push_bytes(buf~, data);
    buf.push(10u8); // '\n'
    let sl = buf.as_slice();
    var off: i64 = 0;
    while off < sl.len() {
        let rem = sl.len() - off;
        let req: u32 = if rem > 65536 { 65536u32 } else { u32(rem) };
        var written: u32 = 0u32;
        var ok: i32 = 0;
        trust {
            ok = WriteFile(stdout_handle, sl[off]^, req, written~, c_null());
        }
        if ok == 0 || written == 0u32 {
            break;
        }
        off += i64(written);
    }
}

struct WinStdinLineReader {
    stdin_handle: i64,
    buf: Vec<u8>,
    pos: i64,
    eof: bool,
}

impl WinStdinLineReader {
    fn new(stdin_handle: i64) -> WinStdinLineReader {
        return WinStdinLineReader {
            stdin_handle: stdin_handle,
            buf: Vec.new(),
            pos: 0,
            eof: stdin_handle == 0 || stdin_handle == -1,
        };
    }

    fn next_line(self~) -> Option<Vec<u8>> {
        var line: Vec<u8> = Vec.new();
        while true {
            while self.pos < self.buf.len() {
                let b = self.buf.as_slice()[self.pos];
                self.pos += 1;
                if b == 10u8 {
                    if line.len() > 0 && line.as_slice()[line.len() - 1] == 13u8 {
                        let _ = line.pop();
                    }
                    return Option.Some(line);
                }
                line.push(b);
            }
            if self.eof {
                if line.len() > 0 {
                    return Option.Some(line);
                }
                return Option.None();
            }
            var chunk: [u8; 4096] = [0u8; 4096];
            var n_read: u32 = 0u32;
            var ok: i32 = 0;
            trust {
                ok = ReadFile(self.stdin_handle, chunk[0]~, 4096u32, n_read~, c_null());
            }
            if ok == 0 || n_read == 0u32 {
                self.eof = true;
                if line.len() > 0 {
                    return Option.Some(line);
                }
                return Option.None();
            }
            self.buf.truncate(0);
            self.pos = 0;
            var k: i64 = 0;
            let count = i64(n_read);
            while k < count {
                self.buf.push(chunk[k]);
                k += 1;
            }
        }
        return Option.None();
    }
}

fn parse_ascii_i64(s: [u8]^) -> i64 {
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < s.len() && s[i] >= 48u8 && s[i] <= 57u8 {
        acc = acc * 10 + i64(s[i] - 48u8);
        i += 1;
    }
    return acc;
}

pub fn main() -> i32 {
    let argc = env.arg_count();
    var script_path: Vec<u8> = Vec.new();
    var width: f64 = 600.0;
    var height: f64 = 400.0;

    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if host_core.bytes_eq(s, "--script") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { script_path = v; }, Option.None() => {} };
                } else if host_core.bytes_eq(s, "--width") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => {
                            let w = parse_ascii_i64(v.as_slice());
                            if w >= 200 { width = f64(w); }
                        },
                        Option.None() => {},
                    };
                } else if host_core.bytes_eq(s, "--height") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => {
                            let h = parse_ascii_i64(v.as_slice());
                            if h >= 200 { height = f64(h); }
                        },
                        Option.None() => {},
                    };
                }
            },
            Option.None() => {},
        };
        i += 1;
    }

    var stdin_h: i64 = -1;
    var stdout_h: i64 = -1;
    trust {
        stdin_h = GetStdHandle(win_std_input_handle());
        stdout_h = GetStdHandle(win_std_output_handle());
    }

    var host = host_core.TsNativeHost.new_with_fonts(
        width,
        height,
        create_win32_host_fonts(),
    );

    if script_path.len() > 0 {
        let data = fs.read_to_bytes(script_path.as_slice()) match {
            .ok(b) => b,
            .err(_) => {
                let _ = io.println("{\"ok\":false,\"error\":\"failed to read script file\"}");
                return 2;
            }
        };
        let s = data.as_slice();
        var start: i64 = 0;
        while start < s.len() {
            var end = start;
            while end < s.len() && s[end] != 10u8 { end += 1; }
            var line_end = end;
            if line_end > start && s[line_end - 1] == 13u8 { line_end -= 1; }
            if line_end > start {
                let (keep, resp) = host.handle_line(s[start..line_end]);
                write_line_stdout(stdout_h, resp.as_slice());
                if !keep { return 0; }
            }
            start = end + 1;
        }
        return 0;
    }

    var reader = WinStdinLineReader.new(stdin_h);
    while true {
        reader.next_line() match {
            Option.None() => { break; }
            Option.Some(line) => {
                if line.len() == 0 { continue; }
                let (keep, resp) = host.handle_line(line.as_slice());
                write_line_stdout(stdout_h, resp.as_slice());
                if !keep { break; }
            }
        };
    }
    return 0;
}
