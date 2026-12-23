import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../orientation/sphere_orientation.dart';
import '../../coverage/sphere_capture_coverage_report.dart';
import '../../guidance/sphere_capture_guide.dart';
import '../../guidance/sphere_capture_stability.dart';
import '../../guidance/sphere_sweep_capture_tracker.dart';
import '../../models/sphere_capture_session.dart';
import '../../planning/sphere_capture_plan_runner.dart';
import '../../validation/sphere_capture_visual_validation.dart';
import 'sphere_capture_bottom_dock.dart';
import 'sphere_capture_overlay.dart';
import 'sphere_sweep_overlay.dart';

/// Corpo principal da tela de captura (overlay 360° + barra inferior).
class SphereCaptureWorkspace extends StatelessWidget {
  final SphereCaptureMode captureMode;
  final ValueChanged<SphereCaptureMode> onCaptureModeChanged;
  final Widget? cameraPreview;
  final bool isSweeping;
  final SphereSweepCaptureTracker? sweepTracker;
  final SphereSweepFeedback sweepFeedback;
  final SphereCaptureGuide? guide;
  final SphereOrientation? orientation;
  final SphereCaptureTarget? activeTarget;
  final List<SphereCapturedFrame> frames;
  final double horizontalFov;
  final double verticalFov;
  final SphereCaptureReadiness readiness;
  final SphereCaptureStabilityConfig stabilityConfig;
  final String? orientationError;
  final bool isPlanningCapture;
  final bool isCapturing;
  final bool isReverting;
  final bool isFinishing;
  final SphereCaptureCoverageReport? coverageReport;
  final bool visualValidationInProgress;
  final SphereVisualValidationReport? visualValidationReport;
  final VoidCallback onStartGuided;
  final VoidCallback onUndoLast;
  final VoidCallback onManualCapture;
  final VoidCallback onComplete;

  const SphereCaptureWorkspace({
    super.key,
    required this.captureMode,
    required this.onCaptureModeChanged,
    this.cameraPreview,
    this.isSweeping = false,
    this.sweepTracker,
    this.sweepFeedback = SphereSweepFeedback.ready,
    required this.guide,
    required this.orientation,
    required this.activeTarget,
    required this.frames,
    required this.horizontalFov,
    required this.verticalFov,
    required this.readiness,
    required this.stabilityConfig,
    required this.orientationError,
    required this.isPlanningCapture,
    required this.isCapturing,
    required this.isReverting,
    required this.isFinishing,
    required this.coverageReport,
    required this.visualValidationInProgress,
    required this.visualValidationReport,
    required this.onStartGuided,
    required this.onUndoLast,
    required this.onManualCapture,
    required this.onComplete,
  });

  @override
  Widget build(BuildContext context) {
    final showSweepView = isSweeping && cameraPreview != null;
    return Column(
      children: [
        Expanded(
          child: showSweepView
              ? SphereSweepOverlay(
                  cameraPreview: cameraPreview!,
                  mode: captureMode,
                  isRecording: isSweeping,
                  orientation: orientation,
                  tracker: sweepTracker,
                  feedback: sweepFeedback,
                  capturedCount: frames.length,
                )
              : SphereCaptureOverlay(
                  cameraPreview: cameraPreview,
                  captureMode: captureMode,
                  guide: guide,
                  orientation: orientation,
                  activeTarget: activeTarget,
                  frames: frames,
                  horizontalFov: horizontalFov,
                  verticalFov: verticalFov,
                  readiness: readiness,
                  stabilityConfig: stabilityConfig,
                  isPlanningCapture: isPlanningCapture,
                ),
        ),
        SphereCaptureBottomDock(
          captureMode: captureMode,
          onCaptureModeChanged: onCaptureModeChanged,
          guide: guide,
          isSweeping: isSweeping,
          sweepCoverageFraction: sweepTracker?.coverageFraction ?? 0,
          hasOrientation: orientation != null,
          orientationError: orientationError,
          capturedCount: frames.length,
          isPlanningCapture: isPlanningCapture,
          isCapturing: isCapturing,
          isReverting: isReverting,
          isFinishing: isFinishing,
          coverageReport: coverageReport,
          visualValidationInProgress: visualValidationInProgress,
          visualValidationReport: visualValidationReport,
          onStartGuided: onStartGuided,
          onUndoLast: onUndoLast,
          onManualCapture: onManualCapture,
          onComplete: onComplete,
        ),
      ],
    );
  }
}

/// Overlay de carregamento translúcido com blur usado durante planejamento de
/// FOV e finalização da sessão de captura.
class SphereCaptureLoadingOverlay extends StatelessWidget {
  final String title;
  final String subtitle;

  const SphereCaptureLoadingOverlay({
    super.key,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: ColoredBox(
          color: const Color(0xFF050E14).withValues(alpha: 0.72),
          child: Center(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 32),
              padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
              decoration: BoxDecoration(
                color: const Color(0xFF102430),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: const Color(0xFF7DE2D1).withValues(alpha: 0.28),
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black54,
                    blurRadius: 24,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      strokeWidth: 3.2,
                      color: Color(0xFF7DE2D1),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 13.5,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Estados de carregamento e erro da inicialização da câmera na tela de captura.
class SphereCaptureCameraStatusView extends StatelessWidget {
  final String? error;

  const SphereCaptureCameraStatusView({super.key, this.error});

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                size: 44,
                color: Color(0xFFFF9B9B),
              ),
              const SizedBox(height: 12),
              Text(
                'Erro ao inicializar a câmera:\n$error',
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: Color(0xFF7DE2D1),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Inicializando câmera…',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.78),
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

/// AppBar padronizada da tela de captura 360°.
class SphereCaptureAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  final String subtitle;
  final bool hasFrames;
  final bool canCancel;
  final bool canFinish;
  final VoidCallback onCancel;
  final VoidCallback onFinish;

  const SphereCaptureAppBar({
    super.key,
    required this.subtitle,
    required this.hasFrames,
    required this.canCancel,
    required this.canFinish,
    required this.onCancel,
    required this.onFinish,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      backgroundColor: const Color(0xFF07151D),
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleSpacing: 4,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Captura 360°',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.65),
            ),
          ),
        ],
      ),
      leading: IconButton(
        icon: const Icon(Icons.close_rounded),
        tooltip: 'Cancelar',
        onPressed: canCancel ? onCancel : null,
      ),
      actions: [
        if (hasFrames)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: canFinish ? onFinish : null,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF087E8B),
                foregroundColor: Colors.white,
                disabledBackgroundColor: const Color(0xFF1A3A47),
                disabledForegroundColor: Colors.white54,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                minimumSize: const ui.Size(0, 36),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              child: const Text(
                'Finalizar',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
      ],
    );
  }
}
