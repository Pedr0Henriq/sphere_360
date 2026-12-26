import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Visualizador 360° em projeção perspectiva real (GPU FragmentShader) para
/// imagens equiretangulares 2:1 (padrão GPano), com fallback 2D automático
/// caso o shader não esteja disponível no ambiente de execução.
class SpherePanoramaViewer extends StatefulWidget {
  const SpherePanoramaViewer({
    required this.image,
    this.maxElevationDegrees = 82,
    this.initialZoom = 1,
    super.key,
  });

  final ImageProvider image;
  final double maxElevationDegrees;
  final double initialZoom;

  @override
  State<SpherePanoramaViewer> createState() => _SpherePanoramaViewerState();
}

class _SpherePanoramaViewerState extends State<SpherePanoramaViewer> {
  static const String _shaderAsset =
      'packages/sphere_360/shaders/sphere_viewer.frag';

  double _heading = 0; // graus, positivo para direita (horário visto de cima)
  double _elevation = 0; // graus, positivo para cima
  late double _zoom;
  double _startHeading = 0;
  double _startElevation = 0;
  double _startZoom = 1;
  Offset _startFocalPoint = Offset.zero;

  ui.FragmentProgram? _program;
  ui.Image? _decodedImage;
  ImageStream? _imageStream;
  ImageStreamListener? _imageListener;

  @override
  void initState() {
    super.initState();
    _zoom = widget.initialZoom.clamp(0.75, 3.0).toDouble();
    _loadShader();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveImage();
  }

  @override
  void didUpdateWidget(covariant SpherePanoramaViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) {
      _resolveImage();
    }
  }

  Future<void> _loadShader() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(_shaderAsset);
      if (!mounted) return;
      setState(() => _program = program);
    } catch (_) {
      // Mantém fallback 2D caso o shader não carregue.
    }
  }

  void _resolveImage() {
    final newStream = widget.image.resolve(createLocalImageConfiguration(context));
    if (newStream.key == _imageStream?.key) return;
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
    }
    _imageStream = newStream;
    _imageListener = ImageStreamListener((ImageInfo info, bool _) {
      if (!mounted) return;
      setState(() => _decodedImage = info.image);
    });
    _imageStream!.addListener(_imageListener!);
  }

  @override
  void dispose() {
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
    }
    super.dispose();
  }

  void _startGesture(ScaleStartDetails details) {
    _startHeading = _heading;
    _startElevation = _elevation;
    _startZoom = _zoom;
    _startFocalPoint = details.focalPoint;
  }

  void _updateGesture(ScaleUpdateDetails details, Size size) {
    final safeWidth = math.max(size.width, 1);
    final safeHeight = math.max(size.height, 1);
    final delta = details.focalPoint - _startFocalPoint;
    final sensitivity = 110.0 / _zoom;
    setState(() {
      _heading = (_startHeading - delta.dx / safeWidth * sensitivity * 1.4) % 360;
      _elevation = (_startElevation + delta.dy / safeHeight * sensitivity)
          .clamp(-widget.maxElevationDegrees, widget.maxElevationDegrees)
          .toDouble();
      _zoom = (_startZoom * details.scale).clamp(0.75, 3.5).toDouble();
    });
  }

  @override
  Widget build(BuildContext context) {
    final shaderProgram = _program;
    final decoded = _decodedImage;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Panorâmica 360°'),
        actions: [
          IconButton(
            tooltip: 'Recentrar',
            icon: const Icon(Icons.refresh),
            onPressed: () => setState(() {
              _heading = 0;
              _elevation = 0;
              _zoom = widget.initialZoom.clamp(0.75, 3.0).toDouble();
            }),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _startGesture,
            onScaleUpdate: (details) => _updateGesture(details, size),
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (shaderProgram != null && decoded != null)
                    CustomPaint(
                      size: size,
                      painter: _EquirectangularPerspectivePainter(
                        program: shaderProgram,
                        image: decoded,
                        headingDegrees: _heading,
                        elevationDegrees: _elevation,
                        zoom: _zoom,
                      ),
                    )
                  else
                    for (var copy = -1; copy <= 1; copy++)
                      _buildFallbackImage(size, copy),
                  const Positioned(
                    left: 16,
                    right: 16,
                    bottom: 16,
                    child: IgnorePointer(
                      child: Text(
                        'Arraste para girar · Pinça para aproximar',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFallbackImage(Size size, int copy) {
    final imageHeight = size.height * 1.25 * _zoom;
    final imageWidth = imageHeight * 2;
    final horizontalOffset =
        size.width / 2 - imageWidth / 2 - _heading / 360 * imageWidth;
    final verticalOffset =
        (size.height - imageHeight) / 2 + _elevation / 180 * imageHeight;

    return Positioned(
      left: horizontalOffset + copy * imageWidth,
      top: verticalOffset,
      width: imageWidth,
      height: imageHeight,
      child: Image(
        image: widget.image,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
      ),
    );
  }
}

class _EquirectangularPerspectivePainter extends CustomPainter {
  const _EquirectangularPerspectivePainter({
    required this.program,
    required this.image,
    required this.headingDegrees,
    required this.elevationDegrees,
    required this.zoom,
  });

  final ui.FragmentProgram program;
  final ui.Image image;
  final double headingDegrees;
  final double elevationDegrees;
  final double zoom;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final shader = program.fragmentShader();
    // FOV vertical base de 75° dividido pelo zoom (entre ~21° e ~100°).
    final fovYRadians = (75.0 / zoom).clamp(20.0, 105.0) * math.pi / 180.0;
    final tanHalfFovY = math.tan(fovYRadians * 0.5);
    // heading positivo gira para a direita (sentido horário visto de cima = -yaw trigonométrico).
    final yaw = -headingDegrees * math.pi / 180.0;
    final pitch = elevationDegrees * math.pi / 180.0;
    final aspect = size.width / size.height;

    shader
      ..setImageSampler(0, image)
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, yaw)
      ..setFloat(3, pitch)
      ..setFloat(4, tanHalfFovY)
      ..setFloat(5, aspect);

    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = shader,
    );
  }

  @override
  bool shouldRepaint(covariant _EquirectangularPerspectivePainter old) =>
      old.image != image ||
      old.headingDegrees != headingDegrees ||
      old.elevationDegrees != elevationDegrees ||
      old.zoom != zoom;
}
