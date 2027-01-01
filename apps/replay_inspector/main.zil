// ZUI Formal Chinese Replay Inspector & Offline Two-Recording First-Diff Viewer
// (v0.6.2 Thin Linux Host + CLI + X11 Live Window — ZERO Win32 dependency!).
//
// Consumes the shared cross-platform `zui_inspector_core` package identically
// to `apps/inspector_win32`, adding Linux WaylandHost / X11LiveWindow /
// VulkanBackend / AtSpiBridge / zwp_text_input_v3 / async wl_data_device clipboard.

import std.env;
import std.io;
import std.string;
import zui_abi;
import zui_2d;
import zui_host;
import zui_data;
import zui_controls;
import zui_inspector_core;
import zui_platform_linux;

extern "C" fn realpath(path: u8^&, resolved: u8~&) -> usize;
extern "C" fn stat(path: u8^&, buf: u8~&) -> i32;
extern "C" fn lstat(path: u8^&, buf: u8~&) -> i32;
extern "C" fn readlink(path: u8^&, buf: u8~&, bufsiz: usize) -> i64;
extern "C" fn openat(dirfd: i32, path: u8^&, flags: i32, mode: u32) -> i32;
extern "C" fn write(fd: i32, buf: u8^&, count: usize) -> i64;
extern "C" fn close(fd: i32) -> i32;
extern "C" fn unlink(path: u8^&) -> i32;
extern "C" fn zil_glibc_errno_exchange(next: i32) -> i32;

// Kernel-atomic POSIX O_CREAT|O_EXCL exclusive temp-file creator (Linux x86_64).
// Contract matches `zui_inspector_core.write_file_atomic_exclusive_with`:
//   0 => exclusively created brand-new file & wrote all bytes
//   1 => EEXIST (existing file/symlink untouched; caller must try next candidate)
//   2 => I/O error (parent missing/unwritable/short write; cleans up ONLY file created by THIS call)
pub fn linux_exclusive_create_file(tmp_path: [u8]^, data: [u8]^) -> i32 {
    if tmp_path.len() == 0 { return 2; }
    var c_path: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < tmp_path.len() {
        if tmp_path[i] == 0u8 { return 2; }
        c_path.push(tmp_path[i]);
        i += 1;
    }
    c_path.push(0u8);
    let ps = c_path.as_slice();

    // Linux x86_64: AT_FDCWD = -100, O_WRONLY(1) | O_CREAT(64) | O_EXCL(128) | O_CLOEXEC(524288) = 524481, mode = 0o600 = 384.
    var fd: i32 = -1;
    var err: i32 = 0;
    trust {
        let _ = zil_glibc_errno_exchange(0);
        fd = openat(-100, ps[0].^&, 524481, 384u32);
        if fd < 0 {
            err = zil_glibc_errno_exchange(0);
        }
    }
    if fd < 0 {
        if err == 17 { return 1; } // EEXIST = 17 on Linux x86_64
        return 2;
    }

    var written_total: i64 = 0;
    var ok = true;
    while written_total < data.len() {
        let rem = data.len() - written_total;
        var chunk: i64 = 0;
        var werr: i32 = 0;
        trust {
            let _ = zil_glibc_errno_exchange(0);
            chunk = write(fd, data[written_total].^&, usize(rem));
            if chunk < 0 {
                werr = zil_glibc_errno_exchange(0);
            }
        }
        if chunk < 0 {
            if werr == 4 { continue; } // EINTR = 4
            ok = false;
            break;
        }
        if chunk == 0 {
            ok = false;
            break;
        }
        written_total += chunk;
    }

    var close_rc: i32 = 0;
    trust { close_rc = close(fd); }
    if !ok || close_rc != 0 {
        // ONLY unlink because openat(O_CREAT|O_EXCL) succeeded for THIS exact call!
        trust { let _ = unlink(ps[0].^&); }
        return 2;
    }
    return 0;
}

fn read_u32_le(buf: [u8]^, off: i64) -> u32 {
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

fn read_u64_le(buf: [u8]^, off: i64) -> u64 {
    return u64(buf[off])
        | (u64(buf[off + 1]) << 8u64)
        | (u64(buf[off + 2]) << 16u64)
        | (u64(buf[off + 3]) << 24u64)
        | (u64(buf[off + 4]) << 32u64)
        | (u64(buf[off + 5]) << 40u64)
        | (u64(buf[off + 6]) << 48u64)
        | (u64(buf[off + 7]) << 56u64);
}

// Linux x86_64 stat(2)/lstat(2): sizeof(struct stat)=144,
// offsetof(st_dev)=0 (u64), offsetof(st_ino)=8 (u64), offsetof(st_mode)=24 (u32).
// S_IFMT = 0o170000 = 61440u32, S_IFDIR = 0o040000 = 16384u32, S_IFLNK = 0o120000 = 40960u32.
// Returns `(status, st_dev, st_ino, st_mode)`:
//   0 => exists and stat/lstat succeeded
//   1 => ENOENT (2) or ENOTDIR (20)
//   2 => other error (e.g. EACCES, ELOOP, EIO -> indeterminate / fail-closed)
fn linux_stat_impl(path: [u8]^, follow_links: bool) -> (i32, u64, u64, u32) {
    if path.len() == 0 {
        return (1, 0u64, 0u64, 0u32);
    }
    var c_path: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < path.len() {
        if path[i] == 0u8 {
            return (2, 0u64, 0u64, 0u32);
        }
        c_path.push(path[i]);
        i += 1;
    }
    c_path.push(0u8);
    let ps = c_path.as_slice();
    var st_buf: [u8; 144] = [0u8; 144];
    var rc: i32 = -1;
    var err: i32 = 0;
    trust {
        let _ = zil_glibc_errno_exchange(0);
        if follow_links {
            rc = stat(ps[0].^&, st_buf[0].~&);
        } else {
            rc = lstat(ps[0].^&, st_buf[0].~&);
        }
        if rc != 0 {
            err = zil_glibc_errno_exchange(0);
        }
    }
    if rc == 0 {
        let dev = read_u64_le(st_buf[0..144], 0);
        let ino = read_u64_le(st_buf[0..144], 8);
        let mode = read_u32_le(st_buf[0..144], 24);
        return (0, dev, ino, mode);
    }
    if err == 2 || err == 20 {
        return (1, 0u64, 0u64, 0u32);
    }
    return (2, 0u64, 0u64, 0u32);
}

fn linux_stat_dev_ino(path: [u8]^) -> (i32, u64, u64) {
    let (rc, dev, ino, _) = linux_stat_impl(path, true);
    return (rc, dev, ino);
}

fn linux_stat_dev_ino_mode(path: [u8]^) -> (i32, u64, u64, u32) {
    return linux_stat_impl(path, true);
}

fn linux_lstat_info(path: [u8]^) -> (i32, u64, u64, u32) {
    return linux_stat_impl(path, false);
}

fn linux_readlink_bytes(path: [u8]^) -> Option<Vec<u8>> {
    if path.len() == 0 {
        return Option.None();
    }
    var c_path: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < path.len() {
        if path[i] == 0u8 {
            return Option.None();
        }
        c_path.push(path[i]);
        i += 1;
    }
    c_path.push(0u8);
    let ps = c_path.as_slice();
    var buf: [u8; 4096] = [0u8; 4096];
    var n: i64 = -1;
    trust {
        n = readlink(ps[0].^&, buf[0].~&, 4095usize);
    }
    if n <= 0 || n >= 4095 {
        return Option.None();
    }
    var res: Vec<u8> = Vec.new();
    var j: i64 = 0;
    while j < n {
        res.push(buf[j]);
        j += 1;
    }
    return Option.Some(res);
}

fn strip_trailing_slashes_posix(path: [u8]^) -> Vec<u8> {
    var end = path.len();
    while end > 1 && path[end - 1] == 47u8 {
        end -= 1;
    }
    var out: Vec<u8> = Vec.new();
    if end > 0 {
        zui_inspector_core.push_bytes(out~, path[0..end]);
    }
    return out;
}

fn try_realpath_bytes(raw: [u8]^) -> Option<Vec<u8>> {
    if raw.len() == 0 {
        return Option.None();
    }
    var c_in: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(c_in~, raw);
    c_in.push(0u8);
    let in_s = c_in.as_slice();
    var out_buf: [u8; 4096] = [0u8; 4096];
    let rc = trust { realpath(in_s[0].^&, out_buf[0].~&) };
    if rc == 0usize {
        return Option.None();
    }
    var res: Vec<u8> = Vec.new();
    var i: i64 = 0;
    while i < 4096 && out_buf[i] != 0u8 {
        res.push(out_buf[i]);
        i += 1;
    }
    return Option.Some(res);
}

fn join_linux_cwd_raw(cwd: [u8]^, raw: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if raw.len() == 0 {
        return out;
    }
    if raw[0] == 47u8 || cwd.len() == 0 {
        zui_inspector_core.push_bytes(out~, raw);
        return out;
    }
    zui_inspector_core.push_bytes(out~, cwd);
    if cwd[cwd.len() - 1] != 47u8 {
        out.push(47u8);
    }
    zui_inspector_core.push_bytes(out~, raw);
    return out;
}

fn is_dot_or_dotdot(s: [u8]^) -> bool {
    if s.len() == 1 && s[0] == 46u8 {
        return true;
    }
    if s.len() == 2 && s[0] == 46u8 && s[1] == 46u8 {
        return true;
    }
    return false;
}

// Splits a raw POSIX path into `(raw_parent, raw_leaf)` WITHOUT collapsing `..` or `.`.
// Preserves symlinks before `..` (e.g. `s/../out` -> `("s/..", "out")`) so the OS kernel resolves them.
fn split_linux_raw_parent_and_leaf(path: [u8]^) -> (Vec<u8>, Vec<u8>) {
    var parent: Vec<u8> = Vec.new();
    var leaf: Vec<u8> = Vec.new();
    if path.len() == 0 {
        return (parent, leaf);
    }
    var end = path.len();
    while end > 1 && path[end - 1] == 47u8 {
        end -= 1;
    }
    if end == 1 && path[0] == 47u8 {
        parent.push(47u8);
        return (parent, leaf);
    }
    var last_slash: i64 = -1;
    var i: i64 = 0;
    while i < end {
        if path[i] == 47u8 {
            last_slash = i;
        }
        i += 1;
    }
    if last_slash < 0 {
        parent.push(46u8); // "."
        zui_inspector_core.push_bytes(leaf~, path[0..end]);
        return (parent, leaf);
    }
    if last_slash == 0 {
        parent.push(47u8);
    } else {
        var p_end = last_slash;
        while p_end > 1 && path[p_end - 1] == 47u8 {
            p_end -= 1;
        }
        zui_inspector_core.push_bytes(parent~, path[0..p_end]);
    }
    if last_slash + 1 < end {
        zui_inspector_core.push_bytes(leaf~, path[(last_slash + 1)..end]);
    }
    return (parent, leaf);
}

fn join_parent_and_leaf_posix(parent: [u8]^, leaf: [u8]^) -> Vec<u8> {
    var joined: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(joined~, parent);
    if joined.len() == 0 || joined.as_slice()[joined.len() - 1] != 47u8 {
        joined.push(47u8);
    }
    zui_inspector_core.push_bytes(joined~, leaf);
    return joined;
}

fn canonicalize_linux_path(cwd: [u8]^, raw: [u8]^) -> Vec<u8> {
    if raw.len() == 0 {
        return Vec.new();
    }
    let os_raw = join_linux_cwd_raw(cwd, raw);
    try_realpath_bytes(os_raw.as_slice()) match {
        Option.Some(p) => { return p; },
        Option.None() => {},
    };
    let (raw_parent, raw_leaf) = split_linux_raw_parent_and_leaf(os_raw.as_slice());
    if raw_leaf.len() > 0 && !is_dot_or_dotdot(raw_leaf.as_slice()) {
        try_realpath_bytes(raw_parent.as_slice()) match {
            Option.Some(rp) => {
                return join_parent_and_leaf_posix(rp.as_slice(), raw_leaf.as_slice());
            },
            Option.None() => {},
        };
    }
    return zui_inspector_core.normalize_path_lexical_with_policy(
        cwd,
        raw,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
    );
}

fn resolve_linux_existing_identity(
    cwd: [u8]^,
    raw: [u8]^,
    os_path: [u8]^,
    f_dev: u64,
    f_ino: u64,
) -> zui_inspector_core.ResolvedPathIdentity {
    let canonical = try_realpath_bytes(os_path) match {
        Option.Some(rp) => rp,
        Option.None() => zui_inspector_core.normalize_path_lexical_with_policy(
            cwd,
            raw,
            zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        ),
    };
    let (parent_dir, leaf_name) = zui_inspector_core.split_parent_and_leaf(
        canonical.as_slice(),
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
    );
    let (p_rc, p_dev, p_ino) = if parent_dir.len() > 0 {
        linux_stat_dev_ino(parent_dir.as_slice())
    } else {
        (1, 0u64, 0u64)
    };
    let eff_p_dev = if p_rc == 0 { p_dev } else { 0u64 };
    let eff_p_ino = if p_rc == 0 { p_ino } else { 0u64 };
    return zui_inspector_core.ResolvedPathIdentity.existing(
        f_dev,
        0u64,
        f_ino,
        eff_p_dev,
        0u64,
        eff_p_ino,
        leaf_name,
        canonical,
    );
}

pub fn resolve_linux_path_identity(cwd: [u8]^, raw: [u8]^) -> zui_inspector_core.ResolvedPathIdentity {
    if raw.len() == 0 {
        return zui_inspector_core.ResolvedPathIdentity.empty();
    }
    let os_raw = join_linux_cwd_raw(cwd, raw);
    let (f_rc, f_dev, f_ino) = linux_stat_dev_ino(os_raw.as_slice());
    if f_rc == 0 {
        return resolve_linux_existing_identity(cwd, raw, os_raw.as_slice(), f_dev, f_ino);
    }
    if f_rc == 2 {
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
    }

    // stat(2) returned ENOENT/ENOTDIR: distinguish a dangling symlink from a regular missing leaf
    // via lstat(2) + iterative readlink(2) (max depth 40, matching Linux SYMLOOP_MAX).
    let lstat_probe = strip_trailing_slashes_posix(os_raw.as_slice());
    let (l_rc, _, _, l_mode) = linux_lstat_info(lstat_probe.as_slice());
    if l_rc == 2 {
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
    }
    if l_rc == 0 {
        if (l_mode & 61440u32) != 40960u32 {
            // Entry exists according to lstat (non-symlink) despite stat ENOENT/ENOTDIR -> fail-closed!
            return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
        }
        // Dangling symlink: follow symlink chain iteratively to resolve the final missing target.
        var cur_path = lstat_probe;
        var depth: i32 = 0;
        var reached_missing = false;
        while depth < 40 {
            let target_opt = linux_readlink_bytes(cur_path.as_slice());
            let target = target_opt match {
                Option.Some(t) => t,
                Option.None() => {
                    return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
                },
            };
            if target.len() == 0 {
                return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
            }
            let ts = target.as_slice();
            if ts[ts.len() - 1] == 47u8 {
                // Dangling directory-intent symlink target (trailing '/') -> cannot prove safe file target; fail-closed!
                return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
            }
            var next_path: Vec<u8> = Vec.new();
            if ts[0] == 47u8 {
                zui_inspector_core.push_bytes(next_path~, ts);
            } else {
                let (cur_parent, _) = split_linux_raw_parent_and_leaf(cur_path.as_slice());
                let resolved_base = try_realpath_bytes(cur_parent.as_slice()) match {
                    Option.Some(rp) => rp,
                    Option.None() => cur_parent,
                };
                next_path = join_parent_and_leaf_posix(resolved_base.as_slice(), ts);
            }

            let (nl_rc, _, _, nl_mode) = linux_lstat_info(next_path.as_slice());
            if nl_rc == 0 {
                if (nl_mode & 61440u32) == 40960u32 {
                    cur_path = next_path;
                    depth += 1;
                    continue;
                }
                let (ns_rc, ns_dev, ns_ino) = linux_stat_dev_ino(next_path.as_slice());
                if ns_rc == 0 {
                    return resolve_linux_existing_identity(cwd, raw, next_path.as_slice(), ns_dev, ns_ino);
                }
                return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
            }
            if nl_rc == 1 {
                cur_path = next_path;
                reached_missing = true;
                break;
            }
            return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
        }
        if !reached_missing {
            // Symlink loop or chain > 40 hops -> fail-closed (exit 5), preserving symlink entries!
            return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
        }

        // Resolve final non-existent target's raw parent without collapsing `..` in userspace.
        let (t_parent, t_leaf) = split_linux_raw_parent_and_leaf(cur_path.as_slice());
        if t_leaf.len() == 0 || is_dot_or_dotdot(t_leaf.as_slice()) {
            return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
        }
        let (tp_rc, tp_dev, tp_ino, tp_mode) = linux_stat_dev_ino_mode(t_parent.as_slice());
        if tp_rc == 0 && (tp_mode & 61440u32) == 16384u32 {
            let canonical = try_realpath_bytes(t_parent.as_slice()) match {
                Option.Some(rp) => join_parent_and_leaf_posix(rp.as_slice(), t_leaf.as_slice()),
                Option.None() => join_parent_and_leaf_posix(t_parent.as_slice(), t_leaf.as_slice()),
            };
            return zui_inspector_core.ResolvedPathIdentity.missing_with_parent(
                tp_dev,
                0u64,
                tp_ino,
                t_leaf,
                canonical,
            );
        }
        // Dangling symlink whose target parent is missing/non-dir/inaccessible: fail-closed (exit 5)!
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
    }

    // Regular missing path (lstat confirmed NOT a symlink): split WITHOUT collapsing `..` first so
    // the kernel resolves symlinks before `..` (e.g. `s/../out` where `s -> real/dir` -> parent `real`).
    let (raw_parent, raw_leaf) = split_linux_raw_parent_and_leaf(os_raw.as_slice());
    if raw_leaf.len() == 0 || is_dot_or_dotdot(raw_leaf.as_slice()) {
        let fallback = zui_inspector_core.normalize_path_lexical_with_policy(
            cwd,
            raw,
            zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        );
        return zui_inspector_core.ResolvedPathIdentity.missing_parent(raw_leaf, fallback);
    }

    let (p_rc, p_dev, p_ino) = linux_stat_dev_ino(raw_parent.as_slice());
    if p_rc == 0 {
        let canonical = try_realpath_bytes(raw_parent.as_slice()) match {
            Option.Some(rp) => join_parent_and_leaf_posix(rp.as_slice(), raw_leaf.as_slice()),
            Option.None() => join_parent_and_leaf_posix(raw_parent.as_slice(), raw_leaf.as_slice()),
        };
        return zui_inspector_core.ResolvedPathIdentity.missing_with_parent(
            p_dev,
            0u64,
            p_ino,
            raw_leaf,
            canonical,
        );
    }
    if p_rc == 2 {
        return zui_inspector_core.ResolvedPathIdentity.unresolvable_indeterminate(os_raw);
    }
    let fallback = zui_inspector_core.normalize_path_lexical_with_policy(
        cwd,
        raw,
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
    );
    return zui_inspector_core.ResolvedPathIdentity.missing_parent(raw_leaf, fallback);
}

// ============================================================================
// Re-exported Canonical Action IDs & Tab Keys (delegated to zui_inspector_core)
// ============================================================================

pub fn act_search_submit() -> u32 { return zui_inspector_core.act_search_submit(); }
pub fn act_toggle_filter_bar() -> u32 { return zui_inspector_core.act_toggle_filter_bar(); }
pub fn act_toggle_only_diff() -> u32 { return zui_inspector_core.act_toggle_only_diff(); }
pub fn act_toggle_only_failed() -> u32 { return zui_inspector_core.act_toggle_only_failed(); }
pub fn act_locate_first_diff() -> u32 { return zui_inspector_core.act_locate_first_diff(); }
pub fn act_copy_location() -> u32 { return zui_inspector_core.act_copy_location(); }
pub fn act_toggle_theme() -> u32 { return zui_inspector_core.act_toggle_theme(); }
pub fn act_toggle_detail_popup() -> u32 { return zui_inspector_core.act_toggle_detail_popup(); }
pub fn act_select_event() -> u32 { return zui_inspector_core.act_select_event(); }
pub fn act_tab_overview() -> u32 { return zui_inspector_core.act_tab_overview(); }
pub fn act_tab_diff() -> u32 { return zui_inspector_core.act_tab_diff(); }
pub fn act_close_popup() -> u32 { return zui_inspector_core.act_close_popup(); }
pub fn act_open_swap_b() -> u32 { return zui_inspector_core.act_open_swap_b(); }
pub fn act_submit_swap_b() -> u32 { return zui_inspector_core.act_submit_swap_b(); }
pub fn act_cancel_swap_b() -> u32 { return zui_inspector_core.act_cancel_swap_b(); }
pub fn act_focus_search() -> u32 { return zui_inspector_core.act_focus_search(); }
pub fn act_toggle_recorded_flag() -> u32 { return zui_inspector_core.act_toggle_recorded_flag(); }

pub fn tab_key_overview() -> u32 { return zui_inspector_core.tab_key_overview(); }
pub fn tab_key_diff() -> u32 { return zui_inspector_core.tab_key_diff(); }

// ============================================================================
// Frame Render & Verification Outcome
// ============================================================================

pub struct RenderFrameOutcome {
    pub width_px: i64,
    pub height_px: i64,
    pub scale: f64,
    pub draw_ops: i64,
    pub glyph_count: i64,
    pub mask_count: i64,
    pub timeline_drawn_items: i64,
    pub timeline_culled_items: i64,
    pub timeline_labels_drawn: i64,
    pub vulkan_passes: i64,
    pub a11y_nodes: i64,
    pub atspi_nodes: i64,
    pub checksum_u64: u64,
    pub ppm_written: bool,
    pub ppm_bytes: i64,
    pub tree_rebuilds: u64,
    pub layout_runs: u64,
    pub paint_runs: u64,
    pub partial_text_updates: u64,
    pub semantics_updates: u64,
    pub detail_text_updates: u64,
    pub detail_text_skips: u64,
}

// ============================================================================
// InspectorApp: Thin Linux Host Shell around Shared zui_inspector_core
// ============================================================================

pub struct InspectorApp {
    pub core: zui_inspector_core.InspectorCore,
    pub host: zui_platform_linux.WaylandHost,
    pub atspi: zui_platform_linux.AtSpiBridge,
    pub vulkan: zui_platform_linux.VulkanBackend,
    pub last_clipboard_offer_id: u64,
    pub last_clipboard_ticket: zui_abi.AsyncReqTicket,
    pub last_popup_spec: zui_platform_linux.XdgPositionerSpec,
}

impl InspectorApp {
    pub fn new(width: f64, height: f64, scale: f64) -> InspectorApp {
        let probe = zui_platform_linux.probe_linux_runtime();
        var host = zui_platform_linux.WaylandHost.new_desktop_wayland(1u64, width, height, scale, probe);
        let root = host.driver.root;
        let dev = host.driver.device;

        var vk = zui_platform_linux.VulkanBackend.new(dev, host.probe^);
        vk.device_state.attach_surface(host.driver.surface);

        let linux_fonts = zui_platform_linux.create_linux_font_registry();
        let core = zui_inspector_core.InspectorCore.new_with_fonts(host.driver~, linux_fonts);
        host.text_input.enter(core.search_editor.session.session);

        let empty_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.zero());
        let empty_spec = zui_platform_linux.lower_popup_anchor_to_xdg_positioner(
            0u64,
            empty_anchor,
            zui_abi.SizeF.zero(),
        );

        var app = InspectorApp {
            core: core,
            host: host,
            atspi: zui_platform_linux.AtSpiBridge.new(root),
            vulkan: vk,
            last_clipboard_offer_id: 0u64,
            last_clipboard_ticket: zui_abi.AsyncReqTicket.invalid(),
            last_popup_spec: empty_spec,
        };
        app.sync_atspi();
        return app;
    }

    pub fn sync_atspi(self~) {
        let summary = zui_host.SemanticsUpdateSummary {
            root: self.core.a11y_tree.root,
            tree_gen: self.core.a11y_tree.tree_gen,
            base_rev: self.core.a11y_tree.rev,
            next_rev: self.core.a11y_tree.rev,
            is_full_snapshot: true,
            node_count: self.core.a11y_tree.nodes.len(),
            focused_node_id: self.core.a11y_tree.focused_node_id,
            needs_full_resync: false,
        };
        self.atspi.sync_from_tree(self.core.a11y_tree^, summary);
    }

    pub fn sync_ui(self~) {
        self.core.sync_ui_if_needed(self.host.driver~);
        self.sync_atspi();
    }

    // Trusted external dual-recording load (UI-1).
    pub fn load_external_recordings(self~, path_a: [u8]^, path_b: [u8]^) -> zui_inspector_core.LoadOutcome {
        return self.core.load_external_pair(self.host.driver~, path_a, path_b);
    }

    // Trusted external single-recording load (UI-1: never silently loads built-in demo).
    pub fn load_single_recording(self~, path_a: [u8]^) -> zui_inspector_core.LoadOutcome {
        return self.core.load_single_recording(self.host.driver~, path_a);
    }

    // Safe swap of candidate recording B (UI-1: preserves previous valid pair on failure).
    pub fn replace_candidate_file(self~, path_b: [u8]^) -> zui_inspector_core.LoadOutcome {
        return self.core.swap_recording_b(self.host.driver~, path_b);
    }

    // GM Rule #2: Async clipboard write via WaylandClipboardBridge with GestureToken.
    pub fn copy_selected_location_async(self~, timestamp_ns: u64) -> (zui_host.ServiceReceipt, u64) {
        let loc = self.core.format_selected_location();
        self.core.last_copied_location = zui_data.clone_string_safe(loc^);
        let gesture = self.host.driver.mint_gesture_token(timestamp_ns);
        let (rec, oid) = self.host.clipboard.request_clipboard_write(
            self.host.driver~,
            gesture,
            1u64,
            self.core.copy_loc_el.binding.node_slot,
            self.core.copy_loc_el.binding.node_gen,
            string.as_bytes(loc^),
        );
        self.last_clipboard_offer_id = oid;
        self.last_clipboard_ticket = rec.ticket;
        return (rec, oid);
    }

    // Bridge platform side-effects requested by shared InspectorCore input handlers.
    pub fn handle_input_result(self~, res: zui_inspector_core.InputResult, ts: u64) {
        if res.wants_clipboard_copy {
            let _ = self.copy_selected_location_async(ts);
        }
        if res.wants_popup_open {
            var anchor_rect = zui_abi.RectF.new(
                zui_abi.f64_max(120.0, self.host.driver.env.viewport.w - 256.0),
                44.0,
                96.0,
                32.0,
            );
            let pidx = self.core.tree.find_index_by_node_id(self.core.popup_btn_el.node_id);
            if pidx >= 0 {
                let nr = self.core.tree.nodes.as_slice()[pidx].rect;
                if !nr.is_empty() {
                    anchor_rect = nr;
                }
            }
            let p_anchor = zui_abi.PopupAnchor.below(anchor_rect);
            self.last_popup_spec = self.host.open_xdg_popup(
                77u64,
                self.core.popup_btn_el.binding,
                p_anchor,
                zui_abi.SizeF.new(240.0, 110.0),
            );
        }
    }

    // Linux zwp_text_input_v3 Chinese IME preedit + commit without triggering form submit.
    pub fn ime_preedit_and_commit(
        self~,
        preedit_utf8: [u8]^,
        commit_utf8: [u8]^,
        serial: u32,
        timestamp_ns: u64,
    ) -> zui_controls.EditorKeyOutcome {
        self.host.text_input.on_preedit_string(preedit_utf8, preedit_utf8.len());
        let _ = self.host.text_input.on_done(serial, self.core.search_editor.session~);

        let enter_ev = zui_abi.KeyEvent {
            intent: zui_abi.KeyIntent.Confirm,
            physical_key: 13u32,
            pressed: true,
            repeat: false,
            modifiers: zui_abi.Modifiers.none(),
            timestamp_ns: timestamp_ns,
        };
        let gesture = self.host.driver.mint_gesture_token(timestamp_ns);
        let key_out = self.core.search_editor.handle_key_event(
            enter_ev,
            gesture,
            self.host.driver.services~,
            self.core.unicode^,
        );

        if !zui_data.utf8_contains_fold(self.core.search_editor.committed_bytes(), commit_utf8) {
            self.host.text_input.on_commit_string(commit_utf8);
            self.host.text_input.on_preedit_string("", 0);
            let _ = self.host.text_input.on_done(serial + 1u32, self.core.search_editor.session~);
        }

        let _ = self.core.diag.record_text_session_edit(
            timestamp_ns,
            self.core.search_editor.session^,
            self.core.search_editor.committed_bytes(),
        );
        self.core.run_filter_sync(self.host.driver~);
        return key_out;
    }

    // ========================================================================
    // UI-3: ONE SINGLE UNIFIED RENDER PATH (Live X11 Window == Headless PPM!)
    // When `present_via_wl_shm == false` (X11 live window), NO redundant wl_shm
    // BGRA conversion runs and dirty flags are cleared strictly ONLY after
    // `X11LiveWindow.present_surface_checked` returns `PresentOutcome.Accepted`.
    // ========================================================================

    pub fn render_surface_for_target(
        self~,
        write_ppm_path: [u8]^,
        present_via_wl_shm: bool,
    ) -> (zui_2d.SoftwareSurface, RenderFrameOutcome) {
        // Propagate host-initiated dirty flags (e.g. fractional DPI change, surface attach).
        if self.host.driver.dirty_layout {
            self.core.dirty_layout = true;
        }
        if self.host.driver.dirty_paint {
            self.core.dirty_paint = true;
        }

        let frame_env_rev = self.host.driver.env.rev;
        let cov_layout_rev = self.host.driver.layout_dirty_rev;
        let cov_paint_rev = self.host.driver.paint_dirty_rev;

        let bundle = self.core.render_frame_bundle_with_writer(
            self.host.driver~,
            write_ppm_path,
            linux_exclusive_create_file,
        );
        if write_ppm_path.len() > 0 && !bundle.metrics.ppm_written {
            let err_b = string.as_bytes(bundle.ppm_error^);
            if err_b.len() > 0 {
                let _ = io.println(err_b);
            }
        }

        // Compile lifecycle-checked Vulkan render plan from bundle.prepared (device + surface + env_rev).
        self.vulkan.on_env_changed(frame_env_rev);
        let vk_passes: i64 = self.vulkan.compile_prepared_frame(bundle.prepared^) match {
            .ok(plan) => plan.passes.len(),
            .err(_) => 0,
        };

        // Sync Linux AT-SPI bridge from shared SemanticsTree.
        self.sync_atspi();

        // Present via wl_shm ONLY on headless/Wayland path with coverage-checked PresentReceipt!
        let m = bundle.metrics;
        if present_via_wl_shm {
            let _ = self.host.present_software_checked(
                bundle.surface^,
                zui_abi.RectI.new(0, 0, m.width_px, m.height_px),
                frame_env_rev,
                bundle.prepared.output_seq.seq,
                cov_layout_rev,
                cov_paint_rev,
            );
        }

        let outcome = RenderFrameOutcome {
            width_px: m.width_px,
            height_px: m.height_px,
            scale: m.scale,
            draw_ops: m.draw_ops,
            glyph_count: m.glyph_count,
            mask_count: m.mask_count,
            timeline_drawn_items: m.timeline_drawn_items,
            timeline_culled_items: m.timeline_culled_items,
            timeline_labels_drawn: m.timeline_labels_drawn,
            vulkan_passes: vk_passes,
            a11y_nodes: m.a11y_nodes,
            atspi_nodes: self.atspi.node_count(),
            checksum_u64: m.checksum_u64,
            ppm_written: m.ppm_written,
            ppm_bytes: m.ppm_bytes,
            tree_rebuilds: m.tree_rebuilds,
            layout_runs: m.layout_runs,
            paint_runs: m.paint_runs,
            partial_text_updates: m.partial_text_updates,
            semantics_updates: m.semantics_updates,
            detail_text_updates: m.detail_text_updates,
            detail_text_skips: m.detail_text_skips,
        };
        return (bundle.surface, outcome);
    }

    pub fn render_to_surface(self~, write_ppm_path: [u8]^) -> (zui_2d.SoftwareSurface, RenderFrameOutcome) {
        return self.render_surface_for_target(write_ppm_path, true);
    }

    pub fn render_frame(self~, write_ppm_path: [u8]^) -> RenderFrameOutcome {
        let (_, out) = self.render_surface_for_target(write_ppm_path, true);
        return out;
    }

    fn present_live_wayland_frame(self~, win: zui_platform_linux.WaylandLiveWindow~) -> zui_host.PresentOutcome {
        var cand = zui_host.PresentCandidate.capture(self.host.driver^, self.core.last_output_seq + 1u64);
        let (surf, _) = self.render_surface_for_target("", false);
        cand.output_seq = self.core.last_output_seq;
        cand.width_px = surf.width;
        cand.height_px = surf.height;
        let pre_ok = self.host.driver.validate_present_candidate(cand);
        if !pre_ok.is_accepted() {
            let _ = self.host.driver.on_present_receipt(cand.into_receipt(pre_ok));
            return pre_ok;
        }
        let po = win.present_surface_checked(surf^);
        let _ = self.host.driver.on_present_receipt(cand.into_receipt(po));
        return po;
    }

    // ========================================================================
    // UI-2/UI-3: Real-Clock, Bounded-Batch, Single-Present Native Wayland Loop
    // Uses real `xdg_toplevel` configure/ack_configure, `wl_shm` double-buffered
    // `wl_buffer.release` reuse, `wl_seat` pointer/keyboard input, and 0% idle poll.
    // ========================================================================

    pub fn run_live_wayland_window(
        self~,
        win_in: zui_platform_linux.WaylandLiveWindow,
        max_events: i64,
        write_ppm_path: [u8]^,
        wayland_smoke: bool,
    ) -> i32 {
        var win = win_in;
        if win.width > 0 && win.height > 0 {
            let cur_w = zui_abi.snap_edge(self.host.driver.env.viewport.w, 1.0);
            let cur_h = zui_abi.snap_edge(self.host.driver.env.viewport.h, 1.0);
            if win.width != cur_w || win.height != cur_h {
                self.core.on_viewport_resized(self.host.driver~, f64(win.width), f64(win.height));
                self.vulkan.on_env_changed(self.host.driver.env.rev);
            }
        }

        // Initial render + Wayland wl_shm frame commit + roundtrip!
        let init_po = self.present_live_wayland_frame(win~);
        let rt_ok = if init_po.is_accepted() { win.roundtrip() } else { false };
        if !init_po.is_accepted()
            || !rt_ok
            || win.frames_committed_count == 0u64
            || win.protocol_errors_count > 0u64
        {
            let _ = io.println("错误: Wayland 实窗首帧提交失败或合成器断开/协议错误");
            win.close();
            return 8;
        }
        let _ = io.println("WAYLAND_LIVE_WINDOW_READY");

        var running = true;
        var close_requested = false;
        var handled: i64 = 0;
        var external_pointer_events: i64 = 0;
        var external_key_events: i64 = 0;
        var internal_smoke_events: i64 = 0;
        var smoke_failed = false;
        var smoke_fail_reason: i32 = 0;
        var idle_waits: i64 = 0;
        var smoke_done = false;
        let max_events_per_batch: i64 = 16;

        bg_bus_scope: {
            let bg_bus = zui_inspector_core.BgSearchBus.new()@bg_bus_scope;
            bg_worker_scope: {
                let bg_worker = go@bg_worker_scope zui_inspector_core.bg_search_worker_loop(bg_bus);
                self.core.attach_bg_search(true);
                zui_inspector_core.sync_bg_search_bus(bg_bus, self.core~);

                while running {
                    var need_redraw = false;
                    var drained_any = false;
                    var draining = true;
                    var batch_events: i64 = 0;

                    while draining && !close_requested && batch_events < max_events_per_batch {
                        let ev = win.poll_next_event(self.host.driver.env.rev);
                        ev match {
                            zui_platform_linux.WaylandOsEvent.None => {
                                draining = false;
                            },
                            zui_platform_linux.WaylandOsEvent.Configure(nw, nh) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                if nw > 0 && nh > 0 {
                                    self.core.on_viewport_resized(self.host.driver~, f64(nw), f64(nh));
                                    self.vulkan.on_env_changed(self.host.driver.env.rev);
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.WaylandOsEvent.Pointer(pe) => {
                                handled += 1;
                                external_pointer_events += 1;
                                batch_events += 1;
                                drained_any = true;
                                let r = self.core.handle_pointer_event(self.host.driver~, pe);
                                self.handle_input_result(r, pe.timestamp_ns);
                                if r.needs_redraw {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.WaylandOsEvent.Scroll(_, dy, _, _) => {
                                handled += 1;
                                external_pointer_events += 1;
                                batch_events += 1;
                                drained_any = true;
                                if self.core.scroll_list_by(self.host.driver~, dy) {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.WaylandOsEvent.KeyInput(ki) => {
                                handled += 1;
                                external_key_events += 1;
                                batch_events += 1;
                                drained_any = true;
                                let r = self.core.handle_key_and_text(
                                    self.host.driver~,
                                    ki.key,
                                    ki.keysym,
                                    ki.text_utf8.as_slice(),
                                );
                                self.handle_input_result(r, ki.key.timestamp_ns);
                                if r.needs_redraw {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.WaylandOsEvent.CloseRequested => {
                                handled += 1;
                                close_requested = true;
                                running = false;
                            },
                        };
                        if max_events > 0 && handled >= max_events {
                            close_requested = true;
                            running = false;
                        }
                    }

                    // Headless compositor smoke mode: dispatch an internal simulated pointer click onto
                    // "仅看差异" checkbox from live ControlTree (counted separately from external wl_pointer),
                    // sync & boundedly await any async background search result, verify frame 2 commit,
                    // wait boundedly on wl_buffer.release (failing closed with exit 8 on timeout/error), and close!
                    if wayland_smoke && !smoke_done && !close_requested {
                        smoke_done = true;
                        let cidx = self.core.tree.find_index_by_node_id(self.core.only_diff_el.node_id);
                        if cidx >= 0 {
                            let _ = io.println("WAYLAND_SMOKE_INTERNAL_CLICK: 仅用于无头合成器自检，不等同于外部 wl_pointer 输入");
                            let crect = self.core.tree.nodes.as_slice()[cidx].rect;
                            let cpt = zui_abi.PointF.new(crect.x + crect.w * 0.5, crect.y + crect.h * 0.5);
                            let erev = self.host.driver.env.rev;
                            let r_dn = self.core.handle_pointer_event(
                                self.host.driver~,
                                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, cpt, erev, 1u64, 1000u64, 1u32),
                            );
                            self.handle_input_result(r_dn, 1000u64);
                            let r_up = self.core.handle_pointer_event(
                                self.host.driver~,
                                zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, cpt, erev, 1u64, 2000u64, 0u32),
                            );
                            self.handle_input_result(r_up, 2000u64);
                            internal_smoke_events += 2;
                            handled += 2;

                            // Sync background worker and boundedly wait (<= 500ms) for async query
                            // result to arrive and commit BEFORE rendering & presenting frame 2!
                            zui_inspector_core.sync_bg_search_bus(bg_bus, self.core~);
                            if self.core.search_in_flight {
                                let settled = zui_inspector_core.wait_bg_search_idle_bounded(
                                    bg_bus,
                                    self.core~,
                                    self.host.driver~,
                                    500u64,
                                );
                                if !settled || self.core.search_in_flight {
                                    smoke_failed = true;
                                    smoke_fail_reason = 1;
                                }
                            }

                            if !smoke_failed {
                                let p2 = self.present_live_wayland_frame(win~);
                                let rt2_ok = if p2.is_accepted() { win.roundtrip() } else { false };
                                if !p2.is_accepted() || !rt2_ok || win.protocol_errors_count > 0u64 {
                                    smoke_failed = true;
                                    smoke_fail_reason = 2;
                                } else {
                                    // Bounded event-dispatch loop (<= 500ms, 0% CPU poll(2), no fixed sleep):
                                    // stops immediately on first wl_buffer.release, protocol error, CloseRequested/EOF, or deadline.
                                    let rel_ok = win.wait_for_buffer_release_bounded(1u64, 500000000u64, erev);
                                    if !rel_ok || win.buffers_released_count == 0u64 || win.protocol_errors_count > 0u64 {
                                        smoke_failed = true;
                                        smoke_fail_reason = 3;
                                    }
                                }
                            }
                        } else {
                            smoke_failed = true;
                            smoke_fail_reason = 4;
                        }
                        if !smoke_failed {
                            win.request_close();
                        }
                        close_requested = true;
                        running = false;
                    }

                    if !running {
                        break;
                    }

                    zui_inspector_core.sync_bg_search_bus(bg_bus, self.core~);
                    if zui_inspector_core.poll_bg_search_bus(bg_bus, self.core~, self.host.driver~) > 0 {
                        need_redraw = true;
                    }

                    let now_ns = zui_platform_linux.monotonic_now_ns();
                    let step_out = self.host.driver.step(now_ns, 16);
                    if need_redraw || step_out.needs_frame {
                        let _ = self.present_live_wayland_frame(win~);
                        idle_waits = 0;
                    } else if drained_any {
                        idle_waits = 0;
                    }

                    if !close_requested {
                        let after_ns = zui_platform_linux.monotonic_now_ns();
                        let post_step = self.host.driver.step(after_ns, 16);
                        if post_step.needs_frame && !close_requested {
                            let _ = self.present_live_wayland_frame(win~);
                        } else if batch_events < max_events_per_batch {
                            let max_wait_ms: i32 = if self.core.search_in_flight { 1 } else if max_events > 0 { 100 } else { 250 };
                            let got_ev = win.wait_for_event_deadline(after_ns, post_step.earliest_deadline_ns, max_wait_ms);
                            if !got_ev {
                                if !win.is_connected() {
                                    running = false;
                                } else if max_events > 0 && !self.core.search_in_flight {
                                    idle_waits += 1;
                                    if idle_waits >= 5 {
                                        running = false;
                                    }
                                }
                            }
                        }
                    }
                }

                zui_inspector_core.shutdown_bg_search_bus(bg_bus, self.core~);
                let _ = bg_worker.wait();
                self.core.attach_bg_search(false);
            }
        }

        if smoke_failed {
            if smoke_fail_reason == 1 {
                let _ = io.println("错误: Wayland 实窗 smoke 异步搜索超时未完成");
            } else if smoke_fail_reason == 2 {
                let _ = io.println("错误: Wayland 实窗 smoke 第二帧提交失败或合成器断开/协议错误");
            } else if smoke_fail_reason == 3 {
                let _ = io.println("错误: Wayland 实窗 smoke 等待 wl_buffer.release 超时或发生协议错误/断开");
            } else {
                let _ = io.println("错误: Wayland 实窗 smoke 未找到“仅看差异”控件或内部自检失败");
            }
            win.close();
            return 8;
        }

        // Write final live screenshot ONLY if --ppm <path> was explicitly requested.
        var ppm_failed = false;
        if write_ppm_path.len() > 0 {
            let ppm_out = self.render_frame(write_ppm_path);
            if !ppm_out.ppm_written {
                ppm_failed = true;
            }
        }

        if win.is_connected() {
            let _ = win.roundtrip();
        }
        let acks = win.configure_acks_count;
        let committed = win.frames_committed_count;
        let released = win.buffers_released_count;
        let proto_errs = win.protocol_errors_count;
        let compositor_closes = win.compositor_close_events_count;
        win.close();

        print_kv_i64("Wayland 实窗处理事件数: ", handled);
        print_kv_i64("Wayland 实窗外部指针事件数: ", external_pointer_events);
        print_kv_i64("Wayland 实窗外部键盘事件数: ", external_key_events);
        print_kv_i64("Wayland 实窗内部模拟事件数(smoke): ", internal_smoke_events);
        print_kv_u64("Wayland 实窗合成器关闭事件数(xdg_toplevel.close): ", compositor_closes);
        print_kv_u64("Wayland 实窗 configure 应答次数: ", acks);
        print_kv_u64("Wayland 实窗提交帧数: ", committed);
        print_kv_u64("Wayland 实窗 wl_buffer.release 回收次数: ", released);
        print_kv_u64("Wayland 实窗协议错误数: ", proto_errs);
        print_kv_i64("Wayland 实窗过滤匹配事件数: ", self.core.filtered_indices.len());
        print_kv_i64("Wayland 实窗结束时选中步骤: #", self.core.selected_step);
        print_kv_i64("Wayland 实窗离线首差步骤: #", self.core.diff_report.first_diff_step());
        print_kv_u64("控件树重建次数(tree_rebuilds): ", self.core.tree_rebuilds);
        print_kv_u64("布局运行次数(layout_runs): ", self.core.layout_runs);
        print_kv_u64("绘制运行次数(paint_runs): ", self.core.paint_runs);
        if proto_errs > 0u64 {
            let _ = io.println("错误: Wayland 合成器报告协议错误");
            return 7;
        }
        if ppm_failed {
            let _ = io.println("错误: 无法写出 PPM 截图（Wayland 实窗退出路径）");
            return 6;
        }
        return 0;
    }

    // Unified live window entrypoint: tries native Wayland (`WAYLAND_DISPLAY`) FIRST,
    // falls back to native X11 (`DISPLAY`), and explicitly reports `WINDOWLESS_FALLBACK`
    // only when neither display server is available!
    pub fn run_live_window(
        self~,
        max_events: i64,
        write_ppm_path: [u8]^,
        wayland_smoke: bool,
    ) -> i32 {
        let vp = self.host.driver.env.viewport;
        let w_px = zui_abi.snap_edge(vp.w, 1.0);
        let h_px = zui_abi.snap_edge(vp.h, 1.0);
        zui_platform_linux.WaylandLiveWindow.open("ZUI 中文回放检查器 v0.6.2", w_px, h_px) match {
            Option.Some(wl_win) => {
                return self.run_live_wayland_window(wl_win, max_events, write_ppm_path, wayland_smoke);
            },
            Option.None() => {},
        };
        return self.run_live_x11_window(max_events, write_ppm_path);
    }

    fn present_live_x11_frame(self~, win: zui_platform_linux.X11LiveWindow~) {
        var cand = zui_host.PresentCandidate.capture(self.host.driver^, self.core.last_output_seq + 1u64);
        let (surf, _) = self.render_surface_for_target("", false);
        cand.output_seq = self.core.last_output_seq;
        cand.width_px = surf.width;
        cand.height_px = surf.height;
        let pre_ok = self.host.driver.validate_present_candidate(cand);
        if !pre_ok.is_accepted() {
            let _ = self.host.driver.on_present_receipt(cand.into_receipt(pre_ok));
            return;
        }
        let po = win.present_surface_checked(surf^);
        let _ = self.host.driver.on_present_receipt(cand.into_receipt(po));
    }

    // ========================================================================
    // UI-2/UI-3: Real-Clock, Bounded-Batch, Single-Present Linux X11 Loop
    // ========================================================================

    pub fn run_live_x11_window(self~, max_events: i64, write_ppm_path: [u8]^) -> i32 {
        let vp = self.host.driver.env.viewport;
        let w_px = zui_abi.snap_edge(vp.w, 1.0);
        let h_px = zui_abi.snap_edge(vp.h, 1.0);
        var win = zui_platform_linux.X11LiveWindow.open("ZUI 中文回放检查器 v0.6.2", w_px, h_px) match {
            Option.Some(w) => w,
            Option.None() => {
                let _ = io.println("WINDOWLESS_FALLBACK: 未检测到可用 Wayland (WAYLAND_DISPLAY) 或 X11 (DISPLAY)，跳过实窗并退回无窗渲染。");
                let fb_out = self.render_frame(write_ppm_path);
                if write_ppm_path.len() > 0 && !fb_out.ppm_written {
                    let _ = io.println("错误: 无法写出 PPM 截图（无窗回退路径）");
                    return 6;
                }
                return 0;
            },
        };

        // Initial render + single X11 present exit with coverage-checked PresentReceipt!
        self.present_live_x11_frame(win~);
        let _ = io.println("X11_LIVE_WINDOW_READY");

        var running = true;
        var close_requested = false;
        var handled: i64 = 0;
        var idle_waits: i64 = 0;
        let max_events_per_batch: i64 = 16;

        bg_bus_scope: {
            let bg_bus = zui_inspector_core.BgSearchBus.new()@bg_bus_scope;
            bg_worker_scope: {
                let bg_worker = go@bg_worker_scope zui_inspector_core.bg_search_worker_loop(bg_bus);
                self.core.attach_bg_search(true);
                zui_inspector_core.sync_bg_search_bus(bg_bus, self.core~);

                while running {
                    var need_redraw = false;
                    var drained_any = false;
                    var draining = true;
                    var batch_events: i64 = 0;

                    // 1. Drain a bounded batch (<= 16) of OS events so rapid input never starves rendering.
                    while draining && !close_requested && batch_events < max_events_per_batch {
                        let ev = win.poll_next_event(self.host.driver.env.rev);
                        ev match {
                            zui_platform_linux.X11OsEvent.None => {
                                draining = false;
                            },
                            zui_platform_linux.X11OsEvent.Expose => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                self.core.mark_paint_dirty(self.host.driver~);
                                need_redraw = true;
                            },
                            zui_platform_linux.X11OsEvent.Resized(nw, nh) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                self.core.on_viewport_resized(self.host.driver~, f64(nw), f64(nh));
                                self.vulkan.on_env_changed(self.host.driver.env.rev);
                                need_redraw = true;
                            },
                            zui_platform_linux.X11OsEvent.Pointer(pe) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                let r = self.core.handle_pointer_event(self.host.driver~, pe);
                                self.handle_input_result(r, pe.timestamp_ns);
                                if r.needs_redraw {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.X11OsEvent.Scroll(_, dy, _, _) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                if self.core.scroll_list_by(self.host.driver~, dy) {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.X11OsEvent.KeyInput(ki) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                let r = self.core.handle_key_and_text(
                                    self.host.driver~,
                                    ki.key,
                                    ki.keysym,
                                    ki.text_utf8.as_slice(),
                                );
                                self.handle_input_result(r, ki.key.timestamp_ns);
                                if r.needs_redraw {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.X11OsEvent.Key(ke) => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                let r = self.core.handle_key_and_text(self.host.driver~, ke, 0u64, "");
                                self.handle_input_result(r, ke.timestamp_ns);
                                if r.needs_redraw {
                                    need_redraw = true;
                                }
                            },
                            zui_platform_linux.X11OsEvent.FocusLost => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                self.core.arena.on_surface_detached(self.core.tree~);
                                self.core.mark_paint_dirty(self.host.driver~);
                                need_redraw = true;
                            },
                            zui_platform_linux.X11OsEvent.CloseRequested => {
                                handled += 1;
                                batch_events += 1;
                                drained_any = true;
                                close_requested = true;
                                running = false;
                            },
                        };
                        if max_events > 0 && handled >= max_events {
                            draining = false;
                        }
                    }

                    if drained_any {
                        idle_waits = 0;
                    }

                    if !close_requested {
                        zui_inspector_core.sync_bg_search_bus(bg_bus, self.core~);
                        if zui_inspector_core.poll_bg_search_bus(bg_bus, self.core~, self.host.driver~) > 0 {
                            need_redraw = true;
                        }
                    }

                    // 2. Step real HostDriver scheduler with real CLOCK_MONOTONIC time & budget.
                    let now_ns = zui_platform_linux.monotonic_now_ns();
                    let step = self.host.driver.step(now_ns, 16);

                    // 3. Render & present ONCE through X11LiveWindow (single BGRA conversion, real receipt).
                    if (need_redraw || step.needs_frame) && !close_requested {
                        self.present_live_x11_frame(win~);
                    }

                    // 4. Respect scripted --max-events exit condition after presenting final frame.
                    if max_events > 0 && handled >= max_events {
                        running = false;
                    }

                    // 5. Deadline-driven kernel poll() sleep when idle -> ~0.00s CPU usage!
                    if running {
                        let after_ns = zui_platform_linux.monotonic_now_ns();
                        let post_step = self.host.driver.step(after_ns, 4);
                        if post_step.needs_frame && !close_requested {
                            self.present_live_x11_frame(win~);
                        } else if batch_events < max_events_per_batch {
                            let max_wait_ms: i32 = if self.core.search_in_flight { 1 } else if max_events > 0 { 100 } else { 250 };
                            let got_ev = win.wait_for_event_deadline(after_ns, post_step.earliest_deadline_ns, max_wait_ms);
                            if !got_ev && max_events > 0 && !self.core.search_in_flight {
                                idle_waits += 1;
                                if idle_waits >= 50 {
                                    running = false;
                                }
                            }
                        }
                    }
                }

                zui_inspector_core.shutdown_bg_search_bus(bg_bus, self.core~);
                let _ = bg_worker.wait();
                self.core.attach_bg_search(false);
            }
        }

        // Write final live screenshot ONLY if --ppm <path> was explicitly requested.
        var ppm_failed = false;
        if write_ppm_path.len() > 0 {
            let ppm_out = self.render_frame(write_ppm_path);
            if !ppm_out.ppm_written {
                ppm_failed = true;
            }
        }

        win.close();
        print_kv_i64("X11 实窗处理 OS 事件数: ", handled);
        print_kv_i64("X11 实窗过滤匹配事件数: ", self.core.filtered_indices.len());
        print_kv_i64("X11 实窗结束时选中步骤: #", self.core.selected_step);
        print_kv_i64("X11 实窗离线首差步骤: #", self.core.diff_report.first_diff_step());
        print_kv_i64("X11 实窗错误状态(has_error): ", if self.core.has_error { 1 } else { 0 });
        if self.core.has_error {
            print_kv_str("X11 实窗错误提示: ", string.as_bytes(self.core.error_banner^));
        }
        print_kv_u64("X11 实窗焦点节点 ID: ", self.core.focused_node_id());
        print_kv_u64("控件树重建次数(tree_rebuilds): ", self.core.tree_rebuilds);
        print_kv_u64("布局运行次数(layout_runs): ", self.core.layout_runs);
        print_kv_u64("绘制运行次数(paint_runs): ", self.core.paint_runs);
        print_kv_u64("局部文本重排次数(partial_text_updates): ", self.core.partial_text_updates);
        print_kv_u64("语义同步次数(semantics_updates): ", self.core.semantics_updates);
        print_kv_u64("详情区局部更新次数(detail_text_updates): ", self.core.detail_text_updates);
        print_kv_u64("详情区 Calc 命中跳过次数(detail_text_skips): ", self.core.detail_text_skips);
        if ppm_failed {
            let _ = io.println("错误: 无法写出 PPM 截图（X11 实窗退出路径）");
            return 6;
        }
        return 0;
    }
}

// ============================================================================
// Standalone Flagship Binary Entrypoint (`main`) with Trusted CLI (UI-1)
// ============================================================================

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn parse_i64_ascii(s: [u8]^) -> i64 {
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < s.len() {
        let ch = s[i];
        if ch >= 48u8 && ch <= 57u8 {
            acc = acc * 10 + i64(ch - 48u8);
        }
        i += 1;
    }
    return acc;
}

fn print_kv_str(label: [u8]^, value: [u8]^) {
    var line: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(line~, label);
    zui_inspector_core.push_bytes(line~, value);
    let _ = io.println(line.as_slice());
}

fn print_kv_i64(label: [u8]^, value: i64) {
    var line: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(line~, label);
    zui_inspector_core.push_i64(line~, value);
    let _ = io.println(line.as_slice());
}

fn print_kv_u64(label: [u8]^, value: u64) {
    var line: Vec<u8> = Vec.new();
    zui_inspector_core.push_bytes(line~, label);
    zui_inspector_core.push_u64(line~, value);
    let _ = io.println(line.as_slice());
}

fn generate_sample_recordings() -> i32 {
    let a = zui_data.ReplayDocument.build_chinese_demo(1u64, 1u64, 520);
    let b42 = zui_data.build_chinese_variant_diff_at(2u64, 1u64, 520, 42, false);
    let c108 = zui_data.build_chinese_variant_diff_at(3u64, 1u64, 520, 108, true);
    if !zui_data.save_recording_file("examples/recordings/baseline_a.zrec", a^) { return 1; }
    if !zui_data.save_recording_file("examples/recordings/candidate_b_diff42.zrec", b42^) { return 2; }
    if !zui_data.save_recording_file("examples/recordings/candidate_c_diff108.zrec", c108^) { return 3; }
    let _ = io.println("已生成 3 份外部中文录制样例到 examples/recordings/");
    return 0;
}

pub fn main() -> i32 {
    let argc = env.arg_count();
    var path_a: Vec<u8> = Vec.new();
    var path_b: Vec<u8> = Vec.new();
    var swap_b: Vec<u8> = Vec.new();
    var query_arg: Vec<u8> = Vec.new();
    var prefs_arg: Vec<u8> = Vec.new();
    // Default ppm_arg is EMPTY: strictly ONLY encode & write PPM when --ppm <path> is passed!
    var ppm_arg: Vec<u8> = Vec.new();
    var opt_only_diff = false;
    var locate_flag_set = false;
    var locate_flag_val = false;
    var live_window = false;
    var wayland_smoke = env.get("ZUI_WAYLAND_SMOKE") match {
        Option.Some(v) => bytes_eq(v.as_slice(), "1") || bytes_eq(v.as_slice(), "true"),
        Option.None() => false,
    };
    var search_mode_arg: Vec<u8> = Vec.new();
    var max_events: i64 = 0;
    var win_w: f64 = 960.0;
    var win_h: f64 = 540.0;

    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--generate-samples") {
                    return generate_sample_recordings();
                } else if bytes_eq(s, "--a") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { path_a = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--b") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { path_b = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--swap-b") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { swap_b = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--query") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { query_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--prefs") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { prefs_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--only-diff") {
                    opt_only_diff = true;
                } else if bytes_eq(s, "--ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { ppm_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--locate-first-diff") {
                    locate_flag_set = true;
                    locate_flag_val = true;
                } else if bytes_eq(s, "--no-locate-first-diff") {
                    locate_flag_set = true;
                    locate_flag_val = false;
                } else if bytes_eq(s, "--live-window") {
                    live_window = true;
                } else if bytes_eq(s, "--wayland-smoke") {
                    wayland_smoke = true;
                } else if bytes_eq(s, "--search-mode") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { search_mode_arg = v; }, Option.None() => {} };
                } else if bytes_eq(s, "--max-events") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match { Option.Some(v) => { max_events = parse_i64_ascii(v.as_slice()); }, Option.None() => {} };
                } else if bytes_eq(s, "--width") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => {
                            let w = parse_i64_ascii(v.as_slice());
                            if w >= 320 { win_w = f64(w); }
                        },
                        Option.None() => {},
                    };
                } else if bytes_eq(s, "--height") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => {
                            let h = parse_i64_ascii(v.as_slice());
                            if h >= 240 { win_h = f64(h); }
                        },
                        Option.None() => {},
                    };
                }
            },
            Option.None() => {},
        };
        i += 1;
    }

    // UI-1: Passing --b without --a is an explicit CLI error (NEVER silently compare against demo A!).
    if path_b.len() > 0 && path_a.len() == 0 {
        let _ = io.println("错误: 指定 --b 时必须同时指定 --a");
        return 4;
    }

    // P0 · UI-1 / UI-4: Centralized read-only recording & output path conflict guard
    // (covers POSIX lexical + realpath symlinks + stat(2) st_dev/st_ino hard links while preserving POSIX case sensitivity!).
    let cwd = zui_inspector_core.current_working_dir_bytes();
    let id_a = resolve_linux_path_identity(cwd.as_slice(), path_a.as_slice());
    let id_b = resolve_linux_path_identity(cwd.as_slice(), path_b.as_slice());
    let id_swap = resolve_linux_path_identity(cwd.as_slice(), swap_b.as_slice());
    let id_prefs = resolve_linux_path_identity(cwd.as_slice(), prefs_arg.as_slice());
    let id_ppm = resolve_linux_path_identity(cwd.as_slice(), ppm_arg.as_slice());
    let conflict = zui_inspector_core.check_output_path_conflicts_resolved(
        cwd.as_slice(),
        zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
        path_a.as_slice(),
        id_a^,
        path_b.as_slice(),
        id_b^,
        swap_b.as_slice(),
        id_swap^,
        prefs_arg.as_slice(),
        id_prefs^,
        ppm_arg.as_slice(),
        id_ppm^,
    );
    if !conflict.ok {
        let _ = io.println(string.as_bytes(conflict.message^));
        return 5;
    }

    // P0 · UI-1: Validate existing --prefs target BEFORE running or saving (NEVER overwrite unknown/V2 files!).
    var has_loaded_prefs = false;
    var loaded_prefs = zui_inspector_core.InspectorPrefs.defaults();
    if prefs_arg.len() > 0 {
        let pr = zui_inspector_core.load_prefs_file_checked(prefs_arg.as_slice());
        if pr.status.eq(zui_inspector_core.PrefsLoadStatus.Loaded) {
            has_loaded_prefs = true;
            loaded_prefs = pr.prefs;
        } else if !pr.status.eq(zui_inspector_core.PrefsLoadStatus.MissingFile) {
            let _ = io.println(string.as_bytes(pr.message^));
            return 6;
        }
    }

    var app = InspectorApp.new(win_w, win_h, 1.0);
    app.core.set_path_match_policy(zui_inspector_core.PathMatchPolicy.PosixCaseSensitive);
    app.core.set_protected_output_paths(
        id_prefs.canonical_path.as_slice(),
        id_ppm.canonical_path.as_slice(),
    );

    // Load external recording(s) cleanly with honest error reporting.
    if path_a.len() > 0 && path_b.len() > 0 {
        let lout = app.load_external_recordings(path_a.as_slice(), path_b.as_slice());
        if !lout.ok && !live_window {
            let _ = io.println(string.as_bytes(lout.message^));
            return lout.error_code;
        }
    } else if path_a.len() > 0 {
        let lout = app.load_single_recording(path_a.as_slice());
        if !lout.ok && !live_window {
            let _ = io.println(string.as_bytes(lout.message^));
            return lout.error_code;
        }
    }

    if swap_b.len() > 0 {
        let sout = app.replace_candidate_file(swap_b.as_slice());
        if !sout.ok && !live_window {
            let _ = io.println(string.as_bytes(sout.message^));
            return sout.error_code;
        }
    }

    // Cross-launch layout/theme/filter preference restoration BEFORE explicit CLI overrides!
    if has_loaded_prefs {
        app.core.restore_prefs(app.host.driver~, loaded_prefs);
    }

    if query_arg.len() > 0 {
        app.core.set_search_query(app.host.driver~, query_arg.as_slice());
    }
    if opt_only_diff {
        app.core.set_only_diff(true);
        app.core.run_filter_sync(app.host.driver~);
    }

    // Default locate-first-diff: false for --live-window (unless explicit), true for headless dual mode (unless --no-locate-first-diff).
    let do_locate_diff = if locate_flag_set {
        locate_flag_val
    } else {
        !live_window && app.core.mode.is_dual()
    };

    var first_diff: i64 = app.core.diff_report.first_diff_step();
    if do_locate_diff {
        first_diff = app.core.locate_first_diff(app.host.driver~);
    }

    if search_mode_arg.len() > 0 {
        let sm = search_mode_arg.as_slice();
        if bytes_eq(sm, "sync") {
            app.core.set_search_execution_mode(zui_inspector_core.SearchExecutionMode.ForceSync);
        } else if bytes_eq(sm, "sync-snapshot") {
            app.core.set_search_execution_mode(zui_inspector_core.SearchExecutionMode.ForceSyncSnapshot);
        } else if bytes_eq(sm, "async") {
            app.core.set_search_execution_mode(zui_inspector_core.SearchExecutionMode.ForceAsync);
        } else if bytes_eq(sm, "auto") {
            app.core.set_search_execution_mode(zui_inspector_core.SearchExecutionMode.Auto);
        }
    }

    if live_window {
        let rc_live = app.run_live_window(max_events, ppm_arg.as_slice(), wayland_smoke);
        print_kv_i64("X11 实窗深色主题(dark_theme): ", if app.core.dark_theme { 1 } else { 0 });
        if prefs_arg.len() > 0 {
            let cur_a = string.as_bytes(app.core.path_a^);
            let cur_b = string.as_bytes(app.core.path_b^);
            let empty_id = zui_inspector_core.ResolvedPathIdentity.empty();
            let post_id_a = resolve_linux_path_identity(cwd.as_slice(), cur_a);
            let post_id_b = resolve_linux_path_identity(cwd.as_slice(), cur_b);
            let post_id_prefs = resolve_linux_path_identity(cwd.as_slice(), prefs_arg.as_slice());
            let post_id_ppm = resolve_linux_path_identity(cwd.as_slice(), ppm_arg.as_slice());
            let post_conf = zui_inspector_core.check_output_path_conflicts_resolved(
                cwd.as_slice(),
                zui_inspector_core.PathMatchPolicy.PosixCaseSensitive,
                cur_a,
                post_id_a^,
                cur_b,
                post_id_b^,
                "",
                empty_id^,
                prefs_arg.as_slice(),
                post_id_prefs^,
                ppm_arg.as_slice(),
                post_id_ppm^,
            );
            if !post_conf.ok {
                let _ = io.println(string.as_bytes(post_conf.message^));
                return 5;
            }
            let sr = zui_inspector_core.save_prefs_file_checked_with(
                prefs_arg.as_slice(),
                app.core.save_prefs(),
                linux_exclusive_create_file,
            );
            if !sr.is_ok() {
                let _ = io.println(string.as_bytes(sr.message^));
                return 6;
            }
        }
        return rc_live;
    }

    let out = app.render_frame(ppm_arg.as_slice());
    if prefs_arg.len() > 0 {
        let sr = zui_inspector_core.save_prefs_file_checked_with(
            prefs_arg.as_slice(),
            app.core.save_prefs(),
            linux_exclusive_create_file,
        );
        if !sr.is_ok() {
            let _ = io.println(string.as_bytes(sr.message^));
            return 6;
        }
    }
    let mode_lbl = app.core.mode match {
        zui_inspector_core.CompareMode.BuiltinDemo => "内置演示双录制 (BuiltinDemo)",
        zui_inspector_core.CompareMode.DualCompare => "外部双录制比对 (DualCompare)",
        zui_inspector_core.CompareMode.SingleFile => "外部单录制查看 (SingleFile)",
    };

    let _ = io.println("=== ZUI v0.6.2 中文回放检查器与离线首差分析器 ===");
    print_kv_str("运行模式: ", mode_lbl);
    print_kv_str("比对范围: ", zui_data.comparison_scope_description_cn());
    print_kv_i64("基准录制 A 事件数: ", app.core.doc_a.len());
    print_kv_i64("候选录制 B 事件数: ", app.core.doc_b.len());
    print_kv_i64("过滤后匹配事件数: ", app.core.filtered_indices.len());
    print_kv_i64("差异总步数: ", app.core.diff_report.total_diff_steps);
    print_kv_i64("离线首差定位步骤: #", first_diff);
    print_kv_i64("当前选中步骤: #", app.core.selected_step);
    print_kv_i64("深色主题(dark_theme): ", if app.core.dark_theme { 1 } else { 0 });
    print_kv_i64("渲染分辨率宽(px): ", out.width_px);
    print_kv_i64("渲染分辨率高(px): ", out.height_px);
    print_kv_i64("绘制指令数(DrawOps): ", out.draw_ops);
    print_kv_i64("中文排版字形数(Glyphs): ", out.glyph_count);
    print_kv_i64("光栅化字形掩码数(Masks): ", out.mask_count);
    print_kv_i64("时间轴绘制片段数: ", out.timeline_drawn_items);
    print_kv_i64("时间轴粗裁剪片段数: ", out.timeline_culled_items);
    print_kv_i64("时间轴绘制轨道标签数: ", out.timeline_labels_drawn);
    print_kv_i64("Vulkan 编译通道数: ", out.vulkan_passes);
    print_kv_i64("AT-SPI 无障碍节点数: ", out.atspi_nodes);
    print_kv_u64("线性光栅化校验和: ", out.checksum_u64);
    print_kv_u64("控件树重建次数(tree_rebuilds): ", out.tree_rebuilds);
    print_kv_u64("布局运行次数(layout_runs): ", out.layout_runs);
    print_kv_u64("绘制运行次数(paint_runs): ", out.paint_runs);
    print_kv_u64("局部文本重排次数(partial_text_updates): ", out.partial_text_updates);
    print_kv_u64("语义同步次数(semantics_updates): ", out.semantics_updates);
    print_kv_u64("详情区局部更新次数(detail_text_updates): ", out.detail_text_updates);
    print_kv_u64("详情区 Calc 命中跳过次数(detail_text_skips): ", out.detail_text_skips);

    if ppm_arg.len() > 0 {
        print_kv_i64("PPM 截图字节数: ", out.ppm_bytes);
        if out.ppm_written {
            print_kv_str("PPM 截图输出路径: ", ppm_arg.as_slice());
            return 0;
        }
        let _ = io.println("错误: 无法写出 PPM 截图（无窗路径）");
        return 6;
    }
    return 0;
}
