# Inpainting model packages (Stage 0 person-removal spike)

## Table of Contents

1. [What lives here](#what-lives-here)
2. [Regenerating the packages](#regenerating-the-packages)
3. [LaMa512.mlpackage](#lama512mlpackage)
4. [MIGAN512.mlpackage and MIGAN256.mlpackage](#migan512mlpackage-and-migan256mlpackage)
5. [Shared mask convention](#shared-mask-convention)
6. [Weights license status](#weights-license-status)
7. [Toolchain](#toolchain)

## What lives here

Core ML inpainting models for the Stage 0 person-removal bench spike. The
`.mlpackage` bundles are large binaries and are gitignored (only this README is
tracked); regenerate them with the scripts below. Converted 2026-07-05 on
macOS (Apple silicon).

| Package | Model | Input | Weights | Size on disk |
| --- | --- | --- | --- | --- |
| `LaMa512.mlpackage` | Big-LaMa | 512x512 | fp32 (fp16 broken, see below) | ~196 MB |
| `MIGAN512.mlpackage` | MI-GAN Places2 512 | 512x512 | fp16 | ~14 MB |
| `MIGAN256.mlpackage` | MI-GAN Places2 256 | 256x256 | fp16 | ~12 MB |

All three are `mlprogram` packages, minimum deployment target iOS 17.

## Regenerating the packages

```sh
cd ios/testbench/scripts
./convert-lama.sh    # downloads big-lama.pt, converts, validates
./convert-migan.sh   # clones MI-GAN, downloads checkpoints from Google Drive, converts, validates
```

Both scripts build a shared venv in `/tmp/myclick-inpaint-build` (override with
the first argument) and end with a synthetic-image validation
(`validate_inpaint.py`) that fails loudly on NaN/black/unfilled output.

## LaMa512.mlpackage

- Source model: Big-LaMa (Suvorov et al., WACV 2022), via the TorchScript
  export hosted by the IOPaint project:
  `https://github.com/Sanster/models/releases/download/add_big_lama/big-lama.pt`
  (MD5 `e3aa4aaa15225a33ec84f9f4bc47e500`). This is the same file the
  CoreMLaMa/IOPaint toolchain uses; the conversion wrapper is adapted from
  mallman/CoreMLaMa (Apache-2.0).
- I/O schema:
  - `image` — ImageType, RGB, 512x512, feed 0-255; a baked-in 1/255 scale
    means the network sees [0,1].
  - `mask` — ImageType, grayscale, 512x512, 0-255; white (any nonzero) = hole
    to inpaint, black = keep.
  - `output` — ImageType, RGB, 512x512, 0-255; full inpainted image.
- Precision: **fp32**. fp16 conversion succeeds but produces garbage fills
  (near-black with speckles) — the known Big-LaMa half-precision overflow in
  the Fourier-convolution (FFC) branch. A mixed-precision attempt (keeping the
  72 name-identifiable FFT/complex ops in fp32) produced the same garbage, so
  the whole model ships fp32.
- Bench-Mac timings (M-series, coremltools predict): load 2.6 s, predict
  2.1 s first call / 0.27 s warm.

## MIGAN512.mlpackage and MIGAN256.mlpackage

- Source model: MI-GAN (Sargsyan et al., ICCV 2023),
  `https://github.com/Picsart-AI-Research/MI-GAN` (MIT). Pretrained
  checkpoints distributed by the authors via Google Drive folder
  `1xNtvN2lto0p5yFKOEEg9RioMjGrYM74w` (linked from the repo README):
  `migan_512_places2.pt` (512) and `migan_256_places2.pt` (256). The folder
  also carries `migan_256_ffhq.pt` (faces-trained; not converted).
- The conversion loads the repo's pure-PyTorch inference Generator
  (`lib/model_zoo/migan_inference.py`), traces it inside a wrapper that does
  the demo.py pre/post-processing, and converts with coremltools.
- I/O schema:
  - `image` — ImageType, RGB, 512x512 (256 for MIGAN256), feed 0-255; the
    wrapper normalizes to [-1,1] internally.
  - `mask` — ImageType, grayscale, same size, 0-255; white (>127) = hole to
    inpaint, black = keep. NOTE: this is the INVERSE of MI-GAN's native
    convention (native: white = known region); flipped inside the wrapper so
    both bench models share one mask polarity.
  - `output` — ImageType, RGB, same size, 0-255; already composited (known
    pixels passed through unchanged, hole filled by the generator), matching
    the repo demo's composition step.
- Precision: fp16 (plain conv net, no FFT; validated clean).
- Bench-Mac timings: MIGAN512 load 1.1 s, predict 0.05 s first / 0.02 s warm;
  MIGAN256 load 0.9 s, predict 0.03 s first / 0.01 s warm.

## Shared mask convention

Both model families take the same mask polarity at the Core ML boundary:
**white = remove/inpaint, black = keep**. A person-removal mask is a white
blob over the person.

## Weights license status

- **MI-GAN weights: MIT.** The repo LICENSE (read 2026-07-05 from a fresh
  clone) is the standard MIT text, "Copyright (c) 2024 Picsart AI Research
  (PAIR)". No separate model card or weights terms exist in the repo; the
  checkpoints are distributed via the README of the MIT-licensed repo without
  distinct terms. (A prior claim that MIT had FAILED verification did not
  reproduce — the LICENSE file is plainly MIT as of today's clone.)
- **Big-LaMa weights: no explicit weights-specific terms found.** The original
  code+weights repo `advimman/lama` is Apache-2.0 (GitHub license API,
  2026-07-05) and publishes the model downloads without a separate weights
  license or model card terms. The TorchScript re-export we download is hosted
  in `Sanster/models`, which has **no license file**; the release note says
  only "big-lama.pt convert from torch==1.8.2". Working assumption for
  Stage 0: Apache-2.0 inherited from the upstream repo, but this remains an
  open legal question flagged for clearance before anything ships.

## Toolchain

Python 3.13.5 venv with: `torch==2.12.1`, `coremltools==9.0`, `numpy==2.5.1`,
`pillow==12.3.0`, `gdown==6.1.0` (checkpoint download only). torchvision
2.12-matching (0.27.1) and opencv-python-headless 5.0.0.93 were present in the
build venv but are not required by the committed scripts. coremltools warns
that torch 2.12 is newer than its tested max (2.7.0); all three conversions
completed and validated regardless.
