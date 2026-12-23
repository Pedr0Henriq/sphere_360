import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../orientation/sphere_orientation.dart';
import '../../guidance/sphere_capture_guide.dart';
import '../../guidance/sphere_capture_stability.dart';
import '../../guidance/sphere_guided_capture_tracker.dart';
import '../../models/sphere_capture_session.dart';
import '../../planning/sphere_capture_plan_runner.dart';
import 'sphere_coverage_panel.dart';
import 'sphere_incremental_preview.dart';

/// Canvas de captura 360° com prévia incremental, mira circular animada,
/// alvos projetados, pílula de instrução e painel de cobertura.
class SphereCaptureOverlay extends StatelessWidget {
  final Widget? cameraPreview;
  final SphereCaptureMode captureMode;
  final SphereCaptureGuide? guide;
  final SphereOrientation? orientation;
  final SphereCaptureTarget? activeTarget;
  final List<SphereCapturedFrame> frames;
  final double horizontalFov;
  final double verticalFov;
  final SphereCaptureReadiness readiness;
  final SphereCaptureStabilityConfig stabilityConfig;
  final bool isPlanningCapture;

  const SphereCaptureOverlay({
    super.key,
    this.cameraPreview,
    required this.captureMode,
    required this.guide,
    required this.orientation,
    required this.activeTarget,
    required this.frames,
    required this.horizontalFov,
    required this.verticalFov,
    required this.readiness,
    required this.stabilityConfig,
    required this.isPlanningCapture,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final currentGuide = guide;
        final currentOrientation = orientation;
        final direction = currentOrientation == null
            ? null
            : SphereCameraDirection.fromOrientation(currentOrientation);

        SphereTargetMatch? match;
        final projections =
            <
              ({SphereCaptureTarget target, SphereTargetProjection projection})
            >[];

        if (currentGuide != null &&
            currentOrientation != null &&
            direction != null) {
          if (activeTarget != null) {
            match = SphereGuidedCaptureTracker.matchTarget(
              activeTarget!,
              direction,
              orientation: currentOrientation,
            );
          }

          for (final target in currentGuide.targets) {
            if (currentGuide.isCaptured(target.id)) continue;
            final targetProjection = SphereTargetProjection.project(
              target: target,
              orientation: currentOrientation,
              horizontalFov: horizontalFov,
              verticalFov: verticalFov,
            );
            if (targetProjection != null &&
                targetProjection.x >= -1 &&
                targetProjection.x <= 1 &&
                targetProjection.y >= -1 &&
                targetProjection.y <= 1) {
              projections.add((target: target, projection: targetProjection));
            }
          }
        }

        final imageRect =
            Offset.zero & ui.Size(constraints.maxWidth, constraints.maxHeight);
        final targetReady = readiness == SphereCaptureReadiness.ready;
        final targetAligned =
            match != null &&
            match.errorDegrees <= stabilityConfig.angularToleranceDegrees;
        final reticleColor = targetReady
            ? const Color(0xFF34D399)
            : targetAligned
            ? const Color(0xFFFBBF24)
            : Colors.white.withValues(alpha: 0.88);
        final rollNeedsFix =
            match != null &&
            match.errorDegrees <= stabilityConfig.angularToleranceDegrees &&
            match.rollErrorDegrees != null &&
            match.target.rollToleranceDegrees != null &&
            match.rollErrorDegrees! > match.target.rollToleranceDegrees!;
        final activeVisible =
            match != null &&
            projections.any((item) => item.target.id == match!.target.id);

        final (IconData guideIcon, String guideMessage, Color pillBorder) =
            targetReady
            ? (
                Icons.check_circle_rounded,
                'Alinhado! Capturando…',
                const Color(0xFF34D399),
              )
            : readiness == SphereCaptureReadiness.moving
            ? (
                Icons.vibration_rounded,
                'Mantenha o celular firme',
                const Color(0xFFFBBF24),
              )
            : readiness == SphereCaptureReadiness.stabilizing
            ? (
                Icons.gps_fixed_rounded,
                'Estabilizando…',
                const Color(0xFFFBBF24),
              )
            : rollNeedsFix
            ? (
                Icons.screen_rotation_rounded,
                'Nivele o celular',
                const Color(0xFFFBBF24),
              )
            : !activeVisible
            ? (
                Icons.explore_rounded,
                'Gire até encontrar o alvo',
                Colors.white.withValues(alpha: 0.18),
              )
            : (
                Icons.adjust_rounded,
                'Centralize o círculo na mira',
                Colors.white.withValues(alpha: 0.22),
              );

        double? headingDelta;
        double? elevationDelta;
        if (match != null && direction != null && !targetAligned) {
          headingDelta =
              (match.target.heading - direction.heading + 540) % 360 - 180;
          elevationDelta = match.target.elevation - direction.elevation;
        }

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            const ColoredBox(color: Color(0xFF050E14)),

            if (cameraPreview != null) Center(child: cameraPreview!),

            if (frames.isNotEmpty)
              Positioned.fill(
                child: SphereIncrementalPreview(
                  frames: List.unmodifiable(frames),
                  orientation: currentOrientation,
                  horizontalFov: horizontalFov,
                  verticalFov: verticalFov,
                ),
              ),

            if (currentGuide == null && !isPlanningCapture)
              _PreStartHeroHint(mode: captureMode),

            if (currentGuide != null) ...[
              _buildReticle(
                center: imageRect.center,
                color: reticleColor,
                targetReady: targetReady,
                targetAligned: targetAligned,
              ),

              for (final item in projections)
                _buildTargetMarker(
                  guide: currentGuide,
                  item: item,
                  imageRect: imageRect,
                  isActive: item.target.id == match?.target.id,
                  targetAligned: targetAligned,
                ),

              if (match != null)
                _buildGuidancePill(
                  icon: guideIcon,
                  message: guideMessage,
                  pillBorder: pillBorder,
                  targetReady: targetReady,
                  targetAligned: targetAligned,
                  rollNeedsFix: rollNeedsFix,
                  headingDelta: headingDelta,
                  elevationDelta: elevationDelta,
                ),

              Positioned(
                bottom: 12,
                left: 12,
                right: 12,
                height: math.min(320.0, constraints.maxHeight * 0.48),
                child: SphereCoveragePanel(
                  guide: currentGuide,
                  activeTargetId: activeTarget?.id,
                  activeTargetAligned: targetAligned,
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildReticle({
    required Offset center,
    required Color color,
    required bool targetReady,
    required bool targetAligned,
  }) {
    return Positioned(
      left: center.dx - 28,
      top: center.dy - 28,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: color,
              width: targetReady ? 3.2 : (targetAligned ? 2.6 : 2),
            ),
            boxShadow: [
              if (targetReady || targetAligned)
                BoxShadow(
                  color: color.withValues(alpha: 0.45),
                  blurRadius: 16,
                  spreadRadius: 1,
                )
              else
                const BoxShadow(color: Colors.black54, blurRadius: 8),
            ],
          ),
          alignment: Alignment.center,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: targetReady ? 10 : 6,
            height: targetReady ? 10 : 6,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
        ),
      ),
    );
  }

  Widget _buildTargetMarker({
    required SphereCaptureGuide guide,
    required ({
      SphereCaptureTarget target,
      SphereTargetProjection projection,
    })
    item,
    required Rect imageRect,
    required bool isActive,
    required bool targetAligned,
  }) {
    final diameter = isActive ? 36.0 : 28.0;
    final radius = diameter / 2;
    final fillColor = isActive
        ? (targetAligned ? const Color(0xFF34D399) : const Color(0xFFFBBF24))
        : const Color(0xFF102430).withValues(alpha: 0.85);
    final textColor = isActive ? const Color(0xFF07151D) : Colors.white;

    return Positioned(
      left:
          imageRect.left +
          (item.projection.x + 1) * imageRect.width / 2 -
          radius,
      top:
          imageRect.top +
          (item.projection.y + 1) * imageRect.height / 2 -
          radius,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: diameter,
          height: diameter,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: fillColor,
            border: Border.all(
              color: isActive
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.55),
              width: isActive ? 2.2 : 1.3,
            ),
            boxShadow: [
              BoxShadow(
                color: isActive
                    ? fillColor.withValues(alpha: 0.45)
                    : Colors.black54,
                blurRadius: isActive ? 12 : 6,
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Text(
            '${guide.targets.indexOf(item.target) + 1}',
            style: TextStyle(
              color: textColor,
              fontSize: isActive ? 13 : 11,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGuidancePill({
    required IconData icon,
    required String message,
    required Color pillBorder,
    required bool targetReady,
    required bool targetAligned,
    required bool rollNeedsFix,
    required double? headingDelta,
    required double? elevationDelta,
  }) {
    return Positioned(
      top: 14,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFF0B1C26).withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: pillBorder, width: 1.2),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black38,
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: targetReady
                        ? const Color(0xFF34D399)
                        : (targetAligned || rollNeedsFix)
                        ? const Color(0xFFFBBF24)
                        : const Color(0xFF7DE2D1),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      message,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: targetReady
                            ? const Color(0xFF34D399)
                            : Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (headingDelta != null && elevationDelta != null) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.58),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '${headingDelta >= 0 ? '→' : '←'} '
                  '${headingDelta.abs().toStringAsFixed(0)}°   '
                  '${elevationDelta >= 0 ? '↑' : '↓'} '
                  '${elevationDelta.abs().toStringAsFixed(0)}°',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.82),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PreStartHeroHint extends StatelessWidget {
  final SphereCaptureMode mode;

  const _PreStartHeroHint({required this.mode});

  @override
  Widget build(BuildContext context) {
    final isHorizontal = mode == SphereCaptureMode.horizontal;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0E2530),
                border: Border.all(
                  color: const Color(0xFF7DE2D1).withValues(alpha: 0.35),
                  width: 1.5,
                ),
              ),
              child: Icon(
                isHorizontal
                    ? Icons.panorama_horizontal_rounded
                    : Icons.threesixty_rounded,
                size: 42,
                color: const Color(0xFF7DE2D1),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              isHorizontal
                  ? 'Captura rápida horizontal'
                  : 'Captura esfera completa 360°',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              isHorizontal
                  ? 'Faça um único giro horizontal devagar. Você pode finalizar antes se quiser apenas um trecho.'
                  : 'Mantenha o celular na vertical, perto do corpo, e gire no mesmo eixo seguindo todos os alvos.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.68),
                fontSize: 14,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
