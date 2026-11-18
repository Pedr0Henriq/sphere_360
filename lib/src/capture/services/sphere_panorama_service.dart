import 'package:flutter/services.dart';

import '../models/sphere_panorama_result.dart';

/// Solicita a geração local da panorâmica sem expor detalhes nativos à UI.
class SpherePanoramaService {
  SpherePanoramaService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sphere_360');

  final MethodChannel _channel;

  Future<SpherePanoramaResult> generate({
    required String sessionDirectory,
  }) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'generatePanorama',
      {'sessionDirectory': sessionDirectory},
    );
    if (response == null) {
      throw StateError('O Android não retornou o resultado da panorâmica.');
    }
    return SpherePanoramaResult.fromMap(response);
  }
}
