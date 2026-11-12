import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models/camera2_models.dart';
import 'widgets/camera2_preview.dart';
import '../services/camera2_service.dart';

class Camera2TestScreen extends StatefulWidget {
  const Camera2TestScreen({super.key});

  @override
  State<Camera2TestScreen> createState() => _Camera2TestScreenState();
}

class _Camera2TestScreenState extends State<Camera2TestScreen> {
  final Camera2Service _service = Camera2Service();
  final TextEditingController _cameraIdController = TextEditingController(
    text: '3',
  );

  Camera2Initialization? _initialization;
  Camera2Capture? _lastCapture;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _cameraIdController.dispose();
    unawaited(_service.dispose());
    super.dispose();
  }

  Future<void> _initialize() async {
    final cameraId = _cameraIdController.text.trim();
    if (cameraId.isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      if (_service.isInitialized) {
        await _service.dispose();
      }

      final initialization = await _service.initialize(cameraId);
      if (!mounted) return;

      setState(() {
        _initialization = initialization;
        _lastCapture = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _capture() async {
    if (!_service.isInitialized) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final capture = await _service.takePicture();
      if (mounted) setState(() => _lastCapture = capture);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      await _service.dispose();
      if (mounted) setState(() => _initialization = null);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final initialization = _initialization;
    final capture = _lastCapture;
    final screenQuarterTurns =
        MediaQuery.orientationOf(context) == Orientation.landscape ? 1 : 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Teste Camera2')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _cameraIdController,
            decoration: const InputDecoration(
              labelText: 'ID da câmera',
              helperText:
                  'No POCO X5 Pro, a ultrawide foi identificada como 3.',
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton(
                onPressed: _busy ? null : _initialize,
                child: const Text('Abrir câmera'),
              ),
              ElevatedButton(
                onPressed: _busy || initialization == null ? null : _capture,
                child: const Text('Capturar JPEG'),
              ),
              OutlinedButton(
                onPressed: _busy || initialization == null ? null : _stop,
                child: const Text('Encerrar'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (initialization != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Preview: ${initialization.previewWidth} × '
                  '${initialization.previewHeight}',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Camera2Preview(
                  initialization: initialization,
                  screenQuarterTurns: screenQuarterTurns,
                ),
              ],
            ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Colors.red.shade700)),
          ],
          if (capture != null) ...[
            const SizedBox(height: 16),
            Text('${capture.width} × ${capture.height} — ${capture.path}'),
            const SizedBox(height: 8),
            Image.file(File(capture.path)),
          ],
        ],
      ),
    );
  }
}
