# Bundled models (local-only)

## Table of contents

- [LaMa512 (person removal)](#lama512-person-removal)
- [Restore on a fresh worktree](#restore-on-a-fresh-worktree)
- [Why it is gitignored](#why-it-is-gitignored)

## LaMa512 (person removal)

Remove People fills erased strangers with **Big-LaMa** (Suvorov et al., WACV 2022) via Core ML.

Expected path (either form works; compiled is preferred):

```
ios/MyClick/Models/LaMa512.mlmodelc/     # compiled (~196 MB fp32) — what device builds ship
ios/MyClick/Models/LaMa512.mlpackage/    # raw package — Core ML compiles on first load
```

`LaMaInpainter` loads `LaMa512` from the app bundle. If the file is missing,
`PersonRemover` refuses removal (no gray silhouette stub in production).

## Restore on a fresh worktree

The binary is **gitignored** and does not travel with `git clone` / new worktrees.
Carl's machines normally already have a copy from an earlier worktree (first
bundled ~2026-07-08 on `feat/general2` / `WT_General2`).

One-shot restore:

```bash
# From any myClick worktree root:
./ios/scripts/ensure-lama-model.sh
```

That script copies from the first sibling it finds, then you regenerate XcodeGen
so Copy Bundle Resources picks it up:

```bash
cd ios && xcodegen generate
```

Known good source on Carl's disk (as of 2026-07-11):

```
/Users/chm/dev/WT_General2/ios/MyClick/Models/LaMa512.mlmodelc
```

Manual copy:

```bash
mkdir -p ios/MyClick/Models
rsync -a /Users/chm/dev/WT_General2/ios/MyClick/Models/LaMa512.mlmodelc/ \
  ios/MyClick/Models/LaMa512.mlmodelc/
```

Rebuild from TorchScript (slow; needs Python + torch + coremltools) — Stage-0
bench scripts on `main` history:

```bash
# ios/testbench/scripts/convert-lama.sh  (commit 8e937cb3 / 890acf0b era)
# writes ios/testbench/models/LaMa512.mlpackage — then copy/compile into
# ios/MyClick/Models/ and run xcodegen.
```

Checkpoint source used by that script:

- URL: `https://github.com/Sanster/models/releases/download/add_big_lama/big-lama.pt`
- MD5: `e3aa4aaa15225a33ec84f9f4bc47e500`
- **fp32 only** — fp16 conversion is broken for Big-LaMa FFC/Fourier layers.

## Why it is gitignored

~196 MB; must not land in git history (open-source mirror + clone size). Local
device / TestFlight packaging copies it into the app bundle at build time when
present. CI stays model-free and uses `StubInpainter` only in unit tests.
