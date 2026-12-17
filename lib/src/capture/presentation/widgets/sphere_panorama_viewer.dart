import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Visualizador offline simples para uma imagem equiretangular 2:1.
///
/// A imagem é repetida horizontalmente para que a passagem de 359° para 0°
/// seja contínua. Esta primeira versão não faz reprojeção perspective; ela é
/// adequada para inspeção do panorama gerado localmente.
class SpherePanoramaViewer extends StatefulWidget {
  const SpherePanoramaViewer({
    required this.image,
    this.maxElevationDegrees = 75,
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
  double _heading = 0;
  double _elevation = 0;
  late double _zoom;
  double _startHeading = 0;
  double _startElevation = 0;
  double _startZoom = 1;
  Offset _startFocalPoint = Offset.zero;

  @override
  void initState() {
    super.initState();
    _zoom = widget.initialZoom.clamp(1.0, 3.0).toDouble();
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
    final minZoom = widget.initialZoom.clamp(1.0, 3.0).toDouble();
    setState(() {
      _heading = _startHeading - delta.dx / safeWidth * 360;
      _elevation = (_startElevation + delta.dy / safeHeight * 120)
          .clamp(-widget.maxElevationDegrees, widget.maxElevationDegrees)
          .toDouble();
      _zoom = (_startZoom * details.scale).clamp(minZoom, 3.5).toDouble();
    });
  }

  @override
  Widget build(BuildContext context) {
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
              _zoom = widget.initialZoom.clamp(1.0, 3.0).toDouble();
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
                  for (var copy = -1; copy <= 1; copy++)
                    _buildImage(size, copy),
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

  Widget _buildImage(Size size, int copy) {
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
