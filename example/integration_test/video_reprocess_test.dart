import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// Run with flutter test --no-uninstall to preserve app data. Back up the session first.
// Explicitly opt in with --dart-define=VIDEO_SESSION_DIRECTORY=/data/user/0/...
// Reprocesses persisted input only; never opens the camera or records video.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const directory = String.fromEnvironment('VIDEO_SESSION_DIRECTORY');
  testWidgets('reprocess saved video with honest composition status', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: Center(child: Padding(padding: EdgeInsets.all(24), child: Text(
        'Reprocessamento offline em andamento.\nMantenha o aplicativo aberto até o teste terminar.\nNenhuma nova captura será realizada.',
        textAlign: TextAlign.center,
      ))),
    )));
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
    final rawNames = ['session.json', 'sensors.ndjson', 'video_pts.ndjson', 'camera_frames.ndjson'];
    final rawBefore = {for (final name in rawNames) name: await File('$directory/$name').readAsBytes()};
    final videoBefore = await File('$directory/capture.mp4').stat();
    final result = await channel.invokeMapMethod<String, dynamic>(
      'generatePanorama', {'sessionDirectory': directory},
    );
    expect(result, isNotNull);
    final report = jsonDecode(await File('$directory/panorama_report.json').readAsString()) as Map;
    final graph = jsonDecode(await File('$directory/pose_graph_report.json').readAsString()) as Map;
    for (final name in rawNames) {
      expect(await File('$directory/$name').readAsBytes(), orderedEquals(rawBefore[name]!), reason: '$name must remain unchanged');
    }
    final videoAfter = await File('$directory/capture.mp4').stat();
    expect(videoAfter.size, videoBefore.size);
    expect(videoAfter.modified, videoBefore.modified);
    final attempts = graph['pairAttemptDiagnostics'] as List? ?? [];
    for (final attempt in attempts.where((entry) => entry['result'] == 'accepted' && (entry['kind'] as String).endsWith('_recovery'))) {
      expect(attempt['matches'], greaterThanOrEqualTo(16));
      expect(attempt['inliers'], greaterThanOrEqualTo(12));
      expect(attempt['inertialDivergenceDegrees'], lessThanOrEqualTo(8));
      expect(attempt['occupiedCells'], greaterThanOrEqualTo(4));
      expect(attempt['targetOccupiedCells'], greaterThanOrEqualTo(4));
      expect(attempt['refitInlierResidualMaxDegrees'], lessThanOrEqualTo(2.000001));
    }
    for (final discontinuity in graph['sensorDiscontinuities'] as List? ?? []) {
      expect(discontinuity['rawDataModified'], isFalse);
    }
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
