# Quaternion-guided stitching proof of concept

This tool is intentionally isolated from the Flutter application. It uses
NumPy and Pillow to reproject JPEGs into a 2048×1024 equirectangular image.
It does not perform full feature matching, exposure correction, lens
distortion correction, or multiband blending. An optional local pose refinement
can compare low-resolution luminance in overlapping regions.

The tool expects a `session.json` produced by the plugin after quaternion
persistence was added. Each frame must contain an `orientation` object with
`w`, `x`, `y`, `z`, and `timestampNanos`. The session should also contain the
portrait FOV used by the capture guide.

Sessions created before quaternion/FOV persistence was added cannot be
stitched reliably by this tool. Supplying a FOV on the command line does not
recover missing orientations; such a result must not be treated as a real
capture.

Run from the repository root:

```bash
python3 tool/stitching/stitch_session.py /path/to/session
```

To apply the optional local refinement:

```bash
python3 tool/stitching/stitch_session.py /path/to/session --refine
```

The refinement uses the recorded quaternion as its initial pose and searches
small yaw/pitch/roll corrections. It is not a replacement for feature-based
alignment and cannot remove parallax caused by moving the phone.

For the visual correspondence experiment, use:

```bash
python3 tool/stitching/stitch_session.py /path/to/session --visual-refine
```

This detects textured patches in overlapping photographs and scores their
projected rays on the sphere. It remains experimental: repeated patterns, low
light, lens distortion, and parallax can still produce incorrect matches.

To inspect the matches without changing any panorama:

```bash
python3 tool/stitching/stitch_session.py /path/to/session \
  --diagnose-matches \
  --output-dir tool/output/stitching/match_diagnostics
```

This writes `visual_match_report.json` and side-by-side `match_pair_*.jpg`
files with the proposed correspondences.

For the OpenCV/SciPy experiment ported from `sphere_py`:

```bash
python3 tool/stitching/stitch_session.py /path/to/session \
  --sift-refine \
  --blend-mode max \
  --output-dir tool/output/stitching/sift_result
```

Install its optional dependencies with:

```bash
python3 -m pip install -r tool/stitching/requirements-sift.txt
```

This mode applies EXIF orientation once, uses the resulting portrait image
dimensions for intrinsics, and reports the accepted RANSAC pairs and the
before/after angular error. It remains an offline experiment and does not
change the Flutter plugin.

`--blend-mode max` reproduces the external experiment's strategy: each
panorama pixel comes from the valid source image with the greatest distance
from its image borders. The default `blend` mode averages overlapping pixels.
`--blend-mode seam` reduces the weight of pixels that disagree strongly with
the composition already accumulated, producing a soft seam without selecting
an entire source image abruptly.
`--blend-mode cv-seam` uses OpenCV's `DpSeamFinder` with color gradients to
calculate masks before feathered composition.
`--blend-mode cv-multiband` adds OpenCV's multiband blender after the same seam
calculation, useful for low-frequency exposure differences.
`--blend-mode local-warp` is a conservative experiment that adds only the
lowest-error SIFT homography contributions; it does not replace the global
projection and must not be treated as a production stitcher.
`--blend-mode anti-ghost` performs a two-pass consensus selection and avoids
averaging conflicting copies of the same object.

To compensate exposure before composing:

```bash
python3 tool/stitching/stitch_session.py /path/to/session \
  --sift-refine --exposure-compensation \
  --output-dir tool/output/stitching/sift_exposure
```

The estimated gains are stored in `stitching_report.json`.

For an older session without persisted FOV, supply it explicitly:

```bash
python3 tool/stitching/stitch_session.py /path/to/session \
  --fov-horizontal 79.10 --fov-vertical 95.51
```

Outputs are written to `tool/output/stitching/<sessionId>/`:

- `panorama_preview.jpg`
- `coverage_mask.png`
- `overlap_map.png`
- `stitching_report.json`

The rear-camera convention is the one used by `SphereTargetProjection`: the
recorded quaternion maps camera-local vectors to global vectors and the
optical axis is local `-Z`. EXIF orientation is applied once with Pillow
before sampling.
