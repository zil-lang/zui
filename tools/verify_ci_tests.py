#!/usr/bin/env python3
"""
ZUI CI Test Runner & False-PASS Guard (`tools/verify_ci_tests.py`).

Compiler capability probing & dual-mode verification:
  Because both un-upgraded `zil 0.10.0 @ d1c6f781` and fixed `zil 0.10.0 >= 642460d5`
  (#333/#335) report the same `zil 0.10.0` version banner, this runner executes a fast
  startup capability probe (`probe_zil_test_capabilities`) on a tiny temporary ZIL
  package containing:
    - `pub fn test_probe_zero() -> i32 { return 0; }`
    - `pub fn test_probe_seven() -> i32 { return 7; }`
    - `#[test] fn test_probe_false() -> bool { return false; }`

  1. Primary mode: `structured_json` (fixed ZIL >= 642460d5 / #335):
     - Detected when `zil test --json` on the probe exits non-zero AND reports
       `passed == 1`, `total == 3`, with `test_probe_zero` passing and both
       `test_probe_seven` and `test_probe_false` failing.
     - Runs `zil test <pkg> --json` (plus `--test-timeout-ms` if provided).
     - Strictly validates:
         * process exit code == 0
         * valid JSON object payload
         * `payload["status"].lower() == "pass"`
         * `total > 0`, `passed == total`, `len(tests) == total`
         * zero top-level error diagnostics
         * EVERY test entry has `outcome.lower() == "pass"`,
           `compile_status == "Success"`, and zero error diagnostics
     - ZERO stdout log guessing: legitimate tests that print integers (e.g. `9`) or
       unterminated text (e.g. `ABC` without trailing newline) and return `0` pass
       cleanly.

  2. Fallback mode: `legacy_i32_stdout` (un-upgraded ZIL d1c6f781 only):
     - Emits an explicit warning recommending upgrade to ZIL >= 642460d5.
     - Runs `zil test <pkg>` capturing merged stdout+stderr and requires EVERY test
       to report `PASS` AND end with an explicit standalone integer line equal to `0`.
     - Any non-zero trailing integer OR missing integer line (such as an unverified
       legacy `bool` test) is rejected as FAIL / FALSE-PASS.

Offline & self-test modes:
  - `--parse-output <file>` verifies a captured human stdout+stderr log (legacy mode).
  - `--parse-json <file>` verifies a captured `zil test --json` payload (structured_json).
  - `--self-test` verifies both modes and edge cases (and runs live synthetic compiler
    tests when `--zil` is also provided).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple

MODE_STRUCTURED_JSON = "structured_json"
MODE_LEGACY_I32_STDOUT = "legacy_i32_stdout"

MARKER_RE = re.compile(
    r"^(PASS|FAIL)\s+(.+?)::([A-Za-z_][A-Za-z0-9_]*)(?:\s+\(([^)]+)\))?\s*$"
)
SUMMARY_RE = re.compile(r"^(\d+)/(\d+)\s+tests passed\s*$")
INT_LINE_RE = re.compile(r"^[+-]?\d+$")

PROBE_MANIFEST = """[package]
root = "lib.zil"
tests = ["test_probe.zil"]
"""

PROBE_LIB_ZIL = """pub fn probe_noop() -> i32 { return 0; }
"""

PROBE_TEST_ZIL = """pub fn test_probe_zero() -> i32 { return 0; }
pub fn test_probe_seven() -> i32 { return 7; }
#[test]
fn test_probe_false() -> bool { return false; }
"""


@dataclass
class TestCaseResult:
    source: str
    name: str
    reported_outcome: str
    verified_pass: bool
    false_pass_caught: bool = False
    return_value: Optional[int] = None
    reason: str = ""
    output_lines: List[str] = field(default_factory=list)


@dataclass
class PackageResult:
    pkg_label: str
    mode: str = MODE_STRUCTURED_JSON
    lock_ok: bool = True
    exit_code: int = 0
    reported_passed: Optional[int] = None
    reported_total: Optional[int] = None
    tests: List[TestCaseResult] = field(default_factory=list)
    errors: List[str] = field(default_factory=list)

    @property
    def total(self) -> int:
        if self.reported_total is not None and self.reported_total > len(self.tests):
            return self.reported_total
        return len(self.tests)

    @property
    def verified_passed(self) -> int:
        return sum(1 for t in self.tests if t.verified_pass)

    @property
    def false_passes_caught(self) -> int:
        return sum(1 for t in self.tests if t.false_pass_caught)

    @property
    def ok(self) -> bool:
        return (
            self.lock_ok
            and self.exit_code == 0
            and not self.errors
            and self.total > 0
            and self.verified_passed == self.total
        )


def _is_strict_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_error_diagnostic(diag: Any) -> bool:
    if not isinstance(diag, dict):
        return True
    severity = str(diag.get("severity") or diag.get("level") or "").strip().lower()
    if severity in ("warning", "warn", "note", "info", "help"):
        return False
    category = str(diag.get("category") or "").strip().lower()
    if category in ("warning", "warn", "note", "info", "help"):
        return False
    return True


def _extract_error_diagnostics(diagnostics: Any) -> Tuple[List[str], bool]:
    """Return (error_descriptions, malformed_flag)."""
    if diagnostics is None:
        return [], False
    if not isinstance(diagnostics, list):
        return [f"diagnostics field is not a list ({type(diagnostics).__name__})"], True
    errs: List[str] = []
    for diag in diagnostics:
        if _is_error_diagnostic(diag):
            if isinstance(diag, dict):
                code = str(diag.get("code") or diag.get("category") or "error")
                msg = str(diag.get("message") or diag)
                errs.append(f"{code}: {msg}")
            else:
                errs.append(str(diag))
    return errs, False


def probe_zil_test_capabilities(zil_bin: str) -> str:
    """Probe `zil_bin` to distinguish fixed `zil test --json` (>= 642460d5) from legacy `d1c6f781`."""
    try:
        with tempfile.TemporaryDirectory(prefix="zui_zil_probe_") as tmpdir:
            with open(os.path.join(tmpdir, "Zil.toml"), "w", encoding="utf-8") as fh:
                fh.write(PROBE_MANIFEST)
            with open(os.path.join(tmpdir, "lib.zil"), "w", encoding="utf-8") as fh:
                fh.write(PROBE_LIB_ZIL)
            with open(os.path.join(tmpdir, "test_probe.zil"), "w", encoding="utf-8") as fh:
                fh.write(PROBE_TEST_ZIL)

            lock_proc = subprocess.run(
                [zil_bin, "lock", tmpdir],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            if lock_proc.returncode != 0:
                return MODE_LEGACY_I32_STDOUT

            test_proc = subprocess.run(
                [zil_bin, "test", tmpdir, "--json"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            if test_proc.returncode == 0:
                return MODE_LEGACY_I32_STDOUT

            payload = json.loads(test_proc.stdout)
            if not isinstance(payload, dict):
                return MODE_LEGACY_I32_STDOUT

            passed = payload.get("passed")
            total = payload.get("total")
            tests = payload.get("tests")
            if (
                not _is_strict_int(passed)
                or not _is_strict_int(total)
                or passed != 1
                or total != 3
                or not isinstance(tests, list)
                or len(tests) != 3
            ):
                return MODE_LEGACY_I32_STDOUT

            by_name: Dict[str, Dict[str, Any]] = {}
            for item in tests:
                if isinstance(item, dict) and isinstance(item.get("name"), str):
                    by_name[item["name"]] = item

            zero_item = by_name.get("test_probe_zero")
            seven_item = by_name.get("test_probe_seven")
            false_item = by_name.get("test_probe_false")
            if not (zero_item and seven_item and false_item):
                return MODE_LEGACY_I32_STDOUT

            zero_ok = (
                str(zero_item.get("outcome", "")).lower() == "pass"
                and str(zero_item.get("compile_status", "")) == "Success"
            )
            seven_failed = (
                str(seven_item.get("outcome", "")).lower() != "pass"
                and str(seven_item.get("compile_status", "")) == "Success"
            )
            false_failed = (
                str(false_item.get("outcome", "")).lower() != "pass"
                and str(false_item.get("compile_status", "")) == "Success"
            )
            if zero_ok and seven_failed and false_failed:
                return MODE_STRUCTURED_JSON
    except (OSError, json.JSONDecodeError, ValueError):
        return MODE_LEGACY_I32_STDOUT

    return MODE_LEGACY_I32_STDOUT


def evaluate_legacy_test_output(
    source: str,
    name: str,
    reported_outcome: str,
    output_lines: List[str],
    marker_detail: str = "",
) -> TestCaseResult:
    """Strict legacy evaluator: requires PASS AND an explicit trailing integer line == 0."""
    outcome_norm = reported_outcome.upper()
    if outcome_norm != "PASS":
        detail_suffix = f" ({marker_detail})" if marker_detail else ""
        return TestCaseResult(
            source=source,
            name=name,
            reported_outcome=outcome_norm,
            verified_pass=False,
            false_pass_caught=False,
            reason=f"zil test reported {reported_outcome}{detail_suffix}",
            output_lines=list(output_lines),
        )

    non_empty = [ln.strip() for ln in output_lines if ln.strip() != ""]
    if not non_empty or not INT_LINE_RE.fullmatch(non_empty[-1]):
        return TestCaseResult(
            source=source,
            name=name,
            reported_outcome="PASS",
            verified_pass=False,
            false_pass_caught=True,
            return_value=None,
            reason=(
                "UNVERIFIABLE-PASS CAUGHT: legacy zil test reported PASS with no trailing "
                "integer return line (e.g. unverified bool test); upgrade ZIL to >= 642460d5"
            ),
            output_lines=list(output_lines),
        )

    ret_val = int(non_empty[-1])
    if ret_val != 0:
        return TestCaseResult(
            source=source,
            name=name,
            reported_outcome="PASS",
            verified_pass=False,
            false_pass_caught=True,
            return_value=ret_val,
            reason=(
                f"FALSE-PASS CAUGHT: legacy zil test reported PASS, "
                f"but test printed non-zero i32 return value {ret_val}"
            ),
            output_lines=list(output_lines),
        )

    return TestCaseResult(
        source=source,
        name=name,
        reported_outcome="PASS",
        verified_pass=True,
        false_pass_caught=False,
        return_value=0,
        reason="legacy-stdout=0",
        output_lines=list(output_lines),
    )


def parse_human_test_output(
    pkg_label: str,
    combined_output: str,
    exit_code: int,
) -> PackageResult:
    """Parse legacy human `zil test` merged stdout+stderr output."""
    res = PackageResult(
        pkg_label=pkg_label,
        mode=MODE_LEGACY_I32_STDOUT,
        exit_code=exit_code,
    )
    pending: List[str] = []

    for raw_line in combined_output.splitlines():
        line = raw_line.rstrip("\r\n")
        m_marker = MARKER_RE.match(line)
        if m_marker:
            outcome = m_marker.group(1)
            source = m_marker.group(2)
            name = m_marker.group(3)
            detail = m_marker.group(4) or ""
            res.tests.append(
                evaluate_legacy_test_output(source, name, outcome, pending, detail)
            )
            pending = []
            continue

        m_summary = SUMMARY_RE.match(line.strip())
        if m_summary:
            res.reported_passed = int(m_summary.group(1))
            res.reported_total = int(m_summary.group(2))
            pending = []
            continue

        pending.append(line)

    if res.reported_total is None:
        res.errors.append(
            "missing '<passed>/<total> tests passed' summary line from zil test"
        )
    else:
        if res.reported_total <= 0:
            res.errors.append("package reported 0 tests")
        if res.reported_passed != res.reported_total:
            res.errors.append(
                f"zil test summary reported {res.reported_passed}/{res.reported_total} passed"
            )
        if len(res.tests) != res.reported_total:
            res.errors.append(
                f"parsed {len(res.tests)} test markers, expected {res.reported_total} from summary"
            )

    if exit_code != 0:
        res.errors.append(f"zil test exited with non-zero code {exit_code}")

    return res


def parse_json_test_output(
    pkg_label: str,
    json_text: str,
    exit_code: int,
) -> PackageResult:
    """Strictly parse `zil test --json` output with ZERO stdout log guessing."""
    res = PackageResult(
        pkg_label=pkg_label,
        mode=MODE_STRUCTURED_JSON,
        exit_code=exit_code,
    )
    try:
        payload = json.loads(json_text)
    except json.JSONDecodeError as exc:
        res.errors.append(f"invalid JSON from zil test --json: {exc}")
        if exit_code != 0:
            res.errors.append(f"zil test exited with non-zero code {exit_code}")
        return res

    if not isinstance(payload, dict):
        res.errors.append(
            f"expected JSON object from zil test --json, got {type(payload).__name__}"
        )
        if exit_code != 0:
            res.errors.append(f"zil test exited with non-zero code {exit_code}")
        return res

    top_diag_errs, top_diag_malformed = _extract_error_diagnostics(
        payload.get("diagnostics")
    )
    if top_diag_malformed:
        res.errors.append("malformed top-level 'diagnostics' field in JSON report")
    elif top_diag_errs:
        res.errors.append(
            f"top-level error diagnostics ({len(top_diag_errs)}): {'; '.join(top_diag_errs[:3])}"
        )

    status = str(payload.get("status", ""))
    passed = payload.get("passed")
    total = payload.get("total")
    tests = payload.get("tests")

    if not _is_strict_int(passed):
        res.errors.append("JSON report missing integer 'passed' field")
    else:
        res.reported_passed = passed

    if not _is_strict_int(total):
        res.errors.append("JSON report missing integer 'total' field")
    else:
        res.reported_total = total

    if not isinstance(tests, list):
        res.errors.append("JSON report missing 'tests' list")
        if status.lower() != "pass":
            res.errors.append(f"JSON status was {status!r}, expected 'pass'")
        if exit_code != 0:
            res.errors.append(f"zil test exited with non-zero code {exit_code}")
        return res

    for idx, item in enumerate(tests):
        if not isinstance(item, dict):
            res.errors.append(f"malformed test entry at index {idx} in JSON report")
            continue

        source = str(item.get("source", "<unknown>"))
        name = str(item.get("name", f"<test_{idx}>"))
        outcome = str(item.get("outcome", ""))
        compile_status = str(item.get("compile_status", ""))
        diag_errs, diag_malformed = _extract_error_diagnostics(item.get("diagnostics"))

        fail_reasons: List[str] = []
        if outcome.lower() != "pass":
            fail_reasons.append(f"outcome={outcome!r}")
        if compile_status != "Success":
            fail_reasons.append(f"compile_status={compile_status!r}")
        if diag_malformed:
            fail_reasons.append("malformed diagnostics")
        elif diag_errs:
            fail_reasons.append(
                f"{len(diag_errs)} error diagnostic(s): {'; '.join(diag_errs[:3])}"
            )

        if fail_reasons:
            res.tests.append(
                TestCaseResult(
                    source=source,
                    name=name,
                    reported_outcome=outcome.upper() if outcome else "UNKNOWN",
                    verified_pass=False,
                    false_pass_caught=False,
                    reason=", ".join(fail_reasons),
                    output_lines=diag_errs,
                )
            )
        else:
            res.tests.append(
                TestCaseResult(
                    source=source,
                    name=name,
                    reported_outcome="PASS",
                    verified_pass=True,
                    false_pass_caught=False,
                    return_value=0,
                    reason="json:pass",
                )
            )

    if status.lower() != "pass":
        res.errors.append(f"JSON status was {status!r}, expected 'pass'")
    if res.reported_total is not None:
        if res.reported_total <= 0:
            res.errors.append("package reported 0 tests")
        if res.reported_passed != res.reported_total:
            res.errors.append(
                f"JSON summary reported {res.reported_passed}/{res.reported_total} passed"
            )
        if len(tests) != res.reported_total:
            res.errors.append(
                f"JSON 'tests' length ({len(tests)}) does not match 'total' ({res.reported_total})"
            )
    if exit_code != 0:
        res.errors.append(f"zil test exited with non-zero code {exit_code}")

    return res


def run_package(
    zil: str,
    pkg_dir: str,
    pkg_label: str,
    timeout_ms: Optional[int],
    mode: str = MODE_STRUCTURED_JSON,
) -> PackageResult:
    if not os.path.isfile(os.path.join(pkg_dir, "Zil.toml")):
        res = PackageResult(pkg_label=pkg_label, mode=mode, lock_ok=False, exit_code=1)
        res.errors.append(f"missing Zil.toml in {pkg_dir}")
        return res

    lock_proc = subprocess.run(
        [zil, "lock", pkg_dir],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
    )
    if lock_proc.returncode != 0:
        res = PackageResult(
            pkg_label=pkg_label,
            mode=mode,
            lock_ok=False,
            exit_code=lock_proc.returncode,
        )
        res.errors.append(
            f"zil lock failed (exit {lock_proc.returncode}): {lock_proc.stdout.strip()}"
        )
        return res

    cmd = [zil, "test", pkg_dir]
    if timeout_ms is not None:
        cmd.extend(["--test-timeout-ms", str(timeout_ms)])

    if mode == MODE_STRUCTURED_JSON:
        cmd.append("--json")
        test_proc = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
        res = parse_json_test_output(pkg_label, test_proc.stdout, test_proc.returncode)
        if not res.ok and test_proc.stderr.strip():
            res.errors.append(f"zil test stderr: {test_proc.stderr.strip()}")
        return res

    test_proc = subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
    )
    return parse_human_test_output(pkg_label, test_proc.stdout, test_proc.returncode)


def print_package_details(res: PackageResult, verbose: bool) -> None:
    print(f"--- Testing {res.pkg_label} [{res.mode}] ---", flush=True)
    for tc in res.tests:
        if tc.verified_pass:
            if verbose:
                print(f"  PASS [{tc.reason}] {tc.name}", flush=True)
        else:
            tag = "FALSE-PASS" if tc.false_pass_caught else "FAIL"
            print(
                f"  {tag} {tc.source}::{tc.name} — {tc.reason}",
                file=sys.stderr,
                flush=True,
            )
            if tc.output_lines:
                for ln in tc.output_lines[-20:]:
                    print(f"      | {ln}", file=sys.stderr, flush=True)
    for err in res.errors:
        print(f"  ERROR [{res.pkg_label}]: {err}", file=sys.stderr, flush=True)
    status = "PASS" if res.ok else "FAIL"
    label = (
        "verified pass"
        if res.mode == MODE_STRUCTURED_JSON
        else "verified zero-return"
    )
    print(
        f"  => {status}: {res.verified_passed}/{res.total} {label}"
        + (
            f" ({res.false_passes_caught} false-PASS caught!)"
            if res.false_passes_caught
            else ""
        ),
        flush=True,
    )


def print_summary_table(results: List[PackageResult]) -> Tuple[int, int, int]:
    print("")
    print("=== ZUI Verified Test Summary ===")
    header = f"{'Package':<32} {'Verified / Total':>16}  {'False-PASS':>10}  {'Status':<6}"
    print(header)
    print("-" * len(header))
    grand_verified = 0
    grand_total = 0
    grand_false_pass = 0
    for r in results:
        grand_verified += r.verified_passed
        grand_total += r.total
        grand_false_pass += r.false_passes_caught
        ratio = f"{r.verified_passed} / {r.total}"
        status = "PASS" if r.ok else "FAIL"
        print(f"{r.pkg_label:<32} {ratio:>16}  {r.false_passes_caught:>10}  {status:<6}")
    print("-" * len(header))
    grand_ratio = f"{grand_verified} / {grand_total}"
    all_ok = all(r.ok for r in results) and len(results) > 0
    print(
        f"{'GRAND TOTAL':<32} {grand_ratio:>16}  {grand_false_pass:>10}  "
        f"{'PASS' if all_ok else 'FAIL':<6}"
    )
    return grand_verified, grand_total, grand_false_pass


def _make_temp_pkg(tmpdir: str, test_zil: str) -> str:
    os.makedirs(tmpdir, exist_ok=True)
    with open(os.path.join(tmpdir, "Zil.toml"), "w", encoding="utf-8") as fh:
        fh.write(PROBE_MANIFEST)
    with open(os.path.join(tmpdir, "lib.zil"), "w", encoding="utf-8") as fh:
        fh.write(PROBE_LIB_ZIL)
    with open(os.path.join(tmpdir, "test_probe.zil"), "w", encoding="utf-8") as fh:
        fh.write(test_zil)
    return tmpdir


def run_self_test(zil_bin: Optional[str] = None) -> int:
    """Verify both `structured_json` and `legacy_i32_stdout` modes & edge cases."""
    failures: List[str] = []

    def check(cond: bool, desc: str) -> None:
        if cond:
            print(f"  [OK]   {desc}")
        else:
            print(f"  [FAIL] {desc}", file=sys.stderr)
            failures.append(desc)

    print("=== verify_ci_tests.py Self-Test (Parser & Verifier Unit Cases) ===")

    # 1. structured_json: clean pass, including stdout with '9' and 'ABC' (ZERO log guessing!)
    json_pass_noisy = json.dumps(
        {
            "status": "Pass",
            "passed": 2,
            "total": 2,
            "tests": [
                {
                    "source": "t.zil",
                    "name": "test_print_nine_zero",
                    "outcome": "pass",
                    "compile_status": "Success",
                    "diagnostics": [],
                    "stdout": "9\n",
                },
                {
                    "source": "t.zil",
                    "name": "test_print_abc_no_nl",
                    "outcome": "pass",
                    "compile_status": "Success",
                    "diagnostics": [],
                    "stdout": "ABC",
                },
            ],
        }
    )
    r = parse_json_test_output("json_pass_noisy", json_pass_noisy, 0)
    check(r.ok and r.verified_passed == 2 and r.total == 2, "structured_json: passes with stdout='9' and 'ABC' (no stdout guessing)")

    # 2. structured_json: non-zero process exit code must fail even if JSON claims Pass
    r = parse_json_test_output("json_nonzero_rc", json_pass_noisy, 1)
    check(not r.ok, "structured_json: rejects non-zero process exit code")

    # 3. structured_json: exit:7 / exit:1 outcome must fail
    json_fail_exit = json.dumps(
        {
            "status": "Fail",
            "passed": 1,
            "total": 3,
            "tests": [
                {"source": "t.zil", "name": "t0", "outcome": "pass", "compile_status": "Success", "diagnostics": []},
                {"source": "t.zil", "name": "t7", "outcome": "exit:7", "compile_status": "Success", "diagnostics": []},
                {"source": "t.zil", "name": "tf", "outcome": "exit:1", "compile_status": "Success", "diagnostics": []},
            ],
        }
    )
    r = parse_json_test_output("json_fail_exit", json_fail_exit, 1)
    check(not r.ok and r.verified_passed == 1 and r.total == 3, "structured_json: rejects exit:7 and exit:1 failures")

    # 4. structured_json: non-Success compile_status must fail
    json_bad_compile = json.dumps(
        {
            "status": "Pass",
            "passed": 1,
            "total": 1,
            "tests": [
                {"source": "t.zil", "name": "t0", "outcome": "pass", "compile_status": "SafeReject", "diagnostics": []},
            ],
        }
    )
    r = parse_json_test_output("json_bad_compile", json_bad_compile, 0)
    check(not r.ok, "structured_json: rejects compile_status != 'Success'")

    # 5. structured_json: non-empty error diagnostics must fail
    json_with_err_diag = json.dumps(
        {
            "status": "Pass",
            "passed": 1,
            "total": 1,
            "tests": [
                {
                    "source": "t.zil",
                    "name": "t0",
                    "outcome": "pass",
                    "compile_status": "Success",
                    "diagnostics": [{"category": "SafeReject", "code": "E-VERIFY", "message": "failed"}],
                },
            ],
        }
    )
    r = parse_json_test_output("json_err_diag", json_with_err_diag, 0)
    check(not r.ok, "structured_json: rejects test with error diagnostics")

    # 6. structured_json: len(tests) != total or total == 0 must fail
    json_zero_tests = json.dumps({"status": "Pass", "passed": 0, "total": 0, "tests": []})
    check(not parse_json_test_output("json_zero", json_zero_tests, 0).ok, "structured_json: rejects total == 0")

    json_len_mismatch = json.dumps(
        {
            "status": "Pass",
            "passed": 2,
            "total": 2,
            "tests": [
                {"source": "t.zil", "name": "t0", "outcome": "pass", "compile_status": "Success", "diagnostics": []},
            ],
        }
    )
    check(not parse_json_test_output("json_len_mismatch", json_len_mismatch, 0).ok, "structured_json: rejects len(tests) != total")

    # 7. legacy_i32_stdout: explicit trailing 0 passes
    legacy_ok = "0\nPASS t.zil::test_zero\n1/1 tests passed\n"
    r = parse_human_test_output("legacy_ok", legacy_ok, 0)
    check(r.ok and r.verified_passed == 1 and r.false_passes_caught == 0, "legacy_i32_stdout: accepts explicit trailing 0")

    # 8. legacy_i32_stdout: trailing 7 and 256 caught as false-PASS
    legacy_bad_int = "7\nPASS t.zil::test_seven\n256\nPASS t.zil::test_256\n2/2 tests passed\n"
    r = parse_human_test_output("legacy_bad_int", legacy_bad_int, 0)
    check(not r.ok and r.verified_passed == 0 and r.false_passes_caught == 2, "legacy_i32_stdout: catches non-zero 7 and 256 false-PASS")

    # 9. legacy_i32_stdout: missing integer line (e.g. legacy bool test) MUST FAIL
    legacy_bool_false = "0\nPASS t.zil::test_zero\nPASS t.zil::test_bool_false\n2/2 tests passed\n"
    r = parse_human_test_output("legacy_bool_false", legacy_bool_false, 0)
    check(not r.ok and r.verified_passed == 1 and r.false_passes_caught == 1, "legacy_i32_stdout: rejects missing integer line (unverifiable bool test)")

    # 10. legacy_i32_stdout: non-integer text without trailing 0 MUST FAIL
    legacy_non_int = "hello world\nPASS t.zil::test_text\n1/1 tests passed\n"
    r = parse_human_test_output("legacy_non_int", legacy_non_int, 0)
    check(not r.ok and r.false_passes_caught == 1, "legacy_i32_stdout: rejects non-integer stdout without trailing 0")

    if zil_bin:
        print(f"=== verify_ci_tests.py Live Compiler Self-Test ({zil_bin}) ===")
        detected_mode = probe_zil_test_capabilities(zil_bin)
        print(f"  Probed mode: {detected_mode}")

        with tempfile.TemporaryDirectory(prefix="zui_selftest_") as base:
            if detected_mode == MODE_STRUCTURED_JSON:
                pkg_pass = _make_temp_pkg(
                    os.path.join(base, "pass_noisy"),
                    """extern "C" fn putchar(c: i32) -> i32;

pub fn test_print_nine_zero() -> i32 {
    trust {
        let _ = putchar(57);
        let _ = putchar(10);
    }
    return 0;
}

pub fn test_print_abc_no_nl_zero() -> i32 {
    trust {
        let _ = putchar(65);
        let _ = putchar(66);
        let _ = putchar(67);
    }
    return 0;
}

#[test]
fn test_bool_true() -> bool {
    return true;
}
""",
                )
                r = run_package(zil_bin, pkg_pass, "live_pass_noisy", None, detected_mode)
                check(
                    r.ok and r.verified_passed == 3 and r.total == 3,
                    "live structured_json: printing '9', printing 'ABC' (no newline), and bool true ALL PASS",
                )
            else:
                pkg_pass = _make_temp_pkg(
                    os.path.join(base, "pass_legacy"),
                    "pub fn test_ok_zero() -> i32 { return 0; }\n",
                )
                r = run_package(zil_bin, pkg_pass, "live_pass_legacy", None, detected_mode)
                check(
                    r.ok and r.verified_passed == 1 and r.total == 1,
                    "live legacy_i32_stdout: i32 return 0 PASSES",
                )

            for case_name, src in [
                ("ret_7", "pub fn test_ret_7() -> i32 { return 7; }\n"),
                ("ret_256", "pub fn test_ret_256() -> i32 { return 256; }\n"),
                ("bool_false", "#[test]\nfn test_bool_false() -> bool { return false; }\n"),
            ]:
                pkg_fail = _make_temp_pkg(os.path.join(base, f"fail_{case_name}"), src)
                r = run_package(zil_bin, pkg_fail, f"live_fail_{case_name}", None, detected_mode)
                check(
                    not r.ok and r.verified_passed == 0,
                    f"live {detected_mode}: {case_name} FAILS",
                )

    if failures:
        print(f"SELF-TEST FAILED ({len(failures)} failure(s))", file=sys.stderr)
        return 1
    print("SELF-TEST PASSED")
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run and strictly verify ZIL test suites with capability-probed JSON / legacy fallback."
    )
    parser.add_argument("--zil", help="Path to the zil compiler binary")
    parser.add_argument(
        "--root",
        default=".",
        help="Workspace root directory for relative package paths",
    )
    parser.add_argument(
        "--test-timeout-ms",
        type=int,
        default=None,
        help="Optional per-test timeout (ms)",
    )
    parser.add_argument(
        "--verbose", action="store_true", help="Print every passing test case"
    )
    parser.add_argument(
        "--parse-output",
        help="Offline mode: verify a captured merged stdout+stderr log file (legacy_i32_stdout)",
    )
    parser.add_argument(
        "--parse-json",
        help="Offline mode: verify a captured zil test --json file (structured_json)",
    )
    parser.add_argument(
        "--exit-code",
        type=int,
        default=0,
        help="Simulated exit code for offline --parse-* modes",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in verification self-tests (and live compiler checks if --zil is given)",
    )
    parser.add_argument("packages", nargs="*", help="Package directories to test")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test(args.zil)

    if args.parse_output:
        with open(args.parse_output, "r", encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        label = args.packages[0] if args.packages else os.path.basename(args.parse_output)
        res = parse_human_test_output(label, text, args.exit_code)
        print_package_details(res, args.verbose)
        print_summary_table([res])
        return 0 if res.ok else 1

    if args.parse_json:
        with open(args.parse_json, "r", encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        label = args.packages[0] if args.packages else os.path.basename(args.parse_json)
        res = parse_json_test_output(label, text, args.exit_code)
        print_package_details(res, args.verbose)
        print_summary_table([res])
        return 0 if res.ok else 1

    if not args.zil:
        print("error: --zil is required when running live packages", file=sys.stderr)
        return 2
    if not args.packages:
        print("error: at least one package directory is required", file=sys.stderr)
        return 2

    mode = probe_zil_test_capabilities(args.zil)
    if mode == MODE_STRUCTURED_JSON:
        print(
            "--- ZIL Test Runner Capability Probe: structured_json (fixed zil test --json) ---",
            flush=True,
        )
    else:
        print(
            "WARNING: ZIL Test Runner Capability Probe fell back to 'legacy_i32_stdout' mode.\n"
            "  The active compiler does not report non-zero i32/bool test failures via `zil test --json`.\n"
            "  Every test must emit an explicit trailing `0` return line (unverified bool tests will FAIL).\n"
            "  Recommendation: upgrade ZIL to commit >= 642460d5 (#333/#335).",
            file=sys.stderr,
            flush=True,
        )

    root = os.path.abspath(args.root)
    results: List[PackageResult] = []
    for pkg in args.packages:
        pkg_dir = pkg if os.path.isabs(pkg) else os.path.join(root, pkg)
        res = run_package(args.zil, pkg_dir, pkg, args.test_timeout_ms, mode)
        print_package_details(res, args.verbose)
        results.append(res)

    print_summary_table(results)
    if all(r.ok for r in results):
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
