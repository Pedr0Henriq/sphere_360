import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/sphere_capture_session.dart';
import '../../../logging/sphere_logger.dart';
import '../../../orientation/sphere_orientation.dart';

/// Panorama parcial compartilhado por todas as fotografias capturadas.
///
/// O atlas é equiretangular e a seleção em regiões de sobreposição é
/// determinística: a primeira fotografia integrada mantém seus pixels.
class SphereIncrementalAtlas {
  SphereIncrementalAtlas({this.width = 1024, this.height = 512})
    : _rgb = Uint8List(width * height * 3),
      _coverage = Uint8List(width * height),
      _sources = Uint16List(width * height);

  final int width;
  final int height;
  Uint8List _rgb;
  Uint8List _coverage;
  Uint16List _sources;
  int integratedPhotographs = 0;
  int failedPhotographs = 0;

  double get coveragePercent =>
      _coverage.where((value) => value != 0).length * 100 / _coverage.length;

  Uint8List get coverageMask => Uint8List.fromList(_coverage);

  Future<ui.Image> integrate({
    required ui.Image image,
    required SphereOrientation orientation,
    required double horizontalFov,
    required double verticalFov,
    required int sourceId,
  }) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) {
      throw StateError('Não foi possível ler o JPEG decodificado.');
    }

    final result = await compute<Map<String, Object?>, Map<String, Object?>>(
      _integrateAtlas,
      <String, Object?>{
        'rgb': _rgb,
        'coverage': _coverage,
        'sources': _sources,
        'source': data.buffer.asUint8List(),
        'sourceWidth': image.width,
        'sourceHeight': image.height,
        'width': width,
        'height': height,
        'horizontalFov': horizontalFov,
        'verticalFov': verticalFov,
        'w': orientation.w,
        'x': orientation.x,
        'y': orientation.y,
        'z': orientation.z,
        'sourceId': sourceId,
      },
    );

    _rgb = result['rgb']! as Uint8List;
    _coverage = result['coverage']! as Uint8List;
    _sources = result['sources']! as Uint16List;
    integratedPhotographs++;
    return _decodeRgb(_rgb, width, height);
  }

  Future<ui.Image> rebuild({
    required Iterable<SphereCapturedFrame> frames,
    required double horizontalFov,
    required double verticalFov,
  }) async {
    for (final frame in frames) {
      final orientation = frame.orientation;
      if (orientation == null) continue;
      try {
        final bytes = await _readFileBytes(frame.path);
        final image = await _decode(bytes);
        await integrate(
          image: image,
          orientation: orientation,
          horizontalFov: horizontalFov,
          verticalFov: verticalFov,
          sourceId: integratedPhotographs + 1,
        );
        image.dispose();
      } catch (_) {
        failedPhotographs++;
      }
    }
    return _decodeRgb(_rgb, width, height);
  }
}

class SphereIncrementalPreview extends StatefulWidget {
  const SphereIncrementalPreview({
    super.key,
    required this.frames,
    required this.orientation,
    required this.horizontalFov,
    required this.verticalFov,
    this.onMetrics,
  });

  final List<SphereCapturedFrame> frames;
  final SphereOrientation? orientation;
  final double horizontalFov;
  final double verticalFov;
  final ValueChanged<SphereIncrementalPreviewMetrics>? onMetrics;

  @override
  State<SphereIncrementalPreview> createState() =>
      _SphereIncrementalPreviewState();
}

class SphereIncrementalPreviewMetrics {
  const SphereIncrementalPreviewMetrics({
    required this.coveragePercent,
    required this.integratedPhotographs,
    required this.failedPhotographs,
  });

  final double coveragePercent;
  final int integratedPhotographs;
  final int failedPhotographs;
}

class _SphereIncrementalPreviewState extends State<SphereIncrementalPreview> {
  final SphereIncrementalAtlas _atlas = SphereIncrementalAtlas();
  final Set<String> _integratedFramePaths = <String>{};
  ui.Image? _atlasImage;
  ui.Image? _pendingPhotoImage;
  SphereOrientation? _pendingPhotoOrientation;
  String? _pendingPhotoPath;
  ui.FragmentProgram? _program;
  Future<void>? _integration;
  String? _lastFrameKey;

  @override
  void didUpdateWidget(covariant SphereIncrementalPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final key = widget.frames.map((frame) => frame.path).join('|');
    if (key != _lastFrameKey) {
      _lastFrameKey = key;
      unawaited(_loadLatestPhoto());
      _queueNewFrames();
    }
  }

  @override
  void initState() {
    super.initState();
    _lastFrameKey = widget.frames.map((frame) => frame.path).join('|');
    unawaited(_loadLatestPhoto());
    _queueNewFrames();
    _loadShader();
  }

  Future<void> _loadShader() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(
        'packages/sphere_360/shaders/sphere_panorama.frag',
      );
      if (mounted) {
        setState(() => _program = program);
      }
    } catch (error) {
      SphereLogger.warning(
        'Shader indisponível: $error',
        tag: 'IncrementalPreview',
      );
    }
  }

  Future<void> _queueNewFrames() async {
    final running = _integration;
    if (running != null) {
      await running;
    }
    final pending = widget.frames
        .where((frame) => !_integratedFramePaths.contains(frame.path))
        .toList(growable: false);
    if (pending.isEmpty) return;
    _integration = _integratePending(pending);
    await _integration;
    _integration = null;
  }

  Future<void> _integratePending(List<SphereCapturedFrame> frames) async {
    for (final frame in frames) {
      final orientation = frame.orientation;
      if (orientation == null) continue;
      try {
        final bytes = await _readFileBytes(frame.path);
        final image = await _decode(bytes);
        final atlasImage = await _atlas.integrate(
          image: image,
          orientation: orientation,
          horizontalFov: widget.horizontalFov,
          verticalFov: widget.verticalFov,
          sourceId: _atlas.integratedPhotographs + 1,
        );
        image.dispose();
        _atlasImage?.dispose();
        _atlasImage = atlasImage;
        _integratedFramePaths.add(frame.path);
        if (_pendingPhotoPath == frame.path) {
          _pendingPhotoImage?.dispose();
          _pendingPhotoImage = null;
          _pendingPhotoOrientation = null;
          _pendingPhotoPath = null;
        }
      } catch (error, stackTrace) {
        _atlas.failedPhotographs++;
        SphereLogger.error(
          'Falha ao integrar frame',
          error: error,
          stackTrace: stackTrace,
          tag: 'IncrementalPreview',
        );
      }
    }
    if (mounted) {
      setState(() {});
    }
    widget.onMetrics?.call(
      SphereIncrementalPreviewMetrics(
        coveragePercent: _atlas.coveragePercent,
        integratedPhotographs: _atlas.integratedPhotographs,
        failedPhotographs: _atlas.failedPhotographs,
      ),
    );
  }

  Future<void> _loadLatestPhoto() async {
    if (widget.frames.isEmpty) return;
    final frame = widget.frames.last;
    if (frame.path == _pendingPhotoPath ||
        _integratedFramePaths.contains(frame.path)) {
      return;
    }

    try {
      final bytes = await _readFileBytes(frame.path);
      final image = await _decode(bytes);
      if (!mounted ||
          widget.frames.last.path != frame.path ||
          _integratedFramePaths.contains(frame.path)) {
        image.dispose();
        return;
      }
      _pendingPhotoImage?.dispose();
      _pendingPhotoImage = image;
      _pendingPhotoOrientation = frame.orientation;
      _pendingPhotoPath = frame.path;
      setState(() {});
    } catch (error) {
      SphereLogger.warning(
        'Prévia imediata falhou: $error',
        tag: 'IncrementalPreview',
      );
    }
  }

  @override
  void dispose() {
    _atlasImage?.dispose();
    _pendingPhotoImage?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _SphereIncrementalPainter(
        // Keep rendering the last completed atlas while the next capture is
        // integrated. Its view still follows the live camera orientation.
        atlas: _atlasImage,
        pendingPhoto: _pendingPhotoImage,
        pendingPhotoOrientation: _pendingPhotoOrientation,
        orientation: widget.orientation,
        horizontalFov: widget.horizontalFov,
        verticalFov: widget.verticalFov,
        program: _program,
      ),
      size: Size.infinite,
    );
  }
}

class _SphereIncrementalPainter extends CustomPainter {
  const _SphereIncrementalPainter({
    required this.atlas,
    required this.pendingPhoto,
    required this.pendingPhotoOrientation,
    required this.orientation,
    required this.horizontalFov,
    required this.verticalFov,
    required this.program,
  });

  final ui.Image? atlas;
  final ui.Image? pendingPhoto;
  final SphereOrientation? pendingPhotoOrientation;
  final SphereOrientation? orientation;
  final double horizontalFov;
  final double verticalFov;
  final ui.FragmentProgram? program;

  @override
  void paint(Canvas canvas, Size size) {
    final image = atlas;
    final pose = orientation;
    if (pose == null || size.isEmpty) return;

    final photo = pendingPhoto;
    final photoPose = pendingPhotoOrientation;
    final showPendingPhoto =
        photo != null &&
        photoPose != null &&
        _isNearCapturePose(pose, photoPose, horizontalFov, verticalFov);

    if (image != null) {
      _paintAtlas(canvas, size, image, pose);
    }

    // Immediately replace the black view with the new photograph while its
    // equirectangular projection is being integrated in the background.
    if (showPendingPhoto) {
      final fitted = applyBoxFit(
        BoxFit.cover,
        Size(photo.width.toDouble(), photo.height.toDouble()),
        size,
      );
      final source = Alignment.center.inscribe(
        fitted.source,
        Offset.zero & Size(photo.width.toDouble(), photo.height.toDouble()),
      );
      final destination = Alignment.center.inscribe(
        fitted.destination,
        Offset.zero & size,
      );
      canvas.drawImageRect(
        photo,
        source,
        destination,
        Paint()..filterQuality = FilterQuality.medium,
      );
      return;
    }
  }

  void _paintAtlas(
    Canvas canvas,
    Size size,
    ui.Image image,
    SphereOrientation pose,
  ) {
    // A textura equiretangular é amostrada pelo shader; yaw/pitch/roll
    // mudam somente o ponto de vista, nunca a posição dos frames no atlas.
    final shader = program?.fragmentShader();
    if (shader == null) {
      return;
    }
    shader.setImageSampler(0, image);
    shader.setFloat(0, pose.w);
    shader.setFloat(1, pose.x);
    shader.setFloat(2, pose.y);
    shader.setFloat(3, pose.z);
    shader.setFloat(4, math.tan(horizontalFov * math.pi / 360));
    shader.setFloat(5, math.tan(verticalFov * math.pi / 360));
    shader.setFloat(6, size.width / size.height);
    shader.setFloat(7, size.width);
    shader.setFloat(8, size.height);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  bool _isNearCapturePose(
    SphereOrientation current,
    SphereOrientation captured,
    double horizontalFov,
    double verticalFov,
  ) {
    final currentNorm = math.sqrt(
      current.w * current.w +
          current.x * current.x +
          current.y * current.y +
          current.z * current.z,
    );
    final capturedNorm = math.sqrt(
      captured.w * captured.w +
          captured.x * captured.x +
          captured.y * captured.y +
          captured.z * captured.z,
    );
    if (currentNorm == 0 || capturedNorm == 0) return false;
    final dot =
        ((current.w * captured.w +
                    current.x * captured.x +
                    current.y * captured.y +
                    current.z * captured.z) /
                (currentNorm * capturedNorm))
            .abs()
            .clamp(0.0, 1.0);
    final angle = 2 * math.acos(dot);
    final tanH = math.tan(horizontalFov * math.pi / 360);
    final tanV = math.tan(verticalFov * math.pi / 360);
    final halfDiagonal = math.atan(math.sqrt(tanH * tanH + tanV * tanV));
    return angle <= halfDiagonal;
  }

  @override
  bool shouldRepaint(covariant _SphereIncrementalPainter oldDelegate) =>
      oldDelegate.atlas != atlas ||
      oldDelegate.pendingPhoto != pendingPhoto ||
      oldDelegate.pendingPhotoOrientation != pendingPhotoOrientation ||
      oldDelegate.orientation != orientation ||
      oldDelegate.program != program ||
      oldDelegate.horizontalFov != horizontalFov ||
      oldDelegate.verticalFov != verticalFov;
}

Future<Uint8List> _readFileBytes(String path) async {
  final file = File(path);
  return file.readAsBytes();
}

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  codec.dispose();
  return frame.image;
}

Future<ui.Image> _decodeRgb(Uint8List rgb, int width, int height) async {
  final rgba = Uint8List(width * height * 4);
  for (var index = 0; index < width * height; index++) {
    rgba[index * 4] = rgb[index * 3];
    rgba[index * 4 + 1] = rgb[index * 3 + 1];
    rgba[index * 4 + 2] = rgb[index * 3 + 2];
    rgba[index * 4 + 3] = 255;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

Map<String, Object?> _integrateAtlas(Map<String, Object?> input) {
  final rgb = Uint8List.fromList(input['rgb']! as Uint8List);
  final coverage = Uint8List.fromList(input['coverage']! as Uint8List);
  final sources = Uint16List.fromList(input['sources']! as Uint16List);
  final source = input['source']! as Uint8List;
  final sourceWidth = input['sourceWidth']! as int;
  final sourceHeight = input['sourceHeight']! as int;
  final width = input['width']! as int;
  final height = input['height']! as int;
  final tanH = math.tan((input['horizontalFov']! as double) * math.pi / 360);
  final tanV = math.tan((input['verticalFov']! as double) * math.pi / 360);
  final q = _Quaternion(
    input['w']! as double,
    input['x']! as double,
    input['y']! as double,
    input['z']! as double,
  ).normalized();
  final sourceId = input['sourceId']! as int;

  for (var y = 0; y < height; y++) {
    final elevation = math.pi / 2 - math.pi * (y + 0.5) / height;
    final cosElevation = math.cos(elevation);
    final sinElevation = math.sin(elevation);
    for (var x = 0; x < width; x++) {
      final heading = 2 * math.pi * (x + 0.5) / width - math.pi;
      final global = _Vec3(
        cosElevation * math.sin(heading),
        cosElevation * math.cos(heading),
        sinElevation,
      );
      final local = q.conjugate().rotate(global);
      if (local.z >= 0) continue;
      final nx = local.x / -local.z;
      final ny = local.y / -local.z;
      if (nx.abs() > tanH || ny.abs() > tanV) continue;
      final sourceX = ((nx / tanH + 1) * 0.5 * (sourceWidth - 1)).round();
      final sourceY = ((-ny / tanV + 1) * 0.5 * (sourceHeight - 1)).round();
      final atlasIndex = y * width + x;
      if (coverage[atlasIndex] != 0) continue;
      final sourceIndex = (sourceY * sourceWidth + sourceX) * 4;
      final rgbIndex = atlasIndex * 3;
      rgb[rgbIndex] = source[sourceIndex];
      rgb[rgbIndex + 1] = source[sourceIndex + 1];
      rgb[rgbIndex + 2] = source[sourceIndex + 2];
      coverage[atlasIndex] = 255;
      sources[atlasIndex] = sourceId;
    }
  }
  return {'rgb': rgb, 'coverage': coverage, 'sources': sources};
}

class _Vec3 {
  const _Vec3(this.x, this.y, this.z);
  final double x;
  final double y;
  final double z;
}

class _Quaternion {
  const _Quaternion(this.w, this.x, this.y, this.z);
  final double w;
  final double x;
  final double y;
  final double z;

  _Quaternion normalized() {
    final norm = math.sqrt(w * w + x * x + y * y + z * z);
    return _Quaternion(w / norm, x / norm, y / norm, z / norm);
  }

  _Quaternion conjugate() => _Quaternion(w, -x, -y, -z);

  _Vec3 rotate(_Vec3 value) {
    final t = _Vec3(
      2 * (y * value.z - z * value.y),
      2 * (z * value.x - x * value.z),
      2 * (x * value.y - y * value.x),
    );
    return _Vec3(
      value.x + w * t.x + y * t.z - z * t.y,
      value.y + w * t.y + z * t.x - x * t.z,
      value.z + w * t.z + x * t.y - y * t.x,
    );
  }
}
