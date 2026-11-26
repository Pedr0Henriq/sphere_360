import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image_size_getter/file_input.dart';
import 'package:image_size_getter/image_size_getter.dart';

import '../models/sphere_ai_enhancement_result.dart';

/// Prompt centralizado no cliente para manter o contrato explícito.
/// O backend também o fixa e nunca aceita prompt arbitrário do dispositivo.
const sphereAiEnhancementPrompt = '''Edit this existing 360-degree equirectangular panoramic photograph of a real indoor environment.

Your primary task is to harmonize the colors and lighting across the entire panorama.

Important requirements:

1. Make walls that are originally the same white color appear consistently white throughout the image.
2. Correct visible color and exposure differences caused by photographs captured with different camera exposure settings.
3. Harmonize the ceiling, walls, and floor while preserving natural lighting.
4. Minimize the visibility of photographic stitching seams and abrupt color transitions.
5. Preserve the original room layout, furniture, people, computers, doors, windows, equipment, and architectural structure as closely as possible.
6. Do not intentionally add, remove, reposition, or redesign any objects.
7. Maintain realistic photographic textures.
8. Preserve the 360-degree equirectangular projection and its 2:1 aspect ratio.
9. Ensure that the left and right edges remain visually continuous for seamless 360-degree viewing.
10. Prioritize natural color consistency and photorealism over dramatic aesthetic enhancements.

The final result should look like the original physical environment photographed with consistent exposure and white balance.''';

class SphereAiEnhancementException implements Exception {
  const SphereAiEnhancementException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Gateway remoto fornecido pelo aplicativo hospedeiro. Não conhece a chave
/// OpenAI e não interfere no pipeline offline de captura/stitching.
class SphereAiEnhancementService {
  SphereAiEnhancementService({required this.backendUri, HttpClient? client})
    : _client = client ?? HttpClient();

  final Uri backendUri;
  final HttpClient _client;

  static const model = 'gpt-image-2.6-sunburst';
  static const outputWidth = 2048;
  static const outputHeight = 1024;
  static const _maxBytes = 12 * 1024 * 1024;

  Future<SphereAiEnhancementResult> enhance({
    required String sessionDirectory,
    required String originalPath,
    bool replaceExisting = false,
  }) async {
    final original = File(originalPath);
    if (!await original.exists()) {
      throw const SphereAiEnhancementException(
        'Panorama original não encontrado.',
      );
    }
    final existing = File('$sessionDirectory/panorama_ai.jpg');
    if (await existing.exists() && !replaceExisting) {
      throw const SphereAiEnhancementException(
        'Esta sessão já possui um aprimoramento. Confirme uma nova geração explicitamente.',
      );
    }
    final inputInfo = ImageSizeGetter.getSizeResult(FileInput(original)).size;
    if (inputInfo.width != outputWidth || inputInfo.height != outputHeight) {
      throw SphereAiEnhancementException(
        'O panorama precisa ser ${outputWidth}x$outputHeight antes do envio; '
        'foi encontrado ${inputInfo.width}x${inputInfo.height}.',
      );
    }
    final inputBytes = await original.readAsBytes();
    if (inputBytes.length > _maxBytes) {
      throw const SphereAiEnhancementException(
        'Panorama excede o limite de 12 MB.',
      );
    }

    final boundary = 'Sphere360-${DateTime.now().microsecondsSinceEpoch}';
    final request = await _client
        .postUrl(backendUri)
        .timeout(const Duration(seconds: 15));
    request.headers
      ..set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      )
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(
        HttpHeaders.contentLengthHeader,
        _multipartLength(boundary, inputBytes.length),
      );
    request.add(_field(boundary, 'model', model));
    request.add(_field(boundary, 'prompt', sphereAiEnhancementPrompt));
    request.add(_file(boundary, inputBytes));
    request.add('--$boundary--\r\n'.codeUnits);
    final response = await request.close().timeout(const Duration(minutes: 4));
    final responseBody = await response.transform(utf8.decoder).join();
    if (response.statusCode != HttpStatus.ok) {
      throw SphereAiEnhancementException(
        'Backend retornou HTTP ${response.statusCode}: ${responseBody.substring(0, responseBody.length.clamp(0, 500))}',
      );
    }

    final decoded = jsonDecode(responseBody);
    if (decoded is! Map || decoded['image_base64'] is! String) {
      throw const SphereAiEnhancementException(
        'Resposta do backend não contém imagem válida.',
      );
    }
    final bytes = base64Decode(decoded['image_base64'] as String);
    final validation = await _validate(bytes);
    if (!validation.valid) {
      throw SphereAiEnhancementException(
        'Imagem aprimorada rejeitada: ${validation.warnings.join('; ')}',
      );
    }

    final temp = File('$sessionDirectory/.panorama_ai.jpg.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(existing.path);
    final metadata = decoded['metadata'] is Map
        ? Map<String, dynamic>.from(decoded['metadata'] as Map)
        : <String, dynamic>{};
    final report = <String, dynamic>{
      'status': validation.warnings.isEmpty
          ? 'VALIDATED'
          : 'VALIDATED_WITH_WARNINGS',
      'model': metadata['model'] ?? model,
      'processed_at': DateTime.now().toUtc().toIso8601String(),
      'original_path': original.path,
      'enhanced_path': existing.path,
      'width': outputWidth,
      'height': outputHeight,
      'request_id': metadata['request_id'],
      'usage': metadata['usage'],
      'left_right_mean_difference': validation.leftRightMeanDifference,
      'validation_warnings': validation.warnings,
      'prompt': sphereAiEnhancementPrompt,
    };
    final reportFile = File('$sessionDirectory/panorama_ai_report.json');
    await reportFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    return SphereAiEnhancementResult(
      originalPath: original.path,
      enhancedPath: existing.path,
      reportPath: reportFile.path,
      width: outputWidth,
      height: outputHeight,
      status: report['status'] as String,
      requestId: metadata['request_id'] as String?,
      usage: metadata['usage'] is Map
          ? Map<String, dynamic>.from(metadata['usage'] as Map)
          : null,
      leftRightMeanDifference: validation.leftRightMeanDifference,
      validationWarnings: List<String>.unmodifiable(validation.warnings),
    );
  }

  Future<_Validation> _validate(Uint8List bytes) async {
    if (bytes.length < 4 || bytes[0] != 0xff || bytes[1] != 0xd8) {
      return const _Validation.invalid(['saída não é JPEG']);
    }
    final codec = await ui.instantiateImageCodec(bytes);
    final image = await codec.getNextFrame();
    final decoded = image.image;
    try {
      if (decoded.width != outputWidth || decoded.height != outputHeight) {
        return _Validation.invalid([
          'dimensões decodificadas ${decoded.width}x${decoded.height}',
        ]);
      }
      final data = await decoded.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        return const _Validation.invalid(['não foi possível ler pixels']);
      }
      final values = data.buffer.asUint8List();
      var difference = 0.0;
      const samples = 16;
      for (var row = 0; row < samples; row++) {
        final y = ((row + .5) * outputHeight / samples).floor();
        final left = (y * outputWidth) * 4;
        final right = (y * outputWidth + outputWidth - 1) * 4;
        difference +=
            ((values[left] - values[right]).abs() +
                (values[left + 1] - values[right + 1]).abs() +
                (values[left + 2] - values[right + 2]).abs()) /
            3.0;
      }
      difference /= samples;
      final warnings = <String>[];
      if (difference > 80) {
        warnings.add(
          'diferença média entre extremidades horizontais: ${difference.toStringAsFixed(1)}',
        );
      }
      return _Validation(true, difference, warnings);
    } finally {
      decoded.dispose();
      codec.dispose();
    }
  }

  List<int> _field(String boundary, String name, String value) =>
      ('--$boundary\r\nContent-Disposition: form-data; name="$name"\r\n\r\n$value\r\n')
          .codeUnits;

  List<int> _file(String boundary, Uint8List bytes) => [
    ...'--$boundary\r\nContent-Disposition: form-data; name="image"; filename="panorama.jpg"\r\nContent-Type: image/jpeg\r\n\r\n'
        .codeUnits,
    ...bytes,
    ...'\r\n'.codeUnits,
  ];

  int _multipartLength(String boundary, int imageLength) =>
      _field(boundary, 'model', model).length +
      _field(boundary, 'prompt', sphereAiEnhancementPrompt).length +
      _file(boundary, Uint8List(imageLength)).length +
      '--$boundary--\r\n'.length;
}

class _Validation {
  const _Validation(this.valid, this.leftRightMeanDifference, this.warnings);
  const _Validation.invalid(this.warnings)
    : valid = false,
      leftRightMeanDifference = double.nan;
  final bool valid;
  final double leftRightMeanDifference;
  final List<String> warnings;
}
