import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// Run with flutter test --no-uninstall to preserve app data. Back up the session first.
// Explicitly opt in with --dart-define=VIDEO_SESSION_DIRECTORY=/data/user/0/...
// Reprocesses persisted input only; never opens the camera or records video.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const directory = String.fromEnvironment('VIDEO_SESSION_DIRECTORY');
  testWidgets('reprocess saved video with honest composition status', (_) async {
    const channel = MethodChannel('sphere_360');
    var lastStep = -1;
    final progress = const EventChannel('sphere_360/video_events')
        .receiveBroadcastStream().listen((event) {
      if (event is Map && event['type'] == 'analysis') {
        final step = ((event['fraction'] as num) * 10).floor();
        if (step != lastStep) {
          lastStep = step;
          // ignore: avoid_print
          print('Video reprocessing progress: ${step * 10}%');
        }
      }
    });
    addTearDown(progress.cancel);
    final result = await channel.invokeMapMethod<String, dynamic>(
      'generatePanorama', {'sessionDirectory': directory},
    );
    expect(result, isNotNull);
    final report = jsonDecode(await File('$directory/panorama_report.json').readAsString()) as Map;
    final graph = jsonDecode(await File('$directory/pose_graph_report.json').readAsString()) as Map;
    expect(report['framesUsedForComposition'], greaterThan(1));
    expect(await File(result!['path'] as String).exists(), isTrue);
    if (report['resultType'] == 'sensor_diagnostic') {
      expect(report['geometricallyValidated'], isFalse);
      expect(report['orientationSource'], 'original_sensors');
      expect(report['warnings'], isNotEmpty);
      expect(graph['status'], isNot('refined'));
    } else {
      expect(graph['globallyValidated'], isTrue);
      expect(graph['components'], hasLength(1));
      expect(graph['loopEdges'], greaterThan(0));
      expect(graph['correctionMaxDegrees'], lessThan(8));
    }
  }, skip: directory.isEmpty, timeout: const Timeout(Duration(minutes: 40)));
}
