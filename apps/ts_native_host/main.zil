// ZUI Native Desktop Host for Same-Source TypeScript Components — Linux Entrypoint (`apps/ts_native_host`).
//
// Thin OS entrypoint delegating ALL bridge/reconciler/layout/hit-test/render logic to
// platform-neutral `zui_ts_host_core.TsNativeHost` with Linux FreeType/HarfBuzz system fonts
// (`zui_platform_linux.create_linux_font_registry()`) and unbuffered POSIX stdin/stdout JSON-Lines IPC.

import std.env;
import std.fs;
import std.io;
import zui_ts_host_core as host_core;
import zui_platform_linux;

extern "C" fn read(fd: i32, buf: u8~&, count: usize) -> i64;
extern "C" fn write(fd: i32, buf: u8^&, count: usize) -> i64;

pub fn new_linux_host(width: f64, height: f64) -> host_core.TsNativeHost {
    return host_core.TsNativeHost.new_with_fonts(
        width,
        height,
        zui_platform_linux.create_linux_font_registry(),
    );
}

// ============================================================================
// Unbuffered POSIX stdin/stdout Line IPC Loop
// ============================================================================

fn write_line_stdout(data: [u8]^) {
    var buf: Vec<u8> = Vec.new();
    host_core.push_bytes(buf~, data);
    buf.push(10u8); // '\n'
    let sl = buf.as_slice();
    var off: i64 = 0;
    while off < sl.len() {
        let rem = sl.len() - off;
        var n: i64 = 0;
        trust {
            n = write(1, sl[off].^&, usize(rem));
        }
        if n <= 0 { break; }
        off += n;
    }
}

struct StdinLineReader {
    buf: Vec<u8>,
    pos: i64,
    eof: bool,
}

impl StdinLineReader {
    fn new() -> StdinLineReader {
        return StdinLineReader { buf: Vec.new(), pos: 0, eof: false };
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
            var n: i64 = 0;
            trust {
                n = read(0, chunk[0].~&, 4096usize);
            }
            if n <= 0 {
                self.eof = true;
                if line.len() > 0 {
                    return Option.Some(line);
                }
                return Option.None();
            }
            self.buf.truncate(0);
            self.pos = 0;
            var k: i64 = 0;
            while k < n {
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

    var host = new_linux_host(width, height);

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
                write_line_stdout(resp.as_slice());
                if !keep { return 0; }
            }
            start = end + 1;
        }
        return 0;
    }

    var reader = StdinLineReader.new();
    while true {
        reader.next_line() match {
            Option.None() => { break; }
            Option.Some(line) => {
                if line.len() == 0 { continue; }
                let (keep, resp) = host.handle_line(line.as_slice());
                write_line_stdout(resp.as_slice());
                if !keep { break; }
            }
        };
    }
    return 0;
}
