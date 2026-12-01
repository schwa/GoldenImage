#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["torch", "torchvision", "lpips", "numpy", "pillow", "typer"]
# ///
"""Export LPIPS (AlexNet, v0.1) weights for GoldenImage, and print reference scores."""

from pathlib import Path

import lpips
import numpy as np
import torch
import typer
from PIL import Image

app = typer.Typer(add_completion=False)

ROOT = Path(__file__).resolve().parent.parent
WEIGHTS = ROOT / "Sources/GoldenImage/Resources/lpips-alex.bin"
TEST_RESOURCES = ROOT / "Tests/GoldenImageTests/Resources"


def load_model() -> lpips.LPIPS:
    return lpips.LPIPS(net="alex", version="0.1", verbose=False).eval()


def load_image(path: Path) -> torch.Tensor:
    # Match the Swift path: sRGB RGBA, premultiplied (composited over black), scaled to [-1, 1].
    rgba = np.asarray(Image.open(path).convert("RGBA"), dtype=np.float32) / 255.0
    rgb = rgba[..., :3] * rgba[..., 3:4]
    return torch.from_numpy(rgb).permute(2, 0, 1).unsqueeze(0) * 2.0 - 1.0


@app.command()
def export() -> None:
    """Write conv weights/biases then the 5 lin weights as little-endian float16."""
    model = load_model()
    convs = [m for m in model.net.modules() if isinstance(m, torch.nn.Conv2d)]
    assert len(convs) == 5
    tensors = []
    for conv in convs:
        tensors += [conv.weight, conv.bias]
    for lin in model.lins:
        tensors.append(lin.model[-1].weight)
    blob = np.concatenate([t.detach().numpy().astype("<f2").ravel() for t in tensors])
    WEIGHTS.parent.mkdir(parents=True, exist_ok=True)
    blob.tofile(WEIGHTS)
    print(f"wrote {blob.size} values to {WEIGHTS}")


@app.command()
def reference(pairs: list[str] = typer.Argument(None)) -> None:
    """Print LPIPS for pairs of test images ('a.png:b.png')."""
    model = load_model()
    pairs = pairs or ["edge_aa_a.png:edge_aa_b.png", "alpha_blend.png:alpha_reference.png"]
    with torch.no_grad():
        for pair in pairs:
            a, b = pair.split(":")
            score = model(load_image(TEST_RESOURCES / a), load_image(TEST_RESOURCES / b)).item()
            print(f"{a} vs {b}: {score:.6f}")


if __name__ == "__main__":
    app()
