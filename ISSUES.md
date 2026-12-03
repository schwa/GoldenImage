# ISSUES.md

---

## 1: HDR comparison

+++
status: closed
priority: medium
kind: none
created: 2025-11-18T00:00:00Z
updated: 2026-04-24T20:20:34Z
closed: 2026-04-24T20:20:34Z
+++

---

## 2: Replace disabled ImageCompareTests with tests that don't depend on ImageMagick

+++
status: closed
priority: medium
kind: task
created: 2026-03-06T00:00:00Z
updated: 2026-04-24T20:23:32Z
closed: 2026-04-24T20:23:32Z
+++

14 tests in ImageCompareTests.swift are disabled because ImageMagick doesn't support EXR. These tests compare CPU/GPU PSNR results against ImageMagick as a reference. Need to either: remove the ImageMagick dependency from these tests (just test CPU vs GPU), or convert test images to a format ImageMagick supports (e.g. PNG) before comparing.

---

## 3: Edge-aware PSNR that ignores 1px AA halos

+++
status: closed
priority: medium
kind: feature
created: 2026-04-24T19:42:18Z
updated: 2026-04-24T20:03:44Z
closed: 2026-04-24T20:03:44Z
+++

Add a PSNR variant that excludes thin single-pixel differences (such as anti-aliasing halos along shape edges) from the error sum, so genuine interior mismatches aren't drowned out by unavoidable rasterizer edge differences.

## Motivation

When comparing two rasterized versions of the same vector artwork (e.g. SwiftUI Canvas vs a custom Metal renderer), the shapes are typically pixel-accurate in their interiors but differ by ~1 pixel of anti-aliasing along edges. This edge noise pulls PSNR down into the 30s even when the images are visually identical, making PSNR a poor signal for detecting real regressions.

A visual 'cleaned diff' using `CIMorphologyMinimum` (radius 1) on the diff image already confirms that eroding the per-pixel error removes the halo and leaves only meaningful differences.

## Proposal

Add an `erodedPSNR` (name TBD) computation that mirrors the visual erosion:

1. Compute the per-pixel squared-error map between A and B.
2. Apply a morphological erosion (minimum filter, radius 1) to that error map — equivalently, zero out any error pixel that has a zero-error neighbor.
3. Average the eroded error map and convert to dB as usual.

This is mathematically consistent with the 'cleaned diff' view: thin bright error pixels adjacent to matching pixels are discarded; solid error regions survive.

## API sketch

Extend `ImageComparison` with a second result field, e.g.:

```swift
public struct ComparisonResult {
    public let psnr: Double
    public let erodedPSNR: Double  // new
    // ...
}
```

Or provide an option on `compare` to select the mode.

## Notes

- Downsample-then-PSNR (2x box) was considered but is less consistent with the eroded-diff visualization and less selective.
- Erosion is asymmetric (only affects bright-on-dark), which matches how the per-pixel squared-error map is structured.
- Context: discovered while tuning the VectorDemo app in the Vector project, which displays A / B / Diff / PSNR per shape.

---

## 4: Generate diff image between two images

+++
status: closed
priority: medium
kind: feature
created: 2026-04-24T19:56:07Z
updated: 2026-04-24T20:13:21Z
closed: 2026-04-24T20:13:21Z
+++

Add a way to generate a visualization image showing the diff between two images.

---

## 5: GPU (MTLTexture) path feature parity with CPU

+++
status: closed
priority: medium
kind: enhancement
labels: effort:l, area:gpu
created: 2026-04-24T20:24:31Z
updated: 2026-12-01T17:28:41Z
closed: 2026-12-01T17:28:41Z
+++

The GPU comparison path (via TextureCompare, used by the MTLTexture overload of ImageComparison.compare) only implements a subset of what the CPU path provides. Clients using the default CGImage/URL/CIImage/Image overloads are unaffected (those all route to CPU), but callers passing MTLTexture directly get weaker functionality.

Gaps to close:

1. **Eroded PSNR.** CPU path returns result.erodedPSNR; GPU path leaves it nil. Either port the 3x3 erosion to a Metal kernel operating on the per-pixel squared-error buffer, or read the buffer back and erode on the CPU.

2. **HDR / float textures.** The Metal shader (calculateSquaredDifferences) is hardcoded for 8-bit texture sampling and uses peak=255 in the PSNR formula. For rgba16Float / rgba32Float textures it should use peak=1.0. Needs either a separate HDR kernel or a generic one with a peak uniform.

3. **Difference image generation.** CPU has differenceImage(_:_:) and erodedDifferenceImage(_:_:); no MTLTexture equivalent exists.

4. **Color-space mismatch validation.** CPUCompare.compareDetailed throws colorSpaceMismatch when the two inputs disagree; the MTLTexture path only checks dimensions. MTLTextures don't carry CGColorSpace directly but we could at least check pixelFormat equivalence and document the expectation.

Current test coverage asserts CPU == GPU within 1 dB for standard PSNR on SDR images, which is the only overlap. Closing any of these would let us extend that oracle check further.

- `2026-12-01T17:25:44Z`: Also missing on the MTLTexture path: LPIPS (perceptualDistance, added in #11) only takes CGImage/URL.

---

## 6: compare and differenceImage silently return wrong results when input color spaces don't match

+++
status: closed
priority: medium
kind: bug
created: 2026-04-25T21:38:34Z
updated: 2026-04-25T21:49:31Z
closed: 2026-04-25T21:49:31Z
+++

Both `ImageComparison.compare(_:_:)` and `differenceImage(_:_:)` walk pixel bytes assuming the two CGImages share a color space, but neither validates this. Feeding mismatched images (e.g. linear-sRGB vs sRGB) returns plausible-looking garbage:

- PSNR comes back low/wrong (bytes interpreted in the wrong gamma)
- Diff image can come back black/empty even when the images visibly differ

Repro: render one image into a CGContext with `CGColorSpace.linearSRGB` (16bpc), another into a normal sRGB texture, pass both to `compare` / `differenceImage`. PSNR will be low, diff will be near-black.

Suggested fix (one of):
1. `precondition(lhs.colorSpace == rhs.colorSpace)` (or at least same name/model).
2. Auto-convert one to match the other (probably via CGContext re-draw into a canonical sRGB-8 context internally) before computing.

Today users have to remember to manually re-encode both images into the same color space before calling these APIs, and forgetting silently produces wrong numbers.

---

## 7: Build warns 'missing creator for mutated node' for the resource bundle

+++
status: closed
priority: low
kind: bug
labels: effort:s
created: 2026-10-06T18:29:09Z
updated: 2026-10-07T17:24:42Z
closed: 2026-10-07T17:24:42Z
+++

Building a package that depends on GoldenImage (seen in MetalSprocketsGLTF with xcb test, Xcode 27.0 build system, macOS) prints:

warning: missing creator for mutated node: ('<package>/.build/out/Products/Debug/GoldenImage_GoldenImage.bundle/Contents/MacOS')

It is the only build warning left in MetalSprocketsGLTF. The bundle comes from the GoldenImage target's resources (.process("TextureComparison.metal")). Cause not verified: my guess is the processed Metal shader (a metallib in the resource bundle) makes the build system create Contents/MacOS in a resources-only bundle without a task that declares it. Possible fixes to try: compile the shader from source at runtime (makeLibrary(source:)) or with a different resource rule, and check whether the warning goes away.

---

## 8: Metal shader is compiled from source at runtime instead of shipping a precompiled metallib

+++
status: closed
priority: low
kind: task
created: 2026-10-07T17:24:58Z
updated: 2026-10-07T17:32:34Z
closed: 2026-10-07T17:32:34Z
+++

The fix for #7 switched TextureComparison.metal from .process to .copy in Package.swift. As a result the bundle ships the raw .metal source and the shader is compiled at runtime via makeLibrary(source:) on first use.

Downsides of runtime source compilation:
- Compilation cost on first use instead of build time.
- Shader errors surface at runtime rather than build time.
- Ships source instead of a compiled metallib.

Want to compile the shader at build time (ship a metallib) while still avoiding the 'missing creator for mutated node' warning from #7.

---

## 9: Mismatched images are not saved to failureOutputDirectory

+++
status: closed
priority: medium
kind: bug
created: 2026-10-15T21:57:51Z
updated: 2026-10-15T22:05:40Z
closed: 2026-10-15T22:05:40Z
+++

GoldenImageComparison.image(image:matchesGoldenImageNamed:) only writes the rendered image when no golden exists. When a golden exists but PSNR is below the threshold, it returns false and writes nothing, even when failureOutputDirectory is set. There is also no PSNR value in the result.

Seen in MetalSprocketsSceneGraph: the shadows-spot and shadows-point golden tests failed with 'Failure images are in <failureOutputDirectory>', but the directory had no new files. The only way to see the render was to delete the golden and rerun.

Expected: on a mismatch, the rendered image (and ideally a diff) is saved to failureOutputDirectory, and the measured PSNR is available to the caller.
Actual: false is returned and nothing is written.

---

## 10: Replace local MetalCompilerPlugin with external schwa/MetalCompilerPlugin package

+++
status: closed
priority: medium
kind: task
created: 2026-10-15T22:09:04Z
updated: 2026-10-15T22:09:52Z
closed: 2026-10-15T22:09:52Z
+++

Plugins/MetalCompilerPlugin is a local copy of functionality already provided by https://github.com/schwa/MetalCompilerPlugin (used by Splats). Add the package dependency, use .plugin(name: "MetalCompilerPlugin", package: "MetalCompilerPlugin") on the GoldenImage target, delete Plugins/MetalCompilerPlugin, and verify the metallib still loads via makeDefaultLibrary(bundle:). Run tests.

---

## 11: No perceptual metric (LPIPS): comparisons are PSNR-only

+++
status: closed
priority: low
kind: feature
created: 2026-11-30T23:31:11Z
updated: 2026-12-01T17:21:31Z
closed: 2026-12-01T17:21:31Z
+++

GoldenImage scores images only by PSNR (plus the eroded and HDR variants). PSNR counts pixel error, so it rewards blur and does not track what a person sees: a soft image can score higher than a crisp one that looks closer.

LPIPS (Learned Perceptual Image Patch Similarity, Zhang et al. 2018, https://arxiv.org/abs/1801.03924) compares deep-net features and was tuned to match human judgements. Lower is better; 0 is identical.

Example from the splat-upscaler project (~/Shared/Projects/Scratch/splat-upscaler, docs/findings.md), 2x upscales against a native render:

| Method | PSNR | LPIPS |
| --- | --- | --- |
| Bicubic | 40.05 dB | 0.0275 |
| FSR1 EASU | 39.97 dB | 0.0191 |
| MetalFX spatial | 38.55 dB | 0.0317 |

EASU is lower than bicubic on PSNR but clearly better on LPIPS. GoldenImage cannot show that difference.

---

## 12: No tests apply known, controlled changes to an image and check the scores

+++
status: closed
priority: medium
kind: task
labels: effort:m, area:testing
created: 2026-12-01T17:22:52Z
updated: 2026-12-01T17:31:09Z
closed: 2026-12-01T17:31:09Z
+++

All near-miss tests compare either two separately rendered SwiftUI Canvas images or fixed fixture pairs on disk. No test takes one image, changes it in code by a known amount, and checks how PSNR, eroded PSNR, and LPIPS respond.

So there is no check that the metrics react as expected to common real-world differences, or that the response grows with the size of the change.

Changes not covered:
- Flip a single pixel (and a few scattered pixels)
- Colour shift (hue, brightness, one channel offset)
- Draw a thin line or small shape over the image
- 1px translation
- Blur
- Added noise
- Lossy (JPEG) round-trip
- Alpha change

Expected: for each change, the tests show the direction and rough size of each metric's response (e.g. one flipped pixel barely moves eroded PSNR; blur drops PSNR a little but raises LPIPS clearly).

- `2026-12-01T17:25:38Z`: Related: #13 (resized copies) is split out from this.

---

## 13: No tests cover comparing an image with a resized copy

+++
status: closed
priority: low
kind: task
labels: effort:s, area:testing
created: 2026-12-01T17:22:52Z
updated: 2026-12-01T17:31:40Z
closed: 2026-12-01T17:31:40Z
+++

No test compares an image against a resized version of itself (downscale then upscale back to the original size, or different resampling filters).

This is a common real case (upscalers, retina vs non-retina renders) and the one where PSNR and LPIPS are known to disagree (see #11). It is not known how either metric scores these pairs.

Comparing images of different sizes directly throws dimensionMismatch; this issue is only about same-size resampled copies.

- `2026-12-01T17:25:38Z`: Related: #12 (other controlled changes).

---

## 14: GoldenImageComparison.Options.copyToTemp overlaps roundTripToDisk and ignoreAlpha

+++
status: closed
priority: medium
kind: bug
created: 2026-12-01T17:39:16Z
updated: 2026-12-01T17:56:45Z
closed: 2026-12-01T17:56:45Z
+++

In Sources/GoldenImage/GoldenImageComparison.swift the option raw values are:

- roundTripToDisk = 1 << 0  (1)
- ignoreAlpha     = 2 << 0  (2)
- copyToTemp      = 3 << 0  (3)
- ignoreEdgeAAHalos = 1 << 2 (4)

copyToTemp (3) is the union of roundTripToDisk and ignoreAlpha, so:

1. options.contains(.copyToTemp) is true whenever both roundTripToDisk and ignoreAlpha are set.
2. Setting .copyToTemp also turns on roundTripToDisk and ignoreAlpha.

Expected: each option is an independent bit.

---

## 15: HDR comparison path ignores color-space mismatch that the SDR path rejects

+++
status: closed
priority: low
kind: bug
created: 2026-12-01T17:39:16Z
updated: 2026-12-01T17:57:57Z
closed: 2026-12-01T17:57:57Z
+++

CPUCompare.compareDetailed sends images to one of two paths:

- SDR (8-bit): throws TextureComparisonError.colorSpaceMismatch when the two images have different color spaces.
- HDR (float, >8bpc, or extended-range): draws both into extendedLinearSRGB and compares, with no color-space check.

So the same pair of differently-tagged images throws or compares depending on bit depth.

Repro:
1. Take a 16-bit image (e.g. Tests/GoldenImageTests/Resources/alpha_blend.png) and a same-size Display P3 copy.
2. ImageComparison().compare(a, b) returns a result.
3. Do the same with 8-bit sRGB vs Display P3 copies: it throws colorSpaceMismatch.

Expected: both paths behave the same way (either both reject or both convert).

---

## 16: No way to choose a background for transparent images

+++
status: closed
priority: medium
kind: feature
labels: effort:m
created: 2026-12-02T17:21:02Z
updated: 2026-12-02T17:29:28Z
closed: 2026-12-02T17:29:28Z
+++

Transparent images are always compared, diffed, and run through LPIPS as if composited over black (premultiplied alpha in Rendering.swift, CPUCompare.swift, LPIPS.swift). There is no option to force a different solid background color. Content that differs only in transparent regions, or whose color is close to black, can be hard to judge.

---

## 17: No checkerboard background option for transparent images

+++
status: closed
priority: medium
kind: feature
labels: effort:s
depends: 16
created: 2026-12-02T17:21:02Z
updated: 2026-12-02T17:30:05Z
closed: 2026-12-02T17:30:05Z
+++

Transparent images can only be composited over black. A checkerboard background is not available. It would make alpha differences visible in comparisons and in saved/difference images.

- `2026-12-02T17:27:01Z`: Related to #16: both add a way to choose what transparent pixels are composited over.

---

## 18: GoldenImageComparison ignores the copyToTemp option

+++
status: closed
priority: medium
kind: bug
labels: effort:s, wontfix
created: 2026-12-02T17:21:06Z
updated: 2026-12-02T17:34:48Z
closed: 2026-12-02T17:34:48Z
+++

GoldenImageComparison.Options.copyToTemp is public, but compare(image:toGoldenImageNamed:) does nothing with it. Setting it has no effect.

- `2026-12-02T17:34:48Z`: Won't fix: the option is being removed instead (#20). Missing and mismatched goldens are already saved to failureOutputDirectory.

---

## 19: GoldenImageComparison ignores the ignoreAlpha option

+++
status: closed
priority: medium
kind: bug
labels: effort:s
created: 2026-12-02T17:21:06Z
updated: 2026-12-02T17:28:19Z
closed: 2026-12-02T17:28:19Z
+++

GoldenImageComparison.Options.ignoreAlpha is public, but compare(image:toGoldenImageNamed:) does nothing with it. Alpha differences still affect PSNR when it is set.

---

## 20: GoldenImageComparison.Options.copyToTemp is public but has no purpose

+++
status: closed
priority: medium
kind: task
labels: effort:xs, breaking
created: 2026-12-02T17:34:45Z
updated: 2026-12-02T17:35:10Z
closed: 2026-12-02T17:35:10Z
+++

copyToTemp is a public option that does nothing. Missing and mismatched goldens are already written to failureOutputDirectory, so the option has no use. Its presence suggests a feature that does not exist. Removing it is a breaking API change.

---

## 21: ImageCompare example app does not use the GoldenImage package

+++
status: closed
priority: medium
kind: task
labels: effort:xs, area:image-compare
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:16:20Z
closed: 2026-12-02T18:16:20Z
+++

Examples/ImageCompare is a fresh template app. It does not link the GoldenImage package, so it cannot compute PSNR or LPIPS.

---

## 22: ImageCompare cannot compare two images

+++
status: closed
priority: medium
kind: feature
labels: effort:m, area:image-compare
depends: 21
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:17:35Z
closed: 2026-12-02T18:17:35Z
+++

There is no way to open two images (file picker or drag and drop) and see their PSNR and LPIPS scores. This is the default mode of the app. Size mismatches and unreadable files need a visible error.

---

## 23: ImageCompare has no side-by-side view

+++
status: closed
priority: medium
kind: feature
labels: effort:s, area:image-compare
depends: 21, 22
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:18:01Z
closed: 2026-12-02T18:18:01Z
+++

The two-image comparison cannot show the images next to each other with synchronized zoom and pan.

---

## 24: ImageCompare has no slider view

+++
status: closed
priority: medium
kind: feature
labels: effort:s, area:image-compare
depends: 21, 22
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:18:40Z
closed: 2026-12-02T18:18:40Z
+++

The two-image comparison cannot show one image over the other with a draggable split line.

---

## 25: ImageCompare has no difference view

+++
status: closed
priority: medium
kind: feature
labels: effort:s, area:image-compare
depends: 21, 22
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:19:03Z
closed: 2026-12-02T18:19:03Z
+++

The two-image comparison cannot show a difference image. Subtle differences need an adjustable gain.

---

## 26: ImageCompare cannot compare folders of images

+++
status: closed
priority: medium
kind: feature
labels: effort:m, area:image-compare
depends: 21
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:20:33Z
closed: 2026-12-02T18:20:33Z
+++

There is no batch mode. The user cannot pick a reference folder plus any number of candidate folders, matched by file name, and score every candidate against its reference (PSNR and LPIPS). Large batches need progress and must not block the UI. Reference: ~/Projects/Scratch/image-batch-compare (Python tool producing an HTML report with the same table and viewer modes).

---

## 27: ImageCompare has no results table for batch comparisons

+++
status: closed
priority: medium
kind: feature
labels: effort:m, area:image-compare
depends: 21, 26
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:21:34Z
closed: 2026-12-02T18:21:34Z
+++

Batch results have no table view. Expected, as in the reference screenshot: one row per set, a reference thumbnail column, one thumbnail column per candidate with a score badge, sortable columns, an optional group column with a filter, and per-candidate summary stats (mean, median, min, max). Clicking a thumbnail opens the two-image viewer for that pair. Reference: ~/Projects/Scratch/image-batch-compare (Python tool producing an HTML report with the same table and viewer modes).

---

## 28: ImageCompare cannot export results as CSV

+++
status: closed
priority: medium
kind: feature
labels: effort:s, area:image-compare
depends: 21, 26
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:22:13Z
closed: 2026-12-02T18:22:13Z
+++

Batch results cannot be exported. Expected: one row per set, one PSNR and one LPIPS column per candidate.

---

## 29: ImageCompare is not usable on iOS

+++
status: open
priority: medium
kind: feature
labels: effort:m, area:image-compare, deferred
depends: 21
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:55:51Z
+++

The app targets macOS and iOS, but nothing confirms that file and folder access, the viewer modes, and the results table work on iOS.

- `2026-12-02T18:55:51Z`: Deferred: app is macOS-only for now (per user); iOS removed from SUPPORTED_PLATFORMS.

---

## 30: ImageCompare example app does not exist yet

+++
status: closed
priority: medium
kind: feature
labels: effort:l, area:image-compare, has-subtasks
depends: 21, 22, 23, 24, 25, 26, 27, 28, 29
created: 2026-12-02T18:14:34Z
updated: 2026-12-02T18:27:37Z
closed: 2026-12-02T18:27:37Z
+++

Examples/ImageCompare is a macOS and iOS app built on GoldenImage for comparing images. By default it compares two images: it shows PSNR and LPIPS, with side-by-side, slider, and difference views. It also compares many folders of images at once, shows the results in a sortable thumbnail table, and exports CSV. Reference: ~/Projects/Scratch/image-batch-compare (Python tool producing an HTML report with the same table and viewer modes).

---

## 31: ImageCompare needs manual mode and folder setup instead of inferring structure from drops

+++
status: closed
priority: medium
kind: enhancement
labels: effort:l, area:image-compare
created: 2026-12-02T18:31:13Z
updated: 2026-12-02T18:34:42Z
closed: 2026-12-02T18:34:42Z
+++

The app has two tabs (Two Images, Folders) and needs explicit folder pickers. Expected (per user): one window that is entirely a drop target. Dropping 1 image opens side-by-side with an empty right pane that accepts a second image; dropping 2 images shows them side by side; dropping a folder with 2+ image subfolders (or several folders) opens the table. Structure is inferred from folder layout or file naming (for example kitchen_ref.png, kitchen_bicubic.png). The user can override the inferred structure (interpretation, reference column, included columns).

---

## 32: No benchmark for comparison throughput

+++
status: closed
priority: medium
kind: task
labels: effort:s
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:26:56Z
closed: 2026-12-02T20:26:56Z
+++

There is no repeatable measurement of how long PSNR, difference images, and LPIPS take for a typical image pair (for example 2 MP) on the CPU and GPU paths. Without it, moving work to the GPU cannot be shown to help.

- `2026-12-02T20:26:56Z`: Baseline (Release, 2048x1024, median of 5): textures x2 2.69 ms; PSNR CPU 34.69 / GPU 15.50 ms; gray diff CPU 21.71 / GPU 5.57 ms; color diff CPU 15.08 ms; LPIPS CGImage 42.61 / MTLTexture 44.84 ms. Debug builds are 10-100x slower on CPU paths (PSNR CPU 3650 ms).

---

## 33: GPU PSNR reads every per-pixel error back to the CPU

+++
status: closed
priority: medium
kind: enhancement
labels: effort:m
depends: 32
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:30:08Z
closed: 2026-12-02T20:30:08Z
+++

TextureCompare.squaredErrors writes one float per pixel to a shared buffer, then copies it into a [Double] on the CPU. The sum (PSNR) and the morphological erosion (erodedPSNR) then run on the CPU in CPUCompare. Only the squared-difference step runs on the GPU.

- `2026-12-02T20:30:08Z`: Squared errors, erosion, and both sums now run in one GPU command buffer; only per-threadgroup partial sums (256 px each) are read back. Release 2 MP: PSNR GPU 15.50 -> 1.20 ms.

---

## 34: GPU difference image is assembled on the CPU

+++
status: closed
priority: medium
kind: enhancement
labels: effort:s
depends: 32
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:31:21Z
closed: 2026-12-02T20:31:21Z
+++

ImageComparison.differenceImage(MTLTexture, MTLTexture) gets per-pixel errors from the GPU, then builds the grayscale image (and the optional erosion) on the CPU with CPUCompare.differenceImage. The result is a CGImage built from a CPU array.

- `2026-12-02T20:31:21Z`: Gray difference and its erosion now run on the GPU; only the 8-bit result is read back. Release 2 MP: 5.57 -> 1.20 ms.

---

## 35: No GPU path for the color difference image

+++
status: closed
priority: medium
kind: enhancement
labels: effort:s
depends: 32
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:33:11Z
closed: 2026-12-02T20:33:11Z
+++

colorDifferenceImage (per-channel |A - B| * gain) exists only for CGImage and runs per pixel on the CPU in CPUCompare. There is no MTLTexture overload.

- `2026-12-02T20:33:11Z`: Added colorDifferenceImage(MTLTexture, MTLTexture, gain:isLinear:). Release 2 MP: 1.85 ms vs CPU 15.08 ms. 8-bit linear textures (texture(from:)) lose some precision near black after sRGB re-encoding; mean RGB difference vs CPU < 0.5 levels at gain 4.

---

## 36: LPIPS texture input round-trips through CPU memory

+++
status: closed
priority: medium
kind: enhancement
labels: effort:m
depends: 32
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:34:30Z
closed: 2026-12-02T20:34:30Z
+++

perceptualDistance(MTLTexture, MTLTexture) runs makeLPIPSInput on the GPU, copies the result into [Float] arrays, concatenates them on the CPU, then copies them into Data for MPSGraphTensorData. The CGImage overload builds the planar input entirely on the CPU (LPIPS.planarRGB).

- `2026-12-02T20:34:30Z`: Both images' LPIPS input is written into one private MTLBuffer and fed to MPSGraph directly (no CPU copy). The CGImage path now uploads 8-bit sRGB pixels and uses the same kernel; LPIPS.planarRGB removed. Release 2 MP: MTLTexture 26.8 -> 16.2 ms, CGImage 29.6 -> 18.8 ms.

---

## 37: LPIPS builds and compiles a new MPSGraph for every comparison

+++
status: closed
priority: medium
kind: enhancement
labels: effort:s
depends: 32
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:27:47Z
closed: 2026-12-02T20:27:47Z
+++

LPIPS.distance creates an MPSGraph, adds the placeholder, builds the whole network, and runs it on each call. Nothing is cached between calls, even when image sizes repeat, so every comparison pays graph construction and compilation cost.

- `2026-12-02T20:27:47Z`: Cached one graph per input size (serialized run per graph). Release 2 MP: LPIPS MTLTexture 44.84 -> 26.79 ms, CGImage 42.61 -> 29.61 ms.

---

## 38: No public way to make comparison textures from CGImage

+++
status: closed
priority: medium
kind: enhancement
labels: effort:s
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:28:26Z
closed: 2026-12-02T20:28:26Z
+++

The GPU compare APIs take MTLTexture, but makeTexture(from:device:) is internal. Clients that start from image files or CGImages (such as the ImageCompare example) cannot use the GPU path without writing their own conversion, which must match the premultiplied linear-sRGB layout the CPU path uses.

---

## 39: ImageCompare scores and diffs images on the CPU

+++
status: closed
priority: medium
kind: enhancement
labels: effort:m, area:image-compare
depends: 38, 33, 34, 35
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:35:05Z
closed: 2026-12-02T20:35:05Z
+++

PairComparison converts both images to 8-bit sRGB CGImages and calls the CGImage APIs, so PSNR and difference images run on the CPU for both the pair view and batch scoring.

---

## 40: Changing the difference gain recomputes the whole difference image

+++
status: closed
priority: medium
kind: enhancement
labels: effort:s, area:image-compare
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:38:28Z
closed: 2026-12-02T20:38:28Z
+++

In ImageCompare's difference view, every gain or style change runs PairComparison.differenceImage again over all pixels. Gain is a per-pixel scale that could be applied at display time.

- `2026-12-02T20:38:28Z`: Textures now upload once per pair (PairComparison.PreparedPair); gain/style changes only rerun the GPU difference (~1-2 ms at 2 MP). Gain is not applied at display time: the 8-bit difference image at gain 1 rounds small differences to 0, so display-time gain would hide them.

---

## 41: Image comparison work runs mostly on the CPU

+++
status: closed
priority: medium
kind: enhancement
labels: effort:l, has-subtasks
depends: 32, 33, 34, 35, 36, 37, 38, 39, 40
created: 2026-12-02T20:22:08Z
updated: 2026-12-02T20:22:38Z
closed: 2026-12-02T20:22:38Z
+++

PSNR, erosion, difference images, and LPIPS input preparation all do per-pixel work on the CPU, even on the texture paths. The ImageCompare app uses only the CGImage (CPU) APIs. Goal: move as much of this as possible to the GPU, measured by a benchmark.

---

## 42: Semi-transparent pixels compare differently for an in-memory image and the same image loaded from PNG

+++
status: closed
priority: medium
kind: bug
created: 2026-12-03T03:53:26Z
updated: 2026-12-03T17:37:53Z
closed: 2026-12-03T17:37:53Z
+++

In 0.1.9, GoldenImageComparison reports a mismatch between a rendered CGImage and a golden PNG of that same render when the image has semi-transparent pixels.

Seen in SceneSprockets (SceneSprocketsDemoSupport golden tests, issue SceneSprockets#691):
1. Render a scene with a transparent clear color and semi-transparent pixels (thin anti-aliased line overlays, additive particle haze). The CGImage is 8-bit sRGB, premultipliedFirst, byteOrder32Little.
2. Record it as the golden (the normalized image written by GoldenImageComparison).
3. Render again and compare, with and without a background (.color(dark gray)).

Expected: match (ImageMagick reports the saved render and the golden as identical, PSNR 120).
Actual: below the 40 dB threshold for the four goldens with semi-transparent pixels. Opaque goldens pass. With 0.1.7 the same goldens pass.

With options: .roundTripToDisk, every golden fails, opaque ones included.

My guess (not verified): the in-memory image and the PNG-loaded image differ in premultiplied vs straight alpha, so compositing (over black when background is nil, or over the background) gives different colors where alpha is between 0 and 1.

---
