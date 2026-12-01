# GoldenImage

Image comparison using PSNR (Peak Signal-to-Noise Ratio), with optional edge-aware
and HDR variants. CPU path by default; a Metal GPU path is available for
`MTLTexture` inputs.

## Usage

```swift
import GoldenImage

let result = try ImageComparison().compare(image1, image2)
print("PSNR: \(result.psnr) dB")
print("Match: \(result.isMatch)") // true if PSNR >= 120 dB (effectively identical)

if let erodedPSNR = result.erodedPSNR {
    print("Eroded PSNR: \(erodedPSNR) dB")  // edge-aware, ignores 1px AA halos
    print("Match (ignoring edges): \(result.isMatchIgnoringEdges)")
}
```

### Choosing your own threshold

`isMatch` and `isMatchIgnoringEdges` use a strict 120 dB threshold meaning
*"effectively identical"*. For many real comparisons that's too strict —
lossy compression, font hinting differences, or different rasterizers will
easily drop PSNR into the 40–60 dB range while still being visually
indistinguishable. Compare against your own threshold instead:

```swift
let result = try ImageComparison().compare(image1, image2)

// Common thresholds:
//   60 dB — nearly indistinguishable, tolerates encoder noise
//   40 dB — good visual match, tolerates JPEG / heavy resampling
//   30 dB — acceptable for thumbnails / previews
let threshold = 40.0
#expect(result.psnr >= threshold)
```

For the golden-image flow, pass your threshold to `GoldenImageComparison`:

```swift
let golden = GoldenImageComparison(
    imageDirectory: goldensDirectory,
    psnrThreshold: 40.0  // accept anything 40 dB or better
)
```

For the CLI use `--threshold`:

```bash
golden-image-compare --threshold 40 a.png b.png
```

### Supported inputs

The `ImageComparison` type has overloads for:

- `CGImage` — Core Graphics images (CPU path)
- `CIImage` — Core Image (rendered to CGImage first, CPU path)
- `MTLTexture` — Metal textures (GPU path; see *Feature matrix* below)
- `URL` — Loads the file, then uses the CPU path
- `SwiftUI.Image` — Rendered via `ImageRenderer`, CPU path

### Difference images

```swift
let diff        = try ImageComparison().differenceImage(image1, image2)
let erodedDiff  = try ImageComparison().erodedDifferenceImage(image1, image2)
```

`erodedDifferenceImage` applies a 3×3 morphological erosion so single-pixel
differences (such as anti-aliasing halos along shape edges) are suppressed.

### Edge-aware PSNR (`erodedPSNR`)

When comparing two rasterizations of the same artwork — for example a SwiftUI
Canvas render vs. a custom Metal renderer — the shapes are typically pixel-
accurate in their interiors but differ by roughly one pixel of anti-aliasing
along edges. This edge noise can pull PSNR into the 30s even when the images
are visually identical.

`erodedPSNR` computes PSNR after applying a 3×3 erosion to the per-pixel
squared-error map (any pixel with a zero-error neighbor is discarded). Solid
regions of error survive; single-pixel halos disappear.

**Caveat.** The kernel cannot distinguish a genuine single-pixel-wide feature
(a 1pt stroke, a hairline, an isolated pixel) from an AA halo — both are
erased. Treat `psnr` as the primary signal and `erodedPSNR` as a secondary
check answering *"does the difference survive edge erosion?"*.

### HDR comparison

Float-component images, >8bpc images, and images in extended-range color
spaces are automatically routed to an HDR comparison path that uses a
`peak=1.0` reference (vs. `peak=255` for 8-bit SDR). Detection is based on
`CGImage.bitmapInfo`, `bitsPerComponent`, and the color space.

### Perceptual distance (LPIPS)

PSNR counts pixel error, so it rewards blur. `perceptualDistance` returns
[LPIPS](https://arxiv.org/abs/1801.03924) (AlexNet, v0.1), which tracks human
judgement better. 0 means identical; lower is closer.

```swift
let distance = try ImageComparison().perceptualDistance(image1, image2)
```

It runs on the GPU with MPSGraph. Images are read as sRGB and composited over
black. Both sides must be at least 31 pixels. The CLI prints it with `--lpips`.

The weights (`Sources/GoldenImage/Resources/lpips-alex.bin`, float16) come
from `Scripts/export_lpips_weights.py export`. The LPIPS weights are BSD-2
(Zhang et al.); the AlexNet weights are from torchvision (BSD-3).

### Golden-image testing

```swift
let golden = GoldenImageComparison(
    imageDirectory: URL(fileURLWithPath: "Tests/GoldenImages"),
    options: .ignoreEdgeAAHalos,   // optional: accept edge-only differences
    psnrThreshold: 120.0
)
let matches = try golden.image(image: rendered, matchesGoldenImageNamed: "my_test")
```

If no golden image exists at that name, the input image is written to
`failureOutputDirectory` (or `FileManager.default.temporaryDirectory` +
`GoldenImages/` by default) and
`GoldenImageError.noGoldenImage(savedTo:)` is thrown — so you can inspect the
output and promote it to the golden directory manually.

### Use in a unit test (Swift Testing)

```swift
import GoldenImage
import Testing

@Test
func renderedShape_matchesGolden() throws {
    let rendered = MyRenderer().render(...)
    let golden = GoldenImageComparison(imageDirectory: goldensDirectory)
    #expect(try golden.image(image: rendered, matchesGoldenImageNamed: "circle"))
}
```

On the first run there's no golden yet, so the call throws
`GoldenImageError.noGoldenImage(savedTo:)` and writes the rendered image to
`savedTo`. Inspect it, copy it into `goldensDirectory`, and the next run
compares against it.
Subsequent runs compare against the saved golden.

## CLI

A `golden-image-compare` executable is included for ad-hoc PSNR comparisons
from the command line, including a macOS preview window. Run with `--help`
for flags and usage.

```bash
# Write a color diff (per-channel |A-B| × 4; black = identical)
golden-image-compare a.png b.png --diff-output diff.png --diff-gain 4
```

`ImageComparison.colorDifferenceImage(_:_:gain:)` produces the same image from code.

## Feature matrix

| Feature                   | CGImage / URL / CIImage / Image | MTLTexture |
|---------------------------|:-:|:-:|
| Standard PSNR             | ✅ | ✅ |
| Eroded PSNR               | ✅ | ✅ |
| HDR / float inputs        | ✅ | ✅ (float pixel formats) |
| Difference image          | ✅ | ✅ |
| Eroded difference image   | ✅ | ✅ |
| Color-space mismatch check| ✅ | Pixel-format check only |
| LPIPS (`perceptualDistance`) | CGImage / URL only | ✅ |

The `MTLTexture` overloads are for Metal-native callers. The squared-error map is
computed on the GPU; erosion and the difference image are built on the CPU from it.
Textures carry no color space, so both must share a pixel format; float formats
compare with peak 1.0. For LPIPS, pass `isLinear:` if the default guess (linear for
`_srgb` and float formats, sRGB-encoded otherwise) is wrong for your textures.

## Platforms

macOS 15+, iOS 18+. Swift 6.1. Preview window is macOS-only.

## License

MIT
