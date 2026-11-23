import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/src/capture/validation/sphere_capture_visual_validation.dart';

void main() {
  test('interpreta estados compatível, inconclusivo e desalinhamento', () {
    final report = SphereVisualValidationReport.fromMap({
      'frameId': 'frame_5',
      'status': 'potential_misalignment',
      'reason': 'teste',
      'elapsedMilliseconds': 12,
      'pairs': [
        {
          'frameId': 'frame_4',
          'status': 'compatible',
          'predictedOverlap': 0.2,
          'matches': 48,
          'consistentSamples': 30,
          'correlation': 0.8,
          'medianLumaError': 0.1,
          'reason': 'consistent_luminance',
        },
      ],
    });

    expect(report.status, SphereVisualValidationStatus.potentialMisalignment);
    expect(report.pairs.single.status, SphereVisualValidationStatus.compatible);
    expect(report.pairs.single.matches, 48);
  });

  test('ausência de pares é inconclusiva, não incompatível', () {
    final report = SphereVisualValidationReport.fromMap({
      'frameId': 'frame_1',
      'status': 'inconclusive',
      'pairs': const [],
    });
    expect(report.status, SphereVisualValidationStatus.inconclusive);
    expect(report.pairs, isEmpty);
  });
}
