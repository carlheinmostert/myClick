#!/bin/zsh
# Reproduce ios/testbench/models/MIGAN512.mlpackage and MIGAN256.mlpackage
# end-to-end: venv setup, repo clone, checkpoint download, conversion,
# validation.
#
# Usage: ./convert-migan.sh [build-dir]
#   build-dir defaults to /tmp/myclick-inpaint-build (venv + clones + cache).
#
# Note: the pretrained checkpoints are distributed by the MI-GAN authors via
# Google Drive (gdown handles the download). If Drive rate-limits, retry later
# or fetch the folder manually in a browser:
#   https://drive.google.com/drive/folders/1xNtvN2lto0p5yFKOEEg9RioMjGrYM74w
#
# Produced with: Python 3.13.5, torch 2.12.1, coremltools 9.0, numpy 2.5.1,
# pillow 12.3.0, gdown 6.1.0 on macOS (Apple silicon), 2026-07-05.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
MODELS_DIR="$SCRIPT_DIR/../models"
BUILD_DIR="${1:-/tmp/myclick-inpaint-build}"

MIGAN_REPO_URL="https://github.com/Picsart-AI-Research/MI-GAN"
MIGAN_DRIVE_FOLDER="https://drive.google.com/drive/folders/1xNtvN2lto0p5yFKOEEg9RioMjGrYM74w"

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
    "torch==2.12.1" "coremltools==9.0" "numpy==2.5.1" "pillow==12.3.0" \
    "gdown==6.1.0"

# 2. MI-GAN repo (MIT; provides lib/model_zoo/migan_inference.py)
if [[ ! -d "$BUILD_DIR/MI-GAN" ]]; then
    git clone --depth 1 "$MIGAN_REPO_URL" "$BUILD_DIR/MI-GAN"
fi

# 3. Pretrained checkpoints (Google Drive folder "migan")
if [[ ! -f "$BUILD_DIR/migan/migan_512_places2.pt" ]]; then
    (cd "$BUILD_DIR" && "$BUILD_DIR/venv/bin/gdown" --folder "$MIGAN_DRIVE_FOLDER")
fi
for f in migan_512_places2.pt migan_256_places2.pt; do
    [[ -f "$BUILD_DIR/migan/$f" ]] || { echo "FATAL: missing $BUILD_DIR/migan/$f" >&2; exit 1; }
done

# 4. Convert (fp16 is fine for MI-GAN — plain conv net, no FFT)
"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/convert_migan.py" \
    --migan-repo "$BUILD_DIR/MI-GAN" \
    --checkpoint "$BUILD_DIR/migan/migan_512_places2.pt" \
    --resolution 512 \
    --output "$MODELS_DIR/MIGAN512.mlpackage" \
    --precision fp16

"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/convert_migan.py" \
    --migan-repo "$BUILD_DIR/MI-GAN" \
    --checkpoint "$BUILD_DIR/migan/migan_256_places2.pt" \
    --resolution 256 \
    --output "$MODELS_DIR/MIGAN256.mlpackage" \
    --precision fp16

# 5. Validate
"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/validate_inpaint.py" \
    --model "$MODELS_DIR/MIGAN512.mlpackage" --size 512
"$BUILD_DIR/venv/bin/python" "$SCRIPT_DIR/validate_inpaint.py" \
    --model "$MODELS_DIR/MIGAN256.mlpackage" --size 256
