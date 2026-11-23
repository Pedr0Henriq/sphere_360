import 'package:flutter/services.dart';

enum SphereVisualValidationStatus {
  compatible,
  inconclusive,
  potentialMisalignment,
}

class SphereVisualValidationPair {
  const SphereVisualValidationPair({
    required this.frameId,
    required this.status,
    required this.predictedOverlap,
    required this.matches,
    required this.consistentSamples,
    required this.correlation,
    required this.medianLumaError,
    required this.reason,
  });

  final String frameId;
  final SphereVisualValidationStatus status;
  final double predictedOverlap;
  final int matches;
  final int consistentSamples;
  final double correlation;
  final double medianLumaError;
  final String reason;

  factory SphereVisualValidationPair.fromMap(Map<dynamic, dynamic> map) {
    final raw = map['status'] as String? ?? 'inconclusive';
    return SphereVisualValidationPair(
      frameId: map['frameId'] as String? ?? '',
      status: switch (raw) {
        'compatible' => SphereVisualValidationStatus.compatible,
        'potential_misalignment' =>
          SphereVisualValidationStatus.potentialMisalignment,
        _ => SphereVisualValidationStatus.inconclusive,
      },
      predictedOverlap: (map['predictedOverlap'] as num?)?.toDouble() ?? 0,
      matches: (map['matches'] as num?)?.toInt() ?? 0,
      consistentSamples: (map['consistentSamples'] as num?)?.toInt() ?? 0,
      correlation: (map['correlation'] as num?)?.toDouble() ?? 0,
      medianLumaError: (map['medianLumaError'] as num?)?.toDouble() ?? 1,
      reason: map['reason'] as String? ?? 'unknown',
    );
  }
}

class SphereVisualValidationReport {
  const SphereVisualValidationReport({
    required this.frameId,
    required this.status,
    required this.pairs,
    required this.elapsedMilliseconds,
    required this.reason,
  });

  final String frameId;
  final SphereVisualValidationStatus status;
  final List<SphereVisualValidationPair> pairs;
  final int elapsedMilliseconds;
  final String reason;

  factory SphereVisualValidationReport.fromMap(Map<dynamic, dynamic> map) {
    final rawPairs = map['pairs'];
    return SphereVisualValidationReport(
      frameId: map['frameId'] as String? ?? '',
      status: SphereVisualValidationPair.fromMap({
        'status': map['status'],
      }).status,
      pairs: rawPairs is List
          ? rawPairs
                .whereType<Map>()
                .map(SphereVisualValidationPair.fromMap)
                .toList(growable: false)
          : const [],
      elapsedMilliseconds: (map['elapsedMilliseconds'] as num?)?.toInt() ?? 0,
      reason: map['reason'] as String? ?? 'unknown',
    );
  }
}

class SphereCaptureVisualValidationService {
  SphereCaptureVisualValidationService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sphere_360');

  final MethodChannel _channel;

  Future<SphereVisualValidationReport> validate({
    required String sessionDirectory,
    required String frameId,
    required List<Map<String, Object?>> frames,
    required double horizontalFov,
    required double verticalFov,
  }) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'validateCaptureOverlap',
      {
        'sessionDirectory': sessionDirectory,
        'frameId': frameId,
        'frames': frames,
        'horizontalFov': horizontalFov,
        'verticalFov': verticalFov,
      },
    );
    if (response == null) {
      throw StateError('O Android não retornou a validação visual.');
    }
    return SphereVisualValidationReport.fromMap(response);
  }
}
