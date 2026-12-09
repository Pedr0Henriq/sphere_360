import 'dart:io';
import 'dart:convert';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../../orientation/sphere_orientation.dart';
import '../../camera/models/sphere_camera_calibration.dart';
import '../models/sphere_capture_session.dart';
import '../models/sphere_stored_session.dart';

/// Persiste e consulta sessões de captura do plugin.
class SphereSessionStore {
  const SphereSessionStore({
    this.documentsDirectoryProvider,
    this.temporaryDirectoryProvider,
  });

  final Future<Directory> Function()? documentsDirectoryProvider;
  final Future<Directory> Function()? temporaryDirectoryProvider;

  static final Random _random = Random.secure();

  /// IDs não dependem apenas do relógio, evitando colisões em sessões
  /// iniciadas em sequência ou em dispositivos com baixa resolução temporal.
  static String generateSessionId() {
    final timestamp = DateTime.now().microsecondsSinceEpoch;
    final suffix = _random.nextInt(1 << 32).toRadixString(36);
    return '${timestamp}_$suffix';
  }

  Future<Directory> sessionsDirectory() async {
    final documents =
        await (documentsDirectoryProvider?.call() ??
            getApplicationDocumentsDirectory());
    final directory = Directory('${documents.path}/sphere_360/sessions');
    await directory.create(recursive: true);
    return directory;
  }

  Future<Directory> sessionDirectory(String sessionId) async {
    if (sessionId.trim().isEmpty ||
        sessionId.contains('/') ||
        sessionId.contains('\\')) {
      throw ArgumentError.value(
        sessionId,
        'sessionId',
        'identificador inválido',
      );
    }
    final sessions = await sessionsDirectory();
    final directory = Directory('${sessions.path}/$sessionId');
    await directory.create(recursive: true);
    return directory;
  }

  Future<String> sessionDirectoryPath(String sessionId) async {
    return (await sessionDirectory(sessionId)).path;
  }

  /// Remove somente os diretórios pertencentes à sessão informada.
  ///
  /// A operação também verifica o diretório legado para permitir excluir
  /// sessões criadas por versões antigas, sem tocar em outras sessões.
  Future<void> deleteSession(String sessionId) async {
    if (sessionId.trim().isEmpty ||
        sessionId.contains('/') ||
        sessionId.contains('\\')) {
      throw ArgumentError.value(
        sessionId,
        'sessionId',
        'identificador inválido',
      );
    }

    for (final sessions in await _knownSessionDirectories()) {
      final directory = Directory('${sessions.path}/$sessionId');
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  }

  Future<void> saveSession(SphereCaptureSession session) async {
    final directory = await sessionDirectory(session.id);
    final manifest = File('${directory.path}/session.json');
    final data = {
      'id': session.id,
      'createdAt': session.createdAt.toUtc().toIso8601String(),
      'horizontalFov': session.horizontalFov,
      'verticalFov': session.verticalFov,
      'sensorOrientation': session.sensorOrientation,
      'cameraId': session.cameraId,
      'capturePlanId': session.capturePlanId,
      'cameraCalibration': session.cameraCalibration?.toJson(),
      'frames': [
        for (final frame in session.frames)
          {
            'path': frame.path,
            'capturedAt': frame.capturedAt.toUtc().toIso8601String(),
            'targetId': frame.targetId,
            'cameraId': frame.cameraId,
            'imageWidth': frame.imageWidth,
            'imageHeight': frame.imageHeight,
            'sensorTimestamp': frame.sensorTimestamp,
            'sensorTimestampSource': frame.sensorTimestampSource,
            'effectiveDistortionCorrectionMode':
                frame.effectiveDistortionCorrectionMode,
            'orientationTimestampNanos': frame.orientationTimestampNanos,
            'orientationDeltaNanos': frame.orientationDeltaNanos,
            'orientationSyncMethod': frame.orientationSyncMethod,
            'orientationSyncReliable': frame.orientationSyncReliable,
            'orientation': frame.orientation == null
                ? null
                : {
                    'w': frame.orientation!.w,
                    'x': frame.orientation!.x,
                    'y': frame.orientation!.y,
                    'z': frame.orientation!.z,
                    'timestampNanos': frame.orientation!.timestampNanos,
                  },
          },
      ],
    };
    await manifest.writeAsString(jsonEncode(data), flush: true);
  }

  Future<void> saveCalibrationReport(
    String sessionId,
    SphereCameraCalibration calibration,
  ) async {
    final directory = await sessionDirectory(sessionId);
    final report = File('${directory.path}/camera_calibration_report.json');
    await report.writeAsString(
      const JsonEncoder.withIndent('  ').convert(calibration.toJson()),
      flush: true,
    );
  }

  /// Remove apenas a saída experimental de IA e seu relatório.
  Future<void> deleteAiEnhancement(String sessionId) async {
    final directory = await sessionDirectory(sessionId);
    for (final name in const ['panorama_ai.jpg', 'panorama_ai_report.json']) {
      final file = File('${directory.path}/$name');
      if (await file.exists()) await file.delete();
    }
  }

  Future<SphereCaptureSession?> loadSession(String sessionId) async {
    final directory = await sessionDirectory(sessionId);
    final manifest = File('${directory.path}/session.json');
    if (!await manifest.exists()) return null;

    final decoded = jsonDecode(await manifest.readAsString());
    if (decoded is! Map) return null;
    final rawFrames = decoded['frames'];
    if (rawFrames is! List) return null;

    final frames = <SphereCapturedFrame>[];
    for (final raw in rawFrames) {
      if (raw is! Map ||
          raw['path'] is! String ||
          raw['capturedAt'] is! String) {
        continue;
      }
      final rawOrientation = raw['orientation'];
      final orientation =
          rawOrientation is Map &&
              rawOrientation['w'] is num &&
              rawOrientation['x'] is num &&
              rawOrientation['y'] is num &&
              rawOrientation['z'] is num &&
              rawOrientation['timestampNanos'] is num
          ? SphereOrientation(
              w: (rawOrientation['w'] as num).toDouble(),
              x: (rawOrientation['x'] as num).toDouble(),
              y: (rawOrientation['y'] as num).toDouble(),
              z: (rawOrientation['z'] as num).toDouble(),
              timestampNanos: (rawOrientation['timestampNanos'] as num).toInt(),
            )
          : null;
      frames.add(
        SphereCapturedFrame(
          path: raw['path'] as String,
          capturedAt: DateTime.parse(raw['capturedAt'] as String),
          targetId: raw['targetId'] as String?,
          orientation: orientation,
          cameraId: raw['cameraId'] as String?,
          imageWidth: (raw['imageWidth'] as num?)?.toInt(),
          imageHeight: (raw['imageHeight'] as num?)?.toInt(),
          sensorTimestamp: (raw['sensorTimestamp'] as num?)?.toInt(),
          sensorTimestampSource: (raw['sensorTimestampSource'] as num?)
              ?.toInt(),
          effectiveDistortionCorrectionMode:
              (raw['effectiveDistortionCorrectionMode'] as num?)?.toInt(),
          orientationTimestampNanos: (raw['orientationTimestampNanos'] as num?)
              ?.toInt(),
          orientationDeltaNanos: (raw['orientationDeltaNanos'] as num?)
              ?.toInt(),
          orientationSyncMethod: raw['orientationSyncMethod'] as String?,
          orientationSyncReliable: raw['orientationSyncReliable'] as bool?,
        ),
      );
    }

    return SphereCaptureSession(
      id: decoded['id'] as String? ?? sessionId,
      frames: frames,
      createdAt:
          DateTime.tryParse(decoded['createdAt'] as String? ?? '') ??
          DateTime.now(),
      horizontalFov: (decoded['horizontalFov'] as num?)?.toDouble(),
      verticalFov: (decoded['verticalFov'] as num?)?.toDouble(),
      sensorOrientation: (decoded['sensorOrientation'] as num?)?.toInt(),
      cameraId: decoded['cameraId'] as String?,
      capturePlanId: decoded['capturePlanId'] as String?,
      cameraCalibration: decoded['cameraCalibration'] is Map
          ? SphereCameraCalibration.fromJson(
              Map<String, dynamic>.from(decoded['cameraCalibration'] as Map),
            )
          : null,
    );
  }

  Future<List<SphereStoredSession>> listSessions() async {
    final result = <SphereStoredSession>[];
    final seenIds = <String>{};

    for (final sessions in await _knownSessionDirectories()) {
      final entries = await sessions.list().toList();
      for (final entry in entries.whereType<Directory>()) {
        final pathSegments = entry.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .toList(growable: false);
        final id = pathSegments.isEmpty ? entry.path : pathSegments.last;
        if (seenIds.contains(id)) continue;

        final files = await entry.list().toList();
        const generatedJpegNames = {
          'panorama.jpg',
          'panorama_blend.jpg',
          'panorama_max.jpg',
          'panorama_ai.jpg',
        };
        final panorama = File('${entry.path}/panorama.jpg');
        final enhancedPanorama = File('${entry.path}/panorama_ai.jpg');
        final frames =
            files
                .whereType<File>()
                .where((file) => file.path.toLowerCase().endsWith('.jpg'))
                .where(
                  (file) => !generatedJpegNames.contains(
                    file.uri.pathSegments.last.toLowerCase(),
                  ),
                )
                .map((file) => file.path)
                .toList()
              ..sort();

        final video = File('${entry.path}/capture.mp4');
        final videoManifest = await video.exists()
            ? await _readVideoManifest(entry)
            : null;
        if (frames.isEmpty && videoManifest == null) continue;
        seenIds.add(id);

        final modifiedAt = await _latestModification(files, entry);
        final createdAt = await _readCreatedAt(entry);
        final capturePlanId = await _readCapturePlanId(entry);
        result.add(
          SphereStoredSession(
            id: id,
            framePaths: videoManifest == null
                ? List.unmodifiable(frames)
                : const [],
            modifiedAt: modifiedAt,
            createdAt: createdAt,
            panoramaPath: await panorama.exists() ? panorama.path : null,
            enhancedPanoramaPath: await enhancedPanorama.exists()
                ? enhancedPanorama.path
                : null,
            capturePlanId: capturePlanId,
            videoPath: videoManifest == null ? null : video.path,
            videoFrameCount: videoManifest?['frameCount'] as int?,
            videoCoverageComplete: videoManifest?['coverageComplete'] as bool?,
          ),
        );
      }
    }

    result.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return List.unmodifiable(result);
  }

  Future<List<Directory>> _knownSessionDirectories() async {
    final documents = await sessionsDirectory();
    final temporary =
        await (temporaryDirectoryProvider?.call() ?? getTemporaryDirectory());
    final legacy = Directory('${temporary.path}/sphere_360/sessions');
    final directories = <Directory>[documents];
    if (await legacy.exists() && legacy.path != documents.path) {
      directories.add(legacy);
    }
    return directories;
  }

  Future<Map<String, Object?>?> _readVideoManifest(Directory directory) async {
    try {
      final manifest = File('${directory.path}/session.json');
      final data = jsonDecode(await manifest.readAsString());
      if (data is Map<String, Object?> &&
          data['captureMode'] == 'video' &&
          data['frameCount'] is int &&
          data['coverageComplete'] is bool) {
        return data;
      }
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
    return null;
  }

  Future<DateTime?> _readCreatedAt(Directory directory) async {
    final manifest = File('${directory.path}/session.json');
    if (!await manifest.exists()) return null;
    try {
      final data = jsonDecode(await manifest.readAsString());
      final value = data is Map ? data['createdAt'] : null;
      return value is String ? DateTime.tryParse(value) : null;
    } catch (_) {
      // JPEGs antigos continuam recuperáveis mesmo se o manifesto estiver
      // ausente ou corrompido.
      return null;
    }
  }

  Future<String?> _readCapturePlanId(Directory directory) async {
    final manifest = File('${directory.path}/session.json');
    if (!await manifest.exists()) return null;
    try {
      final data = jsonDecode(await manifest.readAsString());
      final value = data is Map ? data['capturePlanId'] : null;
      return value is String && value.isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  Future<DateTime> _latestModification(
    List<FileSystemEntity> files,
    Directory fallback,
  ) async {
    var latest = await fallback.stat();
    for (final file in files) {
      final stat = await file.stat();
      if (stat.modified.isAfter(latest.modified)) latest = stat;
    }
    return latest.modified;
  }
}
