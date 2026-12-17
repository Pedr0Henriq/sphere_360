import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image_size_getter/file_input.dart';
import 'package:image_size_getter/image_size_getter.dart';

import '../../camera/backends/camera2_backend.dart';
import '../../camera/backends/flutter_camera_backend.dart';
import '../../camera/backends/sphere_camera_backend.dart';
import '../../camera/models/camera_optics.dart';
import '../../camera/models/sphere_camera_option.dart';
import '../../logging/sphere_logger.dart';
import '../../orientation/sphere_orientation.dart';
import '../../orientation/sphere_orientation_history.dart';
import '../coverage/sphere_capture_coverage_report.dart';
import '../guidance/sphere_capture_guide.dart';
import '../models/sphere_capture_session.dart';
import '../validation/sphere_capture_visual_validation.dart';
import 'sphere_panorama_service.dart';
import 'sphere_session_store.dart';

/// Coordena validação visual, relatórios de cobertura, persistência da sessão
/// e geração do panorama ao concluir uma captura.
class SphereCaptureFinalizer {
  const SphereCaptureFinalizer({
    this.store = const SphereSessionStore(),
  });

  final SphereSessionStore store;

  SphereCameraBackend createCameraBackend({
    required SphereCameraBackendKind defaultBackend,
    SphereCameraOption? option,
    String? camera2CameraId,
  }) {
    final backendKind = option?.backend ?? defaultBackend;
    final cameraId = option?.id ?? camera2CameraId;
    return switch (backendKind) {
      SphereCameraBackendKind.cameraX => FlutterCameraBackend(),
      SphereCameraBackendKind.camera2 => Camera2Backend(
        cameraId: cameraId ?? '',
      ),
    };
  }

  Future<void> deleteFrameFile(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  SphereCaptureSession buildSession({
    required String sessionId,
    required List<SphereCapturedFrame> frames,
    required DateTime createdAt,
    required double? horizontalFov,
    required double? verticalFov,
    required CameraOptics? optics,
    required String? cameraId,
    required String capturePlanId,
  }) {
    return SphereCaptureSession(
      id: sessionId,
      frames: frames,
      createdAt: createdAt,
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      sensorOrientation: optics?.sensorOrientationDeg,
      cameraId: cameraId,
      capturePlanId: capturePlanId,
      cameraCalibration: optics?.toCalibration(
        jpegWidth: frames.first.imageWidth,
        jpegHeight: frames.first.imageHeight,
        effectiveDistortionCorrectionMode:
            frames.first.effectiveDistortionCorrectionMode,
      ),
    );
  }

  Future<SphereCapturedFrame> saveCapturedPicture({
    required String sessionId,
    required int frameNumber,
    required SphereCameraBackend backend,
    required SphereCameraPhoto picture,
    required DateTime capturedAt,
    required SphereCaptureTarget? target,
    required SphereOrientationSelection? syncSelection,
    required SphereOrientation? fallbackPose,
  }) async {
    final capturedPose = syncSelection?.orientation ?? fallbackPose;
    if (kDebugMode) {
      SphereLogger.debug(
        'método=${syncSelection?.method ?? 'none'} '
        'confiável=${syncSelection?.reliable ?? false} '
        'deltaNs=${syncSelection?.deltaNanos ?? 'n/a'} '
        'cameraTs=${picture.sensorTimestamp ?? 'n/a'} '
        'source=${picture.sensorTimestampSource ?? 'n/a'}',
        tag: 'Sync',
      );
    }

    final sessionDirectory = await store.sessionDirectory(sessionId);
    final imagePath = '${sessionDirectory.path}/frame_$frameNumber.jpg';
    final savedImage = await File(picture.path).copy(imagePath);

    if (frameNumber == 1) {
      final size = ImageSizeGetter.getSizeResult(FileInput(savedImage)).size;
      final displayW = size.needRotate ? size.height : size.width;
      final displayH = size.needRotate ? size.width : size.height;
      SphereLogger.debug(
        'JPEG armazenado: ${size.width}x${size.height} '
        '(EXIF: ${displayW}x$displayH)',
        tag: 'Capture',
      );
    }

    return SphereCapturedFrame(
      path: savedImage.path,
      capturedAt: capturedAt,
      targetId: target?.id,
      orientation: capturedPose,
      cameraId: backend.cameraId,
      imageWidth: picture.width,
      imageHeight: picture.height,
      sensorTimestamp: picture.sensorTimestamp,
      sensorTimestampSource: picture.sensorTimestampSource,
      effectiveDistortionCorrectionMode:
          picture.effectiveDistortionCorrectionMode,
      orientationTimestampNanos: syncSelection?.orientationTimestampNanos,
      orientationDeltaNanos: syncSelection?.deltaNanos,
      orientationSyncMethod: syncSelection?.method ?? 'trigger_fallback',
      orientationSyncReliable: syncSelection?.reliable ?? false,
    );
  }

  Future<SphereVisualValidationReport?> validateVisualOverlap({
    required String sessionId,
    required List<SphereCapturedFrame> frames,
    required double horizontalFov,
    required double verticalFov,
  }) async {
    if (frames.length < 2) return null;
    final directory = await store.sessionDirectoryPath(sessionId);
    try {
      final report = await SphereCaptureVisualValidationService().validate(
        sessionDirectory: directory,
        frameId: 'frame_${frames.length}',
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        frames: [
          for (var index = 0; index < frames.length; index++)
            {
              'frameId': 'frame_${index + 1}',
              'path': frames[index].path,
              'orientation': frames[index].orientation == null
                  ? null
                  : {
                      'w': frames[index].orientation!.w,
                      'x': frames[index].orientation!.x,
                      'y': frames[index].orientation!.y,
                      'z': frames[index].orientation!.z,
                    },
            },
        ],
      );
      if (kDebugMode) {
        SphereLogger.debug(
          '${report.frameId}: ${report.status.name} '
          '(${report.pairs.length} pares, ${report.elapsedMilliseconds} ms)',
          tag: 'VisualValidation',
        );
      }
      return report;
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Validação visual inconclusiva',
        error: error,
        stackTrace: stackTrace,
        tag: 'VisualValidation',
      );
      return null;
    }
  }

  SphereCaptureCoverageReport? calculateCoverage({
    required SphereCaptureGuide? guide,
    required List<SphereCapturedFrame> frames,
    required double? horizontalFov,
    required double? verticalFov,
    int sampleCount = 512,
  }) {
    if (guide == null || horizontalFov == null || verticalFov == null) {
      return null;
    }
    try {
      return SphereCaptureCoverageReport.calculate(
        guide: guide,
        frames: List<SphereCapturedFrame>.of(frames),
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        sampleCount: sampleCount,
      );
    } catch (error) {
      SphereLogger.warning(
        'Atualização de cobertura indisponível: $error',
        tag: 'Coverage',
      );
      return null;
    }
  }

  Future<void> saveAndGeneratePanorama({
    required SphereCaptureSession session,
    required ValueChanged<String> onStatusChanged,
  }) async {
    onStatusChanged('Salvando a sessão…');
    await store.saveSession(session);
    onStatusChanged('Gerando o panorama…');

    final calibration = session.cameraCalibration;
    if (calibration != null) {
      await store.saveCalibrationReport(session.id, calibration);
      if (kDebugMode) {
        SphereLogger.debug(
          'Relatório salvo; status=${calibration.status} '
          'intrinsics=${calibration.intrinsicCalibration.length} '
          'distortion=${calibration.distortion?.length ?? 0} '
          'correction=${calibration.distortionCorrectionMode}',
          tag: 'Calibration',
        );
      }
    }

    await _generatePanorama(session.id, onStatusChanged: onStatusChanged);
  }

  Future<void> _generatePanorama(
    String sessionId, {
    required ValueChanged<String> onStatusChanged,
  }) async {
    StreamSubscription<Map<String, dynamic>>? progressSubscription;
    try {
      final directory = await store.sessionDirectoryPath(sessionId);
      final panoramaService = SpherePanoramaService();
      if (Platform.isIOS) {
        progressSubscription = panoramaService.progressEvents.listen((event) {
          final stage = event['stage'] as String? ?? 'Processando';
          final fraction = (event['progress'] as num?)?.toDouble();
          final percent = fraction == null
              ? ''
              : ' ${(fraction * 100).round()}%';
          onStatusChanged('$stage$percent');
        });
      }
      final result = await panoramaService.generate(
        sessionDirectory: directory,
        strategy: 'KOTLIN_REFERENCE_PDI',
        poseRefinement: 'VISUAL_REFINEMENT',
      );
      SphereLogger.info(
        'Gerada: ${result.path} (${result.width}x${result.height}, '
        '${result.coveragePercent.toStringAsFixed(2)}% projetado)',
        tag: 'Panorama',
      );
      for (final warning in result.warnings) {
        SphereLogger.warning(warning, tag: 'Panorama');
      }
    } catch (error, stackTrace) {
      // A sessão já foi salva; falha no processamento não impede o retorno
      // à galeria nem apaga os JPEGs originais.
      SphereLogger.error(
        'Geração indisponível',
        error: error,
        stackTrace: stackTrace,
        tag: 'Panorama',
      );
    } finally {
      await progressSubscription?.cancel();
    }
  }

  void logDebugCoverageReport({
    required SphereCaptureGuide? guide,
    required CameraOptics? optics,
    required List<SphereCapturedFrame> frames,
    required double? horizontalFov,
    required double? verticalFov,
  }) {
    if (!kDebugMode || guide == null || frames.isEmpty) return;
    if (optics == null) {
      SphereLogger.warning(
        'Relatório indisponível: óptica não carregada.',
        tag: 'Coverage',
      );
      return;
    }
    if (horizontalFov == null || verticalFov == null) {
      SphereLogger.warning(
        'Relatório indisponível: FOV não informado.',
        tag: 'Coverage',
      );
      return;
    }
    try {
      final report = SphereCaptureCoverageReport.calculate(
        guide: guide,
        frames: frames,
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
      );
      SphereLogger.info(
        'Fotos: ${report.capturedPhotoCount}/${report.plannedPhotoCount} | '
        'FOV: ${report.horizontalFov.toStringAsFixed(2)}° x '
        '${report.verticalFov.toStringAsFixed(2)}° | '
        'Planejada: ${report.plannedCoveragePercent.toStringAsFixed(2)}% | '
        'Estimada: ${report.coveragePercent.toStringAsFixed(2)}% | '
        'Sobreposição: ${report.overlapPercent.toStringAsFixed(2)}% | '
        'Descoberta: ${report.uncoveredPercent.toStringAsFixed(2)}% | '
        'Componentes: ${report.connectedComponents} | '
        'Isoladas: ${report.isolatedPhotos}',
        tag: 'Coverage',
      );
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao gerar relatório de cobertura',
        error: error,
        stackTrace: stackTrace,
        tag: 'Coverage',
      );
    }
  }
}
