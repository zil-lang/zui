#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHADER_DIR="$ROOT/shaders"
OUT_DIR="$SHADER_DIR/compiled"

CHECK_MODE=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK_MODE=1
elif [[ -n "${1:-}" ]]; then
  echo "usage: $0 [--check]" >&2
  exit 2
fi

if ! command -v glslangValidator >/dev/null 2>&1; then
  echo "error: glslangValidator not found on PATH (install glslang-tools)" >&2
  exit 1
fi

HAS_SPIRV_VAL=0
if command -v spirv-val >/dev/null 2>&1; then
  HAS_SPIRV_VAL=1
fi

SHADERS=(
  "zui_rect_sdf.vert"
  "zui_rect_sdf.frag"
  "zui_glyph_quad.vert"
  "zui_glyph_quad.frag"
  "host_3d_scene.vert"
  "host_3d_scene.frag"
  "world_panel_3d.vert"
  "world_panel_3d.frag"
)

mkdir -p "$OUT_DIR"

if [[ "$CHECK_MODE" -eq 1 ]]; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  echo "=== Verifying Single-Source GLSL -> SPIR-V Artifacts (glslangValidator + spirv-val) ==="
  for name in "${SHADERS[@]}"; do
    src="$SHADER_DIR/$name"
    ref="$OUT_DIR/$name.spv"
    tmp="$TMP_DIR/$name.spv"
    if [[ ! -f "$src" ]]; then
      echo "FAIL: Missing shader source: $src" >&2
      exit 1
    fi
    if [[ ! -f "$ref" ]]; then
      echo "FAIL: Missing checked-in SPIR-V artifact: $ref (run ./tools/compile_shaders.sh)" >&2
      exit 1
    fi
    (cd "$SHADER_DIR" && glslangValidator -V --target-env vulkan1.3 "$name" -o "$tmp" >/dev/null)
    if [[ "$HAS_SPIRV_VAL" -eq 1 ]]; then
      spirv-val --target-env vulkan1.3 "$tmp"
      spirv-val --target-env vulkan1.3 "$ref"
    fi
    if ! cmp -s "$tmp" "$ref"; then
      echo "FAIL: Checked-in SPIR-V differs from source for $name! Run ./tools/compile_shaders.sh to regenerate." >&2
      exit 1
    fi
    sz="$(wc -c < "$ref")"
    echo "PASS: $name -> shaders/compiled/$name.spv (${sz} bytes, exact match)"
  done
  echo "PASS: All ${#SHADERS[@]} single-source shaders match checked-in SPIR-V binaries byte-for-byte."
else
  echo "=== Compiling Single-Source GLSL Shaders to SPIR-V (Vulkan 1.3) ==="
  for name in "${SHADERS[@]}"; do
    src="$SHADER_DIR/$name"
    dst="$OUT_DIR/$name.spv"
    if [[ ! -f "$src" ]]; then
      echo "FAIL: Missing shader source: $src" >&2
      exit 1
    fi
    (cd "$SHADER_DIR" && glslangValidator -V --target-env vulkan1.3 "$name" -o "$dst" >/dev/null)
    if [[ "$HAS_SPIRV_VAL" -eq 1 ]]; then
      spirv-val --target-env vulkan1.3 "$dst"
    fi
    sz="$(wc -c < "$dst")"
    echo "BUILT: $name -> shaders/compiled/$name.spv (${sz} bytes, spirv-val=$([[ "$HAS_SPIRV_VAL" -eq 1 ]] && echo ok || echo skipped))"
  done
fi
