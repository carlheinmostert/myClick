#!/bin/zsh
# Reproduce ios/testbench/models/LaMa512.mlpackage end-to-end:
# venv setup, checkpoint download, Core ML conversion, validation.
#
# Usage: ./convert-lama.sh [build-dir]
#   build-dir defaults to /tmp/myclick-inpaint-build (venv + checkpoint cache).
#
# Produced with: Python 3.13.5, torch 2.12.1, coremltools 9.0, numpy 2.5.1,
# pillow 12.3.0 on macOS (Apple silicon), 2026-07-05.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
MODELS_DIR="$SCRIPT_DIR/../models"
BUILD_DIR="${1:-/tmp/myclick-inpaint-build}"

BIG_LAMA_URL="https://github.com/Sanster/models/releases/download/add_big_lama/big-lama.pt"
BIG_LAMA_MD5="e3aa4aaa15225a33ec84f9f4bc47e500"

mkdir -p "$BUILD_DIR" "$MODELS_DIR"

# 1. venv (needs a Python coremltools supports; 3.13 verified)
if [[ ! -x "$BUILD_DIR/venv/bin/python" ]]; then
    PYTHON="${PYTHON:-python3.13}"
    command -v "$PYTHON" >/dev/null || PYTHON=python3
    echo "Creating venv with $($PYTHON --version)"
    "$PYTHON" -m venv "$BUILD_DIR/venv"
    "$BUILD_DIR/venv/bin/pip" install --upgrade pip
fi
"$BUILD_DIR/venv/bin/pip" install -q \
    "torch==2.12.1" "coremltools==9.0" "numpy==2.5.1" "pillow==12.3.0"

# 2. Big-LaMa TorchScript checkpoint
CKPT="$BUILD_DIR/big-lama.pt"
if [[ ! -f "$CKPT" ]] || [[ "$(md5 -q "$CKPT")" != "$BIG_LAMA_MD5" ]]; then
    echo "Downloading big-lama.pt"
    curl -L -o "$CKPT" "$BIG_LAMA_URL"
fi
if [[ "$(md5 -q "$CKPT")" != "$BIG_LAMA_MD5" ]]; then
    echo "FATAL: big-lama.pt MD5 mismatch" >&2
    exit 1
fi

# 3. Convert (fp32 — fp16 is known-broken for Big-LaMa, see convert_lama.py)
"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/convert_lama.py" \
    --checkpoint "$CKPT" \
    --output "$MODELS_DIR/LaMa512.mlpackage" \
    --size 512 \
    --precision fp32

# 4. Validate
"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/validate_inpaint.py" \
    --model "$MODELS_DIR/LaMa512.mlpackage" --size 512
