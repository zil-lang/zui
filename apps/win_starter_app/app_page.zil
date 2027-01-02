// ZUI Independent Windows x64 2D Desktop Starter App — Business Page (`apps/win_starter_app/app_page.zil`).
//
// THIS IS THE ONLY FILE A PRODUCT DEVELOPER EDITS TO CUSTOMIZE UI & BUSINESS LOGIC!
// Architectural guarantees:
//   - ZERO Win32 code, ZERO WndProc, ZERO HWND, ZERO message loop, ZERO `extern "C"`
//   - ZERO dependency on `zui_inspector_core` or `zui_platform_win32`
//   - 100% cross-platform: runs identical unit tests on Linux & Windows and renders live on Win32 HWND
//
// Demonstrates ALL 4 Web-DOM baseline 2D desktop patterns on ONE cohesive screen:
//   1. Toolbar: Title + Chinese/English search filter + Dark/Light theme switch + "新建任务" + "打开确认弹层"
//   2. Filterable & Selectable List: 7 Chinese/Latin items with status badges & priority tags,
//      instant live filtering, click selection, Up/Down keyboard navigation, and wheel scrolling
//   3. Detail Form: Editable title & note inputs (real cursor, backspace, UTF-8 text input),
//      status toggle switch, interactive priority slider, "保存修改（内存）" clearly marked
//      in-memory (`当前为内存事务保存，未写磁盘`), "撤销", and status banner
//   4. Modal / Popup Overlay: "打开确认弹层" opens modal dialog with Confirm / Cancel buttons;
//      Esc or Cancel closes the modal and restores focus back to the trigger button!

import std.fs as fs;
import std.int as std_int;
import std.io as io;
import std.string as string;
import std.utf8 as utf8;
import zui_abi;
import zui_core;
import zui_style;
import zui_text;
import zui_2d;
import zui_controls;
import zui_host;
import zui_win32_desktop as desktop;

// ============================================================================
// 1. Business Action IDs & Constants
// ============================================================================

pub fn act_toggle_theme() -> u32 { return 7101u32; }
pub fn act_new_task() -> u32 { return 7102u32; }
pub fn act_open_modal() -> u32 { return 7103u32; }
pub fn act_clear_filter() -> u32 { return 7104u32; }
pub fn act_toggle_completed() -> u32 { return 7105u32; }
pub fn act_save_memory() -> u32 { return 7106u32; }
pub fn act_undo_memory() -> u32 { return 7107u32; }
pub fn act_modal_confirm() -> u32 { return 7108u32; }
pub fn act_modal_cancel() -> u32 { return 7109u32; }
pub fn act_search_input() -> u32 { return 7110u32; }
pub fn act_title_input() -> u32 { return 7111u32; }
pub fn act_note_input() -> u32 { return 7112u32; }
pub fn act_close_save_all() -> u32 { return 7113u32; }
pub fn act_close_discard() -> u32 { return 7114u32; }
pub fn act_close_cancel() -> u32 { return 7115u32; }
pub fn act_select_slot_base() -> u32 { return 7200u32; }

fn visible_slot_count() -> i64 { return 8; }

// Single-line UI title constant: editing this one line updates BOTH the toolbar header and
// the Win32 window title bar (verified by tools/build_win_starter.ps1 & CI live edit-run proof).
pub fn app_title_text() -> [u8]^ {
    return "ZUI 任务工作台 · Starter";
}

// ============================================================================
// 2. Byte / UTF-8 / Truncation / Formatting Helpers
// ============================================================================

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

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() {
        return false;
    }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

fn append_bytes(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        dst.push(src[i]);
        i += 1;
    }
}

fn append_i64(dst: Vec<u8>~, v: i64) {
    let dec = std_int.format_i64(v);
    var i: i64 = 0;
    while i < dec.len {
        dst.push(dec.bytes[i]);
        i += 1;
    }
}

fn append_hex_u64(dst: Vec<u8>~, v: u64) {
    let hex = "0123456789abcdef";
    var shift: i64 = 60;
    while shift >= 0 {
        let nib = i64((v >> u64(shift)) & 15u64);
        dst.push(hex[nib]);
        shift -= 4;
    }
}

fn fnv1a_u64_bytes(data: [u8]^) -> u64 {
    var h: u64 = 14695981039346656037u64;
    var i: i64 = 0;
    while i < data.len() {
        h = (h |^ u64(data[i])) *% 1099511628211u64;
        i += 1;
    }
    return h;
}

fn ascii_lower(b: u8) -> u8 {
    if b >= 65u8 && b <= 90u8 {
        return b + 32u8;
    }
    return b;
}

// Case-insensitive ASCII + exact UTF-8 CJK substring matcher for live search filtering.
fn bytes_contains_ci(hay: [u8]^, needle: [u8]^) -> bool {
    if needle.len() == 0 {
        return true;
    }
    if hay.len() < needle.len() {
        return false;
    }
    var i: i64 = 0;
    while i + needle.len() <= hay.len() {
        var matched = true;
        var k: i64 = 0;
        while k < needle.len() {
            if ascii_lower(hay[i + k]) != ascii_lower(needle[k]) {
                matched = false;
                break;
            }
            k += 1;
        }
        if matched {
            return true;
        }
        i += 1;
    }
    return false;
}

// UTF-8-aware ellipsis truncation using CJK-wide=2 / ASCII=1 column budget so narrow 150% DPI
// list items NEVER clip mid-glyph and NEVER split a multi-byte UTF-8 sequence.
pub fn truncate_utf8_cols_with_ellipsis(src: [u8]^, max_cols: i64) -> Vec<u8> {
    if max_cols <= 0 || src.len() == 0 {
        return clone_bytes(src);
    }
    var total_cols: i64 = 0;
    var at: i64 = 0;
    while at < src.len() {
        let sc = utf8.decode(src, at);
        if sc.status == 1 && sc.next > at {
            let cw: i64 = if zui_text.is_cjk_wide(u32(sc.value)) { 2 } else { 1 };
            total_cols += cw;
            at = sc.next;
        } else {
            total_cols += 1;
            at += 1;
        }
    }
    if total_cols <= max_cols {
        return clone_bytes(src);
    }

    let keep_budget = zui_abi.i64_max(1, max_cols - 3);
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len() + 3);
    var used_cols: i64 = 0;
    at = 0;
    while at < src.len() {
        let sc = utf8.decode(src, at);
        let next_at = if sc.status == 1 && sc.next > at { sc.next } else { at + 1 };
        let cw: i64 = if sc.status == 1 && zui_text.is_cjk_wide(u32(sc.value)) { 2 } else { 1 };
        if used_cols + cw > keep_budget {
            break;
        }
        var b = at;
        while b < next_at {
            out.push(src[b]);
            b += 1;
        }
        used_cols += cw;
        at = next_at;
    }
    append_bytes(out~, "...");
    return out;
}

// ============================================================================
// 3. Domain Model (Tasks, Per-Field Edit Undo & Atomic Disk Persistence)
// ============================================================================

pub struct TaskItem {
    pub id: i64,
    pub code: Vec<u8>,
    pub title: Vec<u8>,
    pub note: Vec<u8>,
    pub tag: Vec<u8>,
    pub completed: bool,
    pub priority: i64, // 0..=100
    pub reviewed: bool,
}

impl TaskItem {
    pub fn new(
        id: i64,
        code: [u8]^,
        title: [u8]^,
        note: [u8]^,
        tag: [u8]^,
        completed: bool,
        priority: i64,
    ) -> TaskItem {
        return TaskItem {
            id: id,
            code: clone_bytes(code),
            title: clone_bytes(title),
            note: clone_bytes(note),
            tag: clone_bytes(tag),
            completed: completed,
            priority: zui_abi.i64_clamp(priority, 0, 100),
            reviewed: false,
        };
    }

    pub fn clone_item(self^) -> TaskItem {
        return TaskItem {
            id: self.id,
            code: clone_bytes(self.code.as_slice()),
            title: clone_bytes(self.title.as_slice()),
            note: clone_bytes(self.note.as_slice()),
            tag: clone_bytes(self.tag.as_slice()),
            completed: self.completed,
            priority: self.priority,
            reviewed: self.reviewed,
        };
    }

    pub fn matches_query(self^, q: [u8]^) -> bool {
        if q.len() == 0 {
            return true;
        }
        if bytes_contains_ci(self.code.as_slice(), q) { return true; }
        if bytes_contains_ci(self.title.as_slice(), q) { return true; }
        if bytes_contains_ci(self.note.as_slice(), q) { return true; }
        if bytes_contains_ci(self.tag.as_slice(), q) { return true; }
        if self.completed && bytes_contains_ci("已完成", q) { return true; }
        if !self.completed && bytes_contains_ci("进行中", q) { return true; }
        return false;
    }

    pub fn format_list_label(self^, is_selected: bool) -> Vec<u8> {
        var out: Vec<u8> = Vec.new();
        if is_selected {
            append_bytes(out~, "▸ [");
        } else {
            append_bytes(out~, "  [");
        }
        append_bytes(out~, self.tag.as_slice());
        append_bytes(out~, "] ");
        append_bytes(out~, self.code.as_slice());
        append_bytes(out~, " ");
        append_bytes(out~, self.title.as_slice());
        append_bytes(out~, " · ");
        if self.completed {
            append_bytes(out~, "已完成");
        } else {
            append_bytes(out~, "进行中");
        }
        if self.reviewed {
            append_bytes(out~, " [已复核]");
        }
        return out;
    }

    pub fn format_list_label_for_cols(self^, is_selected: bool, max_cols: i64) -> Vec<u8> {
        let full = self.format_list_label(is_selected);
        if max_cols <= 0 {
            return full;
        }
        return truncate_utf8_cols_with_ellipsis(full.as_slice(), max_cols);
    }
}

pub struct SavedTaskSnapshot {
    pub task_index: i64,
    pub title: Vec<u8>,
    pub note: Vec<u8>,
    pub completed: bool,
    pub priority: i64,
}

// Per-field local edit undo snapshot (isolated per `(task_id, field)` and for `search_input`).
pub struct FieldEditSnapshot {
    pub text: Vec<u8>,
    pub sel_anchor: i64,
    pub caret_byte: i64,
}

fn clone_edit_history(src: [FieldEditSnapshot]^) -> Vec<FieldEditSnapshot> {
    var out: Vec<FieldEditSnapshot> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        let s = src[i]^;
        out.push(FieldEditSnapshot {
            text: clone_bytes(s.text.as_slice()),
            sel_anchor: s.sel_anchor,
            caret_byte: s.caret_byte,
        });
        i += 1;
    }
    return out;
}

fn push_edit_snapshot(stack: Vec<FieldEditSnapshot>~, snap: FieldEditSnapshot) {
    if stack.len() >= 64 {
        var trimmed: Vec<FieldEditSnapshot> = Vec.new();
        let _ = trimmed.reserve(64);
        let cur = stack.as_slice();
        var i: i64 = 1;
        while i < cur.len() {
            let s = cur[i]^;
            trimmed.push(FieldEditSnapshot {
                text: clone_bytes(s.text.as_slice()),
                sel_anchor: s.sel_anchor,
                caret_byte: s.caret_byte,
            });
            i += 1;
        }
        trimmed.push(snap);
        stack.* = trimmed;
        return;
    }
    stack.push(snap);
}

// Per-task unsaved form draft keyed by stable `task_id` so switching tasks, filtering,
// wheel scrolling, or clicking the already-selected row NEVER loses unsaved edits,
// cursor selection, or per-field local undo history.
pub struct TaskDraft {
    pub task_id: u64,
    pub dirty: bool,
    pub title: Vec<u8>,
    pub note: Vec<u8>,
    pub completed: bool,
    pub priority: i64,
    pub title_sel_start: i64,
    pub title_sel_end: i64,
    pub note_sel_start: i64,
    pub note_sel_end: i64,
    pub title_undo: Vec<FieldEditSnapshot>,
    pub note_undo: Vec<FieldEditSnapshot>,
}

// ============================================================================
// 3b. Opt-In Atomic Disk Persistence (`ZUI_STARTER_DATA_V1`)
// ============================================================================

fn append_escaped_field(dst: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        let b = src[i];
        if b == 92u8 {
            dst.push(92u8);
            dst.push(92u8);
        } else if b == 124u8 {
            dst.push(92u8);
            dst.push(124u8);
        } else if b == 10u8 {
            dst.push(92u8);
            dst.push(110u8);
        } else if b == 13u8 {
            dst.push(92u8);
            dst.push(114u8);
        } else {
            dst.push(b);
        }
        i += 1;
    }
}

fn unescape_field(src: [u8]^) -> Option<Vec<u8>> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(src.len());
    var i: i64 = 0;
    while i < src.len() {
        let b = src[i];
        if b == 92u8 {
            if i + 1 >= src.len() {
                return Option.<Vec<u8>>.None();
            }
            let nxt = src[i + 1];
            if nxt == 92u8 { out.push(92u8); }
            else if nxt == 124u8 { out.push(124u8); }
            else if nxt == 110u8 { out.push(10u8); }
            else if nxt == 114u8 { out.push(13u8); }
            else { return Option.<Vec<u8>>.None(); }
            i += 2;
        } else {
            out.push(b);
            i += 1;
        }
    }
    if !utf8.is_valid(out.as_slice()) {
        return Option.<Vec<u8>>.None();
    }
    return Option.<Vec<u8>>.Some(out);
}

fn parse_ascii_i64(src: [u8]^) -> Option<i64> {
    if src.len() == 0 {
        return Option.<i64>.None();
    }
    var neg = false;
    var i: i64 = 0;
    if src[0] == 45u8 {
        neg = true;
        i = 1;
        if i >= src.len() {
            return Option.<i64>.None();
        }
    }
    var acc: i64 = 0;
    while i < src.len() {
        let b = src[i];
        if b < 48u8 || b > 57u8 {
            return Option.<i64>.None();
        }
        let d = i64(b - 48u8);
        if acc > 922337203685477580 {
            return Option.<i64>.None();
        }
        acc = acc * 10 + d;
        i += 1;
    }
    return Option.<i64>.Some(if neg { 0 - acc } else { acc });
}

fn parse_hex_u64(src: [u8]^) -> Option<u64> {
    if src.len() != 16 {
        return Option.<u64>.None();
    }
    var acc: u64 = 0u64;
    var i: i64 = 0;
    while i < 16 {
        let b = src[i];
        var d: u64 = 0u64;
        if b >= 48u8 && b <= 57u8 {
            d = u64(b - 48u8);
        } else if b >= 97u8 && b <= 102u8 {
            d = u64(b - 97u8) + 10u64;
        } else if b >= 65u8 && b <= 70u8 {
            d = u64(b - 65u8) + 10u64;
        } else {
            return Option.<u64>.None();
        }
        acc = (acc << 4u64) | d;
        i += 1;
    }
    return Option.<u64>.Some(acc);
}

fn slice_starts_with(s: [u8]^, prefix: [u8]^) -> bool {
    if s.len() < prefix.len() {
        return false;
    }
    var i: i64 = 0;
    while i < prefix.len() {
        if s[i] != prefix[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

pub fn starter_max_tasks() -> i64 {
    return 4096;
}

pub fn serialize_starter_tasks_v1(tasks: [TaskItem]^, next_task_id: i64) -> Vec<u8> {
    var body: Vec<u8> = Vec.new();
    append_bytes(body~, "ZUI_STARTER_DATA_V1\n");
    append_bytes(body~, "NEXT_ID ");
    append_i64(body~, next_task_id);
    append_bytes(body~, "\nCOUNT ");
    append_i64(body~, tasks.len());
    append_bytes(body~, "\n");

    var i: i64 = 0;
    while i < tasks.len() {
        let t = tasks[i]^;
        append_bytes(body~, "TASK ");
        append_i64(body~, t.id);
        append_bytes(body~, "|");
        append_bytes(body~, if t.completed { "1" } else { "0" });
        append_bytes(body~, "|");
        append_i64(body~, t.priority);
        append_bytes(body~, "|");
        append_bytes(body~, if t.reviewed { "1" } else { "0" });
        append_bytes(body~, "|");
        append_escaped_field(body~, t.code.as_slice());
        append_bytes(body~, "|");
        append_escaped_field(body~, t.tag.as_slice());
        append_bytes(body~, "|");
        append_escaped_field(body~, t.title.as_slice());
        append_bytes(body~, "|");
        append_escaped_field(body~, t.note.as_slice());
        append_bytes(body~, "\n");
        i += 1;
    }

    let crc = fnv1a_u64_bytes(body.as_slice());
    append_bytes(body~, "CRC ");
    append_hex_u64(body~, crc);
    append_bytes(body~, "\n");
    return body;
}

fn find_unescaped_pipe(src: [u8]^, start: i64) -> i64 {
    var i = start;
    while i < src.len() {
        let b = src[i];
        if b == 92u8 {
            i += 2;
            continue;
        }
        if b == 124u8 {
            return i;
        }
        i += 1;
    }
    return -1;
}

fn parse_task_line_v1(line: [u8]^) -> Option<TaskItem> {
    if !slice_starts_with(line, "TASK ") {
        return Option.<TaskItem>.None();
    }
    let rest = line[5..line.len()]^;
    let p0 = find_unescaped_pipe(rest, 0);
    if p0 < 0 { return Option.<TaskItem>.None(); }
    let p1 = find_unescaped_pipe(rest, p0 + 1);
    if p1 < 0 { return Option.<TaskItem>.None(); }
    let p2 = find_unescaped_pipe(rest, p1 + 1);
    if p2 < 0 { return Option.<TaskItem>.None(); }
    let p3 = find_unescaped_pipe(rest, p2 + 1);
    if p3 < 0 { return Option.<TaskItem>.None(); }
    let p4 = find_unescaped_pipe(rest, p3 + 1);
    if p4 < 0 { return Option.<TaskItem>.None(); }
    let p5 = find_unescaped_pipe(rest, p4 + 1);
    if p5 < 0 { return Option.<TaskItem>.None(); }
    let p6 = find_unescaped_pipe(rest, p5 + 1);
    if p6 < 0 { return Option.<TaskItem>.None(); }
    // Ensure no extra unescaped pipe in note
    if find_unescaped_pipe(rest, p6 + 1) >= 0 {
        return Option.<TaskItem>.None();
    }

    let id = parse_ascii_i64(rest[0..p0]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let comp_i = parse_ascii_i64(rest[(p0 + 1)..p1]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let prio = parse_ascii_i64(rest[(p1 + 1)..p2]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let rev_i = parse_ascii_i64(rest[(p2 + 1)..p3]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    if (comp_i != 0 && comp_i != 1) || (rev_i != 0 && rev_i != 1) || prio < 0 || prio > 100 || id <= 0 {
        return Option.<TaskItem>.None();
    }
    let code = unescape_field(rest[(p3 + 1)..p4]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let tag = unescape_field(rest[(p4 + 1)..p5]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let title = unescape_field(rest[(p5 + 1)..p6]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };
    let note = unescape_field(rest[(p6 + 1)..rest.len()]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<TaskItem>.None(); }
    };

    var item = TaskItem.new(
        id,
        code.as_slice(),
        title.as_slice(),
        note.as_slice(),
        tag.as_slice(),
        comp_i == 1,
        prio,
    );
    item.reviewed = (rev_i == 1);
    return Option.<TaskItem>.Some(item);
}

pub fn parse_starter_tasks_v1(raw: [u8]^) -> Option<(Vec<TaskItem>, i64)> {
    if raw.len() < 32 {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }
    // Split lines by '\n'; require trailing newline so truncated files always fail!
    if raw[raw.len() - 1] != 10u8 {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }

    var line_starts: Vec<i64> = Vec.new();
    var line_ends: Vec<i64> = Vec.new();
    var pos: i64 = 0;
    while pos < raw.len() {
        let start = pos;
        while pos < raw.len() && raw[pos] != 10u8 {
            pos += 1;
        }
        var end = pos;
        if end > start && raw[end - 1] == 13u8 {
            end -= 1;
        }
        line_starts.push(start);
        line_ends.push(end);
        pos += 1;
    }

    let nlines = line_starts.len();
    if nlines < 4 {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }

    let l0 = raw[line_starts.as_slice()[0]..line_ends.as_slice()[0]]^;
    if !bytes_eq(l0, "ZUI_STARTER_DATA_V1") {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }

    let l1 = raw[line_starts.as_slice()[1]..line_ends.as_slice()[1]]^;
    if !slice_starts_with(l1, "NEXT_ID ") {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }
    let next_id = parse_ascii_i64(l1[8..l1.len()]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<(Vec<TaskItem>, i64)>.None(); }
    };

    let l2 = raw[line_starts.as_slice()[2]..line_ends.as_slice()[2]]^;
    if !slice_starts_with(l2, "COUNT ") {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }
    let count = parse_ascii_i64(l2[6..l2.len()]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<(Vec<TaskItem>, i64)>.None(); }
    };
    if count <= 0 || count > starter_max_tasks() || nlines != count + 4 {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }

    // Verify FNV-1a 64-bit CRC over exact bytes preceding the final "CRC <hex>" line!
    let crc_line_start = line_starts.as_slice()[nlines - 1];
    let crc_line = raw[crc_line_start..line_ends.as_slice()[nlines - 1]]^;
    if !slice_starts_with(crc_line, "CRC ") {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }
    let want_crc = parse_hex_u64(crc_line[4..crc_line.len()]^) match {
        Option.Some(v) => v,
        Option.None() => { return Option.<(Vec<TaskItem>, i64)>.None(); }
    };
    let got_crc = fnv1a_u64_bytes(raw[0..crc_line_start]^);
    if got_crc != want_crc {
        return Option.<(Vec<TaskItem>, i64)>.None();
    }

    var items: Vec<TaskItem> = Vec.new();
    let _ = items.reserve(count);
    var max_id: i64 = 100;
    var li: i64 = 0;
    while li < count {
        let s = line_starts.as_slice()[3 + li];
        let e = line_ends.as_slice()[3 + li];
        parse_task_line_v1(raw[s..e]^) match {
            Option.Some(item) => {
                if item.id > max_id { max_id = item.id; }
                items.push(item);
            }
            Option.None() => {
                return Option.<(Vec<TaskItem>, i64)>.None();
            }
        };
        li += 1;
    }
    let eff_next = if next_id > max_id { next_id } else { max_id + 1 };
    return Option.<(Vec<TaskItem>, i64)>.Some((items, eff_next));
}

fn build_atomic_temp_path(target_path: [u8]^, salt: u64, attempt: i64) -> Vec<u8> {
    var cand: Vec<u8> = Vec.new();
    let _ = cand.reserve(target_path.len() + 36);
    append_bytes(cand~, target_path);
    append_bytes(cand~, ".zui_tmp_");
    append_hex_u64(cand~, salt);
    append_bytes(cand~, "_");
    append_i64(cand~, attempt);
    return cand;
}

// Writes `data` exclusively to a brand-new sibling temp file (never overwriting existing files)
// and atomically replaces `target_path` via `std.fs.rename` (POSIX renameat / Win32 MoveFileExW).
// On ANY failure (missing parent dir, target is dir, write error, rename error), `target_path`
// remains 100% intact and any exclusively created temp file is cleaned up.
pub fn atomic_write_starter_file(target_path: [u8]^, data: [u8]^, nonce: u64) -> bool {
    if target_path.len() == 0 || fs.is_dir(target_path) {
        return false;
    }
    let salt = fnv1a_u64_bytes(target_path)
        |^ fnv1a_u64_bytes(data)
        |^ ((nonce *% 16777619u64) +% 1315423911u64);

    var owned_tmp: Vec<u8> = Vec.new();
    var created = false;
    var attempt: i64 = 0;
    while attempt < 64 {
        let cand = build_atomic_temp_path(target_path, salt, attempt);
        let stage_res = fs.write_bytes_new(cand.as_slice(), data);
        var need_retry = false;
        var need_fallback = false;
        var fatal_err = false;
        stage_res match {
            .ok(_) => {
                owned_tmp = cand;
                created = true;
            }
            .err(err) => {
                err match {
                    io.Error.AlreadyExists => { need_retry = true; }
                    io.Error.Unsupported => { need_fallback = true; }
                    _ => { fatal_err = true; }
                };
            }
        };
        if created {
            break;
        }
        if need_retry {
            attempt += 1;
            continue;
        }
        if fatal_err {
            return false;
        }
        if need_fallback {
            // Compatibility path when O_TMPFILE is unavailable on container/overlayfs:
            // still uses strict kernel-exclusive O_CREAT|O_EXCL / CREATE_NEW via `io.create_new`.
            let c2 = build_atomic_temp_path(target_path, salt, attempt);
            let f_res = io.create_new(c2.as_slice(), 420);
            var fb_retry = false;
            var fb_ok = false;
            f_res match {
                .ok(file) => {
                    let w_ok = io.write_all(file^, data) match {
                        .ok(_) => true,
                        .err(_) => false,
                    };
                    let cl_ok = file.close() match {
                        .ok(_) => true,
                        .err(_) => false,
                    };
                    if w_ok && cl_ok {
                        fb_ok = true;
                    } else {
                        let _ = fs.remove_file(c2.as_slice());
                        return false;
                    }
                }
                .err(ferr) => {
                    ferr match {
                        io.Error.AlreadyExists => { fb_retry = true; }
                        _ => { return false; }
                    };
                }
            };
            if fb_ok {
                owned_tmp = c2;
                created = true;
                break;
            }
            if fb_retry {
                attempt += 1;
                continue;
            }
            return false;
        }
        attempt += 1;
    }

    if !created {
        return false;
    }

    let renamed = fs.rename(owned_tmp.as_slice(), target_path) match {
        .ok(_) => true,
        .err(_) => false,
    };
    if !renamed {
        let _ = fs.remove_file(owned_tmp.as_slice());
        return false;
    }
    return true;
}

// ============================================================================
// 4. Smoke Verification State Tracker
// ============================================================================

pub struct StarterSmokeChecks {
    pub item_selected: bool,
    pub list_filtered: bool,
    pub switch_toggled: bool,
    pub saved_in_memory: bool,
    pub modal_opened: bool,
    pub modal_closed_focus_restored: bool,
    pub theme_toggled: bool,
    pub stage: i32,
}

impl StarterSmokeChecks {
    pub fn new() -> StarterSmokeChecks {
        return StarterSmokeChecks {
            item_selected: false,
            list_filtered: false,
            switch_toggled: false,
            saved_in_memory: false,
            modal_opened: false,
            modal_closed_focus_restored: false,
            theme_toggled: false,
            stage: 0,
        };
    }

    pub fn all_passed(self^) -> bool {
        return self.item_selected
            && self.list_filtered
            && self.switch_toggled
            && self.saved_in_memory
            && self.modal_opened
            && self.modal_closed_focus_restored
            && self.theme_toggled;
    }
}

// ============================================================================
// 5. StarterAppPage — Complete Declarative 2D Business Page
// ============================================================================

pub struct StarterAppPage {
    pub root_id: zui_abi.RootId,
    pub tree: zui_controls.ControlTree,
    pub focus: zui_controls.FocusManager,
    pub router: zui_controls.ActionRouter,
    pub arena: zui_controls.GestureArena,
    pub styles: zui_style.StyleRegistry,
    pub themes: zui_style.ThemeRegistry,
    pub fonts: zui_text.FontRegistry,
    pub unicode: zui_text.UnicodeProvider,
    pub raster_cache: zui_text.GlyphRasterCache,
    pub a11y_tree: zui_host.SemanticsTree,

    // Business state
    pub dark_theme: bool,
    pub tasks: Vec<TaskItem>,
    pub next_task_id: i64,
    pub filtered_indices: Vec<i64>,
    pub scroll_offset: i64,
    pub selected_task_idx: i64,
    pub selected_task_id: u64,
    pub drafts: Vec<TaskDraft>,
    pub draft_completed: bool,
    pub draft_priority: i64,
    pub draft_dirty: bool,
    pub unsaved_new_task_count: i64,
    pub undo_stack: Vec<SavedTaskSnapshot>,
    pub modal_open: bool,
    pub close_modal_open: bool,
    pub pre_close_modal_focus_node_id: u64,
    pub close_confirmed_ready: bool,
    pub status_banner: Vec<u8>,

    // Opt-in atomic disk persistence (--data-file <path>)
    pub data_file_path: Vec<u8>,
    pub loaded_from_disk: bool,
    pub persistence_load_error: bool,
    pub disk_write_nonce: u64,

    // Real text editors & isolated per-field local edit undo stacks
    pub search_editor: zui_controls.SharedTextEditor,
    pub title_editor: zui_controls.SharedTextEditor,
    pub note_editor: zui_controls.SharedTextEditor,
    pub search_undo: Vec<FieldEditSnapshot>,
    pub title_undo: Vec<FieldEditSnapshot>,
    pub note_undo: Vec<FieldEditSnapshot>,

    // Interactive slider drag capture
    pub slider_dragging: bool,
    pub slider_origin_x: f64,
    pub slider_track_w: f64,

    // Viewport & DPI state
    pub viewport_w_px: i64,
    pub viewport_h_px: i64,
    pub dpi_scale: f64,
    pub env_rev: u64,
    pub pointer_seq: u64,
    pub pointer_down: bool,
    pub pending_layout: bool,
    pub dirty_paint: bool,
    pub layout_compact: bool,
    pub last_responsive_lw: f64,
    pub last_responsive_lh: f64,
    pub list_slot_inner_w: f64,

    // Telemetry counters
    pub layout_runs: u64,
    pub style_evals: u64,
    pub paint_runs: u64,
    pub save_count: u64,
    pub undo_count: u64,
    pub modal_confirm_count: u64,
    pub modal_cancel_count: u64,
    pub focus_restored_after_modal: bool,

    // Stable ControlTree Node IDs (1 tree build, zero tree rebuilds!)
    pub root_node_id: u64,
    pub toolbar_row_node_id: u64,
    pub toolbar_title_node_id: u64,
    pub search_input_node_id: u64,
    pub theme_btn_node_id: u64,
    pub new_task_btn_node_id: u64,
    pub modal_trigger_btn_node_id: u64,
    pub count_badge_node_id: u64,
    pub content_row_node_id: u64,
    pub left_pane_node_id: u64,
    pub list_header_node_id: u64,
    pub list_summary_node_id: u64,
    pub list_slot_node_ids: Vec<u64>,
    pub right_pane_node_id: u64,
    pub detail_header_node_id: u64,
    pub title_label_node_id: u64,
    pub title_input_node_id: u64,
    pub note_label_node_id: u64,
    pub note_input_node_id: u64,
    pub status_switch_node_id: u64,
    pub priority_label_node_id: u64,
    pub slider_track_node_id: u64,
    pub slider_bar_node_id: u64,
    pub form_actions_row_node_id: u64,
    pub save_btn_node_id: u64,
    pub undo_btn_node_id: u64,
    pub clear_filter_btn_node_id: u64,
    pub status_banner_node_id: u64,
    pub modal_popup_node_id: u64,
    pub modal_card_node_id: u64,
    pub modal_title_node_id: u64,
    pub modal_body_node_id: u64,
    pub modal_confirm_btn_node_id: u64,
    pub modal_cancel_btn_node_id: u64,
    pub close_modal_popup_node_id: u64,
    pub close_modal_card_node_id: u64,
    pub close_modal_title_node_id: u64,
    pub close_modal_body_node_id: u64,
    pub close_modal_btns_row_node_id: u64,
    pub close_save_btn_node_id: u64,
    pub close_discard_btn_node_id: u64,
    pub close_cancel_btn_node_id: u64,

    // Automated HWND smoke state
    pub smoke_checks: StarterSmokeChecks,
}

fn seed_default_tasks() -> Vec<TaskItem> {
    var items: Vec<TaskItem> = Vec.new();
    items.push(TaskItem.new(
        101,
        "T-101",
        "渲染管线 DPI 自适应校验",
        "验证 100%/125%/150% 缩放下控件边缘对齐与文字清晰度",
        "P0",
        false,
        90,
    ));
    items.push(TaskItem.new(
        102,
        "T-102",
        "桌面工具栏快捷键与焦点环",
        "核对 Tab 焦点顺序、工具栏按钮命中区与主题切换对比度",
        "P1",
        false,
        75,
    ));
    items.push(TaskItem.new(
        103,
        "T-103",
        "列表过滤与键盘上下导航",
        "支持中英文实时筛选、点击选中、上下方向键与滚轮滚动",
        "P0",
        true,
        85,
    ));
    items.push(TaskItem.new(
        104,
        "T-104",
        "详情表单内存事务保存/撤销",
        "表单修改先写入内存快照，支持一键撤销且明确标注未写磁盘",
        "P1",
        false,
        70,
    ));
    items.push(TaskItem.new(
        105,
        "T-105",
        "确认弹层 Esc 关闭与焦点回退",
        "打开模态弹层后阻断底层点击，按 Esc 或取消后焦点精确回到触发按钮",
        "P0",
        true,
        95,
    ));
    items.push(TaskItem.new(
        106,
        "T-106",
        "Win64 离线压缩包 SHA-256 清单",
        "打包 win_starter_app.exe 与 inspector_win32_live.exe 及校验清单",
        "P2",
        false,
        60,
    ));
    items.push(TaskItem.new(
        107,
        "T-107",
        "Release O2 增量构建耗时基线",
        "记录首次编译与单行 UI 修改后的增量重编耗时指标",
        "P2",
        true,
        50,
    ));
    return items;
}

impl StarterAppPage {
    pub fn new() -> StarterAppPage {
        return StarterAppPage.new_with_fonts_and_data_file(desktop.create_desktop_font_registry(), "");
    }

    pub fn new_with_data_file(data_file: [u8]^) -> StarterAppPage {
        return StarterAppPage.new_with_fonts_and_data_file(desktop.create_desktop_font_registry(), data_file);
    }

    pub fn new_with_fonts(fonts: zui_text.FontRegistry) -> StarterAppPage {
        return StarterAppPage.new_with_fonts_and_data_file(fonts, "");
    }

    pub fn new_with_fonts_and_data_file(fonts: zui_text.FontRegistry, data_file: [u8]^) -> StarterAppPage {
        let root_id = zui_abi.RootId.new(1u64, 1u64);
        var tasks = seed_default_tasks();
        var next_task_id: i64 = 108;
        var loaded_from_disk = false;
        var persistence_load_error = false;
        var init_banner = clone_bytes("就绪 · 当前为内存事务保存，未写磁盘");

        if data_file.len() > 0 {
            if fs.exists(data_file) {
                fs.read_to_bytes(data_file) match {
                    .ok(raw_bytes) => {
                        parse_starter_tasks_v1(raw_bytes.as_slice()) match {
                            Option.Some((loaded_tasks, loaded_next_id)) => {
                                tasks = loaded_tasks;
                                next_task_id = loaded_next_id;
                                loaded_from_disk = true;
                                var msg: Vec<u8> = Vec.new();
                                append_bytes(msg~, "已从磁盘加载数据：");
                                append_bytes(msg~, data_file);
                                init_banner = msg;
                            }
                            Option.None() => {
                                persistence_load_error = true;
                                var msg: Vec<u8> = Vec.new();
                                append_bytes(msg~, "数据文件损坏或格式无效，已回退默认任务（原文件未修改）：");
                                append_bytes(msg~, data_file);
                                init_banner = msg;
                            }
                        };
                    }
                    .err(_) => {
                        persistence_load_error = true;
                        var msg: Vec<u8> = Vec.new();
                        append_bytes(msg~, "无法读取数据文件，已回退默认任务：");
                        append_bytes(msg~, data_file);
                        init_banner = msg;
                    }
                };
            } else {
                var msg: Vec<u8> = Vec.new();
                append_bytes(msg~, "就绪 · 磁盘持久化模式（保存后写入）：");
                append_bytes(msg~, data_file);
                init_banner = msg;
            }
        }

        let save_btn_label = if data_file.len() > 0 { "保存修改（磁盘）" } else { "保存修改（内存）" };

        var u = zui_controls.UiBuilder.begin(root_id, 1u64);

        // --- 1. Toolbar ---
        let title_raw = u.txt("tx-ink fs-15 lh-20 shrink-0", app_title_text());
        let title_el = u.with_dynamic_style(title_raw, zui_style.DynamicStyleParams.with_size(216.0, 24.0));
        let search_raw = u.inp("Ctl px-8 py-4 fs-13 lh-18 shrink-0", "", "搜索任务（中/英）...", act_search_input());
        let search_el = u.with_dynamic_style(search_raw, zui_style.DynamicStyleParams.with_size(216.0, 32.0));
        let theme_btn_raw = u.btn("Sec px-8 py-4 fs-13 lh-18 shrink-0", "切换浅色", act_toggle_theme());
        let theme_btn_el = u.with_dynamic_style(theme_btn_raw, zui_style.DynamicStyleParams.with_size(112.0, 32.0));
        let new_task_btn_raw = u.btn("Act px-8 py-4 fs-13 lh-18 shrink-0", "+ 新建任务", act_new_task());
        let new_task_btn_el = u.with_dynamic_style(new_task_btn_raw, zui_style.DynamicStyleParams.with_size(132.0, 32.0));
        let modal_btn_raw = u.btn("Sec px-8 py-4 fs-13 lh-18 shrink-0", "打开确认弹层", act_open_modal());
        let modal_btn_el = u.with_dynamic_style(modal_btn_raw, zui_style.DynamicStyleParams.with_size(160.0, 32.0));
        let count_badge_raw = u.txt("tx-mut fs-12 lh-18 shrink-0", "7 / 7 项");
        let count_badge_el = u.with_dynamic_style(count_badge_raw, zui_style.DynamicStyleParams.with_size(100.0, 24.0));
        let toolbar_kids: [zui_controls.El; 6] = [
            title_el,
            search_el,
            theme_btn_el,
            new_task_btn_el,
            modal_btn_el,
            count_badge_el,
        ];
        let toolbar_row_raw = u.row("Panel px-8 py-6 gap-8 items-center shrink-0", toolbar_kids[0..6]^);
        let toolbar_row = u.with_dynamic_style(toolbar_row_raw, zui_style.DynamicStyleParams.with_size(1002.0, 48.0));

        // --- 2. Left Pane: Filterable & Selectable List ---
        let list_header_raw = u.txt("tx-ink fs-14 lh-20 shrink-0", "任务列表（点击或 ↑/↓ 切换）");
        let list_header_el = u.with_dynamic_style(list_header_raw, zui_style.DynamicStyleParams.with_size(360.0, 22.0));
        let list_summary_raw = u.txt("tx-mut fs-12 lh-16 shrink-0", "筛选: 全部 (共 7 项)");
        let list_summary_el = u.with_dynamic_style(list_summary_raw, zui_style.DynamicStyleParams.with_size(360.0, 18.0));
        var list_children: Vec<zui_controls.El> = Vec.new();
        list_children.push(list_header_el);
        list_children.push(list_summary_el);

        var slot_node_ids: Vec<u64> = Vec.new();
        var s_idx: i64 = 0;
        while s_idx < visible_slot_count() {
            let item_key = zui_abi.ItemKey.new(1u64, 1u64, u64(s_idx + 1), 1u64);
            let slot_raw = u.list_item(
                "px-8 py-6 r-4 fs-13 lh-18 shrink-0",
                item_key,
                s_idx == 0,
                "",
                act_select_slot_base() + u32(s_idx),
            );
            let slot_el = u.with_dynamic_style(slot_raw, zui_style.DynamicStyleParams.with_size(360.0, 40.0));
            slot_node_ids.push(slot_el.node_id);
            list_children.push(slot_el);
            s_idx += 1;
        }
        let left_pane_raw = u.col("Panel p-10 gap-6 shrink-0", list_children.as_slice());
        let left_pane = u.with_dynamic_style(left_pane_raw, zui_style.DynamicStyleParams.with_size(386.0, 598.0));

        // --- 3. Right Pane: Detail Form ---
        let detail_header_raw = u.txt("tx-ink fs-15 lh-22 shrink-0", "任务详情编辑 · T-101");
        let detail_header_el = u.with_dynamic_style(detail_header_raw, zui_style.DynamicStyleParams.with_size(560.0, 26.0));
        let title_label_raw = u.txt("tx-mut fs-12 lh-16 shrink-0", "任务标题（点击编辑 / 支持中文输入法与 Ctrl+Z）");
        let title_label_el = u.with_dynamic_style(title_label_raw, zui_style.DynamicStyleParams.with_size(560.0, 18.0));
        let title_input_raw = u.inp("Ctl px-8 py-6 fs-13 lh-18 shrink-0", "", "输入任务标题...", act_title_input());
        let title_input_el = u.with_dynamic_style(title_input_raw, zui_style.DynamicStyleParams.with_size(560.0, 34.0));
        let note_label_raw = u.txt("tx-mut fs-12 lh-16 shrink-0", "备注说明");
        let note_label_el = u.with_dynamic_style(note_label_raw, zui_style.DynamicStyleParams.with_size(560.0, 18.0));
        let note_input_raw = u.inp("Ctl px-8 py-6 fs-13 lh-18 shrink-0", "", "输入备注说明...", act_note_input());
        let note_input_el = u.with_dynamic_style(note_input_raw, zui_style.DynamicStyleParams.with_size(560.0, 34.0));
        let status_switch_raw = u.check("px-8 py-6 r-4 fs-13 lh-18 shrink-0", "任务状态：进行中（点击切换已完成）", false, act_toggle_completed());
        let status_switch_el = u.with_dynamic_style(status_switch_raw, zui_style.DynamicStyleParams.with_size(360.0, 32.0));
        let priority_label_raw = u.txt("tx-ink fs-13 lh-18 shrink-0", "优先级权重: 90%（点击或拖拽进度条）");
        let priority_label_el = u.with_dynamic_style(priority_label_raw, zui_style.DynamicStyleParams.with_size(560.0, 22.0));
        let slider_bar_raw = u.txt("bg-main tx-back px-8 py-4 r-4 fs-12 lh-16 shrink-0", "P0 · 90%");
        let slider_bar_el = u.with_dynamic_style(slider_bar_raw, zui_style.DynamicStyleParams.with_size(378.0, 24.0));
        let slider_kids: [zui_controls.El; 1] = [slider_bar_el];
        let slider_track_raw = u.row("bg-back bd-line bw-1 r-4 items-center shrink-0", slider_kids[0..1]^);
        let slider_track_el = u.with_dynamic_style(slider_track_raw, zui_style.DynamicStyleParams.with_size(420.0, 28.0));

        let save_btn_raw = u.btn("Act px-10 py-6 fs-13 lh-18 shrink-0", save_btn_label, act_save_memory());
        let save_btn_el = u.with_dynamic_style(save_btn_raw, zui_style.DynamicStyleParams.with_size(156.0, 34.0));
        let undo_btn_raw = u.btn("Sec px-10 py-6 fs-13 lh-18 shrink-0", "撤销", act_undo_memory());
        let undo_btn_el = u.with_dynamic_style(undo_btn_raw, zui_style.DynamicStyleParams.with_size(84.0, 34.0));
        let clear_filter_btn_raw = u.btn("Sec px-10 py-6 fs-13 lh-18 shrink-0", "清空筛选", act_clear_filter());
        let clear_filter_btn_el = u.with_dynamic_style(clear_filter_btn_raw, zui_style.DynamicStyleParams.with_size(96.0, 34.0));
        let form_actions_row_raw = u.row3("gap-10 items-center shrink-0", save_btn_el, undo_btn_el, clear_filter_btn_el);
        let form_actions_row = u.with_dynamic_style(form_actions_row_raw, zui_style.DynamicStyleParams.with_size(560.0, 34.0));

        let status_banner_raw = u.txt("Panel p-8 tx-ink fs-12 lh-18 shrink-0", init_banner.as_slice());
        let status_banner_el = u.with_dynamic_style(status_banner_raw, zui_style.DynamicStyleParams.with_size(560.0, 40.0));

        var right_kids: Vec<zui_controls.El> = Vec.new();
        right_kids.push(detail_header_el);
        right_kids.push(title_label_el);
        right_kids.push(title_input_el);
        right_kids.push(note_label_el);
        right_kids.push(note_input_el);
        right_kids.push(status_switch_el);
        right_kids.push(priority_label_el);
        right_kids.push(slider_track_el);
        right_kids.push(form_actions_row);
        right_kids.push(status_banner_el);

        let right_pane_raw = u.col("Panel p-12 gap-8 shrink-0", right_kids.as_slice());
        let right_pane = u.with_dynamic_style(right_pane_raw, zui_style.DynamicStyleParams.with_size(604.0, 598.0));

        let content_row_raw = u.row2("gap-12 shrink-0", left_pane, right_pane);
        let content_row = u.with_dynamic_style(content_row_raw, zui_style.DynamicStyleParams.with_size(1002.0, 598.0));

        // --- 4. Modal / Popup Overlay: Review Confirm (initially hidden) ---
        let modal_title_raw = u.txt("tx-ink fs-15 lh-22", "确认操作 · 任务复核弹层");
        let modal_title_el = u.with_dynamic_style(modal_title_raw, zui_style.DynamicStyleParams.with_size(420.0, 26.0));
        let modal_body_raw = u.txt(
            "tx-mut fs-13 lh-18",
            "确认后仅更新当前任务的「已复核」标记，不会自动保存未提交的标题/备注/状态草稿（按 Esc 或取消将焦点归还触发按钮）。",
        );
        let modal_body_el = u.with_dynamic_style(modal_body_raw, zui_style.DynamicStyleParams.with_size(420.0, 56.0));
        let modal_confirm_raw = u.btn("Act px-10 py-6 fs-13 lh-18", "确认执行", act_modal_confirm());
        let modal_confirm_el = u.with_dynamic_style(modal_confirm_raw, zui_style.DynamicStyleParams.with_size(124.0, 34.0));
        let modal_cancel_raw = u.btn("Sec px-10 py-6 fs-13 lh-18", "取消 (Esc)", act_modal_cancel());
        let modal_cancel_el = u.with_dynamic_style(modal_cancel_raw, zui_style.DynamicStyleParams.with_size(124.0, 34.0));
        let modal_btns_row = u.row2("gap-10 items-center", modal_confirm_el, modal_cancel_el);
        let modal_card_raw = u.col3("Panel p-16 gap-12", modal_title_el, modal_body_el, modal_btns_row);
        let modal_card = u.with_dynamic_style(modal_card_raw, zui_style.DynamicStyleParams.with_size(452.0, 200.0));
        let modal_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(180.0, 120.0, 10.0, 10.0));
        let modal_popup_el = u.popup(
            "Panel p-4 min-w-464 min-h-212",
            modal_btn_el.node_id,
            modal_anchor,
            true,
            modal_card,
        );

        // --- 5. Modal / Popup Overlay: Unsaved-Changes Close Confirmation (initially hidden) ---
        let is_disk_mode = data_file.len() > 0;
        let close_title_init = if is_disk_mode {
            "未保存更改提醒"
        } else {
            "未保存更改提醒（内存演示模式 · 不写盘）"
        };
        let close_body_init = if is_disk_mode {
            "检测到未保存的编辑草稿或新建任务（共 1 项未保存）。关闭前请选择「保存并关闭」「放弃并关闭」或「取消（返回编辑）」。"
        } else {
            "当前为内存演示模式，不会写入磁盘，关闭退出后所有更改均不保留（共 1 项未保存）。请选择「仅更新内存并关闭（退出后不保留）」「放弃并关闭」或「取消（返回编辑）」。"
        };
        let close_save_label_init = if is_disk_mode {
            "保存并关闭"
        } else {
            "仅更新内存并关闭（退出后不保留）"
        };
        let close_save_w_init = if is_disk_mode { 128.0 } else { 254.0 };
        let close_disc_w_init = if is_disk_mode { 128.0 } else { 104.0 };
        let close_canc_w_init = if is_disk_mode { 172.0 } else { 134.0 };
        let close_title_raw = u.txt("tx-ink fs-15 lh-22 shrink-0", close_title_init);
        let close_title_el = u.with_dynamic_style(close_title_raw, zui_style.DynamicStyleParams.with_size(510.0, 26.0));
        let close_body_raw = u.txt("tx-mut fs-13 lh-18 shrink-0", close_body_init);
        let close_body_el = u.with_dynamic_style(close_body_raw, zui_style.DynamicStyleParams.with_size(510.0, 60.0));
        let close_save_raw = u.btn("Act px-10 py-6 fs-13 lh-18 shrink-0", close_save_label_init, act_close_save_all());
        let close_save_el = u.with_dynamic_style(close_save_raw, zui_style.DynamicStyleParams.with_size(close_save_w_init, 34.0));
        let close_discard_raw = u.btn("Sec px-10 py-6 fs-13 lh-18 shrink-0", "放弃并关闭", act_close_discard());
        let close_discard_el = u.with_dynamic_style(close_discard_raw, zui_style.DynamicStyleParams.with_size(close_disc_w_init, 34.0));
        let close_cancel_raw = u.btn("Sec px-10 py-6 fs-13 lh-18 shrink-0", "取消（返回编辑）", act_close_cancel());
        let close_cancel_el = u.with_dynamic_style(close_cancel_raw, zui_style.DynamicStyleParams.with_size(close_canc_w_init, 34.0));
        let close_btns_row_raw = u.row3("gap-8 items-center shrink-0", close_save_el, close_discard_el, close_cancel_el);
        let close_btns_row = u.with_dynamic_style(close_btns_row_raw, zui_style.DynamicStyleParams.with_size(510.0, 34.0));
        let close_card_raw = u.col3("Panel p-12 gap-10 shrink-0", close_title_el, close_body_el, close_btns_row);
        let close_card = u.with_dynamic_style(close_card_raw, zui_style.DynamicStyleParams.with_size(540.0, 204.0));
        let close_anchor = zui_abi.PopupAnchor.below(zui_abi.RectF.new(120.0, 110.0, 10.0, 10.0));
        let close_popup_el = u.popup(
            "Panel p-4 min-w-552 min-h-216",
            save_btn_el.node_id,
            close_anchor,
            true,
            close_card,
        );

        let root_el = u.col2("Panel p-10 gap-8", toolbar_row, content_row);
        let shell_kids: [zui_controls.El; 3] = [root_el, modal_popup_el, close_popup_el];
        let shell_el = u.stack("", shell_kids[0..3]^);
        var tree = u.finish_build(shell_el) match {
            .ok(t) => t,
            .err(_) => zui_controls.ControlTree.empty(root_id),
        };
        // Start with BOTH modals hidden & inactive
        let _ = tree.set_node_hidden(modal_popup_el.node_id, true);
        let _ = tree.set_node_hidden(close_popup_el.node_id, true);
        tree.active_modal_idx = -1;
        tree.active_popup_idx = -1;

        let host_view = zui_abi.HostViewId.new(1u64, 1u64);
        let search_editor = zui_controls.SharedTextEditor.open(
            zui_abi.SessionId.new(root_id, host_view, 1u32, 1u64),
            search_el.binding,
            "",
            false,
        );
        let title_editor = zui_controls.SharedTextEditor.open(
            zui_abi.SessionId.new(root_id, host_view, 2u32, 1u64),
            title_input_el.binding,
            tasks.as_slice()[0].title.as_slice(),
            false,
        );
        let note_editor = zui_controls.SharedTextEditor.open(
            zui_abi.SessionId.new(root_id, host_view, 3u32, 1u64),
            note_input_el.binding,
            tasks.as_slice()[0].note.as_slice(),
            false,
        );
        let init_task_id = u64(tasks.as_slice()[0].id);

        var page = StarterAppPage {
            root_id: root_id,
            tree: tree,
            focus: zui_controls.FocusManager.new(),
            router: zui_controls.ActionRouter.new(),
            arena: zui_controls.GestureArena.new(),
            styles: zui_style.StyleRegistry.new(),
            themes: zui_style.ThemeRegistry.new(),
            fonts: fonts,
            unicode: zui_text.UnicodeProvider.builtin(),
            raster_cache: zui_text.GlyphRasterCache.new(1048576),
            a11y_tree: zui_host.SemanticsTree.new(root_id),
            dark_theme: true,
            tasks: tasks,
            next_task_id: next_task_id,
            filtered_indices: Vec.new(),
            scroll_offset: 0,
            selected_task_idx: 0,
            selected_task_id: init_task_id,
            drafts: Vec.new(),
            draft_completed: false,
            draft_priority: 90,
            draft_dirty: false,
            unsaved_new_task_count: 0,
            undo_stack: Vec.new(),
            modal_open: false,
            close_modal_open: false,
            pre_close_modal_focus_node_id: 0u64,
            close_confirmed_ready: false,
            status_banner: init_banner,
            data_file_path: clone_bytes(data_file),
            loaded_from_disk: loaded_from_disk,
            persistence_load_error: persistence_load_error,
            disk_write_nonce: 1u64,
            search_editor: search_editor,
            title_editor: title_editor,
            note_editor: note_editor,
            search_undo: Vec.new(),
            title_undo: Vec.new(),
            note_undo: Vec.new(),
            slider_dragging: false,
            slider_origin_x: 0.0,
            slider_track_w: 420.0,
            viewport_w_px: 1024,
            viewport_h_px: 680,
            dpi_scale: 1.0,
            env_rev: 1u64,
            pointer_seq: 0u64,
            pointer_down: false,
            pending_layout: true,
            dirty_paint: true,
            layout_compact: false,
            last_responsive_lw: 0.0,
            last_responsive_lh: 0.0,
            list_slot_inner_w: 360.0,
            layout_runs: 0u64,
            style_evals: 0u64,
            paint_runs: 0u64,
            save_count: 0u64,
            undo_count: 0u64,
            modal_confirm_count: 0u64,
            modal_cancel_count: 0u64,
            focus_restored_after_modal: false,
            root_node_id: root_el.node_id,
            toolbar_row_node_id: toolbar_row.node_id,
            toolbar_title_node_id: title_el.node_id,
            search_input_node_id: search_el.node_id,
            theme_btn_node_id: theme_btn_el.node_id,
            new_task_btn_node_id: new_task_btn_el.node_id,
            modal_trigger_btn_node_id: modal_btn_el.node_id,
            count_badge_node_id: count_badge_el.node_id,
            content_row_node_id: content_row.node_id,
            left_pane_node_id: left_pane.node_id,
            list_header_node_id: list_header_el.node_id,
            list_summary_node_id: list_summary_el.node_id,
            list_slot_node_ids: slot_node_ids,
            right_pane_node_id: right_pane.node_id,
            detail_header_node_id: detail_header_el.node_id,
            title_label_node_id: title_label_el.node_id,
            title_input_node_id: title_input_el.node_id,
            note_label_node_id: note_label_el.node_id,
            note_input_node_id: note_input_el.node_id,
            status_switch_node_id: status_switch_el.node_id,
            priority_label_node_id: priority_label_el.node_id,
            slider_track_node_id: slider_track_el.node_id,
            slider_bar_node_id: slider_bar_el.node_id,
            form_actions_row_node_id: form_actions_row.node_id,
            save_btn_node_id: save_btn_el.node_id,
            undo_btn_node_id: undo_btn_el.node_id,
            clear_filter_btn_node_id: clear_filter_btn_el.node_id,
            status_banner_node_id: status_banner_el.node_id,
            modal_popup_node_id: modal_popup_el.node_id,
            modal_card_node_id: modal_card.node_id,
            modal_title_node_id: modal_title_el.node_id,
            modal_body_node_id: modal_body_el.node_id,
            modal_confirm_btn_node_id: modal_confirm_el.node_id,
            modal_cancel_btn_node_id: modal_cancel_el.node_id,
            close_modal_popup_node_id: close_popup_el.node_id,
            close_modal_card_node_id: close_card.node_id,
            close_modal_title_node_id: close_title_el.node_id,
            close_modal_body_node_id: close_body_el.node_id,
            close_modal_btns_row_node_id: close_btns_row.node_id,
            close_save_btn_node_id: close_save_el.node_id,
            close_discard_btn_node_id: close_discard_el.node_id,
            close_cancel_btn_node_id: close_cancel_el.node_id,
            smoke_checks: StarterSmokeChecks.new(),
        };

        page.load_task_into_draft(0, 0u64);
        page.recompute_filter_and_sync_ui(0u64);
        return page;
    }

    pub fn is_disk_persistence_enabled(self^) -> bool {
        return self.data_file_path.len() > 0;
    }

    pub fn current_layout_env(self^) -> zui_abi.LayoutEnv {
        let sz = desktop.client_size_to_logical(self.viewport_w_px, self.viewport_h_px, self.dpi_scale);
        let lw = if sz.w >= 320.0 { sz.w } else { 1024.0 };
        let lh = if sz.h >= 240.0 { sz.h } else { 680.0 };
        return zui_abi.LayoutEnv.desktop(lw, lh, self.dpi_scale, self.env_rev);
    }

    pub fn current_app_title_bytes(self^) -> [u8]^ {
        let idx = self.tree.find_index_by_node_id(self.toolbar_title_node_id);
        if idx >= 0 {
            return self.tree.nodes.as_slice()[idx].text.as_slice();
        }
        return app_title_text();
    }

    pub fn search_query_bytes(self^) -> [u8]^ {
        return self.search_editor.committed_bytes();
    }

    pub fn draft_title_bytes(self^) -> [u8]^ {
        return self.title_editor.committed_bytes();
    }

    pub fn draft_note_bytes(self^) -> [u8]^ {
        return self.note_editor.committed_bytes();
    }

    pub fn filtered_count(self^) -> i64 {
        return self.filtered_indices.len();
    }

    pub fn pending_draft_count(self^) -> i64 {
        return self.drafts.len();
    }

    pub fn has_pending_draft(self^, task_id: u64) -> bool {
        let didx = self.find_draft_index(task_id);
        return didx >= 0 && self.drafts.as_slice()[didx].dirty;
    }

    pub fn any_modal_open(self^) -> bool {
        return self.modal_open || self.close_modal_open;
    }

    pub fn unsaved_changes_count(self^) -> i64 {
        var count: i64 = 0;
        let cur_dirty = self.draft_dirty
            || self.title_editor.has_preedit()
            || self.note_editor.has_preedit();
        if cur_dirty {
            count += 1;
        }
        let ds = self.drafts.as_slice();
        var i: i64 = 0;
        while i < ds.len() {
            if ds[i].dirty && ds[i].task_id != self.selected_task_id {
                count += 1;
            }
            i += 1;
        }
        if self.unsaved_new_task_count > 0 {
            count += self.unsaved_new_task_count;
        }
        return count;
    }

    pub fn has_unsaved_changes(self^) -> bool {
        return self.unsaved_changes_count() > 0;
    }

    pub fn list_slot_text_bytes(self^, slot_index: i64) -> [u8]^ {
        let slots = self.list_slot_node_ids.as_slice();
        if slot_index < 0 || slot_index >= slots.len() {
            return "";
        }
        let nidx = self.tree.find_index_by_node_id(slots[slot_index]);
        if nidx < 0 {
            return "";
        }
        return self.tree.nodes.as_slice()[nidx].text.as_slice();
    }

    pub fn node_center_logical(self^, node_id: u64) -> Option<zui_abi.PointF> {
        let idx = self.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return Option.<zui_abi.PointF>.None();
        }
        let n = self.tree.nodes.as_slice()[idx]^;
        if n.hidden || n.rect.is_empty() {
            return Option.<zui_abi.PointF>.None();
        }
        return Option.<zui_abi.PointF>.Some(zui_abi.PointF.new(
            n.rect.x + n.rect.w * 0.5,
            n.rect.y + n.rect.h * 0.5,
        ));
    }

    pub fn point_in_node_rect(self^, node_id: u64, lx: f64, ly: f64) -> bool {
        let idx = self.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return false;
        }
        let n = self.tree.nodes.as_slice()[idx]^;
        if n.hidden || n.rect.is_empty() {
            return false;
        }
        return lx >= n.rect.x
            && lx <= n.rect.right()
            && ly >= n.rect.y
            && ly <= n.rect.bottom();
    }

    fn set_status_banner(self~, msg: [u8]^) {
        self.status_banner = clone_bytes(msg);
    }

    fn recompute_draft_dirty(self^) -> bool {
        if self.selected_task_idx < 0 || self.selected_task_idx >= self.tasks.len() {
            return false;
        }
        let t = self.tasks.as_slice()[self.selected_task_idx]^;
        if !bytes_eq(self.title_editor.committed_bytes(), t.title.as_slice()) {
            return true;
        }
        if !bytes_eq(self.note_editor.committed_bytes(), t.note.as_slice()) {
            return true;
        }
        if self.draft_completed != t.completed {
            return true;
        }
        if self.draft_priority != t.priority {
            return true;
        }
        return false;
    }

    fn find_draft_index(self^, task_id: u64) -> i64 {
        let ds = self.drafts.as_slice();
        var i: i64 = 0;
        while i < ds.len() {
            if ds[i].task_id == task_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    fn remove_draft_for_task(self~, task_id: u64) {
        let didx = self.find_draft_index(task_id);
        if didx < 0 {
            return;
        }
        var kept: Vec<TaskDraft> = Vec.new();
        let cur = self.drafts.as_slice();
        var i: i64 = 0;
        while i < cur.len() {
            if i != didx {
                let d = cur[i]^;
                kept.push(TaskDraft {
                    task_id: d.task_id,
                    dirty: d.dirty,
                    title: clone_bytes(d.title.as_slice()),
                    note: clone_bytes(d.note.as_slice()),
                    completed: d.completed,
                    priority: d.priority,
                    title_sel_start: d.title_sel_start,
                    title_sel_end: d.title_sel_end,
                    note_sel_start: d.note_sel_start,
                    note_sel_end: d.note_sel_end,
                    title_undo: clone_edit_history(d.title_undo.as_slice()),
                    note_undo: clone_edit_history(d.note_undo.as_slice()),
                });
            }
            i += 1;
        }
        self.drafts = kept;
    }

    fn restore_editor_selection(
        ed: zui_controls.SharedTextEditor~,
        anchor_byte: i64,
        active_byte: i64,
    ) {
        let max_b = ed.committed_bytes().len();
        let clamped_anchor = zui_abi.i64_clamp(anchor_byte, 0, max_b);
        let clamped_active = zui_abi.i64_clamp(active_byte, 0, max_b);
        let seq = ed.next_req_seq;
        ed.next_req_seq += 1u64;
        let rev = ed.session.doc_rev;
        let sid = ed.session.session;
        let _ = ed.session.set_selection(
            sid,
            rev,
            seq,
            zui_host.TextIndexUnit.Utf8Byte,
            clamped_anchor,
            clamped_active,
        );
    }

    fn capture_editor_snapshot(ed: zui_controls.SharedTextEditor^) -> FieldEditSnapshot {
        return FieldEditSnapshot {
            text: clone_bytes(ed.committed_bytes()),
            sel_anchor: ed.sel_anchor(),
            caret_byte: ed.caret_byte(),
        };
    }

    fn persist_current_draft(self~) {
        if self.selected_task_id == 0u64 {
            return;
        }
        if !self.draft_dirty {
            self.remove_draft_for_task(self.selected_task_id);
            return;
        }
        let snap = TaskDraft {
            task_id: self.selected_task_id,
            dirty: true,
            title: clone_bytes(self.title_editor.committed_bytes()),
            note: clone_bytes(self.note_editor.committed_bytes()),
            completed: self.draft_completed,
            priority: self.draft_priority,
            title_sel_start: self.title_editor.sel_anchor(),
            title_sel_end: self.title_editor.caret_byte(),
            note_sel_start: self.note_editor.sel_anchor(),
            note_sel_end: self.note_editor.caret_byte(),
            title_undo: clone_edit_history(self.title_undo.as_slice()),
            note_undo: clone_edit_history(self.note_undo.as_slice()),
        };
        let didx = self.find_draft_index(self.selected_task_id);
        if didx >= 0 {
            self.drafts.as_mut_slice()[didx] = snap;
        } else {
            self.drafts.push(snap);
        }
    }

    fn load_task_into_draft(self~, task_idx: i64, ts_ns: u64) {
        if task_idx < 0 || task_idx >= self.tasks.len() {
            return;
        }
        let tid = u64(self.tasks.as_slice()[task_idx].id);
        self.selected_task_idx = task_idx;
        self.selected_task_id = tid;

        let didx = self.find_draft_index(tid);
        if didx >= 0 {
            let title_copy = clone_bytes(self.drafts.as_slice()[didx].title.as_slice());
            let note_copy = clone_bytes(self.drafts.as_slice()[didx].note.as_slice());
            let comp = self.drafts.as_slice()[didx].completed;
            let prio = self.drafts.as_slice()[didx].priority;
            let dirty = self.drafts.as_slice()[didx].dirty;
            let t_sel_s = self.drafts.as_slice()[didx].title_sel_start;
            let t_sel_e = self.drafts.as_slice()[didx].title_sel_end;
            let n_sel_s = self.drafts.as_slice()[didx].note_sel_start;
            let n_sel_e = self.drafts.as_slice()[didx].note_sel_end;
            let t_hist = clone_edit_history(self.drafts.as_slice()[didx].title_undo.as_slice());
            let n_hist = clone_edit_history(self.drafts.as_slice()[didx].note_undo.as_slice());

            let _ = self.title_editor.set_text(title_copy.as_slice(), ts_ns);
            StarterAppPage.restore_editor_selection(self.title_editor~, t_sel_s, t_sel_e);
            let _ = self.note_editor.set_text(note_copy.as_slice(), ts_ns);
            StarterAppPage.restore_editor_selection(self.note_editor~, n_sel_s, n_sel_e);
            self.draft_completed = comp;
            self.draft_priority = prio;
            self.draft_dirty = dirty;
            self.title_undo = t_hist;
            self.note_undo = n_hist;
            return;
        }

        let title_copy = clone_bytes(self.tasks.as_slice()[task_idx].title.as_slice());
        let note_copy = clone_bytes(self.tasks.as_slice()[task_idx].note.as_slice());
        let comp = self.tasks.as_slice()[task_idx].completed;
        let prio = self.tasks.as_slice()[task_idx].priority;

        // Programmatic task load NEVER records into per-field local edit undo stacks!
        let _ = self.title_editor.set_text(title_copy.as_slice(), ts_ns);
        let _ = self.note_editor.set_text(note_copy.as_slice(), ts_ns);
        self.draft_completed = comp;
        self.draft_priority = prio;
        self.draft_dirty = false;
        self.title_undo = Vec.new();
        self.note_undo = Vec.new();
    }

    pub fn recompute_filter_and_sync_ui(self~, ts_ns: u64) {
        let query = clone_bytes(self.search_editor.committed_bytes());
        self.filtered_indices.clear();
        var i: i64 = 0;
        while i < self.tasks.len() {
            if self.tasks.as_slice()[i].matches_query(query.as_slice()) {
                self.filtered_indices.push(i);
            }
            i += 1;
        }
        // Keep selection anchored on stable `selected_task_id` if still visible in filtered results.
        var sel_found = false;
        var fi: i64 = 0;
        while fi < self.filtered_indices.len() {
            let tidx = self.filtered_indices.as_slice()[fi];
            if u64(self.tasks.as_slice()[tidx].id) == self.selected_task_id {
                self.selected_task_idx = tidx;
                sel_found = true;
                break;
            }
            fi += 1;
        }
        if !sel_found && self.filtered_indices.len() > 0 {
            self.persist_current_draft();
            self.load_task_into_draft(self.filtered_indices.as_slice()[0], ts_ns);
        }
        let max_scroll = zui_abi.i64_max(0, self.filtered_indices.len() - visible_slot_count());
        self.scroll_offset = zui_abi.i64_clamp(self.scroll_offset, 0, max_scroll);
        self.sync_ui_nodes();
    }

    fn sync_slider_bar_geometry(self~) {
        let track_w = if self.slider_track_w > 60.0 { self.slider_track_w } else { 360.0 };
        let max_bar_w = zui_abi.f64_max(44.0, track_w - 4.0);
        let min_bar_w = 42.0;
        let bar_w = min_bar_w + (f64(self.draft_priority) / 100.0) * zui_abi.f64_max(0.0, max_bar_w - min_bar_w);
        let bar_h = if self.layout_compact { 22.0 } else { 24.0 };
        let _ = self.tree.set_node_dynamic_style(
            self.slider_bar_node_id,
            zui_style.DynamicStyleParams.with_size(bar_w, bar_h),
        );
    }

    fn list_label_col_budget(self^) -> i64 {
        // CJK-wide=2 / ASCII=1 column budget:
        //   - 100% DPI (slot inner ~362px) -> 64 cols (all default titles show in full)
        //   - 125% DPI (slot inner ~294px) -> 51 cols (all default titles show in full)
        //   - 150% DPI (slot inner ~241px) -> 36 cols (long titles truncate cleanly with "...")
        if self.list_slot_inner_w >= 285.0 {
            return i64(zui_abi.f64_floor((self.list_slot_inner_w - 14.0) / 5.4));
        }
        return zui_abi.i64_max(18, i64(zui_abi.f64_floor((self.list_slot_inner_w - 14.0) / 6.2)));
    }

    fn sync_list_slot_labels(self~) {
        let max_cols = self.list_label_col_budget();
        let slots = self.list_slot_node_ids.as_slice();
        var s: i64 = 0;
        while s < slots.len() {
            let nid = slots[s];
            let fidx = self.scroll_offset + s;
            if fidx >= 0 && fidx < self.filtered_indices.len() {
                let tidx = self.filtered_indices.as_slice()[fidx];
                let is_sel = (tidx == self.selected_task_idx);
                let lbl = self.tasks.as_slice()[tidx].format_list_label_for_cols(is_sel, max_cols);
                let _ = self.tree.set_node_hidden(nid, false);
                let _ = self.tree.set_node_text(nid, lbl.as_slice());
                let _ = self.tree.set_node_selected(nid, is_sel);
            } else {
                let _ = self.tree.set_node_hidden(nid, true);
                let _ = self.tree.set_node_selected(nid, false);
            }
            s += 1;
        }
    }

    pub fn sync_ui_nodes(self~) {
        // 1. Toolbar controls (use display_text_bytes so live IME preedit renders inline)
        let search_disp = self.search_editor.display_text_bytes();
        let _ = self.tree.set_node_text(self.search_input_node_id, search_disp.as_slice());
        self.tree.set_node_selection(
            self.search_input_node_id,
            self.search_editor.sel_anchor(),
            self.search_editor.caret_byte(),
        );
        let theme_lbl = if self.dark_theme { "切换浅色" } else { "切换深色" };
        let _ = self.tree.set_node_text(self.theme_btn_node_id, theme_lbl);

        var badge: Vec<u8> = Vec.new();
        append_i64(badge~, self.filtered_indices.len());
        append_bytes(badge~, " / ");
        append_i64(badge~, self.tasks.len());
        append_bytes(badge~, " 项");
        let _ = self.tree.set_node_text(self.count_badge_node_id, badge.as_slice());

        // 2. List summary & visible item slots (with DPI-width-aware UTF-8 ellipsis truncation)
        var summary: Vec<u8> = Vec.new();
        let q = self.search_editor.committed_bytes();
        if q.len() == 0 {
            append_bytes(summary~, "筛选: 全部 (共 ");
            append_i64(summary~, self.filtered_indices.len());
            append_bytes(summary~, " 项)");
        } else {
            append_bytes(summary~, "筛选 \"");
            append_bytes(summary~, q);
            append_bytes(summary~, "\" -> 命中 ");
            append_i64(summary~, self.filtered_indices.len());
            append_bytes(summary~, " 项");
        }
        let _ = self.tree.set_node_text(self.list_summary_node_id, summary.as_slice());
        self.sync_list_slot_labels();

        // 3. Detail form (always shows full untruncated title & note!)
        var d_hdr: Vec<u8> = Vec.new();
        append_bytes(d_hdr~, "任务详情编辑 · ");
        if self.selected_task_idx >= 0 && self.selected_task_idx < self.tasks.len() {
            append_bytes(d_hdr~, self.tasks.as_slice()[self.selected_task_idx].code.as_slice());
            if self.draft_dirty {
                append_bytes(d_hdr~, "（未保存草稿）");
            }
        } else {
            append_bytes(d_hdr~, "无选中项");
        }
        let _ = self.tree.set_node_text(self.detail_header_node_id, d_hdr.as_slice());

        let title_disp = self.title_editor.display_text_bytes();
        let _ = self.tree.set_node_text(self.title_input_node_id, title_disp.as_slice());
        self.tree.set_node_selection(
            self.title_input_node_id,
            self.title_editor.sel_anchor(),
            self.title_editor.caret_byte(),
        );
        let note_disp = self.note_editor.display_text_bytes();
        let _ = self.tree.set_node_text(self.note_input_node_id, note_disp.as_slice());
        self.tree.set_node_selection(
            self.note_input_node_id,
            self.note_editor.sel_anchor(),
            self.note_editor.caret_byte(),
        );

        let sw_lbl = if self.draft_completed {
            "任务状态：已完成（点击切回进行中）"
        } else {
            "任务状态：进行中（点击标记已完成）"
        };
        let _ = self.tree.set_node_text(self.status_switch_node_id, sw_lbl);
        let _ = self.tree.set_node_checked(self.status_switch_node_id, self.draft_completed);

        var prio_lbl: Vec<u8> = Vec.new();
        append_bytes(prio_lbl~, "优先级权重: ");
        append_i64(prio_lbl~, self.draft_priority);
        append_bytes(prio_lbl~, "%（点击或拖拽进度条调整）");
        let _ = self.tree.set_node_text(self.priority_label_node_id, prio_lbl.as_slice());

        var bar_lbl: Vec<u8> = Vec.new();
        if self.draft_priority >= 80 {
            append_bytes(bar_lbl~, "P0 · ");
        } else if self.draft_priority >= 60 {
            append_bytes(bar_lbl~, "P1 · ");
        } else {
            append_bytes(bar_lbl~, "P2 · ");
        }
        append_i64(bar_lbl~, self.draft_priority);
        append_bytes(bar_lbl~, "%");
        let _ = self.tree.set_node_text(self.slider_bar_node_id, bar_lbl.as_slice());
        self.sync_slider_bar_geometry();

        let _ = self.tree.set_node_text(self.status_banner_node_id, self.status_banner.as_slice());

        // 4. Review confirm modal popup body (explicitly clarifies review-flag-only update!)
        if self.selected_task_idx >= 0 && self.selected_task_idx < self.tasks.len() {
            var mbody: Vec<u8> = Vec.new();
            append_bytes(mbody~, "确认后仅更新任务 ");
            append_bytes(mbody~, self.tasks.as_slice()[self.selected_task_idx].code.as_slice());
            append_bytes(mbody~, " 的「已复核」标记，不会自动保存未提交的标题/备注/状态草稿（按 Esc 或取消将焦点归还触发按钮）。");
            let _ = self.tree.set_node_text(self.modal_body_node_id, mbody.as_slice());
        }

        // 5. Unsaved-changes close-confirmation modal popup title, body, and primary button label
        let unsaved_n = self.unsaved_changes_count();
        let display_n = if unsaved_n > 0 { unsaved_n } else { 1 };
        let has_edit_preedit = self.title_editor.has_preedit() || self.note_editor.has_preedit();
        var cbody: Vec<u8> = Vec.new();
        if self.is_disk_persistence_enabled() {
            let _ = self.tree.set_node_text(self.close_modal_title_node_id, "未保存更改提醒");
            let _ = self.tree.set_node_text(self.close_save_btn_node_id, "保存并关闭");
            append_bytes(cbody~, "检测到未保存的编辑草稿或新建任务（共 ");
            append_i64(cbody~, display_n);
            append_bytes(cbody~, " 项未保存）。关闭前请选择「保存并关闭」「放弃并关闭」或「取消（返回编辑）」。");
            if has_edit_preedit {
                append_bytes(cbody~, "（存在未确认的输入法预编辑，不会自动落盘，点击保存将返回编辑以先确认或取消）");
            }
            if self.persistence_load_error {
                append_bytes(cbody~, "（注意：原损坏数据文件受保护，禁止覆盖原件）");
            }
        } else {
            let _ = self.tree.set_node_text(self.close_modal_title_node_id, "未保存更改提醒（内存演示模式 · 不写盘）");
            let _ = self.tree.set_node_text(self.close_save_btn_node_id, "仅更新内存并关闭（退出后不保留）");
            append_bytes(cbody~, "当前为内存演示模式，不会写入磁盘，关闭退出后所有更改均不保留（共 ");
            append_i64(cbody~, display_n);
            append_bytes(cbody~, " 项未保存）。请选择「仅更新内存并关闭（退出后不保留）」「放弃并关闭」或「取消（返回编辑）」。");
            if has_edit_preedit {
                append_bytes(cbody~, "（存在未确认的输入法预编辑，点击后将返回编辑以先确认或取消）");
            }
        }
        let _ = self.tree.set_node_text(self.close_modal_body_node_id, cbody.as_slice());

        self.pending_layout = true;
        self.dirty_paint = true;
    }

    // ========================================================================
    // 6. Business Actions & Isolated Local Edit Undo
    // ========================================================================

    fn append_persistence_mode_suffix(self^, msg: Vec<u8>~) {
        if self.is_disk_persistence_enabled() {
            append_bytes(msg, " · 磁盘持久化模式");
        } else {
            append_bytes(msg, " · 当前为内存事务保存，未写磁盘");
        }
    }

    pub fn select_task_index(self~, task_idx: i64, ts_ns: u64) -> bool {
        if task_idx < 0 || task_idx >= self.tasks.len() {
            return false;
        }
        let target_tid = u64(self.tasks.as_slice()[task_idx].id);
        // Same-key re-selection is a STRICT NO-OP on editor text, cursor/selection, and dirty state!
        if target_tid == self.selected_task_id && task_idx == self.selected_task_idx {
            return false;
        }

        // Switching to a different task: persist outgoing draft & local undo stacks, then restore target.
        self.persist_current_draft();
        self.load_task_into_draft(task_idx, ts_ns);

        var msg: Vec<u8> = Vec.new();
        append_bytes(msg~, "已选中 ");
        append_bytes(msg~, self.tasks.as_slice()[task_idx].code.as_slice());
        if self.draft_dirty {
            append_bytes(msg~, "（已恢复未保存草稿）");
        }
        self.append_persistence_mode_suffix(msg~);
        self.set_status_banner(msg.as_slice());
        self.sync_ui_nodes();
        return true;
    }

    pub fn step_list_selection(self~, delta: i64, ts_ns: u64) -> bool {
        if self.filtered_indices.len() == 0 {
            return false;
        }
        var cur_pos: i64 = 0;
        var i: i64 = 0;
        while i < self.filtered_indices.len() {
            if self.filtered_indices.as_slice()[i] == self.selected_task_idx {
                cur_pos = i;
                break;
            }
            i += 1;
        }
        let next_pos = zui_abi.i64_clamp(cur_pos + delta, 0, self.filtered_indices.len() - 1);
        if next_pos < self.scroll_offset {
            self.scroll_offset = next_pos;
        } else if next_pos >= self.scroll_offset + visible_slot_count() {
            self.scroll_offset = next_pos - visible_slot_count() + 1;
        }
        let next_tidx = self.filtered_indices.as_slice()[next_pos];
        return self.select_task_index(next_tidx, ts_ns);
    }

    pub fn toggle_theme(self~) {
        self.dark_theme = !self.dark_theme;
        var msg: Vec<u8> = Vec.new();
        if self.dark_theme {
            append_bytes(msg~, "已切换为深色主题");
        } else {
            append_bytes(msg~, "已切换为浅色主题");
        }
        self.append_persistence_mode_suffix(msg~);
        self.set_status_banner(msg.as_slice());
        self.sync_ui_nodes();
    }

    pub fn create_new_task(self~, ts_ns: u64) {
        if self.tasks.len() >= starter_max_tasks() {
            self.set_status_banner("任务数量已达上限（4096 条），无法继续新建任务");
            self.sync_ui_nodes();
            return;
        }
        // Persist any unsaved draft on the currently selected task before switching to the new task!
        self.persist_current_draft();

        let id = self.next_task_id;
        self.next_task_id += 1;
        var code: Vec<u8> = Vec.new();
        append_bytes(code~, "T-");
        append_i64(code~, id);
        var title: Vec<u8> = Vec.new();
        append_bytes(title~, "新建桌面任务 #");
        append_i64(title~, id);

        let item = TaskItem.new(
            id,
            code.as_slice(),
            title.as_slice(),
            "新建任务，可直接在右侧编辑并保存",
            "P1",
            false,
            72,
        );
        self.tasks.push(item);
        self.unsaved_new_task_count += 1;
        // Clear search filter so the newly created item is immediately visible
        let _ = self.search_editor.set_text("", ts_ns);
        self.search_undo.clear();
        let new_idx = self.tasks.len() - 1;
        self.load_task_into_draft(new_idx, ts_ns);
        self.recompute_filter_and_sync_ui(ts_ns);
        if self.filtered_indices.len() > visible_slot_count() {
            self.scroll_offset = self.filtered_indices.len() - visible_slot_count();
        }
        var msg: Vec<u8> = Vec.new();
        append_bytes(msg~, "已新建任务");
        self.append_persistence_mode_suffix(msg~);
        self.set_status_banner(msg.as_slice());
        self.sync_ui_nodes();
    }

    pub fn toggle_draft_completed(self~) {
        self.draft_completed = !self.draft_completed;
        self.draft_dirty = self.recompute_draft_dirty();
        let save_hint = if self.is_disk_persistence_enabled() { "保存修改（磁盘）" } else { "保存修改（内存）" };
        var msg: Vec<u8> = Vec.new();
        if self.draft_completed {
            append_bytes(msg~, "状态草稿已改为「已完成」· 请点击");
        } else {
            append_bytes(msg~, "状态草稿已改为「进行中」· 请点击");
        }
        append_bytes(msg~, save_hint);
        self.set_status_banner(msg.as_slice());
        self.sync_ui_nodes();
    }

    pub fn set_draft_priority(self~, prio: i64) {
        let clamped = zui_abi.i64_clamp(prio, 0, 100);
        if clamped != self.draft_priority {
            self.draft_priority = clamped;
            self.draft_dirty = self.recompute_draft_dirty();
            self.sync_ui_nodes();
        }
    }

    fn persist_tasks_to_disk_if_enabled(self~) -> bool {
        if !self.is_disk_persistence_enabled() {
            return true;
        }
        // P0-1 guard: if the target data file failed to load (corrupt/truncated/unreadable),
        // strictly refuse to overwrite the user's original file with fallback defaults!
        if self.persistence_load_error {
            return false;
        }
        // P0-2 guard: never write a file exceeding `starter_max_tasks()` (4096) that cannot be reopened!
        if self.tasks.len() <= 0 || self.tasks.len() > starter_max_tasks() {
            return false;
        }
        self.disk_write_nonce += 1u64;
        let encoded = serialize_starter_tasks_v1(self.tasks.as_slice(), self.next_task_id);
        return atomic_write_starter_file(
            self.data_file_path.as_slice(),
            encoded.as_slice(),
            self.disk_write_nonce,
        );
    }

    fn format_disk_persist_error_banner(self^, action_prefix: [u8]^) -> Vec<u8> {
        var err_msg: Vec<u8> = Vec.new();
        if self.persistence_load_error {
            append_bytes(err_msg~, "原文件加载失败受保护，禁止覆盖原件；请另存为或修复后重新打开：");
            append_bytes(err_msg~, self.data_file_path.as_slice());
        } else if self.tasks.len() > starter_max_tasks() {
            append_bytes(err_msg~, "任务数量超出上限（最多 4096 条），禁止写入无法重新打开的文件");
        } else {
            append_bytes(err_msg~, action_prefix);
            append_bytes(err_msg~, self.data_file_path.as_slice());
        }
        return err_msg;
    }

    pub fn save_draft_in_memory(self~) -> bool {
        if self.selected_task_idx < 0 || self.selected_task_idx >= self.tasks.len() {
            return false;
        }
        let tidx = self.selected_task_idx;
        let saved_tid = u64(self.tasks.as_slice()[tidx].id);
        let prev = self.tasks.as_slice()[tidx].clone_item();

        let new_title = clone_bytes(self.title_editor.committed_bytes());
        let new_note = clone_bytes(self.note_editor.committed_bytes());
        let new_tag = if self.draft_priority >= 80 {
            clone_bytes("P0")
        } else if self.draft_priority >= 60 {
            clone_bytes("P1")
        } else {
            clone_bytes("P2")
        };

        self.tasks.as_mut_slice()[tidx].title = new_title;
        self.tasks.as_mut_slice()[tidx].note = new_note;
        self.tasks.as_mut_slice()[tidx].completed = self.draft_completed;
        self.tasks.as_mut_slice()[tidx].priority = self.draft_priority;
        self.tasks.as_mut_slice()[tidx].tag = new_tag;

        if self.is_disk_persistence_enabled() {
            if !self.persist_tasks_to_disk_if_enabled() {
                // Disk write refused or failed: rollback in-memory task commit and preserve user's unsaved draft!
                self.tasks.as_mut_slice()[tidx] = prev;
                self.draft_dirty = self.recompute_draft_dirty();
                let err_msg = self.format_disk_persist_error_banner("原子保存失败（原文件未改动）：");
                self.set_status_banner(err_msg.as_slice());
                self.sync_ui_nodes();
                return false;
            }
        }

        self.undo_stack.push(SavedTaskSnapshot {
            task_index: tidx,
            title: prev.title,
            note: prev.note,
            completed: prev.completed,
            priority: prev.priority,
        });
        self.remove_draft_for_task(saved_tid);
        self.title_undo.clear();
        self.note_undo.clear();
        self.draft_dirty = false;
        self.unsaved_new_task_count = 0;
        self.save_count += 1u64;

        if self.is_disk_persistence_enabled() {
            var ok_msg: Vec<u8> = Vec.new();
            append_bytes(ok_msg~, "已原子保存到磁盘：");
            append_bytes(ok_msg~, self.data_file_path.as_slice());
            self.set_status_banner(ok_msg.as_slice());
        } else {
            self.set_status_banner("已保存修改 · 当前为内存事务保存，未写磁盘");
        }
        // Re-sync filter results while keeping selected_task_id stable if visible
        // (and preserving any other tasks' pending drafts cleanly).
        self.recompute_filter_and_sync_ui(0u64);
        return true;
    }

    pub fn undo_last_memory_save(self~, ts_ns: u64) -> bool {
        if self.undo_stack.len() == 0 {
            var msg: Vec<u8> = Vec.new();
            append_bytes(msg~, "无可撤销的保存快照");
            self.append_persistence_mode_suffix(msg~);
            self.set_status_banner(msg.as_slice());
            self.sync_ui_nodes();
            return false;
        }

        // Peek BEFORE popping: protect any newer unsaved draft on the target task!
        let top_idx = self.undo_stack.len() - 1;
        let target_task_idx = self.undo_stack.as_slice()[top_idx].task_index;
        if target_task_idx < 0 || target_task_idx >= self.tasks.len() {
            let _ = self.undo_stack.pop();
            return false;
        }
        let target_tid = u64(self.tasks.as_slice()[target_task_idx].id);
        let target_has_unsaved_draft = if target_tid == self.selected_task_id {
            self.draft_dirty
        } else {
            self.has_pending_draft(target_tid)
        };
        if target_has_unsaved_draft {
            var protect_msg: Vec<u8> = Vec.new();
            append_bytes(protect_msg~, "任务 ");
            append_bytes(protect_msg~, self.tasks.as_slice()[target_task_idx].code.as_slice());
            append_bytes(protect_msg~, " 存在未保存草稿，已保护草稿未覆盖");
            self.set_status_banner(protect_msg.as_slice());
            self.sync_ui_nodes();
            return false;
        }

        self.undo_stack.pop() match {
            Option.None() => {
                return false;
            }
            Option.Some(snap) => {
                let prev_committed = self.tasks.as_slice()[snap.task_index].clone_item();
                let restored_tag = if snap.priority >= 80 {
                    clone_bytes("P0")
                } else if snap.priority >= 60 {
                    clone_bytes("P1")
                } else {
                    clone_bytes("P2")
                };
                self.tasks.as_mut_slice()[snap.task_index].title = clone_bytes(snap.title.as_slice());
                self.tasks.as_mut_slice()[snap.task_index].note = clone_bytes(snap.note.as_slice());
                self.tasks.as_mut_slice()[snap.task_index].completed = snap.completed;
                self.tasks.as_mut_slice()[snap.task_index].priority = snap.priority;
                self.tasks.as_mut_slice()[snap.task_index].tag = restored_tag;

                if self.is_disk_persistence_enabled() {
                    if !self.persist_tasks_to_disk_if_enabled() {
                        // Rollback undo & restore undo_stack entry if atomic disk write fails!
                        self.tasks.as_mut_slice()[snap.task_index] = prev_committed;
                        self.undo_stack.push(snap);
                        let err_msg = self.format_disk_persist_error_banner("撤销写盘失败（原文件未改动）：");
                        self.set_status_banner(err_msg.as_slice());
                        self.sync_ui_nodes();
                        return false;
                    }
                }

                if target_tid != self.selected_task_id {
                    self.persist_current_draft();
                }
                self.remove_draft_for_task(target_tid);
                self.load_task_into_draft(snap.task_index, ts_ns);
                self.undo_count += 1u64;
                if self.is_disk_persistence_enabled() {
                    var ok_msg: Vec<u8> = Vec.new();
                    append_bytes(ok_msg~, "已撤销至上一快照并原子保存到磁盘：");
                    append_bytes(ok_msg~, self.data_file_path.as_slice());
                    self.set_status_banner(ok_msg.as_slice());
                } else {
                    self.set_status_banner("已撤销至上一内存快照 · 当前为内存事务保存，未写磁盘");
                }
                self.recompute_filter_and_sync_ui(ts_ns);
                return true;
            }
        };
    }

    fn undo_focused_field_edit(self~, fnid: u64, ts_ns: u64) -> bool {
        if fnid == self.search_input_node_id {
            if self.search_editor.has_preedit() {
                let _ = self.search_editor.cancel_ime_preedit();
                self.sync_ui_nodes();
                return true;
            }
            self.search_undo.pop() match {
                Option.Some(snap) => {
                    let _ = self.search_editor.set_text(snap.text.as_slice(), ts_ns);
                    StarterAppPage.restore_editor_selection(self.search_editor~, snap.sel_anchor, snap.caret_byte);
                    self.set_status_banner("已撤销搜索框本地编辑");
                    self.recompute_filter_and_sync_ui(ts_ns);
                    return true;
                }
                Option.None() => {
                    self.set_status_banner("搜索框无可撤销编辑");
                    self.sync_ui_nodes();
                    return false;
                }
            };
        }
        if fnid == self.title_input_node_id {
            if self.title_editor.has_preedit() {
                let _ = self.title_editor.cancel_ime_preedit();
                self.sync_ui_nodes();
                return true;
            }
            self.title_undo.pop() match {
                Option.Some(snap) => {
                    let _ = self.title_editor.set_text(snap.text.as_slice(), ts_ns);
                    StarterAppPage.restore_editor_selection(self.title_editor~, snap.sel_anchor, snap.caret_byte);
                    self.draft_dirty = self.recompute_draft_dirty();
                    if !self.draft_dirty {
                        self.remove_draft_for_task(self.selected_task_id);
                    }
                    self.set_status_banner("已撤销标题输入框本地编辑");
                    self.sync_ui_nodes();
                    return true;
                }
                Option.None() => {
                    self.set_status_banner("标题输入框无可撤销编辑");
                    self.sync_ui_nodes();
                    return false;
                }
            };
        }
        if fnid == self.note_input_node_id {
            if self.note_editor.has_preedit() {
                let _ = self.note_editor.cancel_ime_preedit();
                self.sync_ui_nodes();
                return true;
            }
            self.note_undo.pop() match {
                Option.Some(snap) => {
                    let _ = self.note_editor.set_text(snap.text.as_slice(), ts_ns);
                    StarterAppPage.restore_editor_selection(self.note_editor~, snap.sel_anchor, snap.caret_byte);
                    self.draft_dirty = self.recompute_draft_dirty();
                    if !self.draft_dirty {
                        self.remove_draft_for_task(self.selected_task_id);
                    }
                    self.set_status_banner("已撤销备注输入框本地编辑");
                    self.sync_ui_nodes();
                    return true;
                }
                Option.None() => {
                    self.set_status_banner("备注输入框无可撤销编辑");
                    self.sync_ui_nodes();
                    return false;
                }
            };
        }
        return false;
    }

    fn cancel_all_ime_preedits(self~) -> bool {
        var changed = false;
        if self.search_editor.has_preedit() {
            let _ = self.search_editor.cancel_ime_preedit();
            changed = true;
        }
        if self.title_editor.has_preedit() {
            let _ = self.title_editor.cancel_ime_preedit();
            changed = true;
        }
        if self.note_editor.has_preedit() {
            let _ = self.note_editor.cancel_ime_preedit();
            changed = true;
        }
        return changed;
    }

    fn cancel_inactive_ime_preedits(self~) -> bool {
        let fnid = self.focus.focused_node_id;
        var changed = false;
        if fnid != self.search_input_node_id && self.search_editor.has_preedit() {
            let _ = self.search_editor.cancel_ime_preedit();
            changed = true;
        }
        if fnid != self.title_input_node_id && self.title_editor.has_preedit() {
            let _ = self.title_editor.cancel_ime_preedit();
            changed = true;
        }
        if fnid != self.note_input_node_id && self.note_editor.has_preedit() {
            let _ = self.note_editor.cancel_ime_preedit();
            changed = true;
        }
        return changed;
    }

    pub fn open_confirm_modal(self~) {
        if self.any_modal_open() {
            return;
        }
        let _ = self.cancel_all_ime_preedits();
        // Ensure focus is anchored on the trigger button so FocusManager.pop_modal restores back to it!
        let _ = self.focus.focus_node(self.tree~, self.modal_trigger_btn_node_id);
        self.modal_open = true;
        self.focus_restored_after_modal = false;
        self.focus.push_modal(self.tree~, self.modal_popup_node_id);
        self.set_status_banner("复核确认弹层已打开（确认后仅更新复核标记，不自动保存编辑草稿）");
        self.sync_ui_nodes();
    }

    pub fn close_confirm_modal(self~, confirmed: bool) {
        if !self.modal_open {
            return;
        }
        if confirmed {
            self.modal_confirm_count += 1u64;
            if self.selected_task_idx >= 0 && self.selected_task_idx < self.tasks.len() {
                let prev_rev = self.tasks.as_slice()[self.selected_task_idx].reviewed;
                self.tasks.as_mut_slice()[self.selected_task_idx].reviewed = true;
                if self.is_disk_persistence_enabled() {
                    if !self.persist_tasks_to_disk_if_enabled() {
                        self.tasks.as_mut_slice()[self.selected_task_idx].reviewed = prev_rev;
                        let err_msg = self.format_disk_persist_error_banner("确认复核写盘失败（原文件未改动）：");
                        self.set_status_banner(err_msg.as_slice());
                    } else {
                        var ok_msg: Vec<u8> = Vec.new();
                        append_bytes(ok_msg~, "已仅更新「已复核」标记（未自动保存编辑草稿） · 已原子保存到磁盘：");
                        append_bytes(ok_msg~, self.data_file_path.as_slice());
                        self.set_status_banner(ok_msg.as_slice());
                    }
                } else {
                    self.set_status_banner("已仅更新「已复核」标记（未自动保存编辑草稿） · 焦点已返回触发按钮（当前为内存事务保存，未写磁盘）");
                }
            }
        } else {
            self.modal_cancel_count += 1u64;
            self.set_status_banner("已关闭复核确认弹层 · 焦点已返回触发按钮");
        }
        self.modal_open = false;
        let _ = self.focus.pop_modal(self.tree~);
        self.focus_restored_after_modal = (self.focus.focused_node_id == self.modal_trigger_btn_node_id);
        self.sync_ui_nodes();
    }

    pub fn open_close_confirm_modal(self~) {
        if self.close_modal_open {
            return;
        }
        // If review modal was open, close it cleanly first without losing any unsaved drafts.
        if self.modal_open {
            self.modal_open = false;
            let _ = self.focus.pop_modal(self.tree~);
        }
        // Preserve exact previously focused node ID, editor caret/selection, and all unsaved drafts!
        self.pre_close_modal_focus_node_id = self.focus.focused_node_id;
        self.close_modal_open = true;
        self.close_confirmed_ready = false;
        self.focus.push_modal(self.tree~, self.close_modal_popup_node_id);
        if self.is_disk_persistence_enabled() {
            self.set_status_banner("检测到未保存更改 · 请在关闭确认弹层中选择「保存并关闭」「放弃并关闭」或「取消（返回编辑）」");
        } else {
            self.set_status_banner("检测到未保存更改（内存演示模式，不写磁盘、退出后不保留） · 请在关闭确认弹层中选择「仅更新内存并关闭（退出后不保留）」「放弃并关闭」或「取消（返回编辑）」");
        }
        self.sync_ui_nodes();
    }

    pub fn confirm_close_save_all(self~, ts_ns: u64) -> bool {
        if !self.close_modal_open {
            return false;
        }
        let _ = ts_ns;

        // P0 IME negotiation guard: uncommitted IME preedit MUST NEVER be persisted to disk or auto-committed!
        // When composition is unresolved, dismiss the close modal and return focus to the active editor so
        // the user can explicitly commit (`ImeCommit`) or cancel (`ImeCancel`) with the IME first.
        if self.title_editor.has_preedit() || self.note_editor.has_preedit() {
            self.close_modal_open = false;
            self.close_confirmed_ready = false;
            let _ = self.focus.pop_modal(self.tree~);
            let target_focus = if self.pre_close_modal_focus_node_id == self.title_input_node_id
                && self.title_editor.has_preedit()
            {
                self.title_input_node_id
            } else if self.pre_close_modal_focus_node_id == self.note_input_node_id
                && self.note_editor.has_preedit()
            {
                self.note_input_node_id
            } else if self.title_editor.has_preedit() {
                self.title_input_node_id
            } else {
                self.note_input_node_id
            };
            let _ = self.focus.focus_node(self.tree~, target_focus);
            if self.is_disk_persistence_enabled() {
                self.set_status_banner("存在未确认的输入法预编辑，请先确认或取消输入后再保存并关闭（已返回编辑，原文件未改动）");
            } else {
                self.set_status_banner("存在未确认的输入法预编辑，请先确认或取消输入后再关闭（已返回编辑，未写磁盘）");
            }
            self.sync_ui_nodes();
            return false;
        }

        // Snapshot full tasks list before applying any edits so ANY disk error rolls back 100% cleanly!
        var tasks_backup: Vec<TaskItem> = Vec.new();
        let _ = tasks_backup.reserve(self.tasks.len());
        var bi: i64 = 0;
        while bi < self.tasks.len() {
            tasks_backup.push(self.tasks.as_slice()[bi].clone_item());
            bi += 1;
        }

        // 1. Apply all pending drafts from OTHER rows
        let ds = self.drafts.as_slice();
        var di: i64 = 0;
        while di < ds.len() {
            let d = ds[di]^;
            if d.dirty && d.task_id != self.selected_task_id {
                var ti: i64 = 0;
                while ti < self.tasks.len() {
                    if u64(self.tasks.as_slice()[ti].id) == d.task_id {
                        let new_tag = if d.priority >= 80 {
                            clone_bytes("P0")
                        } else if d.priority >= 60 {
                            clone_bytes("P1")
                        } else {
                            clone_bytes("P2")
                        };
                        self.tasks.as_mut_slice()[ti].title = clone_bytes(d.title.as_slice());
                        self.tasks.as_mut_slice()[ti].note = clone_bytes(d.note.as_slice());
                        self.tasks.as_mut_slice()[ti].completed = d.completed;
                        self.tasks.as_mut_slice()[ti].priority = d.priority;
                        self.tasks.as_mut_slice()[ti].tag = new_tag;
                        break;
                    }
                    ti += 1;
                }
            }
            di += 1;
        }

        // 2. Apply current selected row if dirty (committed text ONLY — NEVER display_text_bytes!)
        if self.draft_dirty
            && self.selected_task_idx >= 0
            && self.selected_task_idx < self.tasks.len()
        {
            let tidx = self.selected_task_idx;
            let new_title = clone_bytes(self.title_editor.committed_bytes());
            let new_note = clone_bytes(self.note_editor.committed_bytes());
            let new_tag = if self.draft_priority >= 80 {
                clone_bytes("P0")
            } else if self.draft_priority >= 60 {
                clone_bytes("P1")
            } else {
                clone_bytes("P2")
            };
            self.tasks.as_mut_slice()[tidx].title = new_title;
            self.tasks.as_mut_slice()[tidx].note = new_note;
            self.tasks.as_mut_slice()[tidx].completed = self.draft_completed;
            self.tasks.as_mut_slice()[tidx].priority = self.draft_priority;
            self.tasks.as_mut_slice()[tidx].tag = new_tag;
        }

        // 3. Persist atomically if disk mode enabled; on failure, roll back completely & block close!
        if self.is_disk_persistence_enabled() {
            if !self.persist_tasks_to_disk_if_enabled() {
                self.tasks = tasks_backup;
                self.close_modal_open = false;
                self.close_confirmed_ready = false;
                let _ = self.focus.pop_modal(self.tree~);
                if self.pre_close_modal_focus_node_id != 0u64 {
                    let _ = self.focus.focus_node(self.tree~, self.pre_close_modal_focus_node_id);
                }
                let err_msg = self.format_disk_persist_error_banner("关闭前保存失败（已阻止关闭，草稿已保留）：");
                self.set_status_banner(err_msg.as_slice());
                self.sync_ui_nodes();
                return false;
            }
        }

        // 4. Save succeeded: clear all drafts & unsaved counters, allow close!
        self.drafts.clear();
        self.draft_dirty = false;
        self.unsaved_new_task_count = 0;
        self.title_undo.clear();
        self.note_undo.clear();
        self.save_count += 1u64;
        self.close_modal_open = false;
        let _ = self.focus.pop_modal(self.tree~);
        self.close_confirmed_ready = true;
        if self.is_disk_persistence_enabled() {
            var ok_msg: Vec<u8> = Vec.new();
            append_bytes(ok_msg~, "已原子保存全部未保存更改并关闭：");
            append_bytes(ok_msg~, self.data_file_path.as_slice());
            self.set_status_banner(ok_msg.as_slice());
        } else {
            self.set_status_banner("已仅更新内存并关闭（内存演示模式，未写磁盘，退出后不保留）");
        }
        self.sync_ui_nodes();
        return true;
    }

    pub fn confirm_close_discard(self~) {
        if !self.close_modal_open {
            return;
        }
        let _ = self.cancel_all_ime_preedits();
        self.drafts.clear();
        self.draft_dirty = false;
        self.unsaved_new_task_count = 0;
        self.close_modal_open = false;
        let _ = self.focus.pop_modal(self.tree~);
        self.close_confirmed_ready = true;
        self.set_status_banner("已放弃未保存更改并关闭窗口");
        self.sync_ui_nodes();
    }

    pub fn cancel_close_confirm_modal(self~) {
        if !self.close_modal_open {
            return;
        }
        self.close_modal_open = false;
        self.close_confirmed_ready = false;
        let _ = self.focus.pop_modal(self.tree~);
        if self.pre_close_modal_focus_node_id != 0u64 {
            let _ = self.focus.focus_node(self.tree~, self.pre_close_modal_focus_node_id);
        }
        self.set_status_banner("已取消关闭 · 已返回编辑并保留全部未保存草稿");
        self.sync_ui_nodes();
    }

    fn apply_action_id(self~, action_id: u32, ts_ns: u64) -> desktop.DesktopEventOutcome {
        if action_id == act_close_save_all() {
            if self.confirm_close_save_all(ts_ns) {
                return desktop.DesktopEventOutcome.close();
            }
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_close_discard() {
            self.confirm_close_discard();
            return desktop.DesktopEventOutcome.close();
        }
        if action_id == act_close_cancel() {
            self.cancel_close_confirm_modal();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_toggle_theme() {
            self.toggle_theme();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_new_task() {
            self.create_new_task(ts_ns);
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_open_modal() {
            self.open_confirm_modal();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_clear_filter() {
            let _ = self.search_editor.set_text("", ts_ns);
            self.search_undo.clear();
            self.recompute_filter_and_sync_ui(ts_ns);
            self.set_status_banner("已清空搜索筛选条件");
            self.sync_ui_nodes();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_toggle_completed() {
            self.toggle_draft_completed();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_save_memory() {
            let _ = self.save_draft_in_memory();
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_undo_memory() {
            let _ = self.undo_last_memory_save(ts_ns);
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_modal_confirm() {
            self.close_confirm_modal(true);
            return desktop.DesktopEventOutcome.redraw();
        }
        if action_id == act_modal_cancel() {
            self.close_confirm_modal(false);
            return desktop.DesktopEventOutcome.redraw();
        }
        let base = act_select_slot_base();
        if action_id >= base && action_id < base + u32(visible_slot_count()) {
            let slot = i64(action_id - base);
            let fidx = self.scroll_offset + slot;
            if fidx >= 0 && fidx < self.filtered_indices.len() {
                let tidx = self.filtered_indices.as_slice()[fidx];
                let _ = self.select_task_index(tidx, ts_ns);
                return desktop.DesktopEventOutcome.redraw();
            }
        }
        return desktop.DesktopEventOutcome.ignored();
    }

    // ========================================================================
    // 7. Responsive DPI Layout & Unified Input Event Handler
    // ========================================================================

    // Computes responsive logical metrics for ANY viewport/DPI (100%, 125%, 150%, 640x420+)
    // so every toolbar control, list slot, and detail form child fits inside its parent with
    // ZERO bottom-edge clipping and ZERO sibling overlap.
    fn apply_responsive_layout_metrics(self~, env: zui_abi.LayoutEnv^) {
        let lw = env.viewport.w;
        let lh = env.viewport.h;
        if lw == self.last_responsive_lw && lh == self.last_responsive_lh {
            return;
        }
        self.last_responsive_lw = lw;
        self.last_responsive_lh = lh;

        let compact = (lw < 840.0) || (lh < 560.0);
        let mode_changed = (compact != self.layout_compact) || (self.layout_runs == 0u64);
        self.layout_compact = compact;

        if mode_changed {
            if compact {
                let _ = self.tree.set_node_style_tokens(self.root_node_id, "Panel p-6 gap-6");
                let _ = self.tree.set_node_style_tokens(self.toolbar_row_node_id, "Panel px-6 py-4 gap-4 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.toolbar_title_node_id, "tx-ink fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.search_input_node_id, "Ctl px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.theme_btn_node_id, "Sec px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.new_task_btn_node_id, "Act px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.modal_trigger_btn_node_id, "Sec px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.count_badge_node_id, "tx-mut fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.content_row_node_id, "gap-8 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.left_pane_node_id, "Panel p-6 gap-4 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.list_header_node_id, "tx-ink fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.list_summary_node_id, "tx-mut fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.right_pane_node_id, "Panel p-6 gap-4 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.detail_header_node_id, "tx-ink fs-14 lh-20 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.title_input_node_id, "Ctl px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.note_input_node_id, "Ctl px-6 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.status_switch_node_id, "px-6 py-3 r-4 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.priority_label_node_id, "tx-ink fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.slider_bar_node_id, "bg-main tx-back px-6 py-2 r-4 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.form_actions_row_node_id, "gap-6 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.save_btn_node_id, "Act px-8 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.undo_btn_node_id, "Sec px-8 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.clear_filter_btn_node_id, "Sec px-8 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.status_banner_node_id, "Panel px-6 py-4 tx-ink fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_popup_node_id, "Panel p-4 min-w-492 min-h-192");
                let _ = self.tree.set_node_style_tokens(self.close_modal_card_node_id, "Panel p-10 gap-8 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_title_node_id, "tx-ink fs-14 lh-20 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_body_node_id, "tx-mut fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_btns_row_node_id, "gap-6 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_save_btn_node_id, "Act px-8 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_discard_btn_node_id, "Sec px-8 py-3 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_cancel_btn_node_id, "Sec px-8 py-3 fs-12 lh-16 shrink-0");
                let slots_c = self.list_slot_node_ids.as_slice();
                var sc: i64 = 0;
                while sc < slots_c.len() {
                    let _ = self.tree.set_node_style_tokens(slots_c[sc], "px-6 py-2 r-4 fs-12 lh-16 shrink-0");
                    sc += 1;
                }
            } else {
                let _ = self.tree.set_node_style_tokens(self.root_node_id, "Panel p-10 gap-8");
                let _ = self.tree.set_node_style_tokens(self.toolbar_row_node_id, "Panel px-8 py-6 gap-8 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.toolbar_title_node_id, "tx-ink fs-15 lh-20 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.search_input_node_id, "Ctl px-8 py-4 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.theme_btn_node_id, "Sec px-8 py-4 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.new_task_btn_node_id, "Act px-8 py-4 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.modal_trigger_btn_node_id, "Sec px-8 py-4 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.count_badge_node_id, "tx-mut fs-12 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.content_row_node_id, "gap-12 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.left_pane_node_id, "Panel p-10 gap-6 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.list_header_node_id, "tx-ink fs-14 lh-20 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.list_summary_node_id, "tx-mut fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.right_pane_node_id, "Panel p-12 gap-8 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.detail_header_node_id, "tx-ink fs-15 lh-22 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.title_input_node_id, "Ctl px-8 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.note_input_node_id, "Ctl px-8 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.status_switch_node_id, "px-8 py-6 r-4 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.priority_label_node_id, "tx-ink fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.slider_bar_node_id, "bg-main tx-back px-8 py-4 r-4 fs-12 lh-16 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.form_actions_row_node_id, "gap-10 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.save_btn_node_id, "Act px-10 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.undo_btn_node_id, "Sec px-10 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.clear_filter_btn_node_id, "Sec px-10 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.status_banner_node_id, "Panel p-8 tx-ink fs-12 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_popup_node_id, "Panel p-4 min-w-552 min-h-216");
                let _ = self.tree.set_node_style_tokens(self.close_modal_card_node_id, "Panel p-12 gap-10 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_title_node_id, "tx-ink fs-15 lh-22 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_body_node_id, "tx-mut fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_modal_btns_row_node_id, "gap-8 items-center shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_save_btn_node_id, "Act px-10 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_discard_btn_node_id, "Sec px-10 py-6 fs-13 lh-18 shrink-0");
                let _ = self.tree.set_node_style_tokens(self.close_cancel_btn_node_id, "Sec px-10 py-6 fs-13 lh-18 shrink-0");
                let slots_n = self.list_slot_node_ids.as_slice();
                var sn: i64 = 0;
                while sn < slots_n.len() {
                    let _ = self.tree.set_node_style_tokens(slots_n[sn], "px-8 py-6 r-4 fs-13 lh-18 shrink-0");
                    sn += 1;
                }
            }
        }

        let root_inset = if compact { 14.0 } else { 22.0 };
        let root_gap = if compact { 6.0 } else { 8.0 };
        let inner_w = zui_abi.f64_max(300.0, zui_abi.f64_floor(lw - root_inset));
        let inner_h = zui_abi.f64_max(220.0, zui_abi.f64_floor(lh - root_inset));

        // 1. Toolbar row + 6 children (inner height strictly >= control height so zero bottom clipping!)
        let tb_h_inset = if compact { 14.0 } else { 18.0 };
        let tb_gap = if compact { 4.0 } else { 8.0 };
        let tb_h = if compact { 44.0 } else { 48.0 };
        let tb_ctrl_h = if compact { 30.0 } else { 32.0 };
        let tb_lbl_h = if compact { 22.0 } else { 24.0 };
        let tb_avail = zui_abi.f64_max(240.0, inner_w - tb_h_inset - 5.0 * tb_gap - 2.0);
        let w_title = zui_abi.f64_floor(tb_avail * 0.23);
        let w_search = zui_abi.f64_floor(tb_avail * 0.23);
        let w_theme = zui_abi.f64_floor(tb_avail * 0.12);
        let w_new = zui_abi.f64_floor(tb_avail * 0.14);
        let w_modal = zui_abi.f64_floor(tb_avail * 0.17);
        let w_badge = zui_abi.f64_max(40.0, zui_abi.f64_floor(tb_avail - (w_title + w_search + w_theme + w_new + w_modal)));

        let _ = self.tree.set_node_dynamic_style(self.toolbar_row_node_id, zui_style.DynamicStyleParams.with_size(inner_w, tb_h));
        let _ = self.tree.set_node_dynamic_style(self.toolbar_title_node_id, zui_style.DynamicStyleParams.with_size(w_title, tb_lbl_h));
        let _ = self.tree.set_node_dynamic_style(self.search_input_node_id, zui_style.DynamicStyleParams.with_size(w_search, tb_ctrl_h));
        let _ = self.tree.set_node_dynamic_style(self.theme_btn_node_id, zui_style.DynamicStyleParams.with_size(w_theme, tb_ctrl_h));
        let _ = self.tree.set_node_dynamic_style(self.new_task_btn_node_id, zui_style.DynamicStyleParams.with_size(w_new, tb_ctrl_h));
        let _ = self.tree.set_node_dynamic_style(self.modal_trigger_btn_node_id, zui_style.DynamicStyleParams.with_size(w_modal, tb_ctrl_h));
        let _ = self.tree.set_node_dynamic_style(self.count_badge_node_id, zui_style.DynamicStyleParams.with_size(w_badge, tb_lbl_h));

        // 2. Content row, Left pane, Right pane
        let content_gap = if compact { 8.0 } else { 12.0 };
        let content_h = zui_abi.f64_max(200.0, inner_h - tb_h - root_gap);
        let left_w = zui_abi.f64_floor((inner_w - content_gap) * 0.39);
        let right_w = zui_abi.f64_max(180.0, inner_w - content_gap - left_w);

        let _ = self.tree.set_node_dynamic_style(self.content_row_node_id, zui_style.DynamicStyleParams.with_size(inner_w, content_h));
        let _ = self.tree.set_node_dynamic_style(self.left_pane_node_id, zui_style.DynamicStyleParams.with_size(left_w, content_h));
        let _ = self.tree.set_node_dynamic_style(self.right_pane_node_id, zui_style.DynamicStyleParams.with_size(right_w, content_h));

        // Left pane children
        let lp_inset = if compact { 14.0 } else { 22.0 };
        let lp_gap = if compact { 4.0 } else { 6.0 };
        let lp_hdr_h = if compact { 18.0 } else { 22.0 };
        let lp_sum_h = if compact { 16.0 } else { 18.0 };
        let lp_inner_w = zui_abi.f64_max(120.0, left_w - lp_inset - 2.0);
        let lp_inner_h = zui_abi.f64_max(140.0, content_h - lp_inset);
        let slots_avail_h = lp_inner_h - lp_hdr_h - lp_sum_h - f64(visible_slot_count() + 1) * lp_gap;
        let slot_h = zui_abi.f64_clamp(
            zui_abi.f64_floor(slots_avail_h / f64(visible_slot_count())),
            24.0,
            40.0,
        );

        let _ = self.tree.set_node_dynamic_style(self.list_header_node_id, zui_style.DynamicStyleParams.with_size(lp_inner_w, lp_hdr_h));
        let _ = self.tree.set_node_dynamic_style(self.list_summary_node_id, zui_style.DynamicStyleParams.with_size(lp_inner_w, lp_sum_h));
        let slots = self.list_slot_node_ids.as_slice();
        var si: i64 = 0;
        while si < slots.len() {
            let _ = self.tree.set_node_dynamic_style(slots[si], zui_style.DynamicStyleParams.with_size(lp_inner_w, slot_h));
            si += 1;
        }
        self.list_slot_inner_w = lp_inner_w;
        self.sync_list_slot_labels();

        // Right pane children
        let rp_inset = if compact { 14.0 } else { 26.0 };
        let rp_inner_w = zui_abi.f64_max(180.0, right_w - rp_inset - 2.0);
        let d_hdr_h = if compact { 22.0 } else { 26.0 };
        let lbl_h = if compact { 16.0 } else { 18.0 };
        let inp_h = if compact { 30.0 } else { 34.0 };
        let sw_h = if compact { 28.0 } else { 32.0 };
        let prio_h = if compact { 18.0 } else { 22.0 };
        let track_h = if compact { 26.0 } else { 28.0 };
        let btn_h = if compact { 30.0 } else { 34.0 };
        let banner_h = if compact { 34.0 } else { 40.0 };

        let _ = self.tree.set_node_dynamic_style(self.detail_header_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, d_hdr_h));
        let _ = self.tree.set_node_dynamic_style(self.title_label_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, lbl_h));
        let _ = self.tree.set_node_dynamic_style(self.title_input_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, inp_h));
        let _ = self.tree.set_node_dynamic_style(self.note_label_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, lbl_h));
        let _ = self.tree.set_node_dynamic_style(self.note_input_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, inp_h));
        let _ = self.tree.set_node_dynamic_style(self.status_switch_node_id, zui_style.DynamicStyleParams.with_size(zui_abi.f64_min(360.0, rp_inner_w), sw_h));
        let _ = self.tree.set_node_dynamic_style(self.priority_label_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, prio_h));

        let slider_w = zui_abi.f64_min(420.0, rp_inner_w);
        self.slider_track_w = slider_w;
        let _ = self.tree.set_node_dynamic_style(self.slider_track_node_id, zui_style.DynamicStyleParams.with_size(slider_w, track_h));
        self.sync_slider_bar_geometry();

        let act_gap = if compact { 6.0 } else { 10.0 };
        let act_avail = zui_abi.f64_max(160.0, rp_inner_w - 2.0 * act_gap);
        let save_w = zui_abi.f64_min(168.0, zui_abi.f64_floor(act_avail * 0.46));
        let undo_w = zui_abi.f64_min(96.0, zui_abi.f64_floor(act_avail * 0.24));
        let clear_w = zui_abi.f64_min(108.0, zui_abi.f64_floor(act_avail * 0.28));
        let _ = self.tree.set_node_dynamic_style(self.form_actions_row_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, btn_h));
        let _ = self.tree.set_node_dynamic_style(self.save_btn_node_id, zui_style.DynamicStyleParams.with_size(save_w, btn_h));
        let _ = self.tree.set_node_dynamic_style(self.undo_btn_node_id, zui_style.DynamicStyleParams.with_size(undo_w, btn_h));
        let _ = self.tree.set_node_dynamic_style(self.clear_filter_btn_node_id, zui_style.DynamicStyleParams.with_size(clear_w, btn_h));
        let _ = self.tree.set_node_dynamic_style(self.status_banner_node_id, zui_style.DynamicStyleParams.with_size(rp_inner_w, banner_h));

        // 3. Modal card sizing for 100% / 125% / 150% DPI
        let modal_w = zui_abi.f64_min(452.0, zui_abi.f64_max(280.0, inner_w - 32.0));
        let modal_h = zui_abi.f64_min(200.0, zui_abi.f64_max(164.0, inner_h - 32.0));
        let modal_inner_w = zui_abi.f64_max(220.0, modal_w - 34.0);
        let _ = self.tree.set_node_dynamic_style(self.modal_card_node_id, zui_style.DynamicStyleParams.with_size(modal_w, modal_h));
        let _ = self.tree.set_node_dynamic_style(self.modal_title_node_id, zui_style.DynamicStyleParams.with_size(modal_inner_w, 26.0));
        let _ = self.tree.set_node_dynamic_style(self.modal_body_node_id, zui_style.DynamicStyleParams.with_size(modal_inner_w, 56.0));

        // 4. Close-confirmation modal sizing for 100% / 125% / 150% DPI (zero clipping & zero button overlap!)
        let cm_w = if compact { 480.0 } else { 540.0 };
        let cm_h = if compact { 180.0 } else { 204.0 };
        let cm_inner_w = if compact { 454.0 } else { 510.0 };
        let cm_title_h = if compact { 22.0 } else { 26.0 };
        let cm_body_h = if compact { 54.0 } else { 60.0 };
        let cm_btn_h = if compact { 30.0 } else { 34.0 };
        let cm_save_w = if self.is_disk_persistence_enabled() {
            if compact { 116.0 } else { 128.0 }
        } else {
            if compact { 222.0 } else { 254.0 }
        };
        let cm_disc_w = if self.is_disk_persistence_enabled() {
            if compact { 116.0 } else { 128.0 }
        } else {
            if compact { 92.0 } else { 104.0 }
        };
        let cm_canc_w = if self.is_disk_persistence_enabled() {
            if compact { 156.0 } else { 172.0 }
        } else {
            if compact { 124.0 } else { 134.0 }
        };
        let _ = self.tree.set_node_dynamic_style(self.close_modal_card_node_id, zui_style.DynamicStyleParams.with_size(cm_w, cm_h));
        let _ = self.tree.set_node_dynamic_style(self.close_modal_title_node_id, zui_style.DynamicStyleParams.with_size(cm_inner_w, cm_title_h));
        let _ = self.tree.set_node_dynamic_style(self.close_modal_body_node_id, zui_style.DynamicStyleParams.with_size(cm_inner_w, cm_body_h));
        let _ = self.tree.set_node_dynamic_style(self.close_modal_btns_row_node_id, zui_style.DynamicStyleParams.with_size(cm_inner_w, cm_btn_h));
        let _ = self.tree.set_node_dynamic_style(self.close_save_btn_node_id, zui_style.DynamicStyleParams.with_size(cm_save_w, cm_btn_h));
        let _ = self.tree.set_node_dynamic_style(self.close_discard_btn_node_id, zui_style.DynamicStyleParams.with_size(cm_disc_w, cm_btn_h));
        let _ = self.tree.set_node_dynamic_style(self.close_cancel_btn_node_id, zui_style.DynamicStyleParams.with_size(cm_canc_w, cm_btn_h));
    }

    pub fn ensure_layout(self~) {
        if !self.pending_layout {
            return;
        }
        let want_tid: u64 = if self.dark_theme { 1u64 } else { 2u64 };
        let _ = self.themes.set_active_by_id(want_tid);
        let env = self.current_layout_env();
        self.apply_responsive_layout_metrics(env^);
        let active_theme = self.themes.effective_theme(env.high_contrast);
        zui_controls.layout_controls(
            self.tree~,
            env^,
            self.styles~,
            active_theme^,
            self.fonts~,
            self.unicode^,
        );
        let _ = zui_controls.sync_semantics(self.tree^, self.a11y_tree~);
        self.layout_runs += 1u64;
        self.style_evals += u64(self.tree.nodes.len());
        self.pending_layout = false;
    }

    fn update_slider_from_x(self~, lx: f64) {
        let track_w = if self.slider_track_w > 10.0 { self.slider_track_w } else { 420.0 };
        let frac = zui_abi.f64_clamp((lx - self.slider_origin_x) / track_w, 0.0, 1.0);
        let prio = i64(zui_abi.f64_round(frac * 100.0));
        self.set_draft_priority(prio);
    }

    fn estimate_caret_logical_for_input(self^, node_id: u64, ed: zui_controls.SharedTextEditor^) -> Option<zui_abi.PointF> {
        let nidx = self.tree.find_index_by_node_id(node_id);
        if nidx < 0 {
            return Option.<zui_abi.PointF>.None();
        }
        let nd = self.tree.nodes.as_slice()[nidx]^;
        if nd.hidden || nd.rect.is_empty() {
            return Option.<zui_abi.PointF>.None();
        }
        let font_sz = if self.layout_compact { 12.0 } else { 13.0 };
        let disp = ed.display_text_bytes();
        let dslice = disp.as_slice();
        let limit = zui_abi.i64_clamp(ed.caret_byte(), 0, dslice.len());
        var advance_x: f64 = 0.0;
        var at: i64 = 0;
        while at < limit {
            let sc = utf8.decode(dslice, at);
            if sc.status == 1 && sc.next > at {
                advance_x += zui_text.FontRegistry.procedural_advance(u32(sc.value), font_sz);
                at = sc.next;
            } else {
                advance_x += font_sz * 0.56;
                at += 1;
            }
        }
        let pad_x = if self.layout_compact { 6.0 } else { 8.0 };
        let cx = zui_abi.f64_clamp(nd.rect.x + pad_x + advance_x, nd.rect.x + pad_x, nd.rect.right() - 4.0);
        let cy = nd.rect.bottom();
        return Option.<zui_abi.PointF>.Some(zui_abi.PointF.new(cx, cy));
    }

    pub fn handle_desktop_event(self~, ev: desktop.DesktopInputEvent) -> desktop.DesktopEventOutcome {
        self.ensure_layout();

        ev match {
            desktop.DesktopInputEvent.PointerDown(lx, ly, btn, mods) => {
                if !self.pointer_down {
                    self.pointer_seq += 1u64;
                    self.pointer_down = true;
                }
                let pos = zui_abi.PointF.new(lx, ly);

                // Interactive priority slider hit check (when no modal active)
                if btn == 1u32 && !self.any_modal_open() {
                    let hit = zui_controls.hit_test_tree(self.tree^, self.focus^, pos);
                    if hit >= 0 {
                        let hnid = self.tree.nodes.as_slice()[hit].node_id;
                        if hnid == self.slider_track_node_id || hnid == self.slider_bar_node_id {
                            let tidx = self.tree.find_index_by_node_id(self.slider_track_node_id);
                            if tidx >= 0 {
                                let tr = self.tree.nodes.as_slice()[tidx].rect;
                                self.slider_origin_x = tr.x;
                                self.slider_track_w = tr.w;
                            } else {
                                self.slider_origin_x = self.tree.nodes.as_slice()[hit].rect.x;
                                self.slider_track_w = 420.0;
                            }
                            self.slider_dragging = true;
                            self.update_slider_from_x(lx);
                            return desktop.DesktopEventOutcome.redraw();
                        }
                    }
                }

                var pe = zui_abi.PointerEvent.mouse(
                    zui_abi.PointerPhase.Down,
                    pos,
                    self.env_rev,
                    self.pointer_seq,
                    self.pointer_seq * 1000u64,
                    btn,
                );
                pe.modifiers = mods;
                let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
                if pout.activated {
                    let aout = self.apply_action_id(pout.action.action_id, pe.timestamp_ns);
                    if aout.should_close {
                        return desktop.DesktopEventOutcome.close();
                    }
                }
                if !self.close_modal_open && self.cancel_inactive_ime_preedits() {
                    self.sync_ui_nodes();
                }
                self.dirty_paint = true;
                return desktop.DesktopEventOutcome.redraw();
            }
            desktop.DesktopInputEvent.PointerMove(lx, ly, buttons, mods) => {
                if self.slider_dragging {
                    self.update_slider_from_x(lx);
                    return desktop.DesktopEventOutcome.redraw();
                }
                let pos = zui_abi.PointF.new(lx, ly);
                var pe = zui_abi.PointerEvent.mouse(
                    zui_abi.PointerPhase.Move,
                    pos,
                    self.env_rev,
                    if self.pointer_down { self.pointer_seq } else { 0u64 },
                    self.pointer_seq * 1000u64,
                    buttons,
                );
                pe.modifiers = mods;
                let _ = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.PointerUp(lx, ly, btn, mods) => {
                let seq = self.pointer_seq;
                self.pointer_down = false;
                if self.slider_dragging {
                    self.slider_dragging = false;
                    self.update_slider_from_x(lx);
                    return desktop.DesktopEventOutcome.redraw();
                }
                let pos = zui_abi.PointF.new(lx, ly);
                var pe = zui_abi.PointerEvent.mouse(
                    zui_abi.PointerPhase.Up,
                    pos,
                    self.env_rev,
                    seq,
                    seq * 1000u64 + 500u64,
                    0u32,
                );
                let _ = btn;
                pe.modifiers = mods;
                let pout = self.arena.process_pointer_event(self.tree~, self.focus~, self.router~, pe);
                if pout.activated {
                    let aout = self.apply_action_id(pout.action.action_id, pe.timestamp_ns);
                    if aout.should_close {
                        return desktop.DesktopEventOutcome.close();
                    }
                }
                if !self.close_modal_open && self.cancel_inactive_ime_preedits() {
                    self.sync_ui_nodes();
                }
                self.dirty_paint = true;
                return desktop.DesktopEventOutcome.redraw();
            }
            desktop.DesktopInputEvent.Wheel(lx, ly, _, dy, _) => {
                if self.any_modal_open() {
                    return desktop.DesktopEventOutcome.ignored();
                }
                // Region-scoped Wheel: ONLY scroll/step list when pointer is inside the list pane!
                // Wheel over detail form or toolbar is strictly ignored (never hijacks selection).
                if !self.point_in_node_rect(self.left_pane_node_id, lx, ly) {
                    return desktop.DesktopEventOutcome.ignored();
                }
                let step: i64 = if dy > 0.0 { 1 } else if dy < 0.0 { -1 } else { 0 };
                if step != 0 && self.step_list_selection(step, 0u64) {
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.KeyDown(ke, _) => {
                // 1. Esc closes active modal & restores focus cleanly!
                let is_cancel = ke.intent match { zui_abi.KeyIntent.Cancel => true, _ => false };
                if is_cancel && self.close_modal_open {
                    self.cancel_close_confirm_modal();
                    return desktop.DesktopEventOutcome.redraw();
                }
                if is_cancel && self.modal_open {
                    self.close_confirm_modal(false);
                    return desktop.DesktopEventOutcome.redraw();
                }

                // 2. If a TextInput is focused (and no modal open), handle cursor/editing keys on its SharedTextEditor!
                let fnid = self.focus.focused_node_id;
                let is_text_focused =
                    fnid == self.search_input_node_id
                    || fnid == self.title_input_node_id
                    || fnid == self.note_input_node_id;
                let is_backspace = ke.intent match { zui_abi.KeyIntent.Backspace => true, _ => false };
                let is_delete = ke.intent match { zui_abi.KeyIntent.Delete => true, _ => false };
                let is_left = ke.intent match { zui_abi.KeyIntent.ArrowLeft => true, _ => false };
                let is_right = ke.intent match { zui_abi.KeyIntent.ArrowRight => true, _ => false };
                let is_home = ke.intent match { zui_abi.KeyIntent.Home => true, _ => false };
                let is_end = ke.intent match { zui_abi.KeyIntent.End => true, _ => false };

                if !self.any_modal_open() && is_text_focused {
                    if is_backspace || is_delete || is_left || is_right || is_home || is_end {
                        if fnid == self.search_input_node_id {
                            if is_backspace || is_delete {
                                let before = StarterAppPage.capture_editor_snapshot(self.search_editor^);
                                if is_backspace { let _ = self.search_editor.backspace_grapheme(self.unicode^, ke.timestamp_ns); }
                                else { let _ = self.search_editor.delete_grapheme_forward(self.unicode^, ke.timestamp_ns); }
                                if !bytes_eq(before.text.as_slice(), self.search_editor.committed_bytes()) {
                                    push_edit_snapshot(self.search_undo~, before);
                                }
                            } else if is_left { self.search_editor.move_caret(-1, ke.modifiers.shift, self.unicode^); }
                            else if is_right { self.search_editor.move_caret(1, ke.modifiers.shift, self.unicode^); }
                            else if is_home { self.search_editor.move_caret_to_edge(false, ke.modifiers.shift); }
                            else if is_end { self.search_editor.move_caret_to_edge(true, ke.modifiers.shift); }
                            self.recompute_filter_and_sync_ui(ke.timestamp_ns);
                            return desktop.DesktopEventOutcome.redraw();
                        } else if fnid == self.title_input_node_id {
                            if is_backspace || is_delete {
                                let before = StarterAppPage.capture_editor_snapshot(self.title_editor^);
                                if is_backspace { let _ = self.title_editor.backspace_grapheme(self.unicode^, ke.timestamp_ns); }
                                else { let _ = self.title_editor.delete_grapheme_forward(self.unicode^, ke.timestamp_ns); }
                                if !bytes_eq(before.text.as_slice(), self.title_editor.committed_bytes()) {
                                    push_edit_snapshot(self.title_undo~, before);
                                    self.draft_dirty = self.recompute_draft_dirty();
                                }
                            } else if is_left { self.title_editor.move_caret(-1, ke.modifiers.shift, self.unicode^); }
                            else if is_right { self.title_editor.move_caret(1, ke.modifiers.shift, self.unicode^); }
                            else if is_home { self.title_editor.move_caret_to_edge(false, ke.modifiers.shift); }
                            else if is_end { self.title_editor.move_caret_to_edge(true, ke.modifiers.shift); }
                            self.sync_ui_nodes();
                            return desktop.DesktopEventOutcome.redraw();
                        } else {
                            if is_backspace || is_delete {
                                let before = StarterAppPage.capture_editor_snapshot(self.note_editor^);
                                if is_backspace { let _ = self.note_editor.backspace_grapheme(self.unicode^, ke.timestamp_ns); }
                                else { let _ = self.note_editor.delete_grapheme_forward(self.unicode^, ke.timestamp_ns); }
                                if !bytes_eq(before.text.as_slice(), self.note_editor.committed_bytes()) {
                                    push_edit_snapshot(self.note_undo~, before);
                                    self.draft_dirty = self.recompute_draft_dirty();
                                }
                            } else if is_left { self.note_editor.move_caret(-1, ke.modifiers.shift, self.unicode^); }
                            else if is_right { self.note_editor.move_caret(1, ke.modifiers.shift, self.unicode^); }
                            else if is_home { self.note_editor.move_caret_to_edge(false, ke.modifiers.shift); }
                            else if is_end { self.note_editor.move_caret_to_edge(true, ke.modifiers.shift); }
                            self.sync_ui_nodes();
                            return desktop.DesktopEventOutcome.redraw();
                        }
                    }
                }

                // 3. Up/Down arrow navigation in list (when modal is closed)
                let is_up = ke.intent match { zui_abi.KeyIntent.ArrowUp => true, _ => false };
                let is_down = ke.intent match { zui_abi.KeyIntent.ArrowDown => true, _ => false };
                if !self.any_modal_open() && (is_up || is_down) {
                    let delta: i64 = if is_down { 1 } else { -1 };
                    if self.step_list_selection(delta, ke.timestamp_ns) {
                        return desktop.DesktopEventOutcome.redraw();
                    }
                }

                // 4. Ctrl+Z undo shortcut:
                //    - When focus is inside ANY TextInput: STRICTLY isolated to that `(task_id, field)`
                //      local edit history (NEVER pops global business `undo_stack`, NEVER switches tasks,
                //      and NEVER deletes/overwrites another task's unsaved draft!).
                //    - When NO TextInput is focused: invokes draft-protected business save undo.
                let is_undo = ke.intent match { zui_abi.KeyIntent.Undo => true, _ => false };
                if is_undo && !self.any_modal_open() {
                    if is_text_focused {
                        let _ = self.undo_focused_field_edit(fnid, ke.timestamp_ns);
                    } else {
                        let _ = self.undo_last_memory_save(ke.timestamp_ns);
                    }
                    return desktop.DesktopEventOutcome.redraw();
                }

                // 5. Standard Tab / Enter / Space action routing via zui_controls.ActionRouter
                let act = self.router.dispatch_key_event(self.tree~, self.focus~, ke, false);
                if zui_controls.action_status_is_ok(act.status) {
                    let aout = self.apply_action_id(act.action_id, ke.timestamp_ns);
                    if aout.should_close {
                        return desktop.DesktopEventOutcome.close();
                    }
                }
                if !self.close_modal_open && self.cancel_inactive_ime_preedits() {
                    self.sync_ui_nodes();
                }
                self.dirty_paint = true;
                return desktop.DesktopEventOutcome.redraw();
            }
            desktop.DesktopInputEvent.TextInput(utf8_bytes) => {
                if self.any_modal_open() || utf8_bytes.len() == 0 {
                    return desktop.DesktopEventOutcome.ignored();
                }
                let fnid = self.focus.focused_node_id;
                if fnid == self.search_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.search_editor^);
                    let _ = self.search_editor.insert_text(utf8_bytes.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.search_editor.committed_bytes()) {
                        push_edit_snapshot(self.search_undo~, before);
                    }
                    self.recompute_filter_and_sync_ui(0u64);
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.title_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.title_editor^);
                    let _ = self.title_editor.insert_text(utf8_bytes.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.title_editor.committed_bytes()) {
                        push_edit_snapshot(self.title_undo~, before);
                    }
                    self.draft_dirty = self.recompute_draft_dirty();
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.note_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.note_editor^);
                    let _ = self.note_editor.insert_text(utf8_bytes.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.note_editor.committed_bytes()) {
                        push_edit_snapshot(self.note_undo~, before);
                    }
                    self.draft_dirty = self.recompute_draft_dirty();
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.ImePreedit(preedit_utf8, cursor_byte) => {
                if self.any_modal_open() {
                    return desktop.DesktopEventOutcome.ignored();
                }
                let fnid = self.focus.focused_node_id;
                if fnid == self.search_input_node_id {
                    let _ = self.search_editor.set_ime_preedit(preedit_utf8.as_slice(), cursor_byte);
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.title_input_node_id {
                    let _ = self.title_editor.set_ime_preedit(preedit_utf8.as_slice(), cursor_byte);
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.note_input_node_id {
                    let _ = self.note_editor.set_ime_preedit(preedit_utf8.as_slice(), cursor_byte);
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.ImeCommit(commit_utf8) => {
                if self.any_modal_open() || commit_utf8.len() == 0 {
                    return desktop.DesktopEventOutcome.ignored();
                }
                let fnid = self.focus.focused_node_id;
                if fnid == self.search_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.search_editor^);
                    let _ = self.search_editor.commit_ime_preedit(commit_utf8.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.search_editor.committed_bytes()) {
                        push_edit_snapshot(self.search_undo~, before);
                    }
                    self.recompute_filter_and_sync_ui(0u64);
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.title_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.title_editor^);
                    let _ = self.title_editor.commit_ime_preedit(commit_utf8.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.title_editor.committed_bytes()) {
                        push_edit_snapshot(self.title_undo~, before);
                    }
                    self.draft_dirty = self.recompute_draft_dirty();
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                if fnid == self.note_input_node_id {
                    let before = StarterAppPage.capture_editor_snapshot(self.note_editor^);
                    let _ = self.note_editor.commit_ime_preedit(commit_utf8.as_slice(), 0u64);
                    if !bytes_eq(before.text.as_slice(), self.note_editor.committed_bytes()) {
                        push_edit_snapshot(self.note_undo~, before);
                    }
                    self.draft_dirty = self.recompute_draft_dirty();
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.ImeCancel => {
                if self.cancel_all_ime_preedits() {
                    self.sync_ui_nodes();
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.Resize(w, h) => {
                if w > 0 && h > 0 {
                    self.viewport_w_px = w;
                    self.viewport_h_px = h;
                    self.env_rev += 1u64;
                    self.pending_layout = true;
                    self.dirty_paint = true;
                    return desktop.DesktopEventOutcome.redraw();
                }
                return desktop.DesktopEventOutcome.ignored();
            }
            desktop.DesktopInputEvent.DpiChanged(_, scale, w, h) => {
                if scale > 0.0 {
                    self.dpi_scale = scale;
                }
                if w > 0 && h > 0 {
                    self.viewport_w_px = w;
                    self.viewport_h_px = h;
                }
                self.env_rev += 1u64;
                self.pending_layout = true;
                self.dirty_paint = true;
                return desktop.DesktopEventOutcome.redraw();
            }
            desktop.DesktopInputEvent.FocusChanged(focused) => {
                if !focused && self.cancel_all_ime_preedits() {
                    self.sync_ui_nodes();
                }
                self.dirty_paint = true;
                return desktop.DesktopEventOutcome.redraw();
            }
            desktop.DesktopInputEvent.CloseRequested => {
                if !self.has_unsaved_changes() {
                    self.close_confirmed_ready = true;
                    return desktop.DesktopEventOutcome.close();
                }
                if self.close_modal_open {
                    return desktop.DesktopEventOutcome.redraw();
                }
                self.open_close_confirm_modal();
                return desktop.DesktopEventOutcome.redraw();
            }
        };
    }

    // ========================================================================
    // 8. Pure Software Frame Renderer (`DesktopRenderOutput`)
    // ========================================================================

    pub fn render_frame(self~, width_px: i64, height_px: i64, dpi_scale: f64) -> desktop.DesktopRenderOutput {
        let eff_w = if width_px > 0 { width_px } else { 1024 };
        let eff_h = if height_px > 0 { height_px } else { 680 };
        let eff_s = if dpi_scale > 0.0 { dpi_scale } else { 1.0 };
        if eff_w != self.viewport_w_px || eff_h != self.viewport_h_px || eff_s != self.dpi_scale {
            self.viewport_w_px = eff_w;
            self.viewport_h_px = eff_h;
            self.dpi_scale = eff_s;
            self.env_rev += 1u64;
            self.pending_layout = true;
        }

        self.ensure_layout();

        let env = self.current_layout_env();
        let active_theme = self.themes.effective_theme(env.high_contrast);
        let bg_col = active_theme.back.default_shade();

        var dl = zui_2d.DrawList.new();
        dl.fill_rect(env.viewport, zui_abi.CornerRadiiF.zero(), bg_col);
        zui_controls.paint_controls_logical(self.tree^, self.styles^, active_theme^, dl~);

        // Dim backdrop behind modal when open so overlay pops crisply.
        // Note: paint_controls_logical already painted the modal on top; keep clean contrast!
        let _ = zui_controls.prepare_draw_list_glyphs(
            dl~,
            env.scale,
            self.fonts~,
            self.raster_cache~,
        );

        var surf = zui_2d.SoftwareSurface.new_for_env(
            eff_w,
            eff_h,
            eff_s,
            zui_abi.SurfaceId.new(1u64, 1u64),
            self.env_rev,
        );
        surf.clear(bg_col);
        surf.rasterize(dl^);

        self.paint_runs += 1u64;
        self.dirty_paint = false;

        var rout = desktop.DesktopRenderOutput.new(surf, self.layout_runs, self.style_evals);
        if !self.any_modal_open() {
            let fnid = self.focus.focused_node_id;
            if fnid == self.search_input_node_id {
                self.estimate_caret_logical_for_input(fnid, self.search_editor^) match {
                    Option.Some(pt) => { rout.set_ime_caret(true, pt.x, pt.y); }
                    Option.None() => {}
                };
            } else if fnid == self.title_input_node_id {
                self.estimate_caret_logical_for_input(fnid, self.title_editor^) match {
                    Option.Some(pt) => { rout.set_ime_caret(true, pt.x, pt.y); }
                    Option.None() => {}
                };
            } else if fnid == self.note_input_node_id {
                self.estimate_caret_logical_for_input(fnid, self.note_editor^) match {
                    Option.Some(pt) => { rout.set_ime_caret(true, pt.x, pt.y); }
                    Option.None() => {}
                };
            }
        }
        return rout;
    }

    // ========================================================================
    // 9. Scripted Smoke Step Machine (Shared by Win32 HWND Smoke & Unit Tests)
    // ========================================================================
    // Drives real UI interactions frame-by-frame:
    //   Stage 0 -> Click list item #2 (index 1)
    //   Stage 1 -> Click search box to focus
    //   Stage 2 -> Type "T-105" to live-filter list to 1 item
    //   Stage 3 -> Click "清空筛选" to restore all 7 items
    //   Stage 4 -> Click status toggle switch
    //   Stage 5 -> Click "保存修改（内存）"
    //   Stage 6 -> Click "打开确认弹层"
    //   Stage 7 -> Press Esc (VK_ESCAPE=27) -> closes modal & restores focus to trigger button!
    //   Stage 8 -> Click theme toggle button
    //   Stage 9 -> RequestClose

    pub fn next_smoke_action(self~, stats: desktop.DesktopFrameStats^) -> Option<desktop.SmokeAction> {
        let _ = stats;
        let st = self.smoke_checks.stage;

        if st == 0 {
            self.smoke_checks.stage = 1;
            let slot1_id = self.list_slot_node_ids.as_slice()[1];
            return self.node_center_logical(slot1_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 1 {
            if self.selected_task_idx == 1 {
                self.smoke_checks.item_selected = true;
            }
            self.smoke_checks.stage = 2;
            return self.node_center_logical(self.search_input_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 2 {
            self.smoke_checks.stage = 3;
            return Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.TypeTextUtf8(clone_bytes("T-105")));
        }
        if st == 3 {
            if self.filtered_indices.len() == 1 {
                self.smoke_checks.list_filtered = true;
            }
            self.smoke_checks.stage = 4;
            return self.node_center_logical(self.clear_filter_btn_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 4 {
            self.smoke_checks.stage = 5;
            return self.node_center_logical(self.status_switch_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 5 {
            if self.draft_dirty {
                self.smoke_checks.switch_toggled = true;
            }
            self.smoke_checks.stage = 6;
            return self.node_center_logical(self.save_btn_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 6 {
            if self.save_count >= 1u64 {
                self.smoke_checks.saved_in_memory = true;
            }
            self.smoke_checks.stage = 7;
            return self.node_center_logical(self.modal_trigger_btn_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 7 {
            if self.modal_open {
                self.smoke_checks.modal_opened = true;
            }
            self.smoke_checks.stage = 8;
            return Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.PressVirtualKey(27)); // VK_ESCAPE
        }
        if st == 8 {
            if !self.modal_open && self.focus_restored_after_modal {
                self.smoke_checks.modal_closed_focus_restored = true;
            }
            self.smoke_checks.stage = 9;
            return self.node_center_logical(self.theme_btn_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose),
            };
        }
        if st == 9 {
            if !self.dark_theme {
                self.smoke_checks.theme_toggled = true;
            }
            self.smoke_checks.stage = 10;
            return Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.RequestClose);
        }
        if st == 10 && self.close_modal_open {
            // Only reached if Stage 5 Save was intentionally refused (e.g. corrupt-file overwrite guard).
            // Discard cleanly so the smoke harness exits immediately with saved_in_memory=false (exit 81)
            // instead of hanging until the watchdog timer expires!
            self.smoke_checks.stage = 11;
            return self.node_center_logical(self.close_discard_btn_node_id) match {
                Option.Some(p) => Option.<desktop.SmokeAction>.Some(desktop.SmokeAction.ClickLogical(p.x, p.y)),
                Option.None() => Option.<desktop.SmokeAction>.None(),
            };
        }
        return Option.<desktop.SmokeAction>.None();
    }
}
