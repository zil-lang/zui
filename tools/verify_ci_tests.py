#!/usr/bin/env python3
"""
ZUI CI Test Runner & False-PASS Guard (`tools/verify_ci_tests.py`).

Why this verifier exists:
  In `zil 0.10.0 @ d1c6f781`, `zil test` has two behaviors that can mask failures:
    1. Compiled `i32` test functions print their return value (e.g. `0` or `4`) to
       stdout and exit with process exit code `0`, so `zil test` reports `PASS`
       even when a test returned non-zero (e.g. `4`)!
    2. `zil test --json` redirects child stdout/stderr to `Stdio::null()` and omits
       child stdout from the JSON report, making non-zero `i32` return values
       invisible in `--json` mode on `zil 0.10.0 @ d1c6f781`.

  To be 100% immune to false-PASS results on BOTH current `zil 0.10.0` AND future
  fixed `zil test` (where `i32` return values become real process exit codes and
  stdout may either print `0` or be empty):
    - We run `zil lock <pkg>` and `zil test <pkg>` capturing merged stdout+stderr
      (`stderr=subprocess.STDOUT`), relying on `zil test`'s strict per-test barrier
      (child exits & flushes stdout/stderr before `zil test` prints `PASS/FAIL`).
    - For EVERY test case we enforce:
        1. `zil test` reported `PASS` (no compile error, timeout, signal, or non-zero exit).
        2. If the test's captured output ends with a standalone integer line (the
           `i32` return value printed by `zil 0.10.0`), that integer MUST be `0`.
           Any non-zero integer (e.g. `4`, `7`, `-1`, `256`) FAILS the test even if
           `zil test` mistakenly printed `PASS`.
        3. The package summary `<passed>/<total> tests passed` matches `passed == total`,
           `total > 0`, `len(parsed_tests) == total`, and `zil test` exited with `0`.
    - Also supports `--parse-output <file>` (for offline/unit testing of the parser)
      and `--parse-json <file>` (for future `zil test --json` schemas that carry
      per-test `stdout`/`exit_code`).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from typing import List, Optional, Tuple

MARKER_RE = re.compile(r"^(PASS|FAIL)\s+(.+?)::([A-Za-z_][A-Za-z0-9_]*)\s*$")
SUMMARY_RE = re.compile(r"^(\d+)/(\d+)\s+tests passed\s*$")
INT_LINE_RE = re.compile(r"^[+-]?\d+$")


@dataclass
class TestCaseResult:
    source: str
    name: str
    reported_outcome: str  # "PASS" or "FAIL"
    verified_pass: bool
    false_pass_caught: bool = False
    return_value: Optional[int] = None
    reason: str = ""
    output_lines: List[str] = field(default_factory=list)


@dataclass
class PackageResult:
    pkg_label: str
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


def evaluate_test_output(
    source: str,
    name: str,
    reported_outcome: str,
    output_lines: List[str],
) -> TestCaseResult:
    outcome_norm = reported_outcome.upper()
    if outcome_norm != "PASS":
        return TestCaseResult(
            source=source,
            name=name,
            reported_outcome=outcome_norm,
            verified_pass=False,
            false_pass_caught=False,
            reason=f"zil test reported {reported_outcome}",
            output_lines=list(output_lines),
        )

    non_empty = [ln.strip() for ln in output_lines if ln.strip() != ""]
    if non_empty and INT_LINE_RE.fullmatch(non_empty[-1]):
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
                    f"FALSE-PASS CAUGHT: zil test reported PASS, "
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
            reason="stdout=0",
            output_lines=list(output_lines),
        )

    # Future fixed `zil test`: process exited 0 without printing a trailing integer.
    return TestCaseResult(
        source=source,
        name=name,
        reported_outcome="PASS",
        verified_pass=True,
        false_pass_caught=False,
        return_value=0,
        reason="exit=0" if not non_empty else "exit=0(logs)",
        output_lines=list(output_lines),
    )


def parse_human_test_output(
    pkg_label: str,
    combined_output: str,
    exit_code: int,
) -> PackageResult:
    res = PackageResult(pkg_label=pkg_label, exit_code=exit_code)
    pending: List[str] = []

    for raw_line in combined_output.splitlines():
        line = raw_line.rstrip("\r\n")
        m_marker = MARKER_RE.match(line)
        if m_marker:
            outcome, source, name = m_marker.group(1), m_marker.group(2), m_marker.group(3)
            res.tests.append(evaluate_test_output(source, name, outcome, pending))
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
        res.errors.append("missing '<passed>/<total> tests passed' summary line from zil test")
    else:
        if res.reported_total == 0:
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
    res = PackageResult(pkg_label=pkg_label, exit_code=exit_code)
    try:
        payload = json.loads(json_text)
    except json.JSONDecodeError as exc:
        res.errors.append(f"invalid JSON from zil test --json: {exc}")
        return res

    status = str(payload.get("status", ""))
    passed = payload.get("passed")
    total = payload.get("total")
    tests = payload.get("tests")

    if not isinstance(tests, list):
        res.errors.append("JSON report missing 'tests' list")
        return res

    res.reported_passed = int(passed) if isinstance(passed, int) else None
    res.reported_total = int(total) if isinstance(total, int) else len(tests)

    for item in tests:
        if not isinstance(item, dict):
            res.errors.append("malformed test entry in JSON report")
            continue
        source = str(item.get("source", "<unknown>"))
        name = str(item.get("name", "<unknown>"))
        outcome = str(item.get("outcome", "fail"))
        compile_status = str(item.get("compile_status", "Success"))
        stdout_text = item.get("stdout")
        lines = stdout_text.splitlines() if isinstance(stdout_text, str) else []
        if outcome.lower() != "pass" or compile_status != "Success":
            tc = TestCaseResult(
                source=source,
                name=name,
                reported_outcome=outcome.upper(),
                verified_pass=False,
                reason=f"outcome={outcome}, compile_status={compile_status}",
                output_lines=lines,
            )
        else:
            tc = evaluate_test_output(source, name, "PASS", lines)
        res.tests.append(tc)

    if status != "Pass":
        res.errors.append(f"JSON status was {status!r}, expected 'Pass'")
    if res.reported_total == 0:
        res.errors.append("package reported 0 tests")
    if res.reported_passed != res.reported_total:
        res.errors.append(
            f"JSON summary reported {res.reported_passed}/{res.reported_total} passed"
        )
    if exit_code != 0:
        res.errors.append(f"zil test exited with non-zero code {exit_code}")

    return res


def run_package(zil: str, pkg_dir: str, pkg_label: str, timeout_ms: Optional[int]) -> PackageResult:
    if not os.path.isfile(os.path.join(pkg_dir, "Zil.toml")):
        res = PackageResult(pkg_label=pkg_label, lock_ok=False, exit_code=1)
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
        res = PackageResult(pkg_label=pkg_label, lock_ok=False, exit_code=lock_proc.returncode)
        res.errors.append(f"zil lock failed (exit {lock_proc.returncode}): {lock_proc.stdout.strip()}")
        return res

    cmd = [zil, "test", pkg_dir]
    if timeout_ms is not None:
        cmd.extend(["--test-timeout-ms", str(timeout_ms)])

    test_proc = subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
    )
    return parse_human_test_output(pkg_label, test_proc.stdout, test_proc.returncode)


def print_package_details(res: PackageResult, verbose: bool) -> None:
    print(f"--- Testing {res.pkg_label} ---", flush=True)
    for tc in res.tests:
        if tc.verified_pass:
            if verbose:
                print(f"  PASS [{tc.reason}] {tc.name}", flush=True)
        else:
            tag = "FALSE-PASS" if tc.false_pass_caught else "FAIL"
            print(f"  {tag} {tc.source}::{tc.name} — {tc.reason}", file=sys.stderr, flush=True)
            if tc.output_lines:
                for ln in tc.output_lines[-20:]:
                    print(f"      | {ln}", file=sys.stderr, flush=True)
    for err in res.errors:
        print(f"  ERROR [{res.pkg_label}]: {err}", file=sys.stderr, flush=True)
    status = "PASS" if res.ok else "FAIL"
    print(
        f"  => {status}: {res.verified_passed}/{res.total} verified zero-return"
        + (f" ({res.false_passes_caught} false-PASS caught!)" if res.false_passes_caught else ""),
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


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run and strictly verify ZIL test suites against false-PASS return values."
    )
    parser.add_argument("--zil", help="Path to the zil compiler binary")
    parser.add_argument("--root", default=".", help="Workspace root directory for relative package paths")
    parser.add_argument("--test-timeout-ms", type=int, default=None, help="Optional per-test timeout (ms)")
    parser.add_argument("--verbose", action="store_true", help="Print every passing test case")
    parser.add_argument(
        "--parse-output",
        help="Offline mode: verify a captured merged stdout+stderr log file instead of invoking zil",
    )
    parser.add_argument(
        "--parse-json",
        help="Offline mode: verify a captured zil test --json file instead of invoking zil",
    )
    parser.add_argument("--exit-code", type=int, default=0, help="Simulated exit code for offline --parse-* modes")
    parser.add_argument("packages", nargs="*", help="Package directories to test")
    args = parser.parse_args(argv)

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

    root = os.path.abspath(args.root)
    results: List[PackageResult] = []
    for pkg in args.packages:
        pkg_dir = pkg if os.path.isabs(pkg) else os.path.join(root, pkg)
        res = run_package(args.zil, pkg_dir, pkg, args.test_timeout_ms)
        print_package_details(res, args.verbose)
        results.append(res)

    print_summary_table(results)
    if all(r.ok for r in results):
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
