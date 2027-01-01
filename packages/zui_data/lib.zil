// ZUI Native Data Sources, Variable-Height Index, Virtual List Aligner,
// Async Query Coordinator & Formal Chinese Replay / First-Diff Engine (v0.6.2 Chapter 3).
//
// Canonical package root: all public types and functions are exported directly from `zui_data`
// (see docs/contracts.md ZIL-MOD-DEDUP).

import std.fs as fs;
import std.string;
import zui_abi;

pub fn data_version() -> u32 {
    return 602u32;
}

// ============================================================================
// 1. SOURCE: Data Source Capabilities, Paged Stitching & Ring-Log Anchor Policy (v0.6.2 §3.1)
// ============================================================================

// Explicitly independent source capabilities (v0.6.2 §3.1).
// NEVER infer one capability from another (e.g., known_exact_len does NOT imply random_index_seek).
pub struct SourceCaps {
    pub known_exact_len: bool,
    pub random_index_seek: bool,
    pub key_lookup: bool,
    pub tail_follow: bool,
    pub reverse_page: bool,
    pub delta_history: bool,
}

impl SourceCaps {
    pub fn minimal() -> SourceCaps {
        return SourceCaps {
            known_exact_len: false,
            random_index_seek: false,
            key_lookup: false,
            tail_follow: false,
            reverse_page: false,
            delta_history: false,
        };
    }

    pub fn in_memory() -> SourceCaps {
        return SourceCaps {
            known_exact_len: true,
            random_index_seek: true,
            key_lookup: true,
            tail_follow: false,
            reverse_page: true,
            delta_history: true,
        };
    }

    pub fn paged_cursor(reverse_page: bool, key_lookup: bool) -> SourceCaps {
        return SourceCaps {
            known_exact_len: false,
            random_index_seek: false,
            key_lookup: key_lookup,
            tail_follow: false,
            reverse_page: reverse_page,
            delta_history: false,
        };
    }

    pub fn append_log(delta_history: bool) -> SourceCaps {
        return SourceCaps {
            known_exact_len: true,
            random_index_seek: true,
            key_lookup: true,
            tail_follow: true,
            reverse_page: true,
            delta_history: delta_history,
        };
    }

    pub fn ring_log() -> SourceCaps {
        return SourceCaps {
            known_exact_len: true,
            random_index_seek: true,
            key_lookup: true,
            tail_follow: true,
            reverse_page: true,
            delta_history: false,
        };
    }

    // Strict 1-to-1 capability check without cross-flag inference.
    pub fn supports_anchor(self^, anchor: AnchorKind) -> bool {
        return anchor match {
            AnchorKind.Start() => true,
            AnchorKind.End() => self.tail_follow,
            AnchorKind.Key(_) => self.key_lookup,
            AnchorKind.Index(_) => self.random_index_seek,
            AnchorKind.PageToken(_) => true,
        };
    }
}

pub enum CountEstimate {
    Exact(i64),
    LowerBound(i64),
    Unknown,
}

impl CountEstimate {
    pub fn is_exact(self^) -> bool {
        return self.* match {
            CountEstimate.Exact(_) => true,
            _ => false,
        };
    }

    pub fn known_min(self^) -> i64 {
        return self.* match {
            CountEstimate.Exact(n) => zui_abi.i64_max(0, n),
            CountEstimate.LowerBound(n) => zui_abi.i64_max(0, n),
            CountEstimate.Unknown() => 0,
        };
    }

    pub fn exact_or_neg1(self^) -> i64 {
        return self.* match {
            CountEstimate.Exact(n) => n,
            _ => -1,
        };
    }
}

pub enum AnchorKind {
    Start,
    End,
    Key(zui_abi.ItemKey),
    Index(i64),
    PageToken(u64),
}

impl AnchorKind {
    pub fn eq(self^, other: AnchorKind) -> bool {
        return self.* match {
            AnchorKind.Start() => other match {
                AnchorKind.Start() => true,
                _ => false,
            },
            AnchorKind.End() => other match {
                AnchorKind.End() => true,
                _ => false,
            },
            AnchorKind.Key(a) => other match {
                AnchorKind.Key(b) => a.eq(b),
                _ => false,
            },
            AnchorKind.Index(a) => other match {
                AnchorKind.Index(b) => a == b,
                _ => false,
            },
            AnchorKind.PageToken(a) => other match {
                AnchorKind.PageToken(b) => a == b,
                _ => false,
            },
        };
    }
}

pub enum WindowStatus {
    Ready,
    WaitingPage,
    EndOfStream,
    AnchorInvalidated,
    SeekUnsupported,
}

impl WindowStatus {
    pub fn is_ready(self^) -> bool {
        return self.* match {
            WindowStatus.Ready => true,
            _ => false,
        };
    }

    pub fn eq(self^, other: WindowStatus) -> bool {
        let a: i32 = self.* match {
            WindowStatus.Ready => 0,
            WindowStatus.WaitingPage => 1,
            WindowStatus.EndOfStream => 2,
            WindowStatus.AnchorInvalidated => 3,
            WindowStatus.SeekUnsupported => 4,
        };
        let b: i32 = other match {
            WindowStatus.Ready => 0,
            WindowStatus.WaitingPage => 1,
            WindowStatus.EndOfStream => 2,
            WindowStatus.AnchorInvalidated => 3,
            WindowStatus.SeekUnsupported => 4,
        };
        return a == b;
    }
}

// Page cursor bound to a specific (query_id, source_gen, sort_rev).
// Stitching a page token from a different query/sort version MUST be rejected.
pub struct PageToken {
    pub token_id: u64,
    pub query_id: u64,
    pub source_gen: u64,
    pub sort_rev: u64,
}

impl PageToken {
    pub fn invalid() -> PageToken {
        return PageToken { token_id: 0u64, query_id: 0u64, source_gen: 0u64, sort_rev: 0u64 };
    }

    pub fn new(token_id: u64, query_id: u64, source_gen: u64, sort_rev: u64) -> PageToken {
        return PageToken {
            token_id: token_id,
            query_id: query_id,
            source_gen: source_gen,
            sort_rev: sort_rev,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.token_id != 0u64 && self.query_id != 0u64 && self.source_gen != 0u64;
    }

    pub fn matches_version(self^, query_id: u64, source_gen: u64, sort_rev: u64) -> bool {
        return self.is_valid()
            && self.query_id == query_id
            && self.source_gen == source_gen
            && self.sort_rev == sort_rev;
    }
}

// Metadata snapshot describing the currently loaded slice of a data source.
pub struct SliceView {
    pub source_id: u64,
    pub source_gen: u64,
    pub query_id: u64,
    pub sort_rev: u64,
    pub result_rev: u64,
    pub status: WindowStatus,
    pub count_estimate: CountEstimate,
    pub loaded_start: i64,
    pub loaded_len: i64,
    pub has_more_before: bool,
    pub has_more_after: bool,
    pub prev_token: Option<PageToken>,
    pub next_token: Option<PageToken>,
    pub truncated: bool,
}

impl SliceView {
    pub fn empty(source_id: u64, source_gen: u64, query_id: u64, sort_rev: u64) -> SliceView {
        return SliceView {
            source_id: source_id,
            source_gen: source_gen,
            query_id: query_id,
            sort_rev: sort_rev,
            result_rev: 0u64,
            status: WindowStatus.WaitingPage,
            count_estimate: CountEstimate.Unknown(),
            loaded_start: 0,
            loaded_len: 0,
            has_more_before: false,
            has_more_after: false,
            prev_token: Option.<PageToken>.None(),
            next_token: Option.<PageToken>.None(),
            truncated: false,
        };
    }

    pub fn loaded_end_exclusive(self^) -> i64 {
        return self.loaded_start + self.loaded_len;
    }

    pub fn contains_index(self^, index: i64) -> bool {
        return index >= self.loaded_start && index < self.loaded_start + self.loaded_len;
    }
}

// Version-guarded paged source tracking loaded keys and rejecting mismatched page token stitching.
pub struct PagedSource {
    pub caps: SourceCaps,
    pub view: SliceView,
    pub loaded_keys: Vec<zui_abi.ItemKey>,
    pub rejected_stitch_count: u64,
}

impl PagedSource {
    pub fn new(source_id: u64, source_gen: u64, query_id: u64, sort_rev: u64, caps: SourceCaps) -> PagedSource {
        return PagedSource {
            caps: caps,
            view: SliceView.empty(source_id, source_gen, query_id, sort_rev),
            loaded_keys: Vec.new(),
            rejected_stitch_count: 0u64,
        };
    }

    pub fn reset_query(self~, query_id: u64, source_gen: u64, sort_rev: u64, result_rev: u64) {
        self.loaded_keys.truncate(0);
        self.view.query_id = query_id;
        self.view.source_gen = source_gen;
        self.view.sort_rev = sort_rev;
        self.view.result_rev = result_rev;
        self.view.status = WindowStatus.WaitingPage;
        self.view.count_estimate = CountEstimate.Unknown();
        self.view.loaded_start = 0;
        self.view.loaded_len = 0;
        self.view.has_more_before = false;
        self.view.has_more_after = false;
        self.view.prev_token = Option.<PageToken>.None();
        self.view.next_token = Option.<PageToken>.None();
        self.view.truncated = false;
    }

    pub fn validate_anchor(self^, anchor: AnchorKind) -> WindowStatus {
        if !self.caps.supports_anchor(anchor) {
            return WindowStatus.SeekUnsupported;
        }
        return anchor match {
            AnchorKind.PageToken(tok_id) => {
                if tok_id == 0u64 {
                    return WindowStatus.AnchorInvalidated;
                }
                return WindowStatus.Ready;
            },
            _ => WindowStatus.Ready,
        };
    }

    pub fn load_initial_page(
        self~,
        start_index: i64,
        keys: [zui_abi.ItemKey]^,
        has_more_before: bool,
        has_more_after: bool,
        prev_tok: Option<PageToken>,
        next_tok: Option<PageToken>,
        count_est: CountEstimate,
    ) -> WindowStatus {
        let prev_ok = prev_tok match {
            Option.None() => true,
            Option.Some(t) => t.matches_version(self.view.query_id, self.view.source_gen, self.view.sort_rev),
        };
        let next_ok = next_tok match {
            Option.None() => true,
            Option.Some(t) => t.matches_version(self.view.query_id, self.view.source_gen, self.view.sort_rev),
        };
        if !prev_ok || !next_ok {
            self.rejected_stitch_count += 1u64;
            return WindowStatus.AnchorInvalidated;
        }

        self.loaded_keys.truncate(0);
        var i: i64 = 0;
        while i < keys.len() {
            self.loaded_keys.push(keys[i]);
            i += 1;
        }
        self.view.loaded_start = zui_abi.i64_max(0, start_index);
        self.view.loaded_len = self.loaded_keys.len();
        self.view.has_more_before = has_more_before;
        self.view.has_more_after = has_more_after;
        self.view.prev_token = prev_tok;
        self.view.next_token = next_tok;
        self.view.count_estimate = count_est;
        self.view.result_rev += 1u64;
        self.view.status = if !has_more_after && self.loaded_keys.len() == 0 {
            WindowStatus.EndOfStream
        } else {
            WindowStatus.Ready
        };
        return self.view.status;
    }

    // Stitch a forward or backward page using `token`.
    // Rejects mismatched (query_id, source_gen, sort_rev) tokens and unsupported reverse paging.
    pub fn stitch_page(
        self~,
        token: PageToken,
        is_backward: bool,
        keys: [zui_abi.ItemKey]^,
        has_more_edge: bool,
        edge_tok: Option<PageToken>,
        count_est: CountEstimate,
    ) -> WindowStatus {
        if is_backward && !self.caps.reverse_page {
            self.rejected_stitch_count += 1u64;
            return WindowStatus.SeekUnsupported;
        }
        if !token.matches_version(self.view.query_id, self.view.source_gen, self.view.sort_rev) {
            self.rejected_stitch_count += 1u64;
            return WindowStatus.AnchorInvalidated;
        }
        let edge_ok = edge_tok match {
            Option.None() => true,
            Option.Some(t) => t.matches_version(self.view.query_id, self.view.source_gen, self.view.sort_rev),
        };
        if !edge_ok {
            self.rejected_stitch_count += 1u64;
            return WindowStatus.AnchorInvalidated;
        }

        if is_backward {
            let expected_match = self.view.prev_token match {
                Option.Some(pt) => pt.token_id == token.token_id,
                Option.None() => true,
            };
            if !expected_match {
                self.rejected_stitch_count += 1u64;
                return WindowStatus.AnchorInvalidated;
            }
            var merged: Vec<zui_abi.ItemKey> = Vec.new();
            var i: i64 = 0;
            while i < keys.len() {
                merged.push(keys[i]);
                i += 1;
            }
            var j: i64 = 0;
            let old = self.loaded_keys.as_slice();
            while j < old.len() {
                merged.push(old[j]);
                j += 1;
            }
            self.loaded_keys = merged;
            self.view.loaded_start = zui_abi.i64_max(0, self.view.loaded_start - keys.len());
            self.view.loaded_len = self.loaded_keys.len();
            self.view.has_more_before = has_more_edge;
            self.view.prev_token = edge_tok;
        } else {
            let expected_match = self.view.next_token match {
                Option.Some(nt) => nt.token_id == token.token_id,
                Option.None() => true,
            };
            if !expected_match {
                self.rejected_stitch_count += 1u64;
                return WindowStatus.AnchorInvalidated;
            }
            var i: i64 = 0;
            while i < keys.len() {
                self.loaded_keys.push(keys[i]);
                i += 1;
            }
            self.view.loaded_len = self.loaded_keys.len();
            self.view.has_more_after = has_more_edge;
            self.view.next_token = edge_tok;
        }

        self.view.count_estimate = count_est;
        self.view.result_rev += 1u64;
        if !is_backward && !has_more_edge && keys.len() == 0 {
            self.view.status = WindowStatus.EndOfStream;
        } else {
            self.view.status = WindowStatus.Ready;
        }
        return self.view.status;
    }

    pub fn loaded_count(self^) -> i64 {
        return self.loaded_keys.len();
    }
}

// Append-only & ring-buffer log anchor policy (v0.6.2 §3.1):
// - Follow tail ONLY when user is actively tailing.
// - Keep anchor stationary when scrolled up.
// - If ring buffer evicts the anchor, advance to earliest reachable successor and set `truncated = true`.
pub struct RingLogAnchor {
    pub source_id: u64,
    pub source_gen: u64,
    pub tailing: bool,
    pub anchor_seq: i64,
    pub anchor_key: zui_abi.ItemKey,
    pub earliest_seq: i64,
    pub total_appended: i64,
    pub capacity: i64, // 0 = unbounded append-only; > 0 = bounded ring buffer
    pub truncated: bool,
    pub eviction_count: i64,
}

impl RingLogAnchor {
    pub fn new_append_only(source_id: u64, source_gen: u64, tailing: bool) -> RingLogAnchor {
        return RingLogAnchor {
            source_id: source_id,
            source_gen: source_gen,
            tailing: tailing,
            anchor_seq: -1,
            anchor_key: zui_abi.ItemKey.invalid(),
            earliest_seq: 0,
            total_appended: 0,
            capacity: 0,
            truncated: false,
            eviction_count: 0,
        };
    }

    pub fn new_ring(source_id: u64, source_gen: u64, capacity: i64, tailing: bool) -> RingLogAnchor {
        let cap = if capacity > 0 { capacity } else { 1 };
        return RingLogAnchor {
            source_id: source_id,
            source_gen: source_gen,
            tailing: tailing,
            anchor_seq: -1,
            anchor_key: zui_abi.ItemKey.invalid(),
            earliest_seq: 0,
            total_appended: 0,
            capacity: cap,
            truncated: false,
            eviction_count: 0,
        };
    }

    pub fn key_for_seq(self^, seq: i64) -> zui_abi.ItemKey {
        if seq < 0 {
            return zui_abi.ItemKey.invalid();
        }
        return zui_abi.ItemKey.new(self.source_id, self.source_gen, u64(seq + 1), 1u64);
    }

    pub fn reachable_len(self^) -> i64 {
        return zui_abi.i64_max(0, self.total_appended - self.earliest_seq);
    }

    pub fn latest_seq(self^) -> i64 {
        if self.total_appended <= 0 {
            return -1;
        }
        return self.total_appended - 1;
    }

    pub fn set_tailing(self~, follow: bool) {
        self.tailing = follow;
        if follow && self.total_appended > 0 {
            self.anchor_seq = self.total_appended - 1;
            self.anchor_key = self.key_for_seq(self.anchor_seq);
            self.truncated = false;
        }
    }

    pub fn scroll_to_seq(self~, seq: i64) {
        if self.total_appended <= 0 {
            self.anchor_seq = -1;
            self.anchor_key = zui_abi.ItemKey.invalid();
            return;
        }
        let latest = self.total_appended - 1;
        let clamped = zui_abi.i64_clamp(seq, self.earliest_seq, latest);
        self.anchor_seq = clamped;
        self.anchor_key = self.key_for_seq(clamped);
        self.tailing = clamped == latest;
        self.truncated = false;
    }

    pub fn append_entries(self~, count: i64) -> bool {
        if count <= 0 {
            return false;
        }
        self.total_appended += count;
        if self.capacity > 0 && self.total_appended - self.earliest_seq > self.capacity {
            let new_earliest = self.total_appended - self.capacity;
            self.eviction_count += new_earliest - self.earliest_seq;
            self.earliest_seq = new_earliest;
        }

        if self.tailing {
            self.anchor_seq = self.total_appended - 1;
            self.anchor_key = self.key_for_seq(self.anchor_seq);
            self.truncated = false;
            return false;
        }

        if self.anchor_seq < 0 {
            self.anchor_seq = self.earliest_seq;
            self.anchor_key = self.key_for_seq(self.anchor_seq);
            self.truncated = false;
            return false;
        }

        if self.anchor_seq < self.earliest_seq {
            self.anchor_seq = self.earliest_seq;
            self.anchor_key = self.key_for_seq(self.anchor_seq);
            self.truncated = true;
            return true;
        }

        self.truncated = false;
        return false;
    }
}

// ============================================================================
// 2. VAR_HEIGHT: Variable-Height Cumulative Fenwick Index (v0.6.2 §3.2–3.3)
// ============================================================================

pub struct RowLookup {
    pub valid: bool,
    pub row_index: i64,
    pub row_top: f64,
    pub row_height: f64,
    pub intra_offset: f64,
}

impl RowLookup {
    pub fn empty() -> RowLookup {
        return RowLookup {
            valid: false,
            row_index: -1,
            row_top: 0.0,
            row_height: 0.0,
            intra_offset: 0.0,
        };
    }
}

pub struct VisibleRowRange {
    pub start: i64,
    pub end_exclusive: i64,
}

impl VisibleRowRange {
    pub fn empty() -> VisibleRowRange {
        return VisibleRowRange { start: 0, end_exclusive: 0 };
    }
    pub fn len(self^) -> i64 {
        return zui_abi.i64_max(0, self.end_exclusive - self.start);
    }
}

fn bit_lowbit(x: i64) -> i64 {
    return x & (-x);
}

fn highest_pow2_leq(n: i64) -> i64 {
    if n <= 0 {
        return 0;
    }
    var p: i64 = 1;
    while p <= n / 2 {
        p = p * 2;
    }
    return p;
}

// Fenwick tree storing `(measured_h - estimated_h)` delta over N rows:
// - O(log N) height update
// - O(log N) prefix sum offset query
// - O(log N) binary-lift offset-to-index lookup (valid with negative deltas since every row height > 0)
pub struct VarHeightIndex {
    pub estimated_h: f64,
    pub min_row_h: f64,
    pub count: i64,
    pub deltas: Vec<f64>,
    pub measured_flags: Vec<u8>,
    pub tree: Vec<f64>,
    pub measured_count: i64,
    pub height_rev: u64,
    pub font_rev: u64,
    pub viewport_width: f64,
    pub scale: f64,
    pub invalidation_count: u64,
}

impl VarHeightIndex {
    pub fn new(count: i64, estimated_h: f64) -> VarHeightIndex {
        let n = zui_abi.i64_max(0, count);
        let est = zui_abi.f64_max(1.0, estimated_h);
        var deltas: Vec<f64> = Vec.new();
        var flags: Vec<u8> = Vec.new();
        var tree: Vec<f64> = Vec.new();
        let _ = deltas.reserve(n);
        let _ = flags.reserve(n);
        let _ = tree.reserve(n + 1);
        tree.push(0.0);
        var i: i64 = 0;
        while i < n {
            deltas.push(0.0);
            flags.push(0u8);
            tree.push(0.0);
            i += 1;
        }
        return VarHeightIndex {
            estimated_h: est,
            min_row_h: 1.0,
            count: n,
            deltas: deltas,
            measured_flags: flags,
            tree: tree,
            measured_count: 0,
            height_rev: 1u64,
            font_rev: 1u64,
            viewport_width: 0.0,
            scale: 1.0,
            invalidation_count: 0u64,
        };
    }

    pub fn len(self^) -> i64 {
        return self.count;
    }

    pub fn is_empty(self^) -> bool {
        return self.count == 0;
    }

    fn bit_add(self~, idx: i64, diff: f64) {
        let n = self.count;
        var i = idx;
        let t = self.tree.as_mut_slice();
        while i <= n {
            t[i] = t[i] + diff;
            i += bit_lowbit(i);
        }
    }

    fn bit_sum(self^, k: i64) -> f64 {
        var idx = zui_abi.i64_clamp(k, 0, self.count);
        var acc: f64 = 0.0;
        let t = self.tree.as_slice();
        while idx > 0 {
            acc = acc + t[idx];
            idx -= bit_lowbit(idx);
        }
        return acc;
    }

    fn rebuild_tree(self~) {
        let n = self.count;
        self.tree.truncate(0);
        let _ = self.tree.reserve(n + 1);
        self.tree.push(0.0);
        let ds = self.deltas.as_slice();
        var i: i64 = 0;
        while i < n {
            self.tree.push(ds[i]);
            i += 1;
        }
        let t = self.tree.as_mut_slice();
        var k: i64 = 1;
        while k <= n {
            let parent = k + bit_lowbit(k);
            if parent <= n {
                t[parent] = t[parent] + t[k];
            }
            k += 1;
        }
    }

    pub fn resize(self~, new_count: i64) {
        let n = zui_abi.i64_max(0, new_count);
        if n == self.count {
            return;
        }
        if n < self.count {
            let fl = self.measured_flags.as_slice();
            var i = n;
            while i < self.count {
                if fl[i] != 0u8 {
                    self.measured_count -= 1;
                }
                i += 1;
            }
            self.deltas.truncate(n);
            self.measured_flags.truncate(n);
            self.tree.truncate(n + 1);
            self.count = n;
            self.height_rev += 1u64;
            return;
        }

        let old_n = self.count;
        let _ = self.deltas.reserve(n);
        let _ = self.measured_flags.reserve(n);
        let _ = self.tree.reserve(n + 1);
        var i = old_n;
        while i < n {
            self.deltas.push(0.0);
            self.measured_flags.push(0u8);
            self.tree.push(0.0);
            i += 1;
        }
        self.count = n;
        if n - old_n > 64 {
            self.rebuild_tree();
        } else {
            let prefix_old = self.bit_sum(old_n);
            var idx = old_n + 1;
            while idx <= n {
                let lb = bit_lowbit(idx);
                let span_start = idx - lb;
                if span_start < old_n {
                    let span_sum = prefix_old - self.bit_sum(span_start);
                    let t = self.tree.as_mut_slice();
                    t[idx] = span_sum;
                }
                idx += 1;
            }
        }
        self.height_rev += 1u64;
    }

    pub fn set_measured(self~, row: i64, measured_h: f64) -> bool {
        if row < 0 || row >= self.count {
            return false;
        }
        let clamped_h = zui_abi.f64_max(self.min_row_h, measured_h);
        let new_delta = clamped_h - self.estimated_h;
        let old_delta = self.deltas.as_slice()[row];
        let diff = new_delta - old_delta;

        let ds = self.deltas.as_mut_slice();
        ds[row] = new_delta;
        let fl = self.measured_flags.as_mut_slice();
        if fl[row] == 0u8 {
            fl[row] = 1u8;
            self.measured_count += 1;
        }
        if diff != 0.0 {
            self.bit_add(row + 1, diff);
            self.height_rev += 1u64;
        }
        return true;
    }

    pub fn clear_measured(self~, row: i64) -> bool {
        if row < 0 || row >= self.count {
            return false;
        }
        let old_delta = self.deltas.as_slice()[row];
        let fl = self.measured_flags.as_mut_slice();
        if fl[row] != 0u8 {
            fl[row] = 0u8;
            self.measured_count -= 1;
        }
        if old_delta != 0.0 {
            let ds = self.deltas.as_mut_slice();
            ds[row] = 0.0;
            self.bit_add(row + 1, -old_delta);
            self.height_rev += 1u64;
        }
        return true;
    }

    pub fn is_measured(self^, row: i64) -> bool {
        if row < 0 || row >= self.count {
            return false;
        }
        return self.measured_flags.as_slice()[row] != 0u8;
    }

    pub fn row_height(self^, row: i64) -> f64 {
        if row < 0 || row >= self.count {
            return 0.0;
        }
        return self.estimated_h + self.deltas.as_slice()[row];
    }

    pub fn row_offset(self^, row: i64) -> f64 {
        let clamped = zui_abi.i64_clamp(row, 0, self.count);
        return f64(clamped) * self.estimated_h + self.bit_sum(clamped);
    }

    pub fn total_height(self^) -> f64 {
        return f64(self.count) * self.estimated_h + self.bit_sum(self.count);
    }

    // O(log N) binary-lift lookup mapping offset `target_y` to row index, top, height, and intra-row offset.
    pub fn offset_to_row(self^, target_y: f64) -> RowLookup {
        if self.count <= 0 {
            return RowLookup.empty();
        }
        if target_y <= 0.0 {
            let h0 = self.row_height(0);
            return RowLookup {
                valid: true,
                row_index: 0,
                row_top: 0.0,
                row_height: h0,
                intra_offset: 0.0,
            };
        }

        let n = self.count;
        let t = self.tree.as_slice();
        var idx: i64 = 0;
        var acc: f64 = 0.0;
        var bit = highest_pow2_leq(n);

        while bit > 0 {
            let next = idx + bit;
            if next <= n {
                let block_h = f64(bit) * self.estimated_h + t[next];
                if acc + block_h <= target_y {
                    idx = next;
                    acc = acc + block_h;
                }
            }
            bit = bit / 2;
        }

        if idx >= n {
            let last = n - 1;
            let last_h = self.row_height(last);
            let last_top = zui_abi.f64_max(0.0, acc - last_h);
            return RowLookup {
                valid: true,
                row_index: last,
                row_top: last_top,
                row_height: last_h,
                intra_offset: last_h,
            };
        }

        let rh = self.row_height(idx);
        let intra = zui_abi.f64_clamp(target_y - acc, 0.0, rh);
        return RowLookup {
            valid: true,
            row_index: idx,
            row_top: acc,
            row_height: rh,
            intra_offset: intra,
        };
    }

    pub fn visible_range(self^, scroll_y: f64, viewport_h: f64, overscan_rows: i64) -> VisibleRowRange {
        if self.count <= 0 || viewport_h <= 0.0 {
            return VisibleRowRange.empty();
        }
        let ov = zui_abi.i64_max(0, overscan_rows);
        let first = self.offset_to_row(scroll_y);
        let bottom_y = zui_abi.f64_max(0.0, scroll_y + viewport_h - 0.0001);
        let last = self.offset_to_row(bottom_y);
        let start = zui_abi.i64_max(0, first.row_index - ov);
        let end_ex = zui_abi.i64_min(self.count, last.row_index + 1 + ov);
        return VisibleRowRange { start: start, end_exclusive: end_ex };
    }

    pub fn reset_measured_deltas(self~) {
        let n = self.count;
        let ds = self.deltas.as_mut_slice();
        let fl = self.measured_flags.as_mut_slice();
        var i: i64 = 0;
        while i < n {
            ds[i] = 0.0;
            fl[i] = 0u8;
            i += 1;
        }
        let t = self.tree.as_mut_slice();
        var k: i64 = 0;
        while k <= n {
            t[k] = 0.0;
            k += 1;
        }
        self.measured_count = 0;
        self.height_rev += 1u64;
        self.invalidation_count += 1u64;
    }

    // Reset measured deltas on font/width/scale revision invalidation while preserving `estimated_h`.
    pub fn sync_env_revisions(self~, font_rev: u64, viewport_width: f64, scale: f64) -> bool {
        let width_changed = zui_abi.f64_abs(viewport_width - self.viewport_width) > 0.01;
        let scale_changed = zui_abi.f64_abs(scale - self.scale) > 0.0001;
        let font_changed = font_rev != self.font_rev;
        if !width_changed && !scale_changed && !font_changed {
            return false;
        }
        self.font_rev = font_rev;
        self.viewport_width = viewport_width;
        self.scale = scale;
        self.reset_measured_deltas();
        return true;
    }
}

// ============================================================================
// 3. VLIST: Unified Virtual List Viewport Aligner & Pinned Row Protection (v0.6.2 §3.2–3.3)
// ============================================================================

pub fn pin_reason_ime() -> u32 { return 1u32; }
pub fn pin_reason_pointer_capture() -> u32 { return 2u32; }
pub fn pin_reason_active_edit() -> u32 { return 4u32; }
pub fn pin_reason_focus_retained() -> u32 { return 8u32; }

fn pin_is_protected_edit(reasons: u32) -> bool {
    return (reasons & (1u32 | 2u32 | 4u32)) != 0u32;
}

pub fn instance_key_hash(k: zui_abi.InstanceKey) -> u64 {
    var h: u64 = k.item.hash_u64();
    h = (h |^ u64(k.list_slot)) *% 1099511628211u64;
    h = (h |^ k.projection_id) *% 1099511628211u64;
    h = (h |^ u64(k.occurrence)) *% 1099511628211u64;
    return h;
}

pub enum PinOutcome {
    Pinned,
    EvictedLowerPriority,
    QuotaProtected,
    InvalidReason,
}

impl PinOutcome {
    pub fn is_pinned(self^) -> bool {
        return self.* match {
            PinOutcome.Pinned => true,
            PinOutcome.EvictedLowerPriority => true,
            _ => false,
        };
    }
}

pub struct PinnedEntry {
    pub key: zui_abi.InstanceKey,
    pub reasons: u32,
}

pub struct MountedRow {
    pub slot_id: u32,
    pub active: bool,
    pub row_index: i64,
    pub instance_key: zui_abi.InstanceKey,
    pub binding_gen: u64,
    pub y: f64,
    pub height: f64,
    pub pin_reasons: u32,
    pub offscreen_pinned: bool,
    pub edit_draft_rev: u64,
}

impl MountedRow {
    // Offscreen pinned rows leave hit-test and paint while preserving editing/capture state (§3.2).
    pub fn is_hit_testable(self^) -> bool {
        return self.active && !self.offscreen_pinned;
    }

    pub fn is_paintable(self^) -> bool {
        return self.active && !self.offscreen_pinned;
    }
}

pub struct ViewportAnchor {
    pub valid: bool,
    pub instance_key: zui_abi.InstanceKey,
    pub old_row_index: i64,
    pub intra_row_offset: f64,
    pub fallback_next_key: Option<zui_abi.InstanceKey>,
    pub fallback_prev_key: Option<zui_abi.InstanceKey>,
}

impl ViewportAnchor {
    pub fn empty() -> ViewportAnchor {
        return ViewportAnchor {
            valid: false,
            instance_key: zui_abi.InstanceKey.new(0u32, 0u64, zui_abi.ItemKey.invalid(), 0u32),
            old_row_index: -1,
            intra_row_offset: 0.0,
            fallback_next_key: Option.<zui_abi.InstanceKey>.None(),
            fallback_prev_key: Option.<zui_abi.InstanceKey>.None(),
        };
    }
}

pub enum AnchorOutcome {
    Preserved,
    FallbackNext,
    FallbackPrev,
    FallbackNearest,
    Empty,
}

pub struct AnchorResolution {
    pub outcome: AnchorOutcome,
    pub resolved_row: i64,
    pub new_scroll_y: f64,
}

pub struct SyncStats {
    pub used_overlap_fast_path: bool,
    pub used_key_reorder_path: bool,
    pub reused_by_overlap: i64,
    pub reused_by_key: i64,
    pub promoted_from_pinned: i64,
    pub kept_offscreen_pinned: i64,
    pub rebound_count: i64,
    pub mounted_new_count: i64,
    pub unmounted_count: i64,
    pub touched_rows: i64,
    pub visible_start: i64,
    pub visible_end_exclusive: i64,
    pub screen_start: i64,
    pub screen_end: i64,
}

impl SyncStats {
    pub fn zero() -> SyncStats {
        return SyncStats {
            used_overlap_fast_path: false,
            used_key_reorder_path: false,
            reused_by_overlap: 0,
            reused_by_key: 0,
            promoted_from_pinned: 0,
            kept_offscreen_pinned: 0,
            rebound_count: 0,
            mounted_new_count: 0,
            unmounted_count: 0,
            touched_rows: 0,
            visible_start: 0,
            visible_end_exclusive: 0,
            screen_start: 0,
            screen_end: 0,
        };
    }
}

fn next_pow2_min(n: i64, min_val: i64) -> i64 {
    var p = zui_abi.i64_max(1, min_val);
    while p < n {
        p = p * 2;
    }
    return p;
}

// Local O(W_old + W_new) open-addressed hash table keyed by InstanceKey.
struct KeySlotTable {
    keys: Vec<zui_abi.InstanceKey>,
    slots: Vec<i64>, // -1 means empty bucket
    mask: u64,
}

impl KeySlotTable {
    fn with_expected(expected: i64) -> KeySlotTable {
        let cap = next_pow2_min(expected * 2 + 4, 16);
        var keys: Vec<zui_abi.InstanceKey> = Vec.new();
        var slots: Vec<i64> = Vec.new();
        let _ = keys.reserve(cap);
        let _ = slots.reserve(cap);
        let empty_k = zui_abi.InstanceKey.new(0u32, 0u64, zui_abi.ItemKey.invalid(), 0u32);
        var i: i64 = 0;
        while i < cap {
            keys.push(empty_k);
            slots.push(-1);
            i += 1;
        }
        return KeySlotTable { keys: keys, slots: slots, mask: u64(cap - 1) };
    }

    fn insert(self~, key: zui_abi.InstanceKey, slot_idx: i64) {
        let cap = self.slots.len();
        var idx = i64(instance_key_hash(key) & self.mask);
        let ks = self.keys.as_mut_slice();
        let ss = self.slots.as_mut_slice();
        var probes: i64 = 0;
        while probes < cap {
            if ss[idx] < 0 {
                ks[idx] = key;
                ss[idx] = slot_idx;
                return;
            }
            if ks[idx].eq(key) {
                ss[idx] = slot_idx;
                return;
            }
            idx += 1;
            if idx == cap {
                idx = 0;
            }
            probes += 1;
        }
    }

    fn get(self^, key: zui_abi.InstanceKey) -> i64 {
        let cap = self.slots.len();
        var idx = i64(instance_key_hash(key) & self.mask);
        let ks = self.keys.as_slice();
        let ss = self.slots.as_slice();
        var probes: i64 = 0;
        while probes < cap {
            if ss[idx] < 0 {
                return -1;
            }
            if ks[idx].eq(key) {
                return ss[idx];
            }
            idx += 1;
            if idx == cap {
                idx = 0;
            }
            probes += 1;
        }
        return -1;
    }
}

pub struct VirtualList {
    pub fixed_mode: bool,
    pub fixed_row_h: f64,
    pub heights: VarHeightIndex,
    pub overscan_rows: i64,
    pub max_pinned: i64,
    pub scroll_y: f64,
    pub viewport_h: f64,
    pub has_window: bool,
    pub visible_start: i64,
    pub visible_end_exclusive: i64,
    pub screen_start: i64,
    pub screen_end: i64,
    pub last_source_order_rev: u64,
    pub last_height_rev: u64,
    pub last_total_count: i64,
    pub mounted: Vec<MountedRow>,
    pub free_slots: Vec<i64>,
    pub ring_slots: Vec<i64>, // circular buffer indexed by (row_index % ring_cap) -> slot_idx or -1
    pub ring_cap: i64,
    pub pinned: Vec<PinnedEntry>,
    pub last_stats: SyncStats,
}

impl VirtualList {
    pub fn new_fixed(row_height: f64, overscan_rows: i64, max_pinned: i64) -> VirtualList {
        let rh = zui_abi.f64_max(1.0, row_height);
        let rcap: i64 = 64;
        var ring: Vec<i64> = Vec.new();
        let _ = ring.reserve(rcap);
        var i: i64 = 0;
        while i < rcap {
            ring.push(-1);
            i += 1;
        }
        return VirtualList {
            fixed_mode: true,
            fixed_row_h: rh,
            heights: VarHeightIndex.new(0, rh),
            overscan_rows: zui_abi.i64_max(0, overscan_rows),
            max_pinned: zui_abi.i64_max(1, max_pinned),
            scroll_y: 0.0,
            viewport_h: 0.0,
            has_window: false,
            visible_start: 0,
            visible_end_exclusive: 0,
            screen_start: 0,
            screen_end: 0,
            last_source_order_rev: 0u64,
            last_height_rev: 0u64,
            last_total_count: 0,
            mounted: Vec.new(),
            free_slots: Vec.new(),
            ring_slots: ring,
            ring_cap: rcap,
            pinned: Vec.new(),
            last_stats: SyncStats.zero(),
        };
    }

    pub fn new_variable(count: i64, estimated_h: f64, overscan_rows: i64, max_pinned: i64) -> VirtualList {
        let est = zui_abi.f64_max(1.0, estimated_h);
        let rcap: i64 = 64;
        var ring: Vec<i64> = Vec.new();
        let _ = ring.reserve(rcap);
        var i: i64 = 0;
        while i < rcap {
            ring.push(-1);
            i += 1;
        }
        return VirtualList {
            fixed_mode: false,
            fixed_row_h: est,
            heights: VarHeightIndex.new(count, est),
            overscan_rows: zui_abi.i64_max(0, overscan_rows),
            max_pinned: zui_abi.i64_max(1, max_pinned),
            scroll_y: 0.0,
            viewport_h: 0.0,
            has_window: false,
            visible_start: 0,
            visible_end_exclusive: 0,
            screen_start: 0,
            screen_end: 0,
            last_source_order_rev: 0u64,
            last_height_rev: 0u64,
            last_total_count: count,
            mounted: Vec.new(),
            free_slots: Vec.new(),
            ring_slots: ring,
            ring_cap: rcap,
            pinned: Vec.new(),
            last_stats: SyncStats.zero(),
        };
    }

    pub fn row_offset_for(self^, row: i64, total_count: i64) -> f64 {
        let clamped = zui_abi.i64_clamp(row, 0, total_count);
        if self.fixed_mode {
            return f64(clamped) * self.fixed_row_h;
        }
        return self.heights.row_offset(clamped);
    }

    pub fn row_height_for(self^, row: i64, total_count: i64) -> f64 {
        if row < 0 || row >= total_count {
            return 0.0;
        }
        if self.fixed_mode {
            return self.fixed_row_h;
        }
        return self.heights.row_height(row);
    }

    pub fn total_height_for(self^, total_count: i64) -> f64 {
        if self.fixed_mode {
            return f64(zui_abi.i64_max(0, total_count)) * self.fixed_row_h;
        }
        return self.heights.total_height();
    }

    // O(1) for fixed height, O(log N) for variable height.
    pub fn lookup_offset(self^, target_y: f64, total_count: i64) -> RowLookup {
        if total_count <= 0 {
            return RowLookup.empty();
        }
        if self.fixed_mode {
            if target_y <= 0.0 {
                return RowLookup {
                    valid: true,
                    row_index: 0,
                    row_top: 0.0,
                    row_height: self.fixed_row_h,
                    intra_offset: 0.0,
                };
            }
            let raw = i64(zui_abi.f64_floor(target_y / self.fixed_row_h));
            let row = zui_abi.i64_clamp(raw, 0, total_count - 1);
            let top = f64(row) * self.fixed_row_h;
            let intra = zui_abi.f64_clamp(target_y - top, 0.0, self.fixed_row_h);
            return RowLookup {
                valid: true,
                row_index: row,
                row_top: top,
                row_height: self.fixed_row_h,
                intra_offset: intra,
            };
        }
        return self.heights.offset_to_row(target_y);
    }

    // O(1) for fixed height, O(log N) for variable height.
    pub fn compute_visible_range(self^, scroll_y: f64, viewport_h: f64, total_count: i64) -> VisibleRowRange {
        if total_count <= 0 || viewport_h <= 0.0 {
            return VisibleRowRange.empty();
        }
        if self.fixed_mode {
            let first = zui_abi.i64_clamp(i64(zui_abi.f64_floor(zui_abi.f64_max(0.0, scroll_y) / self.fixed_row_h)), 0, total_count - 1);
            let bottom = zui_abi.f64_max(0.0, scroll_y + viewport_h - 0.0001);
            let last = zui_abi.i64_clamp(i64(zui_abi.f64_floor(bottom / self.fixed_row_h)), 0, total_count - 1);
            let start = zui_abi.i64_max(0, first - self.overscan_rows);
            let end_ex = zui_abi.i64_min(total_count, last + 1 + self.overscan_rows);
            return VisibleRowRange { start: start, end_exclusive: end_ex };
        }
        return self.heights.visible_range(scroll_y, viewport_h, self.overscan_rows);
    }

    // Strictly on-screen viewport range [start, end_exclusive) WITHOUT overscan.
    pub fn compute_screen_range(self^, scroll_y: f64, viewport_h: f64, total_count: i64) -> VisibleRowRange {
        if total_count <= 0 || viewport_h <= 0.0 {
            return VisibleRowRange.empty();
        }
        if self.fixed_mode {
            let first = zui_abi.i64_clamp(i64(zui_abi.f64_floor(zui_abi.f64_max(0.0, scroll_y) / self.fixed_row_h)), 0, total_count - 1);
            let bottom = zui_abi.f64_max(0.0, scroll_y + viewport_h - 0.0001);
            let last = zui_abi.i64_clamp(i64(zui_abi.f64_floor(bottom / self.fixed_row_h)), 0, total_count - 1);
            return VisibleRowRange { start: first, end_exclusive: zui_abi.i64_min(total_count, last + 1) };
        }
        return self.heights.visible_range(scroll_y, viewport_h, 0);
    }

    fn find_pin_index(self^, key: zui_abi.InstanceKey) -> i64 {
        let ps = self.pinned.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            if ps[i].key.eq(key) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn pin_reasons_for(self^, key: zui_abi.InstanceKey) -> u32 {
        let idx = self.find_pin_index(key);
        if idx < 0 {
            return 0u32;
        }
        return self.pinned.as_slice()[idx].reasons;
    }

    pub fn pinned_count(self^) -> i64 {
        return self.pinned.len();
    }

    fn find_active_slot_by_key(self^, key: zui_abi.InstanceKey) -> i64 {
        let ms = self.mounted.as_slice();
        var i: i64 = 0;
        while i < ms.len() {
            if ms[i].active && ms[i].instance_key.eq(key) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Request bounded pinning for a row (e.g. IME composition or pointer capture, v0.6.2 §3.2).
    // When pin quota is full, existing active edits/IME/pointer captures are strictly protected!
    pub fn request_pin(self~, key: zui_abi.InstanceKey, reason_bits: u32) -> PinOutcome {
        if reason_bits == 0u32 {
            return PinOutcome.InvalidReason;
        }
        let existing = self.find_pin_index(key);
        if existing >= 0 {
            let ps = self.pinned.as_mut_slice();
            ps[existing].reasons = ps[existing].reasons | reason_bits;
            let new_bits = ps[existing].reasons;
            let slot_idx = self.find_active_slot_by_key(key);
            if slot_idx >= 0 {
                let ms = self.mounted.as_mut_slice();
                ms[slot_idx].pin_reasons = new_bits;
            }
            return PinOutcome.Pinned;
        }

        if self.pinned.len() < self.max_pinned {
            self.pinned.push(PinnedEntry { key: key, reasons: reason_bits });
            let slot_idx = self.find_active_slot_by_key(key);
            if slot_idx >= 0 {
                let ms = self.mounted.as_mut_slice();
                ms[slot_idx].pin_reasons = reason_bits;
            }
            return PinOutcome.Pinned;
        }

        // Quota full: protect existing active edits / IME / pointer capture.
        // Only evict a non-protected pin (e.g., focus-only) if the incoming request IS a protected edit.
        if pin_is_protected_edit(reason_bits) {
            var victim: i64 = -1;
            let ps_ro = self.pinned.as_slice();
            var i: i64 = 0;
            while i < ps_ro.len() {
                if !pin_is_protected_edit(ps_ro[i].reasons) {
                    victim = i;
                    break;
                }
                i += 1;
            }
            if victim >= 0 {
                let evicted_key = self.pinned.as_slice()[victim].key;
                let ps = self.pinned.as_mut_slice();
                ps[victim] = PinnedEntry { key: key, reasons: reason_bits };

                // Clear pin on evicted mounted slot; if it was offscreen, recycle it now.
                let ev_slot = self.find_active_slot_by_key(evicted_key);
                if ev_slot >= 0 {
                    let was_offscreen = self.mounted.as_slice()[ev_slot].offscreen_pinned;
                    let ms = self.mounted.as_mut_slice();
                    ms[ev_slot].pin_reasons = 0u32;
                    if was_offscreen {
                        ms[ev_slot].active = false;
                        ms[ev_slot].offscreen_pinned = false;
                        self.free_slots.push(ev_slot);
                    }
                }
                let new_slot = self.find_active_slot_by_key(key);
                if new_slot >= 0 {
                    let ms = self.mounted.as_mut_slice();
                    ms[new_slot].pin_reasons = reason_bits;
                }
                return PinOutcome.EvictedLowerPriority;
            }
        }

        return PinOutcome.QuotaProtected;
    }

    pub fn release_pin(self~, key: zui_abi.InstanceKey, reason_bits: u32) -> bool {
        let idx = self.find_pin_index(key);
        if idx < 0 {
            return false;
        }
        let remaining = self.pinned.as_slice()[idx].reasons & (reason_bits |^ 4294967295u32);
        if remaining != 0u32 {
            let ps = self.pinned.as_mut_slice();
            ps[idx].reasons = remaining;
            let slot_idx = self.find_active_slot_by_key(key);
            if slot_idx >= 0 {
                let ms = self.mounted.as_mut_slice();
                ms[slot_idx].pin_reasons = remaining;
            }
            return true;
        }

        // Remove entry from pinned list (swap-remove).
        let last_idx = self.pinned.len() - 1;
        if idx < last_idx {
            let last_val = self.pinned.as_slice()[last_idx];
            let ps = self.pinned.as_mut_slice();
            ps[idx] = last_val;
        }
        let _ = self.pinned.pop();

        let slot_idx = self.find_active_slot_by_key(key);
        if slot_idx >= 0 {
            let was_offscreen = self.mounted.as_slice()[slot_idx].offscreen_pinned;
            let ms = self.mounted.as_mut_slice();
            ms[slot_idx].pin_reasons = 0u32;
            if was_offscreen {
                ms[slot_idx].active = false;
                ms[slot_idx].offscreen_pinned = false;
                self.free_slots.push(slot_idx);
            }
        }
        return true;
    }

    // Set application edit draft revision on a mounted row (to verify state survival across offscreen pinning).
    pub fn set_row_edit_draft_rev(self~, key: zui_abi.InstanceKey, rev: u64) -> bool {
        let slot_idx = self.find_active_slot_by_key(key);
        if slot_idx < 0 {
            return false;
        }
        let ms = self.mounted.as_mut_slice();
        ms[slot_idx].edit_draft_rev = rev;
        return true;
    }

    // Query currently mounted row by InstanceKey (returns index into `self.mounted`, or -1).
    pub fn find_mounted_slot(self^, key: zui_abi.InstanceKey) -> i64 {
        return self.find_active_slot_by_key(key);
    }

    pub fn mounted_active_count(self^) -> i64 {
        let ms = self.mounted.as_slice();
        var count: i64 = 0;
        var i: i64 = 0;
        while i < ms.len() {
            if ms[i].active {
                count += 1;
            }
            i += 1;
        }
        return count;
    }

    pub fn offscreen_pinned_count(self^) -> i64 {
        let ms = self.mounted.as_slice();
        var count: i64 = 0;
        var i: i64 = 0;
        while i < ms.len() {
            if ms[i].active && ms[i].offscreen_pinned {
                count += 1;
            }
            i += 1;
        }
        return count;
    }

    // Ensure `ring_slots` has capacity >= `needed`, re-mapping active window rows [old_start, old_end).
    fn ensure_ring_capacity(self~, needed: i64, old_start: i64, old_end: i64) {
        if needed <= self.ring_cap {
            return;
        }
        let new_cap = next_pow2_min(needed * 2, 64);
        var next_ring: Vec<i64> = Vec.new();
        let _ = next_ring.reserve(new_cap);
        var i: i64 = 0;
        while i < new_cap {
            next_ring.push(-1);
            i += 1;
        }
        let nr = next_ring.as_mut_slice();
        let old_r = self.ring_slots.as_slice();
        var r = old_start;
        while r < old_end {
            let slot_idx = old_r[r % self.ring_cap];
            if slot_idx >= 0 {
                nr[r % new_cap] = slot_idx;
            }
            r += 1;
        }
        self.ring_slots = next_ring;
        self.ring_cap = new_cap;
    }

    fn clear_ring(self~) {
        let rs = self.ring_slots.as_mut_slice();
        var i: i64 = 0;
        while i < rs.len() {
            rs[i] = -1;
            i += 1;
        }
    }

    fn find_offscreen_pinned_slot(self^, key: zui_abi.InstanceKey) -> i64 {
        if self.pinned.len() == 0 {
            return -1;
        }
        let ms = self.mounted.as_slice();
        var i: i64 = 0;
        while i < ms.len() {
            if ms[i].active && ms[i].offscreen_pinned && ms[i].instance_key.eq(key) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Mount or rebind a single row at index `r` with `key`.
    fn mount_or_rebind_row(self~, r: i64, key: zui_abi.InstanceKey, total_count: i64, stats: SyncStats~) -> i64 {
        let y = self.row_offset_for(r, total_count);
        let h = self.row_height_for(r, total_count);
        let pins = self.pin_reasons_for(key);

        // First check if this row was kept alive as an offscreen pinned row.
        let pinned_slot = self.find_offscreen_pinned_slot(key);
        if pinned_slot >= 0 {
            let ms = self.mounted.as_mut_slice();
            ms[pinned_slot].row_index = r;
            ms[pinned_slot].y = y;
            ms[pinned_slot].height = h;
            ms[pinned_slot].pin_reasons = pins;
            ms[pinned_slot].offscreen_pinned = false;
            stats.promoted_from_pinned += 1;
            return pinned_slot;
        }

        // Otherwise reuse a free slot (incrementing binding_gen on ItemKey change) or allocate new.
        self.free_slots.pop() match {
            Option.Some(slot_idx) => {
                let old_item = self.mounted.as_slice()[slot_idx].instance_key.item;
                let old_gen = self.mounted.as_slice()[slot_idx].binding_gen;
                var next_bgen = old_gen;
                if !old_item.eq(key.item) {
                    next_bgen = zui_abi.next_gen(old_gen) match {
                        Option.Some(g) => g,
                        Option.None() => old_gen,
                    };
                    stats.rebound_count += 1;
                }
                let ms = self.mounted.as_mut_slice();
                ms[slot_idx].active = true;
                ms[slot_idx].row_index = r;
                ms[slot_idx].instance_key = key;
                ms[slot_idx].binding_gen = next_bgen;
                ms[slot_idx].y = y;
                ms[slot_idx].height = h;
                ms[slot_idx].pin_reasons = pins;
                ms[slot_idx].offscreen_pinned = false;
                ms[slot_idx].edit_draft_rev = 0u64;
                return slot_idx;
            },
            Option.None() => {
                let slot_idx = self.mounted.len();
                self.mounted.push(MountedRow {
                    slot_id: u32(slot_idx),
                    active: true,
                    row_index: r,
                    instance_key: key,
                    binding_gen: 1u64,
                    y: y,
                    height: h,
                    pin_reasons: pins,
                    offscreen_pinned: false,
                    edit_draft_rev: 0u64,
                });
                stats.mounted_new_count += 1;
                return slot_idx;
            },
        };
    }

    fn retire_leaving_row(self~, r: i64, stats: SyncStats~) {
        let bucket = r % self.ring_cap;
        let slot_idx = self.ring_slots.as_slice()[bucket];
        let rs = self.ring_slots.as_mut_slice();
        rs[bucket] = -1;
        if slot_idx < 0 {
            return;
        }
        let pins = self.mounted.as_slice()[slot_idx].pin_reasons;
        if pins != 0u32 {
            let ms = self.mounted.as_mut_slice();
            ms[slot_idx].offscreen_pinned = true;
            stats.kept_offscreen_pinned += 1;
        } else {
            let ms = self.mounted.as_mut_slice();
            ms[slot_idx].active = false;
            ms[slot_idx].offscreen_pinned = false;
            self.free_slots.push(slot_idx);
            stats.unmounted_count += 1;
        }
    }

    // Unified viewport alignment:
    // - When `source_order_rev` and item count are unchanged: O(Δ) sliding-window overlap reuse!
    // - When `source_order_rev` or count changed: O(W_old + W_new) InstanceKey hash-join!
    pub fn sync_viewport(
        self~,
        scroll_y: f64,
        viewport_h: f64,
        source_order_rev: u64,
        keys: [zui_abi.InstanceKey]^,
    ) -> SyncStats {
        let total = keys.len();
        if !self.fixed_mode && self.heights.len() != total {
            self.heights.resize(total);
        }

        let max_scroll = zui_abi.f64_max(0.0, self.total_height_for(total) - zui_abi.f64_max(0.0, viewport_h));
        let eff_scroll = zui_abi.f64_clamp(scroll_y, 0.0, max_scroll);
        self.scroll_y = eff_scroll;
        self.viewport_h = zui_abi.f64_max(0.0, viewport_h);

        let range = self.compute_visible_range(eff_scroll, self.viewport_h, total);
        let screen = self.compute_screen_range(eff_scroll, self.viewport_h, total);
        let new_start = range.start;
        let new_end = range.end_exclusive;
        var stats = SyncStats.zero();
        stats.visible_start = new_start;
        stats.visible_end_exclusive = new_end;
        stats.screen_start = screen.start;
        stats.screen_end = screen.end_exclusive;

        let cur_hrev = if self.fixed_mode { 1u64 } else { self.heights.height_rev };

        // Fast path: O(Δ) sliding-window overlap reuse when source order and count are unchanged!
        if self.has_window && source_order_rev == self.last_source_order_rev && total == self.last_total_count {
            stats.used_overlap_fast_path = true;
            let old_start = self.visible_start;
            let old_end = self.visible_end_exclusive;
            self.ensure_ring_capacity(new_end - new_start + 1, old_start, old_end);

            let ov_start = zui_abi.i64_max(old_start, new_start);
            let ov_end = zui_abi.i64_min(old_end, new_end);

            if ov_start < ov_end {
                // Retire only leaving rows [old_start, ov_start) and [ov_end, old_end).
                var r = old_start;
                while r < ov_start {
                    self.retire_leaving_row(r, stats~);
                    stats.touched_rows += 1;
                    r += 1;
                }
                r = ov_end;
                while r < old_end {
                    self.retire_leaving_row(r, stats~);
                    stats.touched_rows += 1;
                    r += 1;
                }

                // Overlap [ov_start, ov_end) stays mounted in place with ZERO rebind!
                stats.reused_by_overlap = ov_end - ov_start;
                if !self.fixed_mode && cur_hrev != self.last_height_rev {
                    // Refresh coordinates for overlap rows only if variable heights changed.
                    var k = ov_start;
                    while k < ov_end {
                        let slot_idx = self.ring_slots.as_slice()[k % self.ring_cap];
                        if slot_idx >= 0 {
                            let ny = self.heights.row_offset(k);
                            let nh = self.heights.row_height(k);
                            let ms = self.mounted.as_mut_slice();
                            ms[slot_idx].y = ny;
                            ms[slot_idx].height = nh;
                        }
                        k += 1;
                    }
                }

                // Mount only entering rows [new_start, ov_start) and [ov_end, new_end).
                r = new_start;
                while r < ov_start {
                    let slot_idx = self.mount_or_rebind_row(r, keys[r], total, stats~);
                    let rs = self.ring_slots.as_mut_slice();
                    rs[r % self.ring_cap] = slot_idx;
                    stats.touched_rows += 1;
                    r += 1;
                }
                r = ov_end;
                while r < new_end {
                    let slot_idx = self.mount_or_rebind_row(r, keys[r], total, stats~);
                    let rs = self.ring_slots.as_mut_slice();
                    rs[r % self.ring_cap] = slot_idx;
                    stats.touched_rows += 1;
                    r += 1;
                }
            } else {
                // Disjoint jump scroll within unchanged order: retire old window, mount new window.
                var r = old_start;
                while r < old_end {
                    self.retire_leaving_row(r, stats~);
                    stats.touched_rows += 1;
                    r += 1;
                }
                r = new_start;
                while r < new_end {
                    let slot_idx = self.mount_or_rebind_row(r, keys[r], total, stats~);
                    let rs = self.ring_slots.as_mut_slice();
                    rs[r % self.ring_cap] = slot_idx;
                    stats.touched_rows += 1;
                    r += 1;
                }
            }

            self.visible_start = new_start;
            self.visible_end_exclusive = new_end;
            self.screen_start = screen.start;
            self.screen_end = screen.end_exclusive;
            self.last_height_rev = cur_hrev;
            self.last_stats = stats;
            return stats;
        }

        // General path: O(W_old + W_new) arbitrary reorder / insert / delete matching by InstanceKey!
        stats.used_key_reorder_path = true;
        let mlen = self.mounted.len();
        var old_table = KeySlotTable.with_expected(mlen + 4);
        var matched: Vec<u8> = Vec.new();
        let _ = matched.reserve(mlen);
        var s: i64 = 0;
        while s < mlen {
            matched.push(0u8);
            let row_ro = self.mounted.as_slice()[s];
            if row_ro.active {
                old_table.insert(row_ro.instance_key, s);
            }
            s += 1;
        }

        self.ensure_ring_capacity(new_end - new_start + 1, 0, 0);
        self.clear_ring();

        // Pass 1 (O(W_new)): match new visible rows against previously mounted instances.
        var unmatched_rows: Vec<i64> = Vec.new();
        var r = new_start;
        while r < new_end {
            let key = keys[r];
            let found_slot = old_table.get(key);
            if found_slot >= 0 {
                let m_flags = matched.as_mut_slice();
                m_flags[found_slot] = 1u8;
                let was_offscreen = self.mounted.as_slice()[found_slot].offscreen_pinned;
                let ny = self.row_offset_for(r, total);
                let nh = self.row_height_for(r, total);
                let pins = self.pin_reasons_for(key);
                let ms = self.mounted.as_mut_slice();
                ms[found_slot].active = true;
                ms[found_slot].row_index = r;
                ms[found_slot].y = ny;
                ms[found_slot].height = nh;
                ms[found_slot].pin_reasons = pins;
                ms[found_slot].offscreen_pinned = false;
                let rs = self.ring_slots.as_mut_slice();
                rs[r % self.ring_cap] = found_slot;
                if was_offscreen {
                    stats.promoted_from_pinned += 1;
                } else {
                    stats.reused_by_key += 1;
                }
            } else {
                unmatched_rows.push(r);
            }
            stats.touched_rows += 1;
            r += 1;
        }

        // Pass 2 (O(W_old)): retire unmatched old slots, preserving pinned rows offscreen.
        s = 0;
        while s < mlen {
            let is_active = self.mounted.as_slice()[s].active;
            if is_active && matched.as_slice()[s] == 0u8 {
                let pins = self.mounted.as_slice()[s].pin_reasons;
                if pins != 0u32 {
                    let ms = self.mounted.as_mut_slice();
                    ms[s].offscreen_pinned = true;
                    stats.kept_offscreen_pinned += 1;
                } else {
                    let ms = self.mounted.as_mut_slice();
                    ms[s].active = false;
                    ms[s].offscreen_pinned = false;
                    self.free_slots.push(s);
                    stats.unmounted_count += 1;
                }
            }
            s += 1;
        }

        // Pass 3 (O(W_new)): mount or rebind remaining unmatched visible rows.
        var u: i64 = 0;
        let ur = unmatched_rows.as_slice();
        while u < ur.len() {
            let row_idx = ur[u];
            let slot_idx = self.mount_or_rebind_row(row_idx, keys[row_idx], total, stats~);
            let rs = self.ring_slots.as_mut_slice();
            rs[row_idx % self.ring_cap] = slot_idx;
            u += 1;
        }

        self.has_window = true;
        self.visible_start = new_start;
        self.visible_end_exclusive = new_end;
        self.screen_start = screen.start;
        self.screen_end = screen.end_exclusive;
        self.last_source_order_rev = source_order_rev;
        self.last_height_rev = cur_hrev;
        self.last_total_count = total;
        self.last_stats = stats;
        return stats;
    }

    // Capture viewport anchor by first visible InstanceKey + intra-row offset, plus next/prev fallback neighbors (§3.2–3.3).
    pub fn capture_anchor(self^, keys: [zui_abi.InstanceKey]^) -> ViewportAnchor {
        let total = keys.len();
        if total <= 0 {
            return ViewportAnchor.empty();
        }
        let hit = self.lookup_offset(self.scroll_y, total);
        if !hit.valid || hit.row_index < 0 || hit.row_index >= total {
            return ViewportAnchor.empty();
        }
        let idx = hit.row_index;
        let next_k = if idx + 1 < total {
            Option.<zui_abi.InstanceKey>.Some(keys[idx + 1])
        } else {
            Option.<zui_abi.InstanceKey>.None()
        };
        let prev_k = if idx > 0 {
            Option.<zui_abi.InstanceKey>.Some(keys[idx - 1])
        } else {
            Option.<zui_abi.InstanceKey>.None()
        };
        return ViewportAnchor {
            valid: true,
            instance_key: keys[idx],
            old_row_index: idx,
            intra_row_offset: hit.intra_offset,
            fallback_next_key: next_k,
            fallback_prev_key: prev_k,
        };
    }

    // Resolve anchor after insert, delete, reorder, or height change:
    //   1) Exact InstanceKey match (+ intra-row offset)
    //   2) Original next neighbor (if anchor deleted)
    //   3) Original previous neighbor
    //   4) Explicit reachable nearest index
    pub fn resolve_anchor(
        self~,
        anchor: ViewportAnchor,
        new_keys: [zui_abi.InstanceKey]^,
        viewport_h: f64,
    ) -> AnchorResolution {
        let total = new_keys.len();
        if !self.fixed_mode && self.heights.len() != total {
            self.heights.resize(total);
        }
        if total <= 0 || !anchor.valid {
            self.scroll_y = 0.0;
            return AnchorResolution { outcome: AnchorOutcome.Empty, resolved_row: -1, new_scroll_y: 0.0 };
        }

        let max_scroll = zui_abi.f64_max(0.0, self.total_height_for(total) - zui_abi.f64_max(0.0, viewport_h));

        // 1. Exact anchor match
        var i: i64 = 0;
        while i < total {
            if new_keys[i].eq(anchor.instance_key) {
                let raw_y = self.row_offset_for(i, total) + anchor.intra_row_offset;
                let ny = zui_abi.f64_clamp(raw_y, 0.0, max_scroll);
                self.scroll_y = ny;
                return AnchorResolution { outcome: AnchorOutcome.Preserved, resolved_row: i, new_scroll_y: ny };
            }
            i += 1;
        }

        // 2. Fallback to original next neighbor
        anchor.fallback_next_key match {
            Option.Some(nk) => {
                var j: i64 = 0;
                while j < total {
                    if new_keys[j].eq(nk) {
                        let raw_y = self.row_offset_for(j, total);
                        let ny = zui_abi.f64_clamp(raw_y, 0.0, max_scroll);
                        self.scroll_y = ny;
                        return AnchorResolution { outcome: AnchorOutcome.FallbackNext, resolved_row: j, new_scroll_y: ny };
                    }
                    j += 1;
                }
            },
            Option.None() => {},
        };

        // 3. Fallback to original previous neighbor
        anchor.fallback_prev_key match {
            Option.Some(pk) => {
                var j: i64 = 0;
                while j < total {
                    if new_keys[j].eq(pk) {
                        let raw_y = self.row_offset_for(j, total);
                        let ny = zui_abi.f64_clamp(raw_y, 0.0, max_scroll);
                        self.scroll_y = ny;
                        return AnchorResolution { outcome: AnchorOutcome.FallbackPrev, resolved_row: j, new_scroll_y: ny };
                    }
                    j += 1;
                }
            },
            Option.None() => {},
        };

        // 4. Explicit reachable nearest index
        let fallback_idx = zui_abi.i64_clamp(anchor.old_row_index, 0, total - 1);
        let raw_y = self.row_offset_for(fallback_idx, total);
        let ny = zui_abi.f64_clamp(raw_y, 0.0, max_scroll);
        self.scroll_y = ny;
        return AnchorResolution { outcome: AnchorOutcome.FallbackNearest, resolved_row: fallback_idx, new_scroll_y: ny };
    }
}

// ============================================================================
// 4. QUERY: Generation-Guarded Async Query Coordinator (v0.6.2 §2.5, §3.1)
// ============================================================================

pub fn string_from_bytes_lossless(bytes: [u8]^) -> string.String {
    return string.from_utf8(bytes, 1048576) match {
        .ok(s) => s,
        .err(_) => string.empty(),
    };
}

pub fn clone_string_safe(src: string.String^) -> string.String {
    return string.clone(src, 1048576) match {
        .ok(s) => s,
        .err(_) => string.empty(),
    };
}

pub fn category_mask_all() -> u32 { return 63u32; }

pub struct QueryFilter {
    pub query_text: string.String,
    pub only_diff: bool,
    pub only_failed: bool,
    pub category_mask: u32,
}

impl QueryFilter {
    pub fn empty() -> QueryFilter {
        return QueryFilter {
            query_text: string.empty(),
            only_diff: false,
            only_failed: false,
            category_mask: category_mask_all(),
        };
    }

    pub fn from_bytes(text: [u8]^, only_diff: bool, only_failed: bool, category_mask: u32) -> QueryFilter {
        return QueryFilter {
            query_text: string_from_bytes_lossless(text),
            only_diff: only_diff,
            only_failed: only_failed,
            category_mask: category_mask,
        };
    }

    pub fn clone(self^) -> QueryFilter {
        return QueryFilter {
            query_text: clone_string_safe(self.query_text^),
            only_diff: self.only_diff,
            only_failed: self.only_failed,
            category_mask: self.category_mask,
        };
    }

    pub fn eq(self^, other: QueryFilter^) -> bool {
        return self.only_diff == other.only_diff
            && self.only_failed == other.only_failed
            && self.category_mask == other.category_mask
            && string.compare(self.query_text^, other.query_text^) == 0;
    }
}

pub struct QueryReceipt {
    pub root: zui_abi.RootId,
    pub coordinator_id: u64,
    pub query_gen: u64,
    pub req_seq: u64,
}

impl QueryReceipt {
    pub fn invalid() -> QueryReceipt {
        return QueryReceipt {
            root: zui_abi.RootId.invalid(),
            coordinator_id: 0u64,
            query_gen: 0u64,
            req_seq: 0u64,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.root.is_valid() && self.coordinator_id != 0u64 && self.query_gen != 0u64 && self.req_seq != 0u64;
    }

    pub fn eq(self^, other: QueryReceipt) -> bool {
        return self.root.eq(other.root)
            && self.coordinator_id == other.coordinator_id
            && self.query_gen == other.query_gen
            && self.req_seq == other.req_seq;
    }
}

pub enum QueryStatus {
    Idle,
    Pending,
    Ready,
    StaleWhileRefreshing,
    Cancelled,
}

impl QueryStatus {
    pub fn eq(self^, other: QueryStatus) -> bool {
        let a: i32 = self.* match {
            QueryStatus.Idle => 0,
            QueryStatus.Pending => 1,
            QueryStatus.Ready => 2,
            QueryStatus.StaleWhileRefreshing => 3,
            QueryStatus.Cancelled => 4,
        };
        let b: i32 = other match {
            QueryStatus.Idle => 0,
            QueryStatus.Pending => 1,
            QueryStatus.Ready => 2,
            QueryStatus.StaleWhileRefreshing => 3,
            QueryStatus.Cancelled => 4,
        };
        return a == b;
    }
}

pub enum CompleteOutcome {
    Accepted,
    DiscardedStale,
    DiscardedCancelled,
    DiscardedMismatchedCoordinator,
}

impl CompleteOutcome {
    pub fn eq(self^, other: CompleteOutcome) -> bool {
        let a: i32 = self.* match {
            CompleteOutcome.Accepted => 0,
            CompleteOutcome.DiscardedStale => 1,
            CompleteOutcome.DiscardedCancelled => 2,
            CompleteOutcome.DiscardedMismatchedCoordinator => 3,
        };
        let b: i32 = other match {
            CompleteOutcome.Accepted => 0,
            CompleteOutcome.DiscardedStale => 1,
            CompleteOutcome.DiscardedCancelled => 2,
            CompleteOutcome.DiscardedMismatchedCoordinator => 3,
        };
        return a == b;
    }
}

pub struct QueryResult {
    pub matched_indices: Vec<i64>,
    pub result_rev: u64,
    pub query_gen: u64,
    pub req_seq: u64,
    pub source_gen: u64,
    pub source_b_gen: u64,
}

impl QueryResult {
    pub fn empty() -> QueryResult {
        return QueryResult {
            matched_indices: Vec.new(),
            result_rev: 0u64,
            query_gen: 0u64,
            req_seq: 0u64,
            source_gen: 0u64,
            source_b_gen: 0u64,
        };
    }

    pub fn len(self^) -> i64 {
        return self.matched_indices.len();
    }
}

// Generation-guarded async query coordinator:
// - Synchronously snapshots filter parameters & issues monotonically increasing (query_gen, req_seq).
// - Latest-wins gating: stale completions with older req_seq, query_gen, source_a_gen, or source_b_gen
//   are explicitly counted & discarded.
// - Explicit cancellation immediately revokes the active receipt.
// - Retains stale-while-refreshing committed results until the newer request completes.
pub struct AsyncQueryCoordinator {
    pub root: zui_abi.RootId,
    pub coordinator_id: u64,
    pub current_query_gen: u64,
    pub latest_req_seq: u64,
    pub active_req_seq: u64,
    pub source_a_gen: u64,
    pub source_b_gen: u64,
    pub active_source_a_gen: u64,
    pub active_source_b_gen: u64,
    pub active_has_pair_gens: bool,
    pub status: QueryStatus,
    pub pending_filter: QueryFilter,
    pub committed_filter: QueryFilter,
    pub has_committed_result: bool,
    pub committed_result: QueryResult,
    pub stale_discard_count: u64,
    pub cancelled_discard_count: u64,
    pub completed_count: u64,
    pub cancel_count: u64,
}

impl AsyncQueryCoordinator {
    pub fn new(root: zui_abi.RootId, coordinator_id: u64) -> AsyncQueryCoordinator {
        return AsyncQueryCoordinator {
            root: root,
            coordinator_id: coordinator_id,
            current_query_gen: 0u64,
            latest_req_seq: 0u64,
            active_req_seq: 0u64,
            source_a_gen: 0u64,
            source_b_gen: 0u64,
            active_source_a_gen: 0u64,
            active_source_b_gen: 0u64,
            active_has_pair_gens: false,
            status: QueryStatus.Idle,
            pending_filter: QueryFilter.empty(),
            committed_filter: QueryFilter.empty(),
            has_committed_result: false,
            committed_result: QueryResult.empty(),
            stale_discard_count: 0u64,
            cancelled_discard_count: 0u64,
            completed_count: 0u64,
            cancel_count: 0u64,
        };
    }

    pub fn sync_source_gens(self~, source_a_gen: u64, source_b_gen: u64) {
        self.source_a_gen = source_a_gen;
        self.source_b_gen = source_b_gen;
    }

    pub fn submit(self~, filter: QueryFilter) -> QueryReceipt {
        self.pending_filter = filter;
        self.current_query_gen += 1u64;
        self.latest_req_seq += 1u64;
        self.active_req_seq = self.latest_req_seq;
        self.active_has_pair_gens = false;
        self.status = if self.has_committed_result {
            QueryStatus.StaleWhileRefreshing
        } else {
            QueryStatus.Pending
        };
        return QueryReceipt {
            root: self.root,
            coordinator_id: self.coordinator_id,
            query_gen: self.current_query_gen,
            req_seq: self.latest_req_seq,
        };
    }

    pub fn submit_pair(self~, filter: QueryFilter, source_a_gen: u64, source_b_gen: u64) -> QueryReceipt {
        self.pending_filter = filter;
        self.current_query_gen += 1u64;
        self.latest_req_seq += 1u64;
        self.active_req_seq = self.latest_req_seq;
        self.source_a_gen = source_a_gen;
        self.source_b_gen = source_b_gen;
        self.active_source_a_gen = source_a_gen;
        self.active_source_b_gen = source_b_gen;
        self.active_has_pair_gens = true;
        self.status = if self.has_committed_result {
            QueryStatus.StaleWhileRefreshing
        } else {
            QueryStatus.Pending
        };
        return QueryReceipt {
            root: self.root,
            coordinator_id: self.coordinator_id,
            query_gen: self.current_query_gen,
            req_seq: self.latest_req_seq,
        };
    }

    pub fn cancel(self~) {
        self.active_req_seq = 0u64;
        self.active_has_pair_gens = false;
        self.cancel_count += 1u64;
        self.status = QueryStatus.Cancelled;
    }

    pub fn is_receipt_live(self^, receipt: QueryReceipt) -> bool {
        let gens_ok = !self.active_has_pair_gens
            || (self.active_source_a_gen == self.source_a_gen && self.active_source_b_gen == self.source_b_gen);
        return receipt.root.eq(self.root)
            && receipt.coordinator_id == self.coordinator_id
            && self.active_req_seq != 0u64
            && receipt.req_seq == self.active_req_seq
            && receipt.query_gen == self.current_query_gen
            && gens_ok;
    }

    pub fn is_pair_receipt_live(self^, receipt: QueryReceipt, source_a_gen: u64, source_b_gen: u64) -> bool {
        if !self.is_receipt_live(receipt) {
            return false;
        }
        if self.active_has_pair_gens {
            return source_a_gen == self.active_source_a_gen && source_b_gen == self.active_source_b_gen;
        }
        return (self.source_a_gen == 0u64 || source_a_gen == self.source_a_gen)
            && (self.source_b_gen == 0u64 || source_b_gen == self.source_b_gen);
    }

    pub fn complete(self~, receipt: QueryReceipt, matched: Vec<i64>, source_gen: u64) -> CompleteOutcome {
        if !receipt.root.eq(self.root) || receipt.coordinator_id != self.coordinator_id {
            self.stale_discard_count += 1u64;
            return CompleteOutcome.DiscardedMismatchedCoordinator;
        }
        if self.active_req_seq == 0u64 {
            self.cancelled_discard_count += 1u64;
            return CompleteOutcome.DiscardedCancelled;
        }
        if receipt.req_seq != self.active_req_seq || receipt.query_gen != self.current_query_gen {
            self.stale_discard_count += 1u64;
            return CompleteOutcome.DiscardedStale;
        }
        if self.active_has_pair_gens && (source_gen != self.active_source_a_gen || source_gen != self.source_a_gen) {
            self.stale_discard_count += 1u64;
            return CompleteOutcome.DiscardedStale;
        }

        let next_rev = self.committed_result.result_rev + 1u64;
        self.committed_result = QueryResult {
            matched_indices: matched,
            result_rev: next_rev,
            query_gen: receipt.query_gen,
            req_seq: receipt.req_seq,
            source_gen: source_gen,
            source_b_gen: 0u64,
        };
        self.committed_filter = self.pending_filter.clone();
        self.has_committed_result = true;
        self.active_req_seq = 0u64;
        self.active_has_pair_gens = false;
        self.status = QueryStatus.Ready;
        self.completed_count += 1u64;
        return CompleteOutcome.Accepted;
    }

    pub fn complete_pair(
        self~,
        receipt: QueryReceipt,
        matched_indices: Vec<i64>,
        source_a_gen: u64,
        source_b_gen: u64,
    ) -> CompleteOutcome {
        if !receipt.root.eq(self.root) || receipt.coordinator_id != self.coordinator_id {
            self.stale_discard_count += 1u64;
            return CompleteOutcome.DiscardedMismatchedCoordinator;
        }
        if self.active_req_seq == 0u64 {
            self.cancelled_discard_count += 1u64;
            return CompleteOutcome.DiscardedCancelled;
        }
        if receipt.req_seq != self.active_req_seq || receipt.query_gen != self.current_query_gen {
            self.stale_discard_count += 1u64;
            return CompleteOutcome.DiscardedStale;
        }
        if self.active_has_pair_gens {
            if source_a_gen != self.active_source_a_gen
                || source_b_gen != self.active_source_b_gen
                || source_a_gen != self.source_a_gen
                || source_b_gen != self.source_b_gen
            {
                self.stale_discard_count += 1u64;
                return CompleteOutcome.DiscardedStale;
            }
        } else {
            if (self.source_a_gen != 0u64 && source_a_gen != self.source_a_gen)
                || (self.source_b_gen != 0u64 && source_b_gen != self.source_b_gen)
            {
                self.stale_discard_count += 1u64;
                return CompleteOutcome.DiscardedStale;
            }
        }

        self.source_a_gen = source_a_gen;
        self.source_b_gen = source_b_gen;
        let next_rev = self.committed_result.result_rev + 1u64;
        self.committed_result = QueryResult {
            matched_indices: matched_indices,
            result_rev: next_rev,
            query_gen: receipt.query_gen,
            req_seq: receipt.req_seq,
            source_gen: source_a_gen,
            source_b_gen: source_b_gen,
        };
        self.committed_filter = self.pending_filter.clone();
        self.has_committed_result = true;
        self.active_req_seq = 0u64;
        self.active_has_pair_gens = false;
        self.status = QueryStatus.Ready;
        self.completed_count += 1u64;
        return CompleteOutcome.Accepted;
    }
}

// ============================================================================
// 5. REPLAY: Formal Chinese Replay Document & Offline Two-Recording First-Diff Engine
// (v0.6.2 §0, §1.2, Goal §3)
// ============================================================================

pub fn replay_format_v1() -> u32 { return 1u32; }

pub enum EventSeverity {
    Info,
    Warn,
    Error,
    Diff,
}

impl EventSeverity {
    pub fn code(self^) -> u32 {
        return self.* match {
            EventSeverity.Info => 0u32,
            EventSeverity.Warn => 1u32,
            EventSeverity.Error => 2u32,
            EventSeverity.Diff => 3u32,
        };
    }

    pub fn eq(self^, other: EventSeverity) -> bool {
        return self.code() == other.code();
    }

    pub fn is_failed(self^) -> bool {
        return self.* match {
            EventSeverity.Error => true,
            _ => false,
        };
    }

    pub fn from_code_checked(code: u32) -> Option<EventSeverity> {
        if code == 0u32 { return Option.<EventSeverity>.Some(EventSeverity.Info); }
        if code == 1u32 { return Option.<EventSeverity>.Some(EventSeverity.Warn); }
        if code == 2u32 { return Option.<EventSeverity>.Some(EventSeverity.Error); }
        if code == 3u32 { return Option.<EventSeverity>.Some(EventSeverity.Diff); }
        return Option.<EventSeverity>.None();
    }

    pub fn from_code(code: u32) -> EventSeverity {
        return EventSeverity.from_code_checked(code) match {
            Option.Some(v) => v,
            Option.None() => EventSeverity.Info,
        };
    }
}

pub enum EventCategory {
    Input,
    Layout,
    Render,
    Network,
    Audio,
    State,
}

pub fn cat_input() -> u32 { return 1u32; }
pub fn cat_layout() -> u32 { return 2u32; }
pub fn cat_render() -> u32 { return 4u32; }
pub fn cat_network() -> u32 { return 8u32; }
pub fn cat_audio() -> u32 { return 16u32; }
pub fn cat_state() -> u32 { return 32u32; }

impl EventCategory {
    pub fn code(self^) -> u32 {
        return self.* match {
            EventCategory.Input => 0u32,
            EventCategory.Layout => 1u32,
            EventCategory.Render => 2u32,
            EventCategory.Network => 3u32,
            EventCategory.Audio => 4u32,
            EventCategory.State => 5u32,
        };
    }

    pub fn mask_bit(self^) -> u32 {
        return self.* match {
            EventCategory.Input => 1u32,
            EventCategory.Layout => 2u32,
            EventCategory.Render => 4u32,
            EventCategory.Network => 8u32,
            EventCategory.Audio => 16u32,
            EventCategory.State => 32u32,
        };
    }

    pub fn eq(self^, other: EventCategory) -> bool {
        return self.code() == other.code();
    }

    pub fn from_code_checked(code: u32) -> Option<EventCategory> {
        if code == 0u32 { return Option.<EventCategory>.Some(EventCategory.Input); }
        if code == 1u32 { return Option.<EventCategory>.Some(EventCategory.Layout); }
        if code == 2u32 { return Option.<EventCategory>.Some(EventCategory.Render); }
        if code == 3u32 { return Option.<EventCategory>.Some(EventCategory.Network); }
        if code == 4u32 { return Option.<EventCategory>.Some(EventCategory.Audio); }
        if code == 5u32 { return Option.<EventCategory>.Some(EventCategory.State); }
        return Option.<EventCategory>.None();
    }

    pub fn from_code(code: u32) -> EventCategory {
        return EventCategory.from_code_checked(code) match {
            Option.Some(v) => v,
            Option.None() => EventCategory.Input,
        };
    }
}

pub struct ReplayEvent {
    pub item_key: zui_abi.ItemKey,
    pub occurrence: u32,
    pub step_index: i64,
    pub timestamp_us: i64,
    pub category: EventCategory,
    pub severity: EventSeverity,
    pub title: string.String,
    pub detail: string.String,
    pub hit_target: string.String,
    pub state_hash: u64,
    pub has_diff: bool,
    pub row_rev: u64,
}

impl ReplayEvent {
    pub fn clone(self^) -> ReplayEvent {
        return ReplayEvent {
            item_key: self.item_key,
            occurrence: self.occurrence,
            step_index: self.step_index,
            timestamp_us: self.timestamp_us,
            category: self.category,
            severity: self.severity,
            title: clone_string_safe(self.title^),
            detail: clone_string_safe(self.detail^),
            hit_target: clone_string_safe(self.hit_target^),
            state_hash: self.state_hash,
            has_diff: self.has_diff,
            row_rev: self.row_rev,
        };
    }
}

fn fnv1a_bytes(seed: u64, bytes: [u8]^) -> u64 {
    var h = seed;
    var i: i64 = 0;
    while i < bytes.len() {
        h = (h |^ u64(bytes[i])) *% 1099511628211u64;
        i += 1;
    }
    return h;
}

fn push_bytes(buf: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        buf.push(src[i]);
        i += 1;
    }
}

fn push_i64_decimal(buf: Vec<u8>~, val: i64) {
    if val == 0 {
        buf.push(48u8);
        return;
    }
    var n = val;
    if n < 0 {
        buf.push(45u8);
        n = -n;
    }
    var digits: Vec<u8> = Vec.new();
    while n > 0 {
        let d = u8(n % 10);
        digits.push(48u8 + d);
        n = n / 10;
    }
    var k = digits.len();
    let ds = digits.as_slice();
    while k > 0 {
        k -= 1;
        buf.push(ds[k]);
    }
}

fn fold_ascii_lower(b: u8) -> u8 {
    if b >= 65u8 && b <= 90u8 {
        return b + 32u8;
    }
    return b;
}

// UTF-8 substring search (ASCII case-insensitive; UTF-8 multi-byte sequences >= 0x80 match exact bytes).
// Because UTF-8 is self-synchronizing and multi-byte codepoints never overlap ASCII bytes,
// this works cleanly on mixed Chinese UTF-8 and English/digit search queries.
pub fn utf8_contains_fold(haystack: [u8]^, needle: [u8]^) -> bool {
    let nlen = needle.len();
    if nlen == 0 {
        return true;
    }
    let hlen = haystack.len();
    if nlen > hlen {
        return false;
    }
    let limit = hlen - nlen;
    let first = fold_ascii_lower(needle[0]);
    var i: i64 = 0;
    while i <= limit {
        if fold_ascii_lower(haystack[i]) == first {
            var j: i64 = 1;
            while j < nlen && fold_ascii_lower(haystack[i + j]) == fold_ascii_lower(needle[j]) {
                j += 1;
            }
            if j == nlen {
                return true;
            }
        }
        i += 1;
    }
    return false;
}

// Local O(N) open-addressed table counting occurrences per exact ItemKey in original recording order.
struct ItemKeyCountTable {
    keys: Vec<zui_abi.ItemKey>,
    counts: Vec<u32>, // 0 means empty bucket; >= 1 stores total occurrences seen so far
    mask: u64,
}

impl ItemKeyCountTable {
    fn with_expected(expected: i64) -> ItemKeyCountTable {
        let cap = next_pow2_min(expected * 2 + 4, 16);
        var keys: Vec<zui_abi.ItemKey> = Vec.new();
        var counts: Vec<u32> = Vec.new();
        let _ = keys.reserve(cap);
        let _ = counts.reserve(cap);
        let empty_k = zui_abi.ItemKey.invalid();
        var i: i64 = 0;
        while i < cap {
            keys.push(empty_k);
            counts.push(0u32);
            i += 1;
        }
        return ItemKeyCountTable { keys: keys, counts: counts, mask: u64(cap - 1) };
    }

    fn next_occurrence(self~, key: zui_abi.ItemKey) -> u32 {
        let cap = self.counts.len();
        var idx = i64(key.hash_u64() & self.mask);
        let ks = self.keys.as_mut_slice();
        let cs = self.counts.as_mut_slice();
        var probes: i64 = 0;
        while probes < cap {
            let c = cs[idx];
            if c == 0u32 {
                ks[idx] = key;
                cs[idx] = 1u32;
                return 0u32;
            }
            if ks[idx].eq(key) {
                cs[idx] = c + 1u32;
                return c;
            }
            idx += 1;
            if idx == cap {
                idx = 0;
            }
            probes += 1;
        }
        return 0u32;
    }
}

pub struct ReplayDocument {
    pub events: Vec<ReplayEvent>,
    pub source_id: u64,
    pub source_gen: u64,
    pub doc_rev: u64,
    pub format_version: u32,
    pub recording_name: string.String,
}

impl ReplayDocument {
    pub fn empty_missing() -> ReplayDocument {
        return ReplayDocument {
            events: Vec.new(),
            source_id: 0u64,
            source_gen: 0u64,
            doc_rev: 0u64,
            format_version: 0u32,
            recording_name: string.empty(),
        };
    }

    pub fn new(source_id: u64, source_gen: u64, format_version: u32, name_bytes: [u8]^) -> ReplayDocument {
        return ReplayDocument {
            events: Vec.new(),
            source_id: source_id,
            source_gen: source_gen,
            doc_rev: 1u64,
            format_version: format_version,
            recording_name: string_from_bytes_lossless(name_bytes),
        };
    }

    pub fn is_present(self^) -> bool {
        return self.source_id != 0u64 && self.format_version != 0u32;
    }

    pub fn len(self^) -> i64 {
        return self.events.len();
    }

    pub fn push_event(self~, ev: ReplayEvent) {
        let n = self.events.len();
        var occ: u32 = 0u32;
        var i: i64 = 0;
        while i < n {
            if self.events.at(i).item_key.eq(ev.item_key) {
                occ += 1u32;
            }
            i += 1;
        }
        self.events.push(ev);
        self.events.at_mut(n).occurrence = occ;
        self.doc_rev += 1u64;
    }

    // Assign stable 0-based `occurrence` values ONCE from original recording order so duplicate
    // business keys (`ItemKey`) receive distinct, filter-invariant instance identities (v0.6.2 §3.2).
    pub fn assign_stable_occurrences(self~) {
        let n = self.events.len();
        if n <= 0 {
            return;
        }
        if n == 1 {
            self.events.at_mut(0).occurrence = 0u32;
            return;
        }

        // Fast path: strictly increasing item_id guarantees all keys are unique -> occurrence = 0u32.
        var strictly_inc = true;
        var prev_id = self.events.at(0).item_key.item_id;
        var i: i64 = 1;
        while i < n {
            let cur_id = self.events.at(i).item_key.item_id;
            if cur_id <= prev_id {
                strictly_inc = false;
                break;
            }
            prev_id = cur_id;
            i += 1;
        }
        if strictly_inc {
            i = 0;
            while i < n {
                self.events.at_mut(i).occurrence = 0u32;
                i += 1;
            }
            return;
        }

        // General O(N) path: count occurrences per exact ItemKey in original recording order.
        var counts = ItemKeyCountTable.with_expected(n);
        i = 0;
        while i < n {
            let key = self.events.at(i).item_key;
            let occ = counts.next_occurrence(key);
            self.events.at_mut(i).occurrence = occ;
            i += 1;
        }
    }

    pub fn clone(self^) -> ReplayDocument {
        var out = ReplayDocument {
            events: Vec.new(),
            source_id: self.source_id,
            source_gen: self.source_gen,
            doc_rev: self.doc_rev,
            format_version: self.format_version,
            recording_name: clone_string_safe(self.recording_name^),
        };
        let n = self.events.len();
        let _ = out.events.reserve(n);
        var i: i64 = 0;
        while i < n {
            out.events.push(self.events.at(i).clone());
            i += 1;
        }
        return out;
    }

    pub fn event_instance_key(self^, step: i64, list_slot: u32, projection_id: u64) -> zui_abi.InstanceKey {
        if step < 0 || step >= self.events.len() {
            return zui_abi.InstanceKey.invalid();
        }
        let ev = self.events.at(step);
        return zui_abi.InstanceKey.new(list_slot, projection_id, ev.item_key, ev.occurrence);
    }

    pub fn collect_instance_keys(self^, list_slot: u32, projection_id: u64) -> Vec<zui_abi.InstanceKey> {
        let n = self.events.len();
        var keys: Vec<zui_abi.InstanceKey> = Vec.new();
        let _ = keys.reserve(n);
        var i: i64 = 0;
        while i < n {
            let ev = self.events.at(i);
            keys.push(zui_abi.InstanceKey.new(list_slot, projection_id, ev.item_key, ev.occurrence));
            i += 1;
        }
        return keys;
    }

    pub fn find_step_by_item_id(self^, item_id: u64) -> i64 {
        let n = self.events.len();
        var i: i64 = 0;
        while i < n {
            if self.events.at(i).item_key.item_id == item_id {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_step_by_key(self^, key: zui_abi.ItemKey) -> i64 {
        let n = self.events.len();
        var i: i64 = 0;
        while i < n {
            if self.events.at(i).item_key.eq(key) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_index_by_instance(self^, item: zui_abi.ItemKey, occurrence: u32) -> i64 {
        let n = self.events.len();
        var i: i64 = 0;
        while i < n {
            let ev = self.events.at(i);
            if ev.item_key.eq(item) && ev.occurrence == occurrence {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    pub fn find_step_by_instance(self^, item: zui_abi.ItemKey, occurrence: u32) -> i64 {
        return self.find_index_by_instance(item, occurrence);
    }

    // Deterministic rich Chinese replay dataset builder (supports 500+ realistic Chinese replay events).
    pub fn build_chinese_demo(source_id: u64, source_gen: u64, count: i64) -> ReplayDocument {
        let n = zui_abi.i64_max(0, count);
        var doc = ReplayDocument.new(source_id, source_gen, replay_format_v1(), "中文回放基准录制-v0.6.2");
        let _ = doc.events.reserve(n);

        var i: i64 = 0;
        while i < n {
            let cat_slot = i % 12;
            var category = EventCategory.Input;
            var sev = EventSeverity.Info;
            var has_diff = false;

            var title_buf: Vec<u8> = Vec.new();
            var detail_buf: Vec<u8> = Vec.new();
            var target_buf: Vec<u8> = Vec.new();

            push_bytes(title_buf~, "#");
            push_i64_decimal(title_buf~, i);
            push_bytes(title_buf~, " ");

            if cat_slot == 0 {
                category = EventCategory.Input;
                push_bytes(title_buf~, "输入法组字确认");
                push_bytes(detail_buf~, "中文输入法预编辑提交「北京回放」 候选词同步 步骤=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "search_bar/ime_input_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 1 {
                category = EventCategory.Layout;
                push_bytes(title_buf~, "布局视口重排");
                push_bytes(detail_buf~, "虚拟列表可变行高重测 安全区单次扣减 视口步骤=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "replay_vlist/row_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 2 {
                category = EventCategory.Render;
                push_bytes(title_buf~, "渲染通道提交");
                push_bytes(detail_buf~, "线性空间预乘混色 物理像素边缘对齐 DPI=150% 帧=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "viewport_canvas/pass_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 3 {
                category = EventCategory.Network;
                push_bytes(title_buf~, "网络快照同步");
                push_bytes(detail_buf~, "分页游标版本校验 增量快照拉取 序列=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "net_source/page_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 4 {
                category = EventCategory.State;
                push_bytes(title_buf~, "差异命中校验");
                push_bytes(detail_buf~, "离线双录制状态哈希比对 首次差异定位 步骤=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "diff_inspector/step_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 5 {
                category = EventCategory.Audio;
                push_bytes(title_buf~, "音频时钟同步");
                push_bytes(detail_buf~, "回放时间轴低延迟采样对齐 缓冲帧=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "audio_bus/clock_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 6 {
                category = EventCategory.Input;
                push_bytes(title_buf~, "输入法候选翻页");
                push_bytes(detail_buf~, "指针命中与输入法会话保持 钉住编辑行保护 步骤=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "editor_cell/ime_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 7 {
                category = EventCategory.Layout;
                push_bytes(title_buf~, "虚拟列表锚点校准");
                push_bytes(detail_buf~, "前置插入与删除锚点回退 邻接兄弟接管 索引=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "replay_vlist/anchor_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 8 {
                category = EventCategory.Render;
                push_bytes(title_buf~, "文本图集字形上传");
                push_bytes(detail_buf~, "中日韩混合排版字形缓存命中 缩放倍率=1.25 帧=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "glyph_atlas/tile_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 9 {
                category = EventCategory.Network;
                push_bytes(title_buf~, "异步查询代次门控");
                push_bytes(detail_buf~, "丢弃过期响应 保留刷新中旧结果 序号=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "query_coord/req_");
                push_i64_decimal(target_buf~, i);
            } else if cat_slot == 10 {
                category = EventCategory.State;
                push_bytes(title_buf~, "投影版本原子提交");
                push_bytes(detail_buf~, "模型版本与输出帧序号解耦 事务提交 步=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "projection_store/rev_");
                push_i64_decimal(target_buf~, i);
            } else {
                category = EventCategory.Input;
                push_bytes(title_buf~, "滚轮惯性采样");
                push_bytes(detail_buf~, "滑动窗口重叠复用 O(Delta) 快速路径 步=");
                push_i64_decimal(detail_buf~, i);
                push_bytes(target_buf~, "scroll_viewport/wheel_");
                push_i64_decimal(target_buf~, i);
            }

            // Deterministic realistic severities & diff markers.
            if i == 42 || i % 17 == 8 {
                sev = EventSeverity.Diff;
                has_diff = true;
                push_bytes(detail_buf~, " [差异: 状态摘要偏移]");
            } else if i % 29 == 13 {
                sev = EventSeverity.Error;
                push_bytes(detail_buf~, " [失败: 校验超时]");
            } else if i % 11 == 5 {
                sev = EventSeverity.Warn;
                push_bytes(detail_buf~, " [告警: 帧预算接近阈值]");
            }

            let title_s = string_from_bytes_lossless(title_buf.as_slice());
            let detail_s = string_from_bytes_lossless(detail_buf.as_slice());
            let target_s = string_from_bytes_lossless(target_buf.as_slice());

            var h: u64 = 14695981039346656037u64;
            h = (h |^ u64(i)) *% 1099511628211u64;
            h = (h |^ u64(category.code())) *% 1099511628211u64;
            h = (h |^ u64(sev.code())) *% 1099511628211u64;
            h = fnv1a_bytes(h, string.as_bytes(title_s^));
            h = fnv1a_bytes(h, string.as_bytes(target_s^));

            let key = zui_abi.ItemKey.new(source_id, source_gen, u64(i + 1), 1u64);
            doc.events.push(ReplayEvent {
                item_key: key,
                occurrence: 0u32,
                step_index: i,
                timestamp_us: i * 16667,
                category: category,
                severity: sev,
                title: title_s,
                detail: detail_s,
                hit_target: target_s,
                state_hash: h,
                has_diff: has_diff,
                row_rev: 1u64,
            });
            i += 1;
        }
        doc.assign_stable_occurrences();
        doc.doc_rev += 1u64;
        return doc;
    }
}

pub struct FilterResult {
    pub matched_indices: Vec<i64>,
    pub result_rev: u64,
    pub total_scanned: i64,
    pub diff_count: i64,
    pub failed_count: i64,
}

pub fn filter_replay_document(doc: ReplayDocument^, filter: QueryFilter^, result_rev: u64) -> FilterResult {
    var matched: Vec<i64> = Vec.new();
    var diff_count: i64 = 0;
    var failed_count: i64 = 0;
    let needle = string.as_bytes(filter.query_text^);
    let has_needle = needle.len() > 0;
    let n = doc.events.len();

    var i: i64 = 0;
    while i < n {
        let ev = doc.events.at(i);
        var pass = true;

        if filter.category_mask != 0u32 && (filter.category_mask & ev.category.mask_bit()) == 0u32 {
            pass = false;
        }
        if pass && filter.only_diff && !ev.has_diff {
            pass = false;
        }
        if pass && filter.only_failed && !ev.severity.is_failed() {
            pass = false;
        }
        if pass && has_needle {
            let in_title = utf8_contains_fold(string.as_bytes(ev.title^), needle);
            let in_detail = if in_title { true } else { utf8_contains_fold(string.as_bytes(ev.detail^), needle) };
            let in_target = if in_detail { true } else { utf8_contains_fold(string.as_bytes(ev.hit_target^), needle) };
            if !in_target {
                pass = false;
            }
        }

        if pass {
            matched.push(i);
            if ev.has_diff {
                diff_count += 1;
            }
            if ev.severity.is_failed() {
                failed_count += 1;
            }
        }
        i += 1;
    }

    return FilterResult {
        matched_indices: matched,
        result_rev: result_rev,
        total_scanned: n,
        diff_count: diff_count,
        failed_count: failed_count,
    };
}

// ============================================================================
// Offline Regression Two-Recording First-Diff Comparator (Strictly Read-Only!)
// ============================================================================

pub enum DiffReason {
    None,
    StateHashMismatch,
    SeverityMismatch,
    CategoryMismatch,
    TitleMismatch,
    HitTargetMismatch,
    DetailMismatch,
    KeyMismatch,
    LengthMismatch,
}

impl DiffReason {
    pub fn eq(self^, other: DiffReason) -> bool {
        let a: i32 = self.* match {
            DiffReason.None => 0,
            DiffReason.StateHashMismatch => 1,
            DiffReason.SeverityMismatch => 2,
            DiffReason.CategoryMismatch => 3,
            DiffReason.TitleMismatch => 4,
            DiffReason.HitTargetMismatch => 5,
            DiffReason.DetailMismatch => 6,
            DiffReason.KeyMismatch => 7,
            DiffReason.LengthMismatch => 8,
        };
        let b: i32 = other match {
            DiffReason.None => 0,
            DiffReason.StateHashMismatch => 1,
            DiffReason.SeverityMismatch => 2,
            DiffReason.CategoryMismatch => 3,
            DiffReason.TitleMismatch => 4,
            DiffReason.HitTargetMismatch => 5,
            DiffReason.DetailMismatch => 6,
            DiffReason.KeyMismatch => 7,
            DiffReason.LengthMismatch => 8,
        };
        return a == b;
    }
}

pub struct FirstDiffInfo {
    pub step_index: i64,
    pub key_a: zui_abi.ItemKey,
    pub key_b: zui_abi.ItemKey,
    pub has_a: bool,
    pub has_b: bool,
    pub present_key: zui_abi.ItemKey,
    pub reason: DiffReason,
}

pub struct FormatMismatchInfo {
    pub ver_a: u32,
    pub ver_b: u32,
}

pub enum DiffStatus {
    NoDiff,
    FirstDiffAt(FirstDiffInfo),
    MissingRecording,
    IncompatibleFormat(FormatMismatchInfo),
}

pub struct StepDiffEntry {
    pub step_index: i64,
    pub key_a: zui_abi.ItemKey,
    pub key_b: zui_abi.ItemKey,
    pub has_a: bool,
    pub has_b: bool,
    pub present_key: zui_abi.ItemKey,
    pub reason: DiffReason,
    pub hash_a: u64,
    pub hash_b: u64,
}

pub struct DiffReport {
    pub status: DiffStatus,
    pub compared_steps: i64,
    pub total_diff_steps: i64,
    pub diffs: Vec<StepDiffEntry>,
}

impl DiffReport {
    pub fn is_no_diff(self^) -> bool {
        return self.status match {
            DiffStatus.NoDiff() => true,
            _ => false,
        };
    }

    pub fn first_diff_step(self^) -> i64 {
        return self.status match {
            DiffStatus.FirstDiffAt(info) => info.step_index,
            _ => -1,
        };
    }
}

pub fn comparison_scope_description_cn() -> [u8]^ {
    return "比较字段: 业务键/分类/级别/状态哈希/标题/目标/详情（不含时间戳与录制标记）";
}

fn classify_event_diff(a: ReplayEvent^, b: ReplayEvent^) -> DiffReason {
    if a.item_key.item_id != b.item_key.item_id {
        return DiffReason.KeyMismatch;
    }
    if !a.category.eq(b.category) {
        return DiffReason.CategoryMismatch;
    }
    if !a.severity.eq(b.severity) {
        return DiffReason.SeverityMismatch;
    }
    if a.state_hash != b.state_hash {
        return DiffReason.StateHashMismatch;
    }
    if string.compare(a.title^, b.title^) != 0 {
        return DiffReason.TitleMismatch;
    }
    if string.compare(a.hit_target^, b.hit_target^) != 0 {
        return DiffReason.HitTargetMismatch;
    }
    if string.compare(a.detail^, b.detail^) != 0 {
        return DiffReason.DetailMismatch;
    }
    return DiffReason.None;
}

// Read-only offline two-recording regression comparator (NEVER executes recorded actions!).
// Distinguishes NoDiff, FirstDiffAt, MissingRecording, and IncompatibleFormat.
pub fn compare_recordings(doc_a: ReplayDocument^, doc_b: ReplayDocument^) -> DiffReport {
    if !doc_a.is_present() || !doc_b.is_present() {
        return DiffReport {
            status: DiffStatus.MissingRecording(),
            compared_steps: 0,
            total_diff_steps: 0,
            diffs: Vec.new(),
        };
    }

    if doc_a.format_version != doc_b.format_version {
        return DiffReport {
            status: DiffStatus.IncompatibleFormat(FormatMismatchInfo {
                ver_a: doc_a.format_version,
                ver_b: doc_b.format_version,
            }),
            compared_steps: 0,
            total_diff_steps: 0,
            diffs: Vec.new(),
        };
    }

    let len_a = doc_a.events.len();
    let len_b = doc_b.events.len();
    let common = zui_abi.i64_min(len_a, len_b);
    let max_len = zui_abi.i64_max(len_a, len_b);
    var diffs: Vec<StepDiffEntry> = Vec.new();
    var has_first = false;
    var first_info = FirstDiffInfo {
        step_index: -1,
        key_a: zui_abi.ItemKey.invalid(),
        key_b: zui_abi.ItemKey.invalid(),
        has_a: false,
        has_b: false,
        present_key: zui_abi.ItemKey.invalid(),
        reason: DiffReason.None,
    };

    var i: i64 = 0;
    while i < common {
        let ea = doc_a.events.at(i);
        let eb = doc_b.events.at(i);
        let reason = classify_event_diff(ea, eb);
        if !reason.eq(DiffReason.None) {
            if !has_first {
                has_first = true;
                first_info = FirstDiffInfo {
                    step_index: i,
                    key_a: ea.item_key,
                    key_b: eb.item_key,
                    has_a: true,
                    has_b: true,
                    present_key: ea.item_key,
                    reason: reason,
                };
            }
            diffs.push(StepDiffEntry {
                step_index: i,
                key_a: ea.item_key,
                key_b: eb.item_key,
                has_a: true,
                has_b: true,
                present_key: ea.item_key,
                reason: reason,
                hash_a: ea.state_hash,
                hash_b: eb.state_hash,
            });
        }
        i += 1;
    }

    var j: i64 = common;
    while j < max_len {
        let has_a = j < len_a;
        let has_b = j < len_b;
        let ka = if has_a { doc_a.events.at(j).item_key } else { zui_abi.ItemKey.invalid() };
        let kb = if has_b { doc_b.events.at(j).item_key } else { zui_abi.ItemKey.invalid() };
        let pk = if has_a { ka } else { kb };
        let ha = if has_a { doc_a.events.at(j).state_hash } else { 0u64 };
        let hb = if has_b { doc_b.events.at(j).state_hash } else { 0u64 };
        if !has_first {
            has_first = true;
            first_info = FirstDiffInfo {
                step_index: j,
                key_a: ka,
                key_b: kb,
                has_a: has_a,
                has_b: has_b,
                present_key: pk,
                reason: DiffReason.LengthMismatch,
            };
        }
        diffs.push(StepDiffEntry {
            step_index: j,
            key_a: ka,
            key_b: kb,
            has_a: has_a,
            has_b: has_b,
            present_key: pk,
            reason: DiffReason.LengthMismatch,
            hash_a: ha,
            hash_b: hb,
        });
        j += 1;
    }

    let status = if has_first {
        DiffStatus.FirstDiffAt(first_info)
    } else {
        DiffStatus.NoDiff()
    };

    return DiffReport {
        status: status,
        compared_steps: max_len,
        total_diff_steps: diffs.len(),
        diffs: diffs,
    };
}

pub fn find_step_diff(report: DiffReport^, step_index: i64) -> Option<StepDiffEntry> {
    let entries = report.diffs.as_slice();
    var lo: i64 = 0;
    var hi: i64 = entries.len();
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        let entry = entries[mid];
        if entry.step_index == step_index {
            return Option.<StepDiffEntry>.Some(entry);
        } else if entry.step_index < step_index {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return Option.<StepDiffEntry>.None();
}

pub fn diff_report_has_step(report: DiffReport^, step_index: i64) -> bool {
    return find_step_diff(report, step_index) match {
        Option.Some(_) => true,
        Option.None() => false,
    };
}

pub struct PairFilterOptions {
    pub query_text: string.String,
    pub only_compare_diff: bool,
    pub only_recorded_flag: bool,
    pub only_failed: bool,
    pub category_mask: u32,
}

impl PairFilterOptions {
    pub fn empty() -> PairFilterOptions {
        return PairFilterOptions {
            query_text: string.empty(),
            only_compare_diff: false,
            only_recorded_flag: false,
            only_failed: false,
            category_mask: category_mask_all(),
        };
    }

    pub fn from_bytes(
        query: [u8]^,
        only_compare_diff: bool,
        only_recorded_flag: bool,
        only_failed: bool,
        category_mask: u32,
    ) -> PairFilterOptions {
        return PairFilterOptions {
            query_text: string_from_bytes_lossless(query),
            only_compare_diff: only_compare_diff,
            only_recorded_flag: only_recorded_flag,
            only_failed: only_failed,
            category_mask: category_mask,
        };
    }

    pub fn clone(self^) -> PairFilterOptions {
        return PairFilterOptions {
            query_text: clone_string_safe(self.query_text^),
            only_compare_diff: self.only_compare_diff,
            only_recorded_flag: self.only_recorded_flag,
            only_failed: self.only_failed,
            category_mask: self.category_mask,
        };
    }

    pub fn eq(self^, other: PairFilterOptions^) -> bool {
        return self.only_compare_diff == other.only_compare_diff
            && self.only_recorded_flag == other.only_recorded_flag
            && self.only_failed == other.only_failed
            && self.category_mask == other.category_mask
            && string.compare(self.query_text^, other.query_text^) == 0;
    }
}

pub fn filter_replay_against_diff(
    doc: ReplayDocument^,
    report: DiffReport^,
    opts: PairFilterOptions^,
    result_rev: u64,
) -> FilterResult {
    var matched: Vec<i64> = Vec.new();
    var diff_count: i64 = 0;
    var failed_count: i64 = 0;
    let needle = string.as_bytes(opts.query_text^);
    let has_needle = needle.len() > 0;
    let n = doc.events.len();
    let use_compare_diff_count = report.diffs.len() > 0 || (report.status match {
        DiffStatus.FirstDiffAt(_) => true,
        DiffStatus.NoDiff() => true,
        _ => false,
    });

    var i: i64 = 0;
    while i < n {
        let ev = doc.events.at(i);
        var pass = true;

        if opts.category_mask != 0u32 && (opts.category_mask & ev.category.mask_bit()) == 0u32 {
            pass = false;
        }
        var in_report_diff = false;
        var checked_report_diff = false;
        if pass && opts.only_compare_diff {
            in_report_diff = diff_report_has_step(report, i);
            checked_report_diff = true;
            if !in_report_diff {
                pass = false;
            }
        }
        if pass && opts.only_recorded_flag && !ev.has_diff {
            pass = false;
        }
        if pass && opts.only_failed && !ev.severity.is_failed() {
            pass = false;
        }
        if pass && has_needle {
            let in_title = utf8_contains_fold(string.as_bytes(ev.title^), needle);
            let in_detail = if in_title { true } else { utf8_contains_fold(string.as_bytes(ev.detail^), needle) };
            let in_target = if in_detail { true } else { utf8_contains_fold(string.as_bytes(ev.hit_target^), needle) };
            if !in_target {
                pass = false;
            }
        }

        if pass {
            matched.push(i);
            if use_compare_diff_count {
                let is_diff = if checked_report_diff { in_report_diff } else { diff_report_has_step(report, i) };
                if is_diff {
                    diff_count += 1;
                }
            } else if ev.has_diff {
                diff_count += 1;
            }
            if ev.severity.is_failed() {
                failed_count += 1;
            }
        }
        i += 1;
    }

    return FilterResult {
        matched_indices: matched,
        result_rev: result_rev,
        total_scanned: n,
        diff_count: diff_count,
        failed_count: failed_count,
    };
}

pub struct VisibleRowEntry {
    pub step_index: i64,
    pub has_a: bool,
    pub has_b: bool,
    pub item_key: zui_abi.ItemKey,
    pub occurrence: u32,
    pub instance_key: zui_abi.InstanceKey,
    pub is_diff: bool,
}

pub struct PairFilterResult {
    pub rows: Vec<VisibleRowEntry>,
    pub matched_indices: Vec<i64>,
    pub result_rev: u64,
    pub total_scanned: i64,
    pub diff_count: i64,
    pub failed_count: i64,
}

pub fn bilateral_projection_id(source_a_gen: u64, source_b_gen: u64) -> u64 {
    let h = (source_a_gen *% 1315423911u64) |^ (source_b_gen + 1u64);
    return if h == 0u64 { 1u64 } else { h };
}

fn event_matches_query(ev: ReplayEvent^, needle: [u8]^) -> bool {
    if utf8_contains_fold(string.as_bytes(ev.title^), needle) {
        return true;
    }
    if utf8_contains_fold(string.as_bytes(ev.detail^), needle) {
        return true;
    }
    return utf8_contains_fold(string.as_bytes(ev.hit_target^), needle);
}

// Unified bilateral filter across (doc_a, doc_b) up to max(len_a, len_b) when doc_b is present.
// Preserves candidate-only and baseline-only extra steps with a valid non-zero present ItemKey,
// carries each event's original recording-order `occurrence` into a stable `InstanceKey`
// (never renumbered by filtering), and matches search/failed/category/recorded_flag predicates
// across whichever side(s) exist.
pub fn filter_replay_pair_bilateral(
    doc_a: ReplayDocument^,
    doc_b: ReplayDocument^,
    report: DiffReport^,
    opts: PairFilterOptions^,
    result_rev: u64,
) -> PairFilterResult {
    var rows: Vec<VisibleRowEntry> = Vec.new();
    var matched: Vec<i64> = Vec.new();
    var diff_count: i64 = 0;
    var failed_count: i64 = 0;
    let needle = string.as_bytes(opts.query_text^);
    let has_needle = needle.len() > 0;
    let a_present = doc_a.is_present();
    let b_present = doc_b.is_present();
    let len_a = if a_present { doc_a.len() } else { 0 };
    let len_b = if b_present { doc_b.len() } else { 0 };
    let total = if b_present { zui_abi.i64_max(len_a, len_b) } else { len_a };
    let projection_id = bilateral_projection_id(doc_a.source_gen, doc_b.source_gen);
    let use_compare_diff_count = report.diffs.len() > 0 || (report.status match {
        DiffStatus.FirstDiffAt(_) => true,
        DiffStatus.NoDiff() => true,
        _ => false,
    });

    var i: i64 = 0;
    while i < total {
        let has_a = i < len_a;
        let has_b = b_present && i < len_b;
        if !has_a && !has_b {
            i += 1;
            continue;
        }

        let present_key = if has_a {
            doc_a.events.at(i).item_key
        } else {
            doc_b.events.at(i).item_key
        };
        let present_occ = if has_a {
            doc_a.events.at(i).occurrence
        } else {
            doc_b.events.at(i).occurrence
        };
        let present_inst = zui_abi.InstanceKey.new(1u32, projection_id, present_key, present_occ);
        let is_cmp_diff = diff_report_has_step(report, i);
        let has_rec_flag = (if has_a { doc_a.events.at(i).has_diff } else { false })
            || (if has_b { doc_b.events.at(i).has_diff } else { false });
        let is_failed = (if has_a { doc_a.events.at(i).severity.is_failed() } else { false })
            || (if has_b { doc_b.events.at(i).severity.is_failed() } else { false });

        var pass = true;
        if opts.category_mask != 0u32 {
            let cat_a = if has_a { (opts.category_mask & doc_a.events.at(i).category.mask_bit()) != 0u32 } else { false };
            let cat_b = if has_b { (opts.category_mask & doc_b.events.at(i).category.mask_bit()) != 0u32 } else { false };
            if !cat_a && !cat_b {
                pass = false;
            }
        }
        if pass && opts.only_compare_diff && !is_cmp_diff {
            pass = false;
        }
        if pass && opts.only_recorded_flag && !has_rec_flag {
            pass = false;
        }
        if pass && opts.only_failed && !is_failed {
            pass = false;
        }
        if pass && has_needle {
            let q_a = if has_a { event_matches_query(doc_a.events.at(i), needle) } else { false };
            let q_b = if q_a { true } else if has_b { event_matches_query(doc_b.events.at(i), needle) } else { false };
            if !q_b {
                pass = false;
            }
        }

        if pass {
            rows.push(VisibleRowEntry {
                step_index: i,
                has_a: has_a,
                has_b: has_b,
                item_key: present_key,
                occurrence: present_occ,
                instance_key: present_inst,
                is_diff: is_cmp_diff,
            });
            matched.push(i);
            if use_compare_diff_count {
                if is_cmp_diff {
                    diff_count += 1;
                }
            } else if has_rec_flag {
                diff_count += 1;
            }
            if is_failed {
                failed_count += 1;
            }
        }
        i += 1;
    }

    return PairFilterResult {
        rows: rows,
        matched_indices: matched,
        result_rev: result_rev,
        total_scanned: total,
        diff_count: diff_count,
        failed_count: failed_count,
    };
}

// ============================================================================
// 5b. COMPACT BILATERAL SEARCH SNAPSHOT (Built Once Per Load/Swap, Cancellable)
// ============================================================================

pub struct SearchStepMeta {
    pub item_key: zui_abi.ItemKey,
    pub occurrence: u32,
    pub cat_mask_ab: u32,
    pub flags: u8, // bit0=has_a, bit1=has_b, bit2=is_cmp_diff, bit3=has_rec_flag, bit4=is_failed
    pub text_off: u64,
    pub text_len: u32,
}

pub struct BilateralSearchSnapshot {
    pub source_rev: i64,
    pub source_a_gen: u64,
    pub source_b_gen: u64,
    pub projection_id: u64,
    pub total_steps: i64,
    pub use_compare_diff_count: bool,
    pub any_field_has_nul: bool,
    pub meta: Vec<SearchStepMeta>,
    pub text_pool: Vec<u8>,
}

impl BilateralSearchSnapshot {
    pub fn empty() -> BilateralSearchSnapshot {
        return BilateralSearchSnapshot {
            source_rev: 0,
            source_a_gen: 0u64,
            source_b_gen: 0u64,
            projection_id: 1u64,
            total_steps: 0,
            use_compare_diff_count: false,
            any_field_has_nul: false,
            meta: Vec.new(),
            text_pool: Vec.new(),
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.source_rev > 0;
    }

    // Approximate heap footprint in bytes (2 contiguous Vec allocations total).
    pub fn estimated_bytes(self^) -> i64 {
        return self.meta.len() * 48 + self.text_pool.len();
    }
}

fn push_folded_field(dst: Vec<u8>~, src: [u8]^, has_nul_out: bool~) {
    var i: i64 = 0;
    while i < src.len() {
        let b = src[i];
        if b == 0u8 {
            has_nul_out.* = true;
        }
        dst.push(fold_ascii_lower(b));
        i += 1;
    }
}

fn append_event_folded_fields(dst: Vec<u8>~, ev: ReplayEvent^, has_nul_out: bool~) {
    push_folded_field(dst, string.as_bytes(ev.title^), has_nul_out);
    dst.push(0u8);
    push_folded_field(dst, string.as_bytes(ev.detail^), has_nul_out);
    dst.push(0u8);
    push_folded_field(dst, string.as_bytes(ev.hit_target^), has_nul_out);
}

fn bytes_contains_prefolded(pool: [u8]^, start: i64, len: i64, needle: [u8]^) -> bool {
    let nlen = needle.len();
    if nlen == 0 {
        return true;
    }
    if nlen > len {
        return false;
    }
    let end = start + len - nlen;
    let first = needle[0];
    var i = start;
    while i <= end {
        if pool[i] == first {
            var j: i64 = 1;
            while j < nlen && pool[i + j] == needle[j] {
                j += 1;
            }
            if j == nlen {
                return true;
            }
        }
        i += 1;
    }
    return false;
}

// Builds a compact read-only search snapshot ONCE when recordings A/B load or swap.
// - Pre-computes `is_cmp_diff` in O(N) via ascending cursor over `report.diffs`.
// - Deduplicates identical B text whenever `compare_recordings` proved step `i` identical.
// - Pre-folds ASCII case once into a single contiguous `text_pool` (zero per-event heap allocs).
pub fn build_bilateral_search_snapshot(
    doc_a: ReplayDocument^,
    doc_b: ReplayDocument^,
    report: DiffReport^,
    source_rev: i64,
) -> BilateralSearchSnapshot {
    let a_present = doc_a.is_present();
    let b_present = doc_b.is_present();
    let len_a = if a_present { doc_a.len() } else { 0 };
    let len_b = if b_present { doc_b.len() } else { 0 };
    let total = if b_present { zui_abi.i64_max(len_a, len_b) } else { len_a };
    let projection_id = bilateral_projection_id(doc_a.source_gen, doc_b.source_gen);
    let report_compared = report.status match {
        DiffStatus.FirstDiffAt(_) => true,
        DiffStatus.NoDiff() => true,
        _ => false,
    };
    let use_compare_diff_count = report.diffs.len() > 0 || report_compared;

    var meta: Vec<SearchStepMeta> = Vec.new();
    let _ = meta.reserve(total);

    let diffs = report.diffs.as_slice();
    let diff_n = diffs.len();

    // Exact byte-length pre-pass so text_pool does ONE exact allocation with zero
    // Vec doubling reallocations or transient 2x peak RSS spikes on 100k+ recordings.
    var exact_text_bytes: i64 = 0;
    var p_diff_cur: i64 = 0;
    var pi: i64 = 0;
    while pi < total {
        let has_a = pi < len_a;
        let has_b = b_present && pi < len_b;
        while p_diff_cur < diff_n && diffs[p_diff_cur].step_index < pi {
            p_diff_cur += 1;
        }
        let is_cmp_diff = p_diff_cur < diff_n && diffs[p_diff_cur].step_index == pi;
        if has_a {
            let ev_a = doc_a.events.at(pi);
            exact_text_bytes += string.as_bytes(ev_a.title^).len()
                + string.as_bytes(ev_a.detail^).len()
                + string.as_bytes(ev_a.hit_target^).len()
                + 2;
        }
        if has_b && (!has_a || is_cmp_diff || !report_compared) {
            if has_a {
                exact_text_bytes += 1;
            }
            let ev_b = doc_b.events.at(pi);
            exact_text_bytes += string.as_bytes(ev_b.title^).len()
                + string.as_bytes(ev_b.detail^).len()
                + string.as_bytes(ev_b.hit_target^).len()
                + 2;
        }
        pi += 1;
    }

    var text_pool: Vec<u8> = Vec.new();
    if exact_text_bytes > 0 {
        let _ = text_pool.reserve(exact_text_bytes);
    }

    var diff_cur: i64 = 0;
    var any_nul = false;

    var i: i64 = 0;
    while i < total {
        let has_a = i < len_a;
        let has_b = b_present && i < len_b;

        while diff_cur < diff_n && diffs[diff_cur].step_index < i {
            diff_cur += 1;
        }
        let is_cmp_diff = diff_cur < diff_n && diffs[diff_cur].step_index == i;

        let present_key = if has_a {
            doc_a.events.at(i).item_key
        } else if has_b {
            doc_b.events.at(i).item_key
        } else {
            zui_abi.ItemKey.invalid()
        };
        let present_occ = if has_a {
            doc_a.events.at(i).occurrence
        } else if has_b {
            doc_b.events.at(i).occurrence
        } else {
            0u32
        };

        var cat_mask_ab: u32 = 0u32;
        if has_a {
            cat_mask_ab = cat_mask_ab | doc_a.events.at(i).category.mask_bit();
        }
        if has_b {
            cat_mask_ab = cat_mask_ab | doc_b.events.at(i).category.mask_bit();
        }

        let has_rec_flag = (if has_a { doc_a.events.at(i).has_diff } else { false })
            || (if has_b { doc_b.events.at(i).has_diff } else { false });
        let is_failed = (if has_a { doc_a.events.at(i).severity.is_failed() } else { false })
            || (if has_b { doc_b.events.at(i).severity.is_failed() } else { false });

        var flags: u8 = 0u8;
        if has_a { flags = flags | 1u8; }
        if has_b { flags = flags | 2u8; }
        if is_cmp_diff { flags = flags | 4u8; }
        if has_rec_flag { flags = flags | 8u8; }
        if is_failed { flags = flags | 16u8; }

        let off = text_pool.len();
        if has_a {
            append_event_folded_fields(text_pool~, doc_a.events.at(i), any_nul~);
        }
        // Append B text only when A is absent, or step differs, or report did not compare A/B.
        if has_b && (!has_a || is_cmp_diff || !report_compared) {
            if has_a {
                text_pool.push(0u8);
            }
            append_event_folded_fields(text_pool~, doc_b.events.at(i), any_nul~);
        }
        let tlen = text_pool.len() - off;

        meta.push(SearchStepMeta {
            item_key: present_key,
            occurrence: present_occ,
            cat_mask_ab: cat_mask_ab,
            flags: flags,
            text_off: u64(off),
            text_len: u32(tlen),
        });
        i += 1;
    }

    return BilateralSearchSnapshot {
        source_rev: source_rev,
        source_a_gen: doc_a.source_gen,
        source_b_gen: doc_b.source_gen,
        projection_id: projection_id,
        total_steps: total,
        use_compare_diff_count: use_compare_diff_count,
        any_field_has_nul: any_nul,
        meta: meta,
        text_pool: text_pool,
    };
}

fn filter_search_snapshot_inner(
    snap: BilateralSearchSnapshot^,
    opts: PairFilterOptions^,
    result_rev: u64,
    check_cancel: bool,
    cancel_job_seq: AtomicI64^,
    my_job_seq: i64,
    cancel_source_rev: AtomicI64^,
    my_source_rev: i64,
    stop_flag: AtomicI32^,
) -> Option<PairFilterResult> {
    var rows: Vec<VisibleRowEntry> = Vec.new();
    var matched: Vec<i64> = Vec.new();
    var diff_count: i64 = 0;
    var failed_count: i64 = 0;

    let raw_needle = string.as_bytes(opts.query_text^);
    let has_needle = raw_needle.len() > 0;
    var folded_needle: Vec<u8> = Vec.new();
    var needle_has_nul = false;
    if has_needle {
        let _ = folded_needle.reserve(raw_needle.len());
        var ni: i64 = 0;
        while ni < raw_needle.len() {
            let b = raw_needle[ni];
            if b == 0u8 {
                needle_has_nul = true;
            }
            folded_needle.push(fold_ascii_lower(b));
            ni += 1;
        }
    }
    let needle_s = folded_needle.as_slice();
    let total = snap.total_steps;
    let meta_s = snap.meta.as_slice();
    let pool_s = snap.text_pool.as_slice();
    let proj_id = snap.projection_id;

    if has_needle && needle_has_nul && !snap.any_field_has_nul {
        return Option.Some(PairFilterResult {
            rows: rows,
            matched_indices: matched,
            result_rev: result_rev,
            total_scanned: total,
            diff_count: 0,
            failed_count: 0,
        });
    }

    if !has_needle && !opts.only_compare_diff && !opts.only_recorded_flag && !opts.only_failed {
        let _ = rows.reserve(total);
        let _ = matched.reserve(total);
    }

    var i: i64 = 0;
    while i < total {
        if check_cancel && (i & 1023) == 0 {
            if atomic_load_ordered(stop_flag, MemoryOrder.Acquire) != 0
                || atomic_load_ordered(cancel_job_seq, MemoryOrder.Acquire) != my_job_seq
                || atomic_load_ordered(cancel_source_rev, MemoryOrder.Acquire) != my_source_rev
            {
                return Option.None();
            }
        }

        let m = meta_s[i];
        let fl = m.flags;
        let has_a = (fl & 1u8) != 0u8;
        let has_b = (fl & 2u8) != 0u8;
        if !has_a && !has_b {
            i += 1;
            continue;
        }
        let is_cmp_diff = (fl & 4u8) != 0u8;
        let has_rec_flag = (fl & 8u8) != 0u8;
        let is_failed = (fl & 16u8) != 0u8;

        var pass = true;
        if opts.category_mask != 0u32 && (opts.category_mask & m.cat_mask_ab) == 0u32 {
            pass = false;
        }
        if pass && opts.only_compare_diff && !is_cmp_diff {
            pass = false;
        }
        if pass && opts.only_recorded_flag && !has_rec_flag {
            pass = false;
        }
        if pass && opts.only_failed && !is_failed {
            pass = false;
        }
        if pass && has_needle {
            if !bytes_contains_prefolded(pool_s, i64(m.text_off), i64(m.text_len), needle_s) {
                pass = false;
            }
        }

        if pass {
            let inst = zui_abi.InstanceKey.new(1u32, proj_id, m.item_key, m.occurrence);
            rows.push(VisibleRowEntry {
                step_index: i,
                has_a: has_a,
                has_b: has_b,
                item_key: m.item_key,
                occurrence: m.occurrence,
                instance_key: inst,
                is_diff: is_cmp_diff,
            });
            matched.push(i);
            if snap.use_compare_diff_count {
                if is_cmp_diff {
                    diff_count += 1;
                }
            } else if has_rec_flag {
                diff_count += 1;
            }
            if is_failed {
                failed_count += 1;
            }
        }
        i += 1;
    }

    return Option.Some(PairFilterResult {
        rows: rows,
        matched_indices: matched,
        result_rev: result_rev,
        total_scanned: total,
        diff_count: diff_count,
        failed_count: failed_count,
    });
}

// Synchronous filter over a prebuilt `BilateralSearchSnapshot` (100% parity with `filter_replay_pair_bilateral`).
pub fn filter_search_snapshot_sync(
    snap: BilateralSearchSnapshot^,
    opts: PairFilterOptions^,
    result_rev: u64,
) -> PairFilterResult {
    let dummy_seq = AtomicI64.new(0i64);
    let dummy_rev = AtomicI64.new(0i64);
    let dummy_stop = AtomicI32.new(0);
    return filter_search_snapshot_inner(
        snap,
        opts,
        result_rev,
        false,
        dummy_seq^,
        0i64,
        dummy_rev^,
        0i64,
        dummy_stop^,
    ) match {
        Option.Some(res) => res,
        Option.None() => PairFilterResult {
            rows: Vec.new(),
            matched_indices: Vec.new(),
            result_rev: result_rev,
            total_scanned: snap.total_steps,
            diff_count: 0,
            failed_count: 0,
        },
    };
}

// Cancellable background-worker filter over `BilateralSearchSnapshot`.
// Checks atomic latest-job-seq, source-rev, and stop-flag every 1024 steps (< 0.1ms abort latency).
pub fn filter_search_snapshot_cancellable(
    snap: BilateralSearchSnapshot^,
    opts: PairFilterOptions^,
    result_rev: u64,
    cancel_job_seq: AtomicI64^,
    my_job_seq: i64,
    cancel_source_rev: AtomicI64^,
    my_source_rev: i64,
    stop_flag: AtomicI32^,
) -> Option<PairFilterResult> {
    return filter_search_snapshot_inner(
        snap,
        opts,
        result_rev,
        true,
        cancel_job_seq,
        my_job_seq,
        cancel_source_rev,
        my_source_rev,
        stop_flag,
    );
}

// ============================================================================
// 6. EXTERNAL RECORDING PERSISTENCE (.zrec v1 UTF-8 Format & Swappable Diff Fixtures)
// ============================================================================

fn push_u64_decimal(buf: Vec<u8>~, val: u64) {
    if val == 0u64 {
        buf.push(48u8);
        return;
    }
    var n = val;
    var digits: Vec<u8> = Vec.new();
    while n > 0u64 {
        let d = u8(n % 10u64);
        digits.push(48u8 + d);
        n = n / 10u64;
    }
    var k = digits.len();
    let ds = digits.as_slice();
    while k > 0 {
        k -= 1;
        buf.push(ds[k]);
    }
}

fn push_sanitized_field(buf: Vec<u8>~, src: [u8]^) {
    var i: i64 = 0;
    while i < src.len() {
        let b = src[i];
        if b == 9u8 || b == 10u8 || b == 13u8 {
            buf.push(32u8);
        } else {
            buf.push(b);
        }
        i += 1;
    }
}

fn slice_starts_with(bytes: [u8]^, start: i64, end: i64, prefix: [u8]^) -> bool {
    let plen = prefix.len();
    if end - start < plen {
        return false;
    }
    var i: i64 = 0;
    while i < plen {
        if bytes[start + i] != prefix[i] {
            return false;
        }
        i += 1;
    }
    return true;
}

fn parse_u64_range(bytes: [u8]^, start: i64, end: i64) -> Option<u64> {
    var s = start;
    var e = end;
    while s < e && bytes[s] == 32u8 {
        s += 1;
    }
    while e > s && bytes[e - 1] == 32u8 {
        e -= 1;
    }
    if s >= e {
        return Option.<u64>.None();
    }
    var acc: u64 = 0u64;
    var i = s;
    while i < e {
        let b = bytes[i];
        if b < 48u8 || b > 57u8 {
            return Option.<u64>.None();
        }
        let d = u64(b - 48u8);
        if acc > 1844674407370955161u64 || (acc == 1844674407370955161u64 && d > 5u64) {
            return Option.<u64>.None();
        }
        acc = acc * 10u64 + d;
        i += 1;
    }
    return Option.<u64>.Some(acc);
}

fn parse_i64_range(bytes: [u8]^, start: i64, end: i64) -> Option<i64> {
    var s = start;
    var e = end;
    while s < e && bytes[s] == 32u8 {
        s += 1;
    }
    while e > s && bytes[e - 1] == 32u8 {
        e -= 1;
    }
    if s >= e {
        return Option.<i64>.None();
    }
    var neg = false;
    if bytes[s] == 45u8 {
        neg = true;
        s += 1;
    } else if bytes[s] == 43u8 {
        s += 1;
    }
    if s >= e {
        return Option.<i64>.None();
    }
    return parse_u64_range(bytes, s, e) match {
        Option.None() => Option.<i64>.None(),
        Option.Some(mag) => {
            if neg {
                if mag > 9223372036854775808u64 {
                    return Option.<i64>.None();
                }
                if mag == 9223372036854775808u64 {
                    return Option.<i64>.Some(-9223372036854775807 - 1);
                }
                return Option.<i64>.Some(-i64(mag));
            }
            if mag > 9223372036854775807u64 {
                return Option.<i64>.None();
            }
            return Option.<i64>.Some(i64(mag));
        },
    };
}

fn parse_u32_range(bytes: [u8]^, start: i64, end: i64) -> Option<u32> {
    return parse_u64_range(bytes, start, end) match {
        Option.None() => Option.<u32>.None(),
        Option.Some(v) => {
            if v > 4294967295u64 {
                return Option.<u32>.None();
            }
            return Option.<u32>.Some(u32(v));
        },
    };
}

pub fn parse_bool_range_checked(bytes: [u8]^, start: i64, end: i64) -> Option<bool> {
    var s = start;
    var e = end;
    while s < e && bytes[s] == 32u8 {
        s += 1;
    }
    while e > s && bytes[e - 1] == 32u8 {
        e -= 1;
    }
    let len = e - s;
    if len == 1 {
        if bytes[s] == 48u8 {
            return Option.<bool>.Some(false);
        }
        if bytes[s] == 49u8 {
            return Option.<bool>.Some(true);
        }
        return Option.<bool>.None();
    }
    if len == 4 {
        if fold_ascii_lower(bytes[s]) == 116u8
            && fold_ascii_lower(bytes[s + 1]) == 114u8
            && fold_ascii_lower(bytes[s + 2]) == 117u8
            && fold_ascii_lower(bytes[s + 3]) == 101u8
        {
            return Option.<bool>.Some(true);
        }
        return Option.<bool>.None();
    }
    if len == 5 {
        if fold_ascii_lower(bytes[s]) == 102u8
            && fold_ascii_lower(bytes[s + 1]) == 97u8
            && fold_ascii_lower(bytes[s + 2]) == 108u8
            && fold_ascii_lower(bytes[s + 3]) == 115u8
            && fold_ascii_lower(bytes[s + 4]) == 101u8
        {
            return Option.<bool>.Some(false);
        }
        return Option.<bool>.None();
    }
    return Option.<bool>.None();
}

fn parse_bool_range(bytes: [u8]^, start: i64, end: i64) -> bool {
    return parse_bool_range_checked(bytes, start, end) match {
        Option.Some(v) => v,
        Option.None() => false,
    };
}

fn string_from_range_lossless(bytes: [u8]^, start: i64, end: i64) -> string.String {
    if end <= start || start < 0 || end > bytes.len() {
        return string.empty();
    }
    return string_from_bytes_lossless(bytes[start..end]^);
}

// Encode a ReplayDocument into the deterministic UTF-8 `.zrec` v1 format:
//   Line 1: `ZUI_REPLAY_V1`
//   Optional metadata comment: `# name=<utf8_name>`
//   Subsequent lines: 10 tab-separated fields:
//     step_index\titem_id\ttimestamp_us\tcategory_id\tseverity_id\tstate_hash\thas_diff\ttitle\tdetail\thit_target
pub fn encode_recording_v1(doc: ReplayDocument^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let n = doc.events.len();
    let _ = out.reserve(64 + n * 160);

    push_bytes(out~, "ZUI_REPLAY_V1\n");
    let rec_name = string.as_bytes(doc.recording_name^);
    if rec_name.len() > 0 {
        push_bytes(out~, "# name=");
        push_sanitized_field(out~, rec_name);
        out.push(10u8);
    }

    var i: i64 = 0;
    while i < n {
        let ev = doc.events.at(i);
        push_i64_decimal(out~, ev.step_index);
        out.push(9u8);
        push_u64_decimal(out~, ev.item_key.item_id);
        out.push(9u8);
        push_i64_decimal(out~, ev.timestamp_us);
        out.push(9u8);
        push_u64_decimal(out~, u64(ev.category.code()));
        out.push(9u8);
        push_u64_decimal(out~, u64(ev.severity.code()));
        out.push(9u8);
        push_u64_decimal(out~, ev.state_hash);
        out.push(9u8);
        out.push(if ev.has_diff { 49u8 } else { 48u8 });
        out.push(9u8);
        push_sanitized_field(out~, string.as_bytes(ev.title^));
        out.push(9u8);
        push_sanitized_field(out~, string.as_bytes(ev.detail^));
        out.push(9u8);
        push_sanitized_field(out~, string.as_bytes(ev.hit_target^));
        out.push(10u8);
        i += 1;
    }
    return out;
}

pub enum LoadRecordingStatus {
    Ok,
    MissingFile,
    IncompatibleVersion,
    UnrecognizedFormat,
    MalformedRow,
}

impl LoadRecordingStatus {
    pub fn eq(self^, other: LoadRecordingStatus) -> bool {
        let a: i32 = self.* match {
            LoadRecordingStatus.Ok => 0,
            LoadRecordingStatus.MissingFile => 1,
            LoadRecordingStatus.IncompatibleVersion => 2,
            LoadRecordingStatus.UnrecognizedFormat => 3,
            LoadRecordingStatus.MalformedRow => 4,
        };
        let b: i32 = other match {
            LoadRecordingStatus.Ok => 0,
            LoadRecordingStatus.MissingFile => 1,
            LoadRecordingStatus.IncompatibleVersion => 2,
            LoadRecordingStatus.UnrecognizedFormat => 3,
            LoadRecordingStatus.MalformedRow => 4,
        };
        return a == b;
    }

    pub fn is_ok(self^) -> bool {
        return self.* match {
            LoadRecordingStatus.Ok => true,
            _ => false,
        };
    }
}

pub struct LoadRecordingResult {
    pub status: LoadRecordingStatus,
    pub found_version: u32,
    pub error_line: i64,
    pub error_field: i64,
    pub doc: ReplayDocument,
}

fn malformed_row_result(line_no: i64, field_no: i64) -> LoadRecordingResult {
    return LoadRecordingResult {
        status: LoadRecordingStatus.MalformedRow,
        found_version: replay_format_v1(),
        error_line: line_no,
        error_field: field_no,
        doc: ReplayDocument.empty_missing(),
    };
}

// Decode UTF-8 `.zrec` v1 bytes with strict row validation and explicit status reporting.
// - Header does not start with `ZUI_REPLAY_V` or unparseable/0 version ->
//   `LoadRecordingStatus.UnrecognizedFormat`, `found_version = 999u32`.
// - Header `ZUI_REPLAY_V<N>` where `N != 1` ->
//   `LoadRecordingStatus.IncompatibleVersion`, `found_version = N`.
// - Any truncated, extra-tab, or invalid-typed non-empty non-comment data row ->
//   `LoadRecordingStatus.MalformedRow` with exact 1-based `error_line` & `error_field`,
//   and `doc = ReplayDocument.empty_missing()` (NEVER silently skipped!).
// - Valid `ZUI_REPLAY_V1` header (including 0 event lines) ->
//   `LoadRecordingStatus.Ok`, `found_version = 1u32`, `error_line = 0`, `error_field = 0`,
//   `doc.is_present() == true`.
pub fn decode_recording_v1_checked(bytes: [u8]^, source_id: u64, source_gen: u64) -> LoadRecordingResult {
    let n = bytes.len();
    var pos: i64 = 0;

    // Skip optional UTF-8 BOM (0xEF 0xBB 0xBF).
    if n >= 3 && bytes[0] == 239u8 && bytes[1] == 187u8 && bytes[2] == 191u8 {
        pos = 3;
    }

    // Parse line 1 header.
    var line_no: i64 = 1;
    let h_start = pos;
    while pos < n && bytes[pos] != 10u8 {
        pos += 1;
    }
    var h_end = pos;
    if pos < n {
        pos += 1;
    }
    if h_end > h_start && bytes[h_end - 1] == 13u8 {
        h_end -= 1;
    }
    while h_end > h_start && bytes[h_end - 1] == 32u8 {
        h_end -= 1;
    }

    let hdr_prefix = "ZUI_REPLAY_V";
    if !slice_starts_with(bytes, h_start, h_end, hdr_prefix) {
        return LoadRecordingResult {
            status: LoadRecordingStatus.UnrecognizedFormat,
            found_version: 999u32,
            error_line: 1,
            error_field: 1,
            doc: ReplayDocument.new(source_id, source_gen, 999u32, "unrecognized-format"),
        };
    }

    let ver_opt = parse_u32_range(bytes, h_start + hdr_prefix.len(), h_end);
    let parsed_ok = ver_opt match {
        Option.Some(v) => v != 0u32,
        Option.None() => false,
    };
    if !parsed_ok {
        return LoadRecordingResult {
            status: LoadRecordingStatus.UnrecognizedFormat,
            found_version: 999u32,
            error_line: 1,
            error_field: 1,
            doc: ReplayDocument.new(source_id, source_gen, 999u32, "unrecognized-format"),
        };
    }
    let parsed_ver: u32 = ver_opt match {
        Option.Some(v) => v,
        Option.None() => 999u32,
    };
    if parsed_ver != replay_format_v1() {
        return LoadRecordingResult {
            status: LoadRecordingStatus.IncompatibleVersion,
            found_version: parsed_ver,
            error_line: 1,
            error_field: 1,
            doc: ReplayDocument.new(source_id, source_gen, parsed_ver, "incompatible-version"),
        };
    }

    var doc = ReplayDocument.new(source_id, source_gen, replay_format_v1(), "外部录制-v1");
    let name_prefix = "# name=";

    while pos < n {
        line_no += 1;
        let ls = pos;
        while pos < n && bytes[pos] != 10u8 {
            pos += 1;
        }
        var le = pos;
        if pos < n {
            pos += 1;
        }
        if le > ls && bytes[le - 1] == 13u8 {
            le -= 1;
        }
        if le <= ls {
            continue;
        }
        if bytes[ls] == 35u8 {
            if slice_starts_with(bytes, ls, le, name_prefix) {
                doc.recording_name = string_from_range_lossless(bytes, ls + name_prefix.len(), le);
            }
            continue;
        }

        // Scan ALL tabs across the full data line: must have exactly 9 tabs (10 fields).
        var tabs = [0, 0, 0, 0, 0, 0, 0, 0, 0];
        var tab_count: i64 = 0;
        var p = ls;
        while p < le {
            if bytes[p] == 9u8 {
                if tab_count < 9 {
                    tabs[tab_count] = p;
                }
                tab_count += 1;
            }
            p += 1;
        }
        if tab_count < 9 {
            return malformed_row_result(line_no, tab_count + 2);
        }
        if tab_count > 9 {
            return malformed_row_result(line_no, 10);
        }

        // Validate each typed field individually (1-based field index) so errors report exact field.
        let step_opt = parse_i64_range(bytes, ls, tabs[0]);
        let step_ok = step_opt match { Option.Some(_) => true, Option.None() => false };
        if !step_ok {
            return malformed_row_result(line_no, 1);
        }
        let item_opt = parse_u64_range(bytes, tabs[0] + 1, tabs[1]);
        let item_ok = item_opt match { Option.Some(_) => true, Option.None() => false };
        if !item_ok {
            return malformed_row_result(line_no, 2);
        }
        let ts_opt = parse_i64_range(bytes, tabs[1] + 1, tabs[2]);
        let ts_ok = ts_opt match { Option.Some(_) => true, Option.None() => false };
        if !ts_ok {
            return malformed_row_result(line_no, 3);
        }
        let cat_opt = parse_u32_range(bytes, tabs[2] + 1, tabs[3]);
        let cat_val_opt = cat_opt match {
            Option.Some(c) => EventCategory.from_code_checked(c),
            Option.None() => Option.<EventCategory>.None(),
        };
        let cat_ok = cat_val_opt match { Option.Some(_) => true, Option.None() => false };
        if !cat_ok {
            return malformed_row_result(line_no, 4);
        }
        let sev_opt = parse_u32_range(bytes, tabs[3] + 1, tabs[4]);
        let sev_val_opt = sev_opt match {
            Option.Some(s) => EventSeverity.from_code_checked(s),
            Option.None() => Option.<EventSeverity>.None(),
        };
        let sev_ok = sev_val_opt match { Option.Some(_) => true, Option.None() => false };
        if !sev_ok {
            return malformed_row_result(line_no, 5);
        }
        let hash_opt = parse_u64_range(bytes, tabs[4] + 1, tabs[5]);
        let hash_ok = hash_opt match { Option.Some(_) => true, Option.None() => false };
        if !hash_ok {
            return malformed_row_result(line_no, 6);
        }
        let diff_opt = parse_bool_range_checked(bytes, tabs[5] + 1, tabs[6]);
        let diff_ok = diff_opt match { Option.Some(_) => true, Option.None() => false };
        if !diff_ok {
            return malformed_row_result(line_no, 7);
        }

        let step_index = step_opt match { Option.Some(v) => v, Option.None() => 0 };
        let item_id = item_opt match { Option.Some(v) => v, Option.None() => 0u64 };
        let timestamp_us = ts_opt match { Option.Some(v) => v, Option.None() => 0 };
        let category = cat_val_opt match { Option.Some(v) => v, Option.None() => EventCategory.Input };
        let severity = sev_val_opt match { Option.Some(v) => v, Option.None() => EventSeverity.Info };
        let state_hash = hash_opt match { Option.Some(v) => v, Option.None() => 0u64 };
        let has_diff = diff_opt match { Option.Some(v) => v, Option.None() => false };

        let title_s = string_from_range_lossless(bytes, tabs[6] + 1, tabs[7]);
        let detail_s = string_from_range_lossless(bytes, tabs[7] + 1, tabs[8]);
        let target_s = string_from_range_lossless(bytes, tabs[8] + 1, le);

        let key = zui_abi.ItemKey.new(source_id, source_gen, item_id, 1u64);
        doc.events.push(ReplayEvent {
            item_key: key,
            occurrence: 0u32,
            step_index: step_index,
            timestamp_us: timestamp_us,
            category: category,
            severity: severity,
            title: title_s,
            detail: detail_s,
            hit_target: target_s,
            state_hash: state_hash,
            has_diff: has_diff,
            row_rev: 1u64,
        });
    }

    doc.assign_stable_occurrences();
    doc.doc_rev += 1u64;
    return LoadRecordingResult {
        status: LoadRecordingStatus.Ok,
        found_version: replay_format_v1(),
        error_line: 0,
        error_field: 0,
        doc: doc,
    };
}

// Decode UTF-8 `.zrec` v1 bytes into a ReplayDocument.
// - Recognizes `ZUI_REPLAY_V1` header (line 1).
// - If header is `ZUI_REPLAY_V<other>` (with parsed version != 1 and != 0), returns a present
//   ReplayDocument with `format_version = <other>` so `compare_recordings` reports
//   `DiffStatus.IncompatibleFormat(1, <other>)`.
// - If header is unrecognized or malformed, sets `format_version = 999u32` so `compare_recordings`
//   cleanly reports `DiffStatus.IncompatibleFormat`.
pub fn decode_recording_v1(bytes: [u8]^, source_id: u64, source_gen: u64) -> ReplayDocument {
    return decode_recording_v1_checked(bytes, source_id, source_gen).doc;
}

// Save a ReplayDocument to disk in UTF-8 `.zrec` v1 format.
pub fn save_recording_file(path: [u8]^, doc: ReplayDocument^) -> bool {
    let encoded = encode_recording_v1(doc);
    return fs.write_bytes(path, encoded.as_slice()) match {
        .ok(_) => true,
        .err(_) => false,
    };
}

// Load a ReplayDocument from disk in UTF-8 `.zrec` v1 format with explicit load status.
pub fn load_recording_file_checked(path: [u8]^, source_id: u64, source_gen: u64) -> LoadRecordingResult {
    return fs.read_to_bytes(path) match {
        .ok(bytes) => decode_recording_v1_checked(bytes.as_slice(), source_id, source_gen),
        .err(_) => LoadRecordingResult {
            status: LoadRecordingStatus.MissingFile,
            found_version: 0u32,
            error_line: 0,
            error_field: 0,
            doc: ReplayDocument.empty_missing(),
        },
    };
}

// Load a ReplayDocument from disk in UTF-8 `.zrec` v1 format.
// Returns `ReplayDocument.empty_missing()` if the file does not exist or cannot be read
// so `compare_recordings` cleanly yields `DiffStatus.MissingRecording()`.
pub fn load_recording_file(path: [u8]^, source_id: u64, source_gen: u64) -> ReplayDocument {
    return load_recording_file_checked(path, source_id, source_gen).doc;
}

// Build a deterministic Chinese replay variant identical to `ReplayDocument.build_chinese_demo`
// EXCEPT diverging at `diff_step`:
// - `mutate_title == false`: diverges state_hash -> `DiffReason.StateHashMismatch`
// - `mutate_title == true`: diverges title while preserving state_hash -> `DiffReason.TitleMismatch`
pub fn build_chinese_variant_diff_at(
    source_id: u64,
    source_gen: u64,
    count: i64,
    diff_step: i64,
    mutate_title: bool,
) -> ReplayDocument {
    var doc = ReplayDocument.build_chinese_demo(source_id, source_gen, count);

    var name_buf: Vec<u8> = Vec.new();
    push_bytes(name_buf~, "中文回放候选录制-");
    if mutate_title {
        push_bytes(name_buf~, "标题偏差#");
    } else {
        push_bytes(name_buf~, "状态偏差#");
    }
    push_i64_decimal(name_buf~, diff_step);
    doc.recording_name = string_from_bytes_lossless(name_buf.as_slice());

    if diff_step >= 0 && diff_step < doc.events.len() {
        let old_hash = doc.events.at(diff_step).state_hash;
        let old_row_rev = doc.events.at(diff_step).row_rev;

        var dbuf: Vec<u8> = Vec.new();
        push_bytes(dbuf~, string.as_bytes(doc.events.at(diff_step).detail^));

        if mutate_title {
            var tbuf: Vec<u8> = Vec.new();
            push_bytes(tbuf~, string.as_bytes(doc.events.at(diff_step).title^));
            push_bytes(tbuf~, " [候选标题变更]");
            push_bytes(dbuf~, " [候选录制偏差: 标题文本变更]");

            doc.events.at_mut(diff_step).title = string_from_bytes_lossless(tbuf.as_slice());
            doc.events.at_mut(diff_step).detail = string_from_bytes_lossless(dbuf.as_slice());
            doc.events.at_mut(diff_step).has_diff = true;
            doc.events.at_mut(diff_step).row_rev = old_row_rev + 1u64;
        } else {
            push_bytes(dbuf~, " [候选录制偏差: 状态哈希分歧]");

            doc.events.at_mut(diff_step).state_hash = old_hash |^ 999983u64;
            doc.events.at_mut(diff_step).detail = string_from_bytes_lossless(dbuf.as_slice());
            doc.events.at_mut(diff_step).has_diff = true;
            doc.events.at_mut(diff_step).row_rev = old_row_rev + 1u64;
        }
        doc.doc_rev += 1u64;
    }

    return doc;
}

