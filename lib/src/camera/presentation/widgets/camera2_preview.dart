import 'package:flutter/material.dart';

import '../../models/camera2_models.dart';

/// Presents a Camera2 texture without stretching its source buffer.
class Camera2Preview extends StatelessWidget {
  const Camera2Preview({
    super.key,
    required this.initialization,
    this.screenQuarterTurns = 0,
    this.fit = BoxFit.contain,
  });

  final Camera2Initialization initialization;

  /// Rotation of the current display relative to its natural orientation.
  final int screenQuarterTurns;

  /// `contain` is the safe default for calibration and guided capture.
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final sensorQuarterTurns = (initialization.sensorOrientation ~/ 90) % 4;
    final appliedQuarterTurns = initialization.handlesCropAndRotation
        ? 0
        : _normalizeQuarterTurns(sensorQuarterTurns - screenQuarterTurns);
    final sourceWidth = initialization.previewWidth.toDouble();
    final sourceHeight = initialization.previewHeight.toDouble();
    final displayedWidth = appliedQuarterTurns.isOdd
        ? sourceHeight
        : sourceWidth;
    final displayedHeight = appliedQuarterTurns.isOdd
        ? sourceWidth
        : sourceHeight;

    return AspectRatio(
      aspectRatio: displayedWidth / displayedHeight,
      child: FittedBox(
        fit: fit,
        alignment: Alignment.center,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: displayedWidth,
          height: displayedHeight,
          child: RotatedBox(
            quarterTurns: appliedQuarterTurns,
            child: Texture(
              textureId: initialization.textureId,
              filterQuality: FilterQuality.high,
            ),
          ),
        ),
      ),
    );
  }

  static int _normalizeQuarterTurns(int turns) => (turns % 4 + 4) % 4;
}
