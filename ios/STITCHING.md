# iOS stitching: implementation and Android audit

## Executed Android flow

`Sphere360Plugin.generatePanorama` calls `SpherePanoramaGenerator.generate` on a single-thread executor. The generator resolves a composition string and pose-refinement mode, then calls `SphereReferencePanoramaGenerator.generate`. The resolution's `executed` strategy is not passed through: only its requested string is recorded. `SphereSeamComposer` is not called by this flow.

The reference generator performs these stages:

1. Reads `session.json`, the horizontal/vertical FOV, optional `cameraCalibration`, each frame path, and each frame's `orientation` quaternion. It decodes images with EXIF orientation and skips frames without a usable pose or image. It does not check the synchronization reliability/timestamp fields.
2. Builds camera intrinsics from `intrinsicCalibration` when present, scales and center-crop-adjusts them to the decoded image, otherwise derives focal lengths from the session FOV. Distortion coefficients are not applied.
3. Calls `SpherePoseRefiner`. The default service mode is disabled. The capture screen explicitly requests `VISUAL_REFINEMENT`; when OpenCV initializes, the refiner uses ORB, Hamming ratio matching, spherical-overlap candidate pairs, 240-iteration rotation RANSAC/Wahba estimates, sensor-deviation rejection, and a sensor-regularized rotation graph update. It falls back to the original sensor poses if no edges pass, reprojection does not improve, or any correction exceeds 5 degrees. This is opt-in, not a universal stage.
4. Projects camera pixels into a 1024x512 equirectangular label grid using each quaternion and intrinsics. It uses bilinear image sampling, the camera optical-axis `-Z` convention, periodic longitude, and clamped latitude. There is no lens-distortion correction.
5. Chooses an initial source per pixel using a center-weight score, then runs six ICM sweeps with a color-difference/label-change penalty. This is explicitly an approximation to OpenCV `DpSeamFinder COLOR_GRAD`; there is no Graph Cut or multiscale coarse-to-fine seam optimization in the executed path. `SphereSeamComposer` is separate and unused here.
6. Estimates scalar exposure gains against the first frame from median overlap luminance ratios, sampled every seventh pixel and clamped to 0.72–1.30. It does not optimize global RGB gains or white balance.
7. Renders 2048x1024 from the low-resolution labels, applies the scalar gains, and fills uncovered samples from the first valid source. It does not perform multiband blending.
8. Runs the reference adaptive seam filter. It computes boundary distance with horizontal wrap, luminance high-frequency energy and Gaussian RGB fields (periodic X, clamped Y), then blends toward the blur only within seam bands and adapts alpha to texture.
9. Encodes raw and filtered candidates, then calls `SpherePostProcessingAgent` to compare boundary RGB discontinuity, dark covered pixels, and coverage. It chooses one candidate deterministically and saves candidate/report copies. It writes `panorama.jpg`, legacy JPEG aliases, `composition_report.json`, and `panorama_report.json`; it injects GPano XMP into the final JPEG. It does not currently write `coverage_mask.png` or `overlap_map.png`.

`MAX_FEATHER` is the default resolved strategy name, but it is not an independent executed compositor in this path. `BLEND_LEGACY`, `MAX`, and fallback strategy names also reach the same reference generator. The separate strategy enum's fallback metadata is not included in the reference report.

## Sharing decision

The Android execution path is Kotlin/Android Bitmap plus optional OpenCV for visual pose refinement. The rest of its reference compositor is already a Kotlin implementation, including its ICM and adaptive seam filter; no reusable C++ stitching core or OpenCV stitching dependency is present. Moving Android to C++ now would replace a working path, expand build/linking and image-ownership risk, and still would not reproduce a more capable validated Graph Cut/multiband pipeline because those stages are not currently executed. This change therefore keeps Android untouched and ports its called reference path in Swift. A shared C++ core should be reconsidered only with parity fixtures and a planned Android migration.

## iOS implementation and known gaps

`SpherePanoramaGenerator` reads the existing session manifest and emits the 2048x1024 projection, deterministic ICM source labels, scalar exposure gains, a seam treatment, coverage/overlap PNGs, GPano JPEG, and `panorama_report.json`. It runs away from the Flutter main queue. An event channel reports reading, projection, seam, composition, export, and completion progress; the existing Dart method-channel API/result model remains intact, and the capture screen displays progress while generation runs.

The iOS implementation is an isolated Swift port. It does **not** claim feature equivalence with Android's optional OpenCV refiner: a request for visual refinement is reported as a fallback and sensor poses are retained. It also omits radial-distortion correction (the Android reference also omits it), global RGB/white-balance optimization, Graph Cut, multiband blending, Android's raw-vs-PDI candidate evaluation, and its detailed `post_processing` candidate archive. The current iOS seam smoother uses a bounded local neighborhood to limit scratch memory, so its output is not pixel-equivalent to Android's Gaussian PDI. These differences are reported and must be resolved before claiming visual parity.

Memory still scales with decoded source pixels and the number of projected frames. Intermediate projection buffers are retained per frame to support ICM and gain estimation. Large sessions need device profiling and likely tiled/recomputed projections or a shared native core. Cancellation is checked during high-resolution composition but the current MethodChannel API does not expose a user cancel action.

## Validation status

An XCTest smoke test covers session loading, output dimensions, GPano XMP, coverage/overlap PNG creation, and the report. Run it on macOS with `swift test --package-path ios/sphere_360`. This checkout environment has no Swift compiler/Xcode, so that test cannot be run here. Flutter tests/analyze cover the unchanged Dart contract and screen changes; neither proves pixel parity or iPhone memory/time characteristics. No Android source was modified.
