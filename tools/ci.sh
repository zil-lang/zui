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

if ! command -v rg >/dev/null 2>&1; then
  echo "error: rg (ripgrep) is required for boundary and portability checks" >&2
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

# 2. Strictly verified test execution across all 20 ZUI targets (immune to false-PASS returns)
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
  packages/zui_settings_panel \
  packages/zui_platform_linux \
  packages/zui_platform_win32 \
  packages/zui_timeline \
  packages/zui_ts_bridge \
  packages/zui_web_mobile \
  packages/zui_devtools \
  packages/zui_inspector_core \
  apps/replay_inspector \
  apps/inspector_win32 \
  apps/ts_native_host

# 2b. Workstream W5: Same-source TypeScript dual-target parity (In-memory DOM model + Real Chrome DOM + Zero-WebView Native ZUI)
if [[ -f "$ROOT/tools/ts_dual_target/verify_dual_target.mjs" ]]; then
  echo "--- W5 Same-Source TypeScript Dual-Target Parity Check ---"
  if command -v node >/dev/null 2>&1; then
    NODE_VER="$(node -v 2>/dev/null || true)"
    NODE_MAJOR="${NODE_VER#v}"
    NODE_MAJOR="${NODE_MAJOR%%.*}"
    if [[ "$NODE_MAJOR" =~ ^[0-9]+$ ]] && (( NODE_MAJOR >= 22 )); then
      W5_EXTRA_ARGS=()
      if [[ -x "/usr/bin/google-chrome" ]] || command -v google-chrome >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 || command -v chromium-browser >/dev/null 2>&1; then
        W5_EXTRA_ARGS+=("--require-browser")
      fi
      ZIL="$ZIL" node --experimental-strip-types "$ROOT/tools/ts_dual_target/verify_dual_target.mjs" "${W5_EXTRA_ARGS[@]}"
    else
      echo "SKIP: W5 dual-target TS runner requires Node.js >= 22 (found '${NODE_VER:-unknown}'); apps/ts_native_host ZIL tests already passed above."
    fi
  else
    echo "SKIP: node not found on PATH; apps/ts_native_host ZIL tests already passed above."
  fi
fi

# 3. Architectural boundary check
echo "--- Architectural Boundary Check: no shared/linux/app dependency on zui_platform_win32 ---"
if (cd "$ROOT" && rg -n "^\s*(import\s+zui_platform_win32|zui_platform_win32\s*=)" packages apps --glob '!packages/zui_platform_win32/**' --glob '!apps/inspector_win32*/**'); then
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

# 5. Win64 cross-check & COFF symbol purity gate
NM_BIN=""
if command -v llvm-nm >/dev/null 2>&1; then
  NM_BIN="$(command -v llvm-nm)"
elif command -v nm >/dev/null 2>&1; then
  NM_BIN="$(command -v nm)"
fi

WIN64_TMPDIRS=()
cleanup_win64_tmpdirs() {
  local d
  for d in "${WIN64_TMPDIRS[@]:-}"; do
    if [[ -n "$d" && -d "$d" ]]; then
      rm -rf "$d"
    fi
  done
}
trap cleanup_win64_tmpdirs EXIT

verify_win64_target() {
  local target_rel="$1"
  shift
  local required_syms=("$@")
  local target_dir="$ROOT/$target_rel"

  echo "--- Win64 Cross-Check & COFF Symbol Purity Gate ($target_rel) ---"
  "$ZIL" lock "$target_dir" >/dev/null
  "$ZIL" check "$target_dir" --target win64

  if command -v clang >/dev/null 2>&1 && [[ -n "$NM_BIN" ]]; then
    local win64_tmpdir
    win64_tmpdir="$(mktemp -d)"
    WIN64_TMPDIRS+=("$win64_tmpdir")

    # On Linux hosts without Windows CRT/SDK libraries, the final link step is expected to fail
    # after LLVM IR emission; verify that at least one *.ll unit is emitted and compiles cleanly
    # to x86_64 Windows COFF with zero Linux dynamic-loader symbols (and all required Win32 imports).
    "$ZIL" build "$target_dir" --target win64 \
      --emit-dir "$win64_tmpdir" -o "$win64_tmpdir/app.exe" \
      >"$win64_tmpdir/win64_build.log" 2>&1 || true

    shopt -s nullglob
    local win64_ll_files=("$win64_tmpdir"/*.ll)
    shopt -u nullglob

    if [[ ${#win64_ll_files[@]} -eq 0 ]]; then
      echo "FAIL: zil build $target_rel --target win64 did not emit any LLVM IR (*.ll)!" >&2
      cat "$win64_tmpdir/win64_build.log" >&2
      exit 1
    fi

    local all_syms_file="$win64_tmpdir/all_syms.txt"
    : > "$all_syms_file"
    local ll_file obj_file sym_file leaked_syms
    for ll_file in "${win64_ll_files[@]}"; do
      obj_file="${ll_file%.ll}.obj"
      sym_file="${ll_file%.ll}.syms"
      clang -c -target x86_64-pc-windows-msvc "$ll_file" -o "$obj_file"
      "$NM_BIN" "$obj_file" > "$sym_file"
      if [[ ! -s "$sym_file" ]]; then
        echo "FAIL: $NM_BIN returned empty symbol table for $(basename "$obj_file")!" >&2
        exit 1
      fi
      leaked_syms="$(grep -E '(^|[^A-Za-z0-9_])(__imp_)?(dlopen|dlsym|dlclose)($|[^A-Za-z0-9_])' "$sym_file" || true)"
      if [[ -n "$leaked_syms" ]]; then
        echo "FAIL: Forbidden Linux dlopen/dlsym/dlclose symbol(s) leaked into Win64 COFF object $(basename "$obj_file"):" >&2
        printf '%s\n' "$leaked_syms" >&2
        exit 1
      fi
      cat "$sym_file" >> "$all_syms_file"
    done

    if [[ ${#required_syms[@]} -gt 0 ]]; then
      local req_sym
      for req_sym in "${required_syms[@]}"; do
        if ! grep -Eq "[[:space:]]U[[:space:]]+(__imp_)?${req_sym}([[:space:]]|\$)" "$all_syms_file"; then
          echo "FAIL: Required Win32 COFF symbol '$req_sym' not found in $target_rel!" >&2
          exit 1
        fi
      done
      echo "PASS: Win64 cross-check and COFF symbol purity verified for $target_rel (0 dlopen/dlsym/dlclose across ${#win64_ll_files[@]} object(s); required Win32 symbols present: ${required_syms[*]})."
    else
      echo "PASS: Win64 cross-check and COFF symbol purity verified for $target_rel (0 dlopen/dlsym/dlclose across ${#win64_ll_files[@]} object(s))."
    fi

    rm -rf "$win64_tmpdir"
  else
    if [[ ${#required_syms[@]} -gt 0 ]]; then
      echo "PASS: Win64 zil check succeeded for $target_rel (clang or nm/llvm-nm not available on PATH; COFF symbol scan for ${required_syms[*]} skipped)."
    else
      echo "PASS: Win64 zil check succeeded for $target_rel (clang or nm/llvm-nm not available on PATH; COFF symbol scan skipped)."
    fi
  fi
}

verify_win64_target "apps/inspector_win32"

if [[ -f "$ROOT/apps/inspector_win32_live/Zil.toml" ]]; then
  verify_win64_target "apps/inspector_win32_live" CreateWindowExW StretchDIBits GetFileInformationByHandle GetFullPathNameW CompareStringOrdinal GetFileAttributesW
else
  echo "--- Win64 Cross-Check (apps/inspector_win32_live): skipped (apps/inspector_win32_live/Zil.toml not present) ---"
fi

if [[ -f "$ROOT/apps/win_starter_app/Zil.toml" ]]; then
  echo "--- Cross-Platform Starter & Win32 Desktop/Font Unit Tests (Linux host) ---"
  python3 "$ROOT/tools/verify_ci_tests.py" \
    --zil "$ZIL" \
    --root "$ROOT" \
    packages/zui_win32_font \
    packages/zui_win32_desktop \
    apps/win_starter_app
  verify_win64_target "apps/win_starter_app" CreateWindowExW StretchDIBits GetGlyphOutlineW CreateFontIndirectW LoadLibraryA GetProcAddress
fi

if [[ -f "$ROOT/apps/gallery/Zil.toml" ]]; then
  echo "--- Standard Components & Native Gallery Unit Tests (Linux host) ---"
  python3 "$ROOT/tools/verify_ci_tests.py" \
    --zil "$ZIL" \
    --root "$ROOT" \
    packages/zui_components \
    apps/gallery
  verify_win64_target "apps/gallery" CreateWindowExW StretchDIBits GetGlyphOutlineW CreateFontIndirectW LoadLibraryA GetProcAddress
fi

echo "=== ALL ZUI CHECKS PASSED ==="


