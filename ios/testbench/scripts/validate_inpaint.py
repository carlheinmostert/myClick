# Validate converted Core ML inpainting packages.
# Builds a synthetic textured-gradient image with a solid-colour hole,
# runs a prediction, and checks the filled region is plausible
# (not NaN, not black, not the original hole colour).

import argparse
import time

import coremltools as ct
import numpy as np
from PIL import Image


def build_test_pair(size):
    # Textured gradient background
    yy, xx = np.mgrid[0:size, 0:size].astype(np.float32)
    r = 64 + 128 * xx / size
    g = 64 + 128 * yy / size
    b = 96 + 64 * np.sin(xx / 12.0) * np.cos(yy / 12.0)
    img = np.stack([r, g, b], axis=-1)
    # add mild noise texture
    rng = np.random.default_rng(42)
    img += rng.normal(0, 6, img.shape)
    img = np.clip(img, 0, 255).astype(np.uint8)

    # Solid magenta hole (the thing to remove)
    h0, h1 = int(size * 0.35), int(size * 0.65)
    img[h0:h1, h0:h1] = [255, 0, 255]

    mask = np.zeros((size, size), dtype=np.uint8)
    # mask slightly larger than the hole, white = inpaint
    pad = int(size * 0.02)
    mask[h0 - pad:h1 + pad, h0 - pad:h1 + pad] = 255
    return img, mask, (h0, h1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--size", type=int, required=True)
    parser.add_argument("--save-prefix", default=None)
    args = parser.parse_args()

    img_arr, mask_arr, (h0, h1) = build_test_pair(args.size)
    image = Image.fromarray(img_arr, "RGB")
    mask = Image.fromarray(mask_arr, "L")

    t0 = time.perf_counter()
    model = ct.models.MLModel(args.model)
    t_load = time.perf_counter() - t0

    spec = model.get_spec()
    print(f"model: {args.model}")
    print(f"load wall-clock: {t_load:.2f}s")
    for inp in spec.description.input:
        print(f"  input:  {inp.name}  {inp.type}")
    for out in spec.description.output:
        print(f"  output: {out.name}  {out.type}")

    # warm + timed predictions
    t0 = time.perf_counter()
    result = model.predict({"image": image, "mask": mask})
    t_first = time.perf_counter() - t0
    t0 = time.perf_counter()
    result = model.predict({"image": image, "mask": mask})
    t_second = time.perf_counter() - t0
    print(f"predict wall-clock: first {t_first:.2f}s, second {t_second:.2f}s")

    out = result["output"]
    out_arr = np.asarray(out).astype(np.float32)
    hole = out_arr[h0:h1, h0:h1]
    print(f"output size: {out.size}, mode: {out.mode}")
    print(f"output range: [{out_arr.min():.1f}, {out_arr.max():.1f}], mean {out_arr.mean():.1f}")
    print(f"hole region:  mean {hole.mean():.1f}, std {hole.std():.1f}")
    magenta_like = (hole[..., 0] > 200) & (hole[..., 1] < 60) & (hole[..., 2] > 200)
    print(f"hole still magenta: {magenta_like.mean() * 100:.2f}% of pixels")
    black_like = hole.mean(axis=-1) < 10
    print(f"hole near-black:    {black_like.mean() * 100:.2f}% of pixels")
    nan_found = np.isnan(out_arr).any()
    print(f"NaN in output: {nan_found}")

    verdict = "PASS"
    if nan_found or black_like.mean() > 0.5 or magenta_like.mean() > 0.5:
        verdict = "FAIL"
    print(f"verdict: {verdict}")

    if args.save_prefix:
        image.save(args.save_prefix + "_input.png")
        mask.save(args.save_prefix + "_mask.png")
        out.save(args.save_prefix + "_output.png")


if __name__ == "__main__":
    main()
