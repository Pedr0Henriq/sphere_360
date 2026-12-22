import 'package:flutter/material.dart';

import '../../coverage/sphere_capture_coverage_report.dart';
import '../../guidance/sphere_capture_guide.dart';
import '../../planning/sphere_capture_plan_runner.dart';
import '../../validation/sphere_capture_visual_validation.dart';

/// Barra inferior compacta na zona do polegar para iniciar captura, acompanhar
/// progresso, desfazer última foto e concluir a sessão.
class SphereCaptureBottomDock extends StatelessWidget {
  final SphereCaptureMode captureMode;
  final ValueChanged<SphereCaptureMode> onCaptureModeChanged;
  final SphereCaptureGuide? guide;
  final bool isSweeping;
  final double sweepCoverageFraction;
  final bool hasOrientation;
  final String? orientationError;
  final int capturedCount;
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

  const SphereCaptureBottomDock({
    super.key,
    required this.captureMode,
    required this.onCaptureModeChanged,
    required this.guide,
    this.isSweeping = false,
    this.sweepCoverageFraction = 0,
    required this.hasOrientation,
    required this.orientationError,
    required this.capturedCount,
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
    final currentGuide = guide;
    final allCaptured =
        currentGuide != null &&
        currentGuide.capturedCount >= currentGuide.totalCount;
    final progress = currentGuide != null && currentGuide.totalCount > 0
        ? (currentGuide.capturedCount / currentGuide.totalCount).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0E212B),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (orientationError != null) _buildSensorErrorBanner(),
              if (isSweeping)
                _buildSweepActiveControls()
              else if (currentGuide == null)
                _buildPreStartControls()
              else ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: const Color(0xFF1C3644),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      allCaptured
                          ? const Color(0xFF34D399)
                          : const Color(0xFF7DE2D1),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _buildActiveControls(currentGuide, allCaptured: allCaptured),
                if (coverageReport != null ||
                    visualValidationInProgress ||
                    visualValidationReport != null) ...[
                  const SizedBox(height: 8),
                  _buildMetricsFooter(),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSensorErrorBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF471A21),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFFF9B9B).withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.sensors_off_rounded,
            color: Color(0xFFFF9B9B),
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Sensor indisponível: $orientationError',
              style: const TextStyle(color: Color(0xFFFFD1D1), fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreStartControls() {
    final isHorizontal = captureMode == SphereCaptureMode.horizontal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: _ModeOptionChip(
                selected: isHorizontal,
                enabled: !isPlanningCapture,
                icon: Icons.videocam_rounded,
                title: 'Vídeo 360°',
                subtitle: 'Giro contínuo',
                onTap: () => onCaptureModeChanged(SphereCaptureMode.horizontal),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ModeOptionChip(
                selected: !isHorizontal,
                enabled: !isPlanningCapture,
                icon: Icons.threesixty_rounded,
                title: 'Esfera 360°',
                subtitle: 'Teto e chão',
                onTap: () => onCaptureModeChanged(SphereCaptureMode.fullSphere),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton.icon(
            onPressed: !hasOrientation || isPlanningCapture
                ? null
                : onStartGuided,
            icon: Icon(
              isHorizontal
                  ? Icons.fiber_manual_record_rounded
                  : Icons.explore_rounded,
              size: 22,
            ),
            label: Text(
              !hasOrientation
                  ? 'Calibrando sensores…'
                  : isHorizontal
                  ? 'Gravar giro contínuo'
                  : 'Iniciar esfera 360°',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: isHorizontal
                  ? const Color(0xFFD93848)
                  : const Color(0xFF087E8B),
              foregroundColor: Colors.white,
              disabledBackgroundColor: const Color(0xFF1B3A47),
              disabledForegroundColor: Colors.white54,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
        if (orientationError != null) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: OutlinedButton.icon(
              onPressed: isCapturing ? null : onManualCapture,
              icon: const Icon(Icons.camera_alt_rounded, size: 19),
              label: const Text('Capturar foto manualmente'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSweepActiveControls() {
    final progress = sweepCoverageFraction.clamp(0.0, 1.0);
    final isFull = progress >= 0.97;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 5,
            backgroundColor: const Color(0xFF1C3644),
            valueColor: AlwaysStoppedAnimation<Color>(
              isFull ? const Color(0xFF34D399) : const Color(0xFF7DE2D1),
            ),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton.icon(
            onPressed: capturedCount == 0 || isFinishing ? null : onComplete,
            icon: Icon(
              isFull ? Icons.check_circle_rounded : Icons.stop_rounded,
              size: 24,
            ),
            label: Text(
              isFull
                  ? 'Concluir panorama 360°'
                  : 'Parar e gerar ($capturedCount frames)',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: isFull
                  ? const Color(0xFF34D399)
                  : const Color(0xFFD93848),
              foregroundColor: isFull ? const Color(0xFF07151D) : Colors.white,
              disabledBackgroundColor: const Color(0xFF1B3A47),
              disabledForegroundColor: Colors.white54,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActiveControls(
    SphereCaptureGuide currentGuide, {
    required bool allCaptured,
  }) {
    return Row(
      children: [
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: capturedCount == 0 || isCapturing || isReverting
                ? null
                : onUndoLast,
            icon: const Icon(Icons.undo_rounded, size: 19),
            label: const Text('Refazer'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white30,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: allCaptured
              ? SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: isCapturing || isReverting || isFinishing
                        ? null
                        : onComplete,
                    icon: const Icon(Icons.check_circle_rounded, size: 20),
                    label: const Text(
                      'Concluir',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF34D399),
                      foregroundColor: const Color(0xFF07151D),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                )
              : orientationError != null
              ? SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: isCapturing ? null : onManualCapture,
                    icon: const Icon(Icons.camera_alt_rounded),
                    label: const Text('Capturar'),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF087E8B),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                )
              : Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF142E3B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isCapturing
                          ? const Color(0xFF7DE2D1)
                          : Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (isCapturing) ...[
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Color(0xFF7DE2D1),
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Capturando…',
                          style: TextStyle(
                            color: Color(0xFF7DE2D1),
                            fontWeight: FontWeight.w600,
                            fontSize: 13.5,
                          ),
                        ),
                      ] else ...[
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 16,
                          color: const Color(0xFF7DE2D1).withValues(alpha: 0.9),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'Auto-captura ativa',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
        const SizedBox(width: 12),
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF142E3B),
            borderRadius: BorderRadius.circular(14),
          ),
          alignment: Alignment.center,
          child: RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '$capturedCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(
                  text: '/${currentGuide.totalCount}',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.58),
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMetricsFooter() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (coverageReport != null)
          Text(
            'Cobertura ${coverageReport!.coveragePercent.toStringAsFixed(0)}%',
            style: TextStyle(
              color: coverageReport!.uncoveredPercent > 0
                  ? const Color(0xFFFBBF24)
                  : const Color(0xFF34D399),
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        if (coverageReport != null &&
            (visualValidationInProgress || visualValidationReport != null))
          Text(
            '  ·  ',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.35),
              fontSize: 11.5,
            ),
          ),
        if (visualValidationInProgress)
          Text(
            'Validando sobreposição…',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.65),
              fontSize: 11.5,
            ),
          )
        else if (visualValidationReport != null)
          Text(
            switch (visualValidationReport!.status) {
              SphereVisualValidationStatus.compatible => 'Sobreposição OK',
              SphereVisualValidationStatus.potentialMisalignment =>
                'Possível desalinhamento',
              SphereVisualValidationStatus.inconclusive =>
                'Sobreposição inconclusiva',
            },
            style: TextStyle(
              color: switch (visualValidationReport!.status) {
                SphereVisualValidationStatus.compatible =>
                  const Color(0xFF34D399),
                SphereVisualValidationStatus.potentialMisalignment =>
                  const Color(0xFFFBBF24),
                SphereVisualValidationStatus.inconclusive => Colors.white60,
              },
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }
}

class _ModeOptionChip extends StatelessWidget {
  final bool selected;
  final bool enabled;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _ModeOptionChip({
    required this.selected,
    required this.enabled,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF143542) : const Color(0xFF0A1922),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? const Color(0xFF7DE2D1)
                : Colors.white.withValues(alpha: 0.12),
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: selected ? const Color(0xFF7DE2D1) : Colors.white60,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    subtitle,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected
                          ? const Color(0xFF7DE2D1).withValues(alpha: 0.85)
                          : Colors.white38,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
