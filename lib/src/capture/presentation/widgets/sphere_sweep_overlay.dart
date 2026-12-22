import 'package:flutter/material.dart';

import '../../../orientation/sphere_orientation.dart';
import '../../guidance/sphere_capture_guide.dart';
import '../../guidance/sphere_sweep_capture_tracker.dart';
import '../../planning/sphere_capture_plan_runner.dart';

/// Overlay ao vivo de varredura contínua ("modo vídeo"):
/// - No modo `horizontal`, exibe preview da câmera, linha de horizonte nivelada
///   e barra de cobertura 0°–360°.
/// - No modo `fullSphere`, exibe preview da câmera e minimapa 2D da esfera
///   pintado em tempo real conforme você varre horizonte, teto e chão.
class SphereSweepOverlay extends StatelessWidget {
  final Widget cameraPreview;
  final SphereCaptureMode mode;
  final bool isRecording;
  final SphereOrientation? orientation;
  final SphereSweepCaptureTracker? tracker;
  final SphereSweepFeedback feedback;
  final int capturedCount;

  const SphereSweepOverlay({
    super.key,
    required this.cameraPreview,
    required this.mode,
    required this.isRecording,
    required this.orientation,
    required this.tracker,
    required this.feedback,
    required this.capturedCount,
  });

  @override
  Widget build(BuildContext context) {
    final isFullSphere = mode == SphereCaptureMode.fullSphere;
    final direction = orientation == null
        ? null
        : SphereCameraDirection.fromOrientation(orientation!);
    final elevation = direction?.elevation ?? 0.0;
    final heading = direction?.heading ?? 0.0;
    final isLevel = elevation.abs() <= 15.0;
    final coveragePercent = ((tracker?.coverageFraction ?? 0.0) * 100).round();
    final coverageDegrees = (tracker?.coveredDegrees ?? 0.0).round();

    final (IconData icon, String message, Color accent) = !isRecording
        ? (
            Icons.videocam_rounded,
            isFullSphere
                ? 'Toque para gravar a esfera 360° (horizonte, teto e chão)'
                : 'Aponte na horizontal e toque para gravar o giro',
            const Color(0xFF7DE2D1),
          )
        : switch (feedback) {
            SphereSweepFeedback.complete => (
                Icons.check_circle_rounded,
                isFullSphere
                    ? 'Esfera completa! Toque em Concluir'
                    : '360° completo! Toque em Concluir',
                const Color(0xFF34D399),
              ),
            SphereSweepFeedback.tooFast => (
                Icons.speed_rounded,
                'Gire mais devagar',
                const Color(0xFFFBBF24),
              ),
            SphereSweepFeedback.sweepUpper => (
                Icons.arrow_upward_rounded,
                'Agora incline para cima (teto)',
                const Color(0xFF7DE2D1),
              ),
            SphereSweepFeedback.sweepLower => (
                Icons.arrow_downward_rounded,
                'Agora incline para baixo (chão)',
                const Color(0xFF7DE2D1),
              ),
            SphereSweepFeedback.tiltDown => (
                Icons.arrow_downward_rounded,
                'Abaixe um pouco o celular',
                const Color(0xFFFBBF24),
              ),
            SphereSweepFeedback.tiltUp => (
                Icons.arrow_upward_rounded,
                'Levante um pouco o celular',
                const Color(0xFFFBBF24),
              ),
            SphereSweepFeedback.ready || SphereSweepFeedback.sweeping => (
                Icons.sync_rounded,
                'Gire devagar na horizontal…',
                const Color(0xFF34D399),
              ),
          };

    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        const ColoredBox(color: Colors.black),
        Positioned.fill(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: MediaQuery.sizeOf(context).width,
              child: cameraPreview,
            ),
          ),
        ),

        if (!isFullSphere)
          IgnorePointer(
            child: Center(
              child: _HorizonLevelGuide(
                elevationDegrees: elevation,
                isLevel: isLevel,
                isRecording: isRecording,
              ),
            ),
          ),

        Positioned(
          top: 14,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isRecording) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF07151D).withValues(alpha: 0.84),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(0xFFEF4444),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              isFullSphere ? 'ESFERA 360°' : 'VARREDURA',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.8,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              isFullSphere
                                  ? '$coveragePercent%  ·  $capturedCount frames'
                                  : '$coverageDegrees° / 360°  ·  $capturedCount frames',
                              style: const TextStyle(
                                color: Color(0xFF7DE2D1),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (isFullSphere)
                          SizedBox(
                            height: 64,
                            width: double.infinity,
                            child: CustomPaint(
                              painter: _SphereCoverageMapPainter(
                                grid:
                                    tracker?.sphereCoverageGrid ??
                                    const <bool>[],
                                cols: SphereSweepCaptureTracker.sphereGridCols,
                                rows: SphereSweepCaptureTracker.sphereGridRows,
                                currentHeadingDegrees: heading,
                                currentElevationDegrees: elevation,
                              ),
                            ),
                          )
                        else
                          SizedBox(
                            height: 10,
                            width: double.infinity,
                            child: CustomPaint(
                              painter: _SweepStripPainter(
                                buckets:
                                    tracker?.coverageBuckets ?? const <bool>[],
                                currentHeadingDegrees: heading,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B1C26).withValues(alpha: 0.84),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.65),
                      width: 1.2,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18, color: accent),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          message,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _HorizonLevelGuide extends StatelessWidget {
  final double elevationDegrees;
  final bool isLevel;
  final bool isRecording;

  const _HorizonLevelGuide({
    required this.elevationDegrees,
    required this.isLevel,
    required this.isRecording,
  });

  @override
  Widget build(BuildContext context) {
    final color = isLevel
        ? (isRecording ? const Color(0xFF34D399) : const Color(0xFF7DE2D1))
        : const Color(0xFFFBBF24);
    final dy = (-elevationDegrees * 1.8).clamp(-60.0, 60.0);

    return SizedBox(
      height: 140,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            height: 1.5,
            margin: const EdgeInsets.symmetric(horizontal: 28),
            color: Colors.white.withValues(alpha: 0.35),
          ),
          Transform.translate(
            offset: Offset(0, dy),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 72,
              height: 4,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(4),
                boxShadow: [
                  BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 8),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SweepStripPainter extends CustomPainter {
  final List<bool> buckets;
  final double currentHeadingDegrees;

  const _SweepStripPainter({
    required this.buckets,
    required this.currentHeadingDegrees,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(5)),
      Paint()..color = const Color(0xFF1A3544),
    );

    if (buckets.isNotEmpty) {
      final segWidth = size.width / buckets.length;
      final fillPaint = Paint()..color = const Color(0xFF34D399);
      for (var i = 0; i < buckets.length; i++) {
        if (!buckets[i]) continue;
        canvas.drawRect(
          Rect.fromLTWH(i * segWidth, 0, segWidth + 0.6, size.height),
          fillPaint,
        );
      }
    }

    final normalized = ((currentHeadingDegrees % 360) + 360) % 360;
    final markerX = (normalized / 360.0) * size.width;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(markerX, size.height / 2),
          width: 4,
          height: size.height + 2,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _SweepStripPainter oldDelegate) =>
      oldDelegate.currentHeadingDegrees != currentHeadingDegrees ||
      oldDelegate.buckets != buckets;
}

class _SphereCoverageMapPainter extends CustomPainter {
  final List<bool> grid;
  final int cols;
  final int rows;
  final double currentHeadingDegrees;
  final double currentElevationDegrees;

  const _SphereCoverageMapPainter({
    required this.grid,
    required this.cols,
    required this.rows,
    required this.currentHeadingDegrees,
    required this.currentElevationDegrees,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final clip = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(8),
    );
    canvas.save();
    canvas.clipRRect(clip);
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF1A3544));

    // Linha sutil do horizonte no meio do minimapa.
    canvas.drawLine(
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.18)
        ..strokeWidth = 1,
    );

    if (grid.length == cols * rows) {
      final cellW = size.width / cols;
      final cellH = size.height / rows;
      final fillPaint = Paint()..color = const Color(0xFF34D399).withValues(alpha: 0.85);
      for (var r = 0; r < rows; r++) {
        for (var c = 0; c < cols; c++) {
          if (!grid[r * cols + c]) continue;
          canvas.drawRect(
            Rect.fromLTWH(c * cellW, r * cellH, cellW + 0.5, cellH + 0.5),
            fillPaint,
          );
        }
      }
    }

    final normH = ((currentHeadingDegrees % 360) + 360) % 360;
    final cx = (normH / 360.0) * size.width;
    final cy = ((90.0 - currentElevationDegrees.clamp(-90.0, 90.0)) / 180.0) * size.height;
    canvas.drawCircle(
      Offset(cx, cy),
      5.5,
      Paint()..color = Colors.white.withValues(alpha: 0.35),
    );
    canvas.drawCircle(Offset(cx, cy), 3.2, Paint()..color = Colors.white);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SphereCoverageMapPainter oldDelegate) =>
      oldDelegate.currentHeadingDegrees != currentHeadingDegrees ||
      oldDelegate.currentElevationDegrees != currentElevationDegrees ||
      oldDelegate.grid != grid;
}
