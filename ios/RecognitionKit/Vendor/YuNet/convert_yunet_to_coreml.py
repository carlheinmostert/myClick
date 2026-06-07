#!/usr/bin/env python3
"""Convert the vendored YuNet ONNX face detector to a CoreML .mlpackage.

This is the EXACT, reproducible conversion path for `face_detection_yunet_2023mar.onnx`
(OpenCV Zoo, MIT-licensed; see ./LICENSE and ./README.md for provenance). It produces
`YuNetFace.mlpackage`, the on-device model `YuNetFaceDetector` loads via `Bundle.module`.

WHY THIS PATH
-------------
coremltools >= 7 removed the direct ONNX frontend (`coremltools.converters.onnx`), and
coremltools 9 only accepts TensorFlow or PyTorch (TorchScript) front ends. The clean,
dependency-light route for this PyTorch-1.7-exported, opset-11, fixed-shape model is:

    ONNX  --(onnx2torch)-->  torch.nn.Module  --(jit.trace)-->  TorchScript  --(ct.convert)-->  .mlpackage

No onnx-runtime / onnx-tf / TensorFlow is involved, and nothing onnx-runtime ships in the
app (the hard constraint: Apple-native CoreML only). onnx2torch + torch are BUILD-TIME ONLY.

WHAT IS AND IS NOT BAKED INTO THE MODEL
---------------------------------------
The model is converted as a pure tensor -> tensor function:
  * Input:  a Float32 MLMultiArray `input` of shape (1, 3, 640, 640), NCHW.
  * Outputs: the 12 raw YuNet head tensors, RENAMED to the ONNX graph names
             (cls_8/16/32, obj_8/16/32, bbox_8/16/32, kps_8/16/32) so the Swift
             decoder can address them by stable name instead of coremltools'
             auto-generated `var_NNN` names (which change between tool versions).

Deliberately NOT baked in (kept in reviewable Swift instead — see YuNetFaceDetector.swift):
  * the resize / letterbox of the source image to 640x640,
  * the channel order and value range of the input,
  * the anchor decode of the raw head tensors into boxes + landmarks.
Keeping preprocessing in Swift means the (unverified, see README) channel-order / value-range
assumption can be retuned on a Mac WITHOUT re-running this conversion.

USAGE (run on a Mac for a validatable result)
---------------------------------------------
    python3 -m venv .venv && source .venv/bin/activate
    pip install "torch==2.7.0" onnx onnx2torch "coremltools>=8,<10"
    python3 convert_yunet_to_coreml.py \
        --onnx face_detection_yunet_2023mar.onnx \
        --out  ../../Sources/RecognitionKit/Resources/YuNetFace.mlpackage

Then add the resource to Package.swift (one line, see README.md) and run the bench.

The pinned torch (2.7.0) is the most recent version coremltools 9 has been TESTED against.
A newer torch may convert without erroring yet produce a numerically wrong model, so pin it.
"""
import argparse
import sys


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--onnx", default="face_detection_yunet_2023mar.onnx",
                    help="path to the vendored YuNet ONNX model")
    ap.add_argument("--out", default="YuNetFace.mlpackage",
                    help="output .mlpackage path")
    ap.add_argument("--size", type=int, default=640,
                    help="fixed square input edge the ONNX expects (YuNet 2023mar = 640)")
    args = ap.parse_args()

    import onnx
    import torch
    from onnx2torch import convert as onnx2torch_convert
    import coremltools as ct

    print(f"[1/6] loading ONNX: {args.onnx}")
    onnx_model = onnx.load(args.onnx)
    # The ORDER of graph outputs is the source of truth for which raw head each
    # converted output is. onnx2torch preserves graph-output order, jit.trace
    # preserves the module return order, and ct.convert preserves that order in
    # the spec. So output index i below == ONNX graph output i.
    onnx_output_names = [o.name for o in onnx_model.graph.output]
    print(f"      ONNX graph outputs (order is load-bearing): {onnx_output_names}")

    print("[2/6] ONNX -> torch (onnx2torch)")
    torch_model = onnx2torch_convert(onnx_model)
    torch_model.eval()

    print(f"[3/6] tracing at (1, 3, {args.size}, {args.size})")
    dummy = torch.randn(1, 3, args.size, args.size)
    with torch.no_grad():
        traced = torch.jit.trace(torch_model, dummy, strict=False)

    print("[4/6] TorchScript -> CoreML mlprogram (iOS17 minimum)")
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, args.size, args.size))],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
    )

    print("[5/6] renaming auto-generated outputs to the ONNX graph names")
    spec = mlmodel.get_spec()
    current = [o.name for o in spec.description.output]
    if len(current) != len(onnx_output_names):
        print(f"ERROR: converted model has {len(current)} outputs, "
              f"ONNX has {len(onnx_output_names)} — aborting.", file=sys.stderr)
        return 2
    for auto_name, target_name in zip(current, onnx_output_names):
        if auto_name != target_name:
            ct.utils.rename_feature(spec, auto_name, target_name,
                                    rename_inputs=False, rename_outputs=True)
    renamed = ct.models.MLModel(spec, weights_dir=mlmodel.weights_dir)

    print(f"[6/6] saving: {args.out}")
    renamed.save(args.out)

    # Structural validation (spec-level; works without a CoreML runtime, i.e. on Linux too).
    reloaded = ct.utils.load_spec(args.out)
    out_names = [o.name for o in reloaded.description.output]
    in_names = [i.name for i in reloaded.description.input]
    print(f"      saved input(s):  {in_names}")
    print(f"      saved output(s): {out_names}")
    assert set(out_names) == set(onnx_output_names), "output rename did not stick"
    print("DONE.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
