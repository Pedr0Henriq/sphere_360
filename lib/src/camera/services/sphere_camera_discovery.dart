// ignore_for_file: prefer_initializing_formals

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../backends/sphere_camera_backend.dart';
import '../models/sphere_camera_option.dart';

class SphereCameraDiscoveryService {
  SphereCameraDiscoveryService({
    MethodChannel? channel,
    Future<List<CameraDescription>> Function()? cameraList,
    Future<List<dynamic>> Function()? additionalCameraList,
    Future<bool> Function(String cameraId)? camera2Probe,
  }) : _channel = channel ?? const MethodChannel('sphere_360'),
       _cameraList = cameraList,
       _additionalCameraList = additionalCameraList,
       _camera2Probe = camera2Probe;

  final MethodChannel _channel;
  final Future<List<CameraDescription>> Function()? _cameraList;
  final Future<List<dynamic>> Function()? _additionalCameraList;
  final Future<bool> Function(String cameraId)? _camera2Probe;
  Future<List<SphereCameraOption>>? _inFlight;
  List<SphereCameraOption>? _cached;

  /// Solicitações simultâneas compartilham a mesma operação e só recebem a
  /// lista depois de ela estar consolidada, filtrada e ordenada.
  Future<List<SphereCameraOption>> discover({bool forceRefresh = false}) {
    final cached = _cached;
    if (!forceRefresh && cached != null) return Future.value(cached);

    final current = _inFlight;
    if (current != null) return current;

    final future = _discover().timeout(const Duration(seconds: 15));
    final shared = future.then((options) {
      final consolidated = List<SphereCameraOption>.unmodifiable(options);
      _cached = consolidated;
      return consolidated;
    });
    _inFlight = shared.whenComplete(() => _inFlight = null);
    return _inFlight!;
  }

  void invalidate() {
    _cached = null;
  }

  Future<List<SphereCameraOption>> _discover() async {
    final options = <SphereCameraOption>[];
    final seenIds = <String>{};

    final available = await (_cameraList?.call() ?? availableCameras());
    final backCameras = available
        .where((camera) => camera.lensDirection == CameraLensDirection.back)
        .toList();

    // A principal CameraX é mantida como opção estável. As lentes adicionais
    // são consolidadas pelo Camera2 usando características ópticas.
    final primary = backCameras.isEmpty ? null : backCameras.first;
    if (primary != null) {
      seenIds.add(primary.name);
      options.add(
        SphereCameraOption(
          id: primary.name,
          label: 'Principal',
          backend: SphereCameraBackendKind.cameraX,
        ),
      );
    }

    List<dynamic>? response;
    try {
      final additionalCameraList = _additionalCameraList;
      response = additionalCameraList != null
          ? await additionalCameraList()
          : await _channel.invokeListMethod<dynamic>('listAdditionalCameras');
    } on MissingPluginException {
      // Plataformas sem Camera2 continuam usando a câmera traseira do CameraX.
    }
    final candidates = <_CameraCandidate>[];

    for (final raw in response ?? const <dynamic>[]) {
      final candidate = _CameraCandidate.fromMap(raw);
      if (candidate == null || seenIds.contains(candidate.id)) continue;
      if (!candidate.isUsableBackCamera) continue;
      // A descoberta não inicializa o pipeline completo Camera2. Isso poderia
      // descartar uma lente por uma combinação temporária de streams durante
      // o probe. A abertura real é validada pelo backend após a seleção.
      final probe = _camera2Probe;
      if (probe != null && !await probe(candidate.id)) continue;
      candidates.add(candidate);
    }

    final ultrawide =
        candidates
            .where(
              (candidate) => candidate.classification == _LensClass.ultrawide,
            )
            .toList()
          ..sort(_CameraCandidate.compareQuality);
    final principal =
        candidates
            .where(
              (candidate) => candidate.classification == _LensClass.principal,
            )
            .toList()
          ..sort(_CameraCandidate.compareQuality);

    // Evita duplicar a principal e reduz várias configurações equivalentes da
    // mesma ultrawide a uma opção determinística.
    final selected = <_CameraCandidate>[];
    if (primary == null && principal.isNotEmpty) selected.add(principal.first);
    if (ultrawide.isNotEmpty) selected.add(ultrawide.first);

    for (final candidate in selected) {
      if (!seenIds.add(candidate.id)) continue;
      options.add(
        SphereCameraOption(
          id: candidate.id,
          label: candidate.classification == _LensClass.ultrawide
              ? 'Ultrawide'
              : 'Principal',
          backend: SphereCameraBackendKind.camera2,
        ),
      );
    }

    return options;
  }
}

enum _LensClass { principal, ultrawide }

class _CameraCandidate {
  const _CameraCandidate({
    required this.id,
    required this.isBackCamera,
    required this.jpegArea,
    required this.focalLength,
    required this.sensorWidth,
    required this.sensorHeight,
    required this.horizontalFov,
    required this.verticalFov,
  });

  final String id;
  final bool isBackCamera;
  final int jpegArea;
  final double focalLength;
  final double sensorWidth;
  final double sensorHeight;
  final double horizontalFov;
  final double verticalFov;

  bool get isUsableBackCamera =>
      isBackCamera &&
      jpegArea >= 4 * 1000 * 1000 &&
      focalLength > 0 &&
      sensorWidth > 0 &&
      sensorHeight > 0 &&
      horizontalFov > 0 &&
      verticalFov > 0;

  _LensClass? get classification {
    final sensorArea = sensorWidth * sensorHeight;
    if (horizontalFov >= 70 &&
        horizontalFov <= 100 &&
        verticalFov >= 70 &&
        verticalFov <= 125) {
      return _LensClass.ultrawide;
    }
    if (horizontalFov >= 45 &&
        horizontalFov < 70 &&
        verticalFov >= 45 &&
        verticalFov <= 100 &&
        sensorArea > 0) {
      return _LensClass.principal;
    }
    return null;
  }

  static _CameraCandidate? fromMap(dynamic raw) {
    if (raw is! Map || raw['status'] != 'CHARACTERISTICS_AVAILABLE') {
      return null;
    }
    final id = raw['id']?.toString();
    final focalLengths = raw['focalLengthsMm'];
    final sizes = raw['jpegSizes'];
    if (id == null || focalLengths is! List || sizes is! List) return null;

    var jpegArea = 0;
    for (final size in sizes) {
      final parts = size.toString().split('x');
      if (parts.length != 2) continue;
      final width = int.tryParse(parts[0]) ?? 0;
      final height = int.tryParse(parts[1]) ?? 0;
      jpegArea = jpegArea > width * height ? jpegArea : width * height;
    }

    final candidate = _CameraCandidate(
      id: id,
      isBackCamera: raw['isBackCamera'] == true,
      jpegArea: jpegArea,
      focalLength: focalLengths.isEmpty
          ? 0
          : (focalLengths.first as num?)?.toDouble() ?? 0,
      sensorWidth: (raw['sensorWidthMm'] as num?)?.toDouble() ?? 0,
      sensorHeight: (raw['sensorHeightMm'] as num?)?.toDouble() ?? 0,
      horizontalFov: (raw['horizontalFov'] as num?)?.toDouble() ?? 0,
      verticalFov: (raw['verticalFov'] as num?)?.toDouble() ?? 0,
    );
    return candidate.classification == null ? null : candidate;
  }

  static int compareQuality(_CameraCandidate a, _CameraCandidate b) {
    if (a.classification == _LensClass.ultrawide &&
        b.classification == _LensClass.ultrawide) {
      final horizontalFov = b.horizontalFov.compareTo(a.horizontalFov);
      if (horizontalFov != 0) return horizontalFov;
      final verticalFov = b.verticalFov.compareTo(a.verticalFov);
      if (verticalFov != 0) return verticalFov;
    }
    final area = b.jpegArea.compareTo(a.jpegArea);
    if (area != 0) return area;
    final sensor = (b.sensorWidth * b.sensorHeight).compareTo(
      a.sensorWidth * a.sensorHeight,
    );
    if (sensor != 0) return sensor;
    return a.id.compareTo(b.id);
  }
}
