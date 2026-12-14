import 'dart:async';

import 'package:flutter/services.dart';

import '../models/sphere_panorama_result.dart';

/// Solicita a geração local da panorâmica sem expor detalhes nativos à UI.
class SpherePanoramaService {
  SpherePanoramaService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sphere_360');

  final MethodChannel _channel;
  final EventChannel _progressChannel = const EventChannel(
    'sphere_360/progress',
  );

  /// iOS processing progress. Android keeps its existing method-channel flow.
  Stream<Map<String, dynamic>> get progressEvents => _progressChannel
      .receiveBroadcastStream()
      .map((event) => Map<String, dynamic>.from(event as Map));

  Future<SpherePanoramaResult> generate({
    required String sessionDirectory,
    String strategy = 'KOTLIN_REFERENCE_PDI',
    String poseRefinement = 'VISUAL_REFINEMENT',
  }) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'generatePanorama',
      {
        'sessionDirectory': sessionDirectory,
        'strategy': strategy,
        'poseRefinement': poseRefinement,
      },
    );
    if (response == null) {
      throw StateError('O plugin não retornou o resultado da panorâmica.');
    }
    return SpherePanoramaResult.fromMap(response);
  }
}
