# Convert MI-GAN (Picsart AI Research, MIT) inference checkpoints to Core ML packages.
#
# Uses the Generator from MI-GAN's lib/model_zoo/migan_inference.py (pure PyTorch,
# no custom CUDA ops) and the pretrained state dicts the repo distributes via
# Google Drive (folder id 1xNtvN2lto0p5yFKOEEg9RioMjGrYM74w):
#   migan_512_places2.pt, migan_256_places2.pt, migan_256_ffhq.pt
#
# The wrapper gives the Core ML package the same bench-facing interface as
# LaMa512.mlpackage:
#   image: RGB, 0-255 (Core ML ImageType)
#   mask:  grayscale, 0-255; WHITE (>127) = hole to inpaint, black = keep.
#          NOTE: this is the INVERSE of MI-GAN's native convention (native:
#          white = known region). Flipped here so both bench models share one
#          mask polarity.
#   output: RGB image, 0-255, already composited (known pixels passed through,
#           hole filled with the generator's prediction) — same as the repo's
#           demo.py composition step.

import argparse
import sys

import coremltools as ct
import torch
import torch.nn as nn


class CoreMIGAN(nn.Module):
    def __init__(self, migan):
        super().__init__()
        self.migan = migan

    def forward(self, image, mask):
        # image arrives 0..255 (ImageType default scale); normalize to [-1, 1]
        img = image * (2.0 / 255.0) - 1.0
        # mask arrives 0..255 grayscale; white = hole. MI-GAN wants known=1.
        known = (mask <= 127.5).to(img.dtype)
        x = torch.cat([known - 0.5, img * known], dim=1)
        pred = self.migan(x)  # [-1, 1]
        composed = img * known + pred * (1.0 - known)
        return torch.clamp((composed * 0.5 + 0.5) * 255.0, min=0.0, max=255.0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--migan-repo", required=True, help="Path to a clone of Picsart-AI-Research/MI-GAN")
    parser.add_argument("--checkpoint", required=True, help="Path to migan_<res>_*.pt state dict")
    parser.add_argument("--resolution", type=int, required=True, choices=[256, 512])
    parser.add_argument("--output", required=True, help="Output .mlpackage path")
    parser.add_argument("--precision", choices=["fp16", "fp32"], default="fp16")
    args = parser.parse_args()

    sys.path.insert(0, args.migan_repo)
    from lib.model_zoo.migan_inference import Generator as MIGAN

    model = MIGAN(resolution=args.resolution)
    model.load_state_dict(torch.load(args.checkpoint, map_location="cpu"))
    model.eval()

    wrapper = CoreMIGAN(model).eval()

    image_shape = (1, 3, args.resolution, args.resolution)
    mask_shape = (1, 1, args.resolution, args.resolution)

    print("Tracing CoreMIGAN")
    example_image = torch.rand(image_shape) * 255.0
    example_mask = (torch.rand(mask_shape) > 0.5).float() * 255.0
    with torch.no_grad():
        traced = torch.jit.trace(wrapper, (example_image, example_mask))

    precision = ct.precision.FLOAT16 if args.precision == "fp16" else ct.precision.FLOAT32

    print(f"Converting model ({args.precision}, {args.resolution}x{args.resolution})")
    coreml_model = ct.convert(
        traced,
        convert_to="mlprogram",
        compute_precision=precision,
        minimum_deployment_target=ct.target.iOS17,
        inputs=[
            ct.ImageType(name="image", shape=image_shape),
            ct.ImageType(name="mask", shape=mask_shape, color_layout=ct.colorlayout.GRAYSCALE),
        ],
        outputs=[ct.ImageType(name="output")],
        skip_model_load=True,
    )

    coreml_model.short_description = (
        f"MI-GAN inpainting, {args.resolution}x{args.resolution}, {args.precision}. "
        "mask: white (>127) = hole to inpaint, black = keep (polarity flipped vs MI-GAN native). "
        "Output is pre-composited."
    )
    print(f"Saving model to {args.output}")
    coreml_model.save(args.output)
    print("Done")


if __name__ == "__main__":
    main()
