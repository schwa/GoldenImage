# /// script
# requires-python = ">=3.12"
# dependencies = ["pillow", "numpy", "typer"]
# ///
"""Generate sample images for ImageCompare in folder, file-name, and pair layouts."""

import zlib
from pathlib import Path

import numpy as np
import typer
from PIL import Image, ImageDraw, ImageFilter

SIZE = (320, 240)
SCENES = {
    "indoor": ["kitchen", "bathroom", "bedroom"],
    "outdoor": ["garden", "street", "beach"],
}


def scene(name: str) -> Image.Image:
    rng = np.random.default_rng(zlib.crc32(name.encode()))
    top, bottom = rng.integers(40, 220, 3), rng.integers(40, 220, 3)
    gradient = np.linspace(0, 1, SIZE[1])[:, None, None]
    pixels = (top * (1 - gradient) + bottom * gradient).repeat(SIZE[0], axis=1)
    image = Image.fromarray(pixels.astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(image)
    for _ in range(12):
        x, y = rng.integers(0, SIZE[0]), rng.integers(0, SIZE[1])
        w, h = rng.integers(10, 90, 2)
        color = tuple(int(c) for c in rng.integers(0, 256, 3))
        if rng.random() < 0.5:
            draw.rectangle([x, y, x + w, y + h], fill=color)
        else:
            draw.ellipse([x, y, x + w, y + h], fill=color)
    draw.text((8, 8), name, fill=(255, 255, 255))
    return image


def noisy(image: Image.Image) -> Image.Image:
    rng = np.random.default_rng(0)
    pixels = np.asarray(image).astype(np.int16) + rng.normal(0, 8, (SIZE[1], SIZE[0], 3)).astype(np.int16)
    return Image.fromarray(pixels.clip(0, 255).astype(np.uint8), "RGB")


VARIANTS = {
    "blur": lambda image: image.filter(ImageFilter.GaussianBlur(1.2)),
    "noise": noisy,
    "half-res": lambda image: image.resize((SIZE[0] // 2, SIZE[1] // 2)).resize(SIZE, Image.Resampling.BICUBIC),
}


def main(output: Path = Path(__file__).parent.parent / "SampleImages") -> None:
    for group, names in SCENES.items():
        for name in names:
            reference = scene(name)
            variants = {key: make(reference) for key, make in VARIANTS.items()}

            # Folder layout: one subfolder per column, groups as nested folders.
            for column, image in {"reference": reference, **variants}.items():
                path = output / "folders" / column / group / f"{name}.png"
                path.parent.mkdir(parents=True, exist_ok=True)
                image.save(path)
            # File-name layout: flat folder, variant as suffix.
            flat = output / "names"
            flat.mkdir(parents=True, exist_ok=True)
            reference.save(flat / f"{name}_ref.png")
            for column, image in variants.items():
                image.save(flat / f"{name}_{column}.png")

    pair = output / "pair"
    pair.mkdir(parents=True, exist_ok=True)
    scene("kitchen").save(pair / "kitchen_ref.png")
    VARIANTS["blur"](scene("kitchen")).save(pair / "kitchen_blur.png")
    print(f"Wrote samples to {output}")


if __name__ == "__main__":
    typer.run(main)
