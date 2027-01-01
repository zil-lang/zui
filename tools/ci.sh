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

if ! command -v python3 >/dev/null 2>&1; then
  echo "error: python3 is required for tools/verify_ci_tests.py" >&2
  exit 1
fi

echo "=== ZUI Continuous Integration ($("$ZIL" version)) ==="

# 1. Host CJK font preflight check (fail fast instead of masking missing CJK glyphs)
echo "--- Preflight Check: Real System CJK Font Availability ---"
RESOLVED_CJK_FONT=""
if [[ -n "${ZUI_CJK_FONT:-}" ]]; then
  if [[ -f "$ZUI_CJK_FONT" && -r "$ZUI_CJK_FONT" ]]; then
    RESOLVED_CJK_FONT="$ZUI_CJK_FONT"
  else
    echo "FAIL: ZUI_CJK_FONT is set to '$ZUI_CJK_FONT', but the file is missing or unreadable." >&2
    exit 1
  fi
else
  for candidate in \
    /usr/share/fonts/truetype/wqy/wqy-zenhei.ttc \
    /usr/share/fonts/wqy-zenhei/wqy-zenhei.ttc \
    /usr/share/fonts/wenquanyi/wqy-zenhei/wqy-zenhei.ttc \
    /usr/share/fonts/truetype/wqy/wqy-microhei.ttc \
    /usr/share/fonts/wqy-microhei/wqy-microhei.ttc \
    /usr/share/fonts/wenquanyi/wqy-microhei/wqy-microhei.ttc \
    /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc \
    /usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc \
    /usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc \
    /usr/share/fonts/noto-cjk/NotoSansCJK-Bold.ttc \
    /usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc \
    /usr/share/fonts/google-noto-cjk/NotoSansCJK-Bold.ttc \
    /usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc \
    /usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc \
    /usr/share/fonts/opentype/noto/NotoSansCJKsc-Regular.otf \
    /usr/share/fonts/noto-cjk/NotoSansCJKsc-Regular.otf \
    /usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc \
    /usr/share/fonts/opentype/adobe-source-han-sans/SourceHanSansSC-Regular.otf \
    /usr/share/fonts/adobe-source-han-sans/SourceHanSansSC-Regular.otf \
    /usr/share/fonts/adobe-source-han-sans/SourceHanSansCN-Regular.otf \
    /usr/share/fonts/OTF/SourceHanSansSC-Regular.otf \
    /usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf \
    /usr/share/fonts/truetype/droid/DroidSansFallback.ttf \
    /usr/share/fonts/droid/DroidSansFallbackFull.ttf \
    /usr/share/fonts/truetype/arphic/uming.ttc \
    /usr/share/fonts/truetype/arphic/ukai.ttc \
    /usr/share/fonts/cjkuni-uming/uming.ttc \
    /usr/share/fonts/opentype/unifont/unifont.otf \
    /usr/share/fonts/truetype/unifont/unifont.ttf
  do
    if [[ -f "$candidate" && -r "$candidate" ]]; then
      RESOLVED_CJK_FONT="$candidate"
      break
    fi
  done

  if [[ -z "$RESOLVED_CJK_FONT" ]] && command -v fc-list >/dev/null 2>&1; then
    while IFS= read -r fc_path; do
      fc_path="${fc_path%%:*}"
      if [[ -n "$fc_path" && -f "$fc_path" && -r "$fc_path" ]]; then
        RESOLVED_CJK_FONT="$fc_path"
        export ZUI_CJK_FONT="$fc_path"
        break
      fi
    done < <(fc-list :lang=zh file 2>/dev/null || true)
  fi
fi

if [[ -z "$RESOLVED_CJK_FONT" ]]; then
  echo "FAIL: No CJK font found on host." >&2
  echo "  Install a CJK font package (e.g. 'sudo apt-get install -y fonts-wqy-zenhei fonts-noto-cjk' or distro equivalent)" >&2
  echo "  or set ZUI_CJK_FONT=/path/to/cjk-font.ttc before running tools/ci.sh." >&2
  exit 1
fi
echo "PASS: CJK font available at $RESOLVED_CJK_FONT"

# 2. Strictly verified test execution across all 18 ZUI targets (immune to false-PASS returns)
python3 "$ROOT/tools/verify_ci_tests.py" \
  --zil "$ZIL" \
  --root "$ROOT" \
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

# 3. Architectural boundary check
echo "--- Architectural Boundary Check: no shared/linux/app dependency on zui_platform_win32 ---"
if rg -n "^\s*(import\s+zui_platform_win32|zui_platform_win32\s*=)" "$ROOT/packages" "$ROOT/apps/replay_inspector" --glob '!packages/zui_platform_win32/**'; then
  echo "FAIL: Forbidden dependency on zui_platform_win32 found outside win32 entry!" >&2
  exit 1
fi
echo "PASS: Shared, Linux, and Inspector packages are 100% independent of zui_platform_win32."

# 4. Portability check: zero hardcoded machine-specific home paths
echo "--- Portability Check: zero hardcoded machine-specific home paths ---"
FORBIDDEN_HOME="/home/""antigravity"
if rg -n --fixed-strings "$FORBIDDEN_HOME" "$ROOT" --glob '!.git/**'; then
  echo "FAIL: Hardcoded machine-specific path ($FORBIDDEN_HOME) found in repository!" >&2
  exit 1
fi
echo "PASS: Zero hardcoded machine-specific home paths found."

echo "=== ALL ZUI CHECKS PASSED ==="
