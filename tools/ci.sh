#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -z "${ZIL:-}" ]]; then
  if command -v zil >/dev/null 2>&1; then
    ZIL="$(command -v zil)"
  elif [[ -x "$ROOT/../zil/target/release/zil" ]]; then
    ZIL="$ROOT/../zil/target/release/zil"
  else
    echo "error: ZIL compiler not found; set ZIL=/path/to/zil or add zil to PATH" >&2
    exit 1
  fi
fi

if [[ ! -x "$ZIL" ]]; then
  echo "error: ZIL compiler not executable at $ZIL" >&2
  exit 1
fi

echo "=== ZUI Continuous Integration ($("$ZIL" version)) ==="

run_pkg() {
  local dir="$1"
  if [[ -f "$ROOT/$dir/Zil.toml" ]]; then
    echo "--- Testing $dir ---"
    "$ZIL" lock "$ROOT/$dir" >/dev/null
    "$ZIL" test "$ROOT/$dir"
  fi
}

for pkg in \
  packages/zui_abi \
  packages/zui_core \
  packages/zui_text \
  packages/zui_2d \
  packages/zui_gfx \
  packages/zui_style \
  packages/zui_host \
  packages/zui_data \
  packages/zui_controls \
  packages/zui_platform_linux \
  packages/zui_platform_win32 \
  packages/zui_timeline \
  packages/zui_ts_bridge \
  packages/zui_web_mobile \
  packages/zui_devtools \
  packages/zui_inspector_core \
  apps/replay_inspector \
  apps/inspector_win32
do
  run_pkg "$pkg"
done

echo "--- Architectural Boundary Check: no shared/linux/app dependency on zui_platform_win32 ---"
if rg -n "^\s*(import\s+zui_platform_win32|zui_platform_win32\s*=)" "$ROOT/packages" "$ROOT/apps/replay_inspector" --glob '!packages/zui_platform_win32/**'; then
  echo "FAIL: Forbidden dependency on zui_platform_win32 found outside win32 entry!" >&2
  exit 1
fi
echo "PASS: Shared, Linux, and Inspector packages are 100% independent of zui_platform_win32."
echo "=== ALL ZUI CHECKS PASSED ==="
