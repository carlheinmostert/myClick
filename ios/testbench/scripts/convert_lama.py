# Convert Big-LaMa (TorchScript checkpoint) to a Core ML package.
#
# Adapted from mallman/CoreMLaMa (Apache-2.0), convert_lama.py.
# Differences from upstream:
#   - Loads the Big-LaMa TorchScript checkpoint directly with torch.jit.load
#     instead of pulling in the IOPaint package. It is the identical file:
#     IOPaint's LaMa class does load_jit_model on the same URL, and CoreMLaMa
#     goes through IOPaint.
#   - 512x512 fixed input instead of 800x800.
#   - Default precision is fp32. fp16 was tried and produces garbage fills
#     (near-black with speckles) — a known Big-LaMa problem: the Fourier
#     convolution (FFC) branch overflows in half precision. A mixed-precision
#     attempt (fp32 only for name-identifiable FFT/complex ops, 72 ops kept)
#     produced the same garbage, so the whole model ships fp32.
#
# Big-LaMa checkpoint:
#   https://github.com/Sanster/models/releases/download/add_big_lama/big-lama.pt
#   MD5: e3aa4aaa15225a33ec84f9f4bc47e500
#
# Core ML I/O (512x512):
#   image  ImageType RGB 512x512, 8-bit; scale=1/255 baked in, so feed a plain
#          0-255 RGB image and the model sees [0,1].
#   mask   ImageType GRAYSCALE 512x512, 0-255; WHITE (any nonzero) = hole to
#          inpaint, black = keep.
#   output ImageType RGB 512x512, 0-255, full inpainted image.

import argparse
import hashlib
import sys

import coremltools as ct
import torch

BIG_LAMA_MD5 = "e3aa4aaa15225a33ec84f9f4bc47e500"


class CoreMLaMa(torch.nn.Module):
    # Wrapper from mallman/CoreMLaMa (Apache-2.0)
    def __init__(self, lama):
        super(CoreMLaMa, self).__init__()
        self.lama = lama

    def forward(self, image, mask):
        normalized_mask = ((mask > 0) * 1).byte()
        lama_out = self.lama(image, normalized_mask)
        output = torch.clamp(lama_out * 255, min=0, max=255)
        return output


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--checkpoint", required=True, help="Path to big-lama.pt (TorchScript)")
    parser.add_argument("--output", required=True, help="Output .mlpackage path")
    parser.add_argument("--size", type=int, default=512)
    parser.add_argument(
        "--precision",
        choices=["fp16", "fp32"],
        default="fp32",
        help="fp16 is known-broken for Big-LaMa (FFC overflow); default fp32",
    )
    args = parser.parse_args()

    with open(args.checkpoint, "rb") as f:
        md5 = hashlib.md5(f.read()).hexdigest()
    print(f"Checkpoint MD5: {md5}")
    if md5 != BIG_LAMA_MD5:
        print("WARNING: MD5 does not match the known big-lama.pt checksum", file=sys.stderr)

    lama_jit = torch.jit.load(args.checkpoint, map_location="cpu").eval()
    model = CoreMLaMa(lama_jit).eval()

    image_shape = (1, 3, args.size, args.size)
    mask_shape = (1, 1, args.size, args.size)

    print("Scripting CoreMLaMa")
    jit_model = torch.jit.script(model)

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32

    print(f"Converting model ({args.precision}, {args.size}x{args.size})")
    coreml_model = ct.convert(
        jit_model,
        convert_to="mlprogram",
        compute_precision=precision,
        minimum_deployment_target=ct.target.iOS17,
        inputs=[
            ct.ImageType(name="image", shape=image_shape, scale=1 / 255.0),
            ct.ImageType(name="mask", shape=mask_shape, color_layout=ct.colorlayout.GRAYSCALE),
        ],
        outputs=[ct.ImageType(name="output")],
        skip_model_load=True,
    )

    coreml_model.short_description = (
        f"Big-LaMa inpainting, {args.size}x{args.size}, {args.precision}. "
        "mask: white (nonzero) = hole to inpaint, black = keep."
    )
    print(f"Saving model to {args.output}")
    coreml_model.save(args.output)
    print("Done")


if __name__ == "__main__":
    main()
