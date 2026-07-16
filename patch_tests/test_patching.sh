#!/usr/bin/env bash
# test_patching.sh — download fresh vLLM source files and optionally run apply_gfx12x_patch.py
#
# Usage:
#   bash patch_tests/test_patching.sh download   # download files only, then exit
#   bash patch_tests/test_patching.sh test       # download files, then run the patch script

set -euo pipefail

MODE="${1:-test}"

case "$MODE" in
    download|test) ;;
    *) echo "Usage: $0 {download|test}"; exit 1 ;;
esac

BASE_URL="https://raw.githubusercontent.com/vllm-project/vllm/releases/v0.25.1"
FILES=(
    "vllm/_aiter_ops.py"
    "vllm/platforms/rocm.py"
    "vllm/v1/attention/backends/rocm_aiter_fa.py"
    "vllm/model_executor/layers/fla/ops/chunk_scaled_dot_kkt.py"
    "vllm/v1/sample/ops/topk_topp_sampler.py"
)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_SCRIPT="$SCRIPT_DIR/../apply_gfx12x_patch.py"
WORK_DIR="$SCRIPT_DIR/site-packages"

# ---------------------------------------------------------------------------
# Step 1: Download original files into a fake site-packages layout
# ---------------------------------------------------------------------------
echo "=== Downloading original files ==="

for rel in "${FILES[@]}"; do
    dir="$WORK_DIR/$(dirname "$rel")"
    mkdir -p "$dir"
    dest="$WORK_DIR/$rel"
    url="$BASE_URL/$rel"

    if curl -fsSL "$url" -o "$dest" 2>/dev/null; then
        echo "  ✓ downloaded $rel (saved to $dest)"
    else
        echo "  ✗ failed to download $rel ($url)"
        exit 1
    fi
done

echo ""

if [ "$MODE" = "download" ]; then
    echo ""
    echo "Download complete. Files are in:"
    echo "  $WORK_DIR"
    echo ""
    echo "Run with 'test' to apply patches."
    exit 0
fi

# ---------------------------------------------------------------------------
# Step 2: Save originals, then patch, so you can compare before/after
# ---------------------------------------------------------------------------
BEFORE_DIR="$SCRIPT_DIR/before"
mkdir -p "$BEFORE_DIR"

# Copy originals to before/
for rel in "${FILES[@]}"; do
    src="$WORK_DIR/$rel"
    dst="$BEFORE_DIR/$rel"
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst"
done

echo "=== Originals saved to $BEFORE_DIR ==="
echo ""

echo "=== Running apply_gfx12x_patch.py ==="
echo "(targeting $WORK_DIR as site-packages)"
echo ""

# Run the patch script — let it fail, but files stay in place for inspection
python3 -c "
import os, sys

sp = '$WORK_DIR'
patch_path = '$PATCH_SCRIPT'

patch_src = open(patch_path).read()
patch_src = patch_src.replace(
    'sp = next(p for p in site.getsitepackages() if p.endswith(\"site-packages\"))',
    'sp = ' + repr(sp)
)
exec(compile(patch_src, patch_path, 'exec'))
"

echo ""
echo "Patched files are in:"
echo "  $WORK_DIR"
echo ""
echo "Originals are in:"
echo "  $BEFORE_DIR"
echo ""
echo "Done."
