import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  late Directory root;
  late Directory documents;
  late Directory temporary;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sphere_360_store_test_');
    documents = Directory('${root.path}/documents');
    temporary = Directory('${root.path}/temporary');
    await documents.create(recursive: true);
    await temporary.create(recursive: true);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  SphereSessionStore store() {
    return SphereSessionStore(
      documentsDirectoryProvider: () async => documents,
      temporaryDirectoryProvider: () async => temporary,
    );
  }

  Future<SphereCaptureSession> createSession(
    SphereSessionStore sessionStore,
    String id,
  ) async {
    final directory = await sessionStore.sessionDirectory(id);
    final path = '${directory.path}/frame_1.jpg';
    await File(path).writeAsBytes(const [0xff, 0xd8, 0xff]);
    final session = SphereCaptureSession(
      id: id,
      frames: [
        SphereCapturedFrame(path: path, capturedAt: DateTime(2026, 1, 1)),
      ],
    );
    await sessionStore.saveSession(session);
    return session;
  }

  test('duas sessões independentes permanecem na listagem', () async {
    final first = store();
    final firstSession = await createSession(first, 'first');
    final secondSession = await createSession(first, 'second');

    final sessions = await store().listSessions();

    expect(
      sessions.map((session) => session.id),
      containsAll(['first', 'second']),
    );
    expect(firstSession.id, isNot(secondSession.id));
    expect(sessions, hasLength(2));
  });

  test('IDs gerados são diferentes mesmo em chamadas consecutivas', () {
    final ids = {
      SphereSessionStore.generateSessionId(),
      SphereSessionStore.generateSessionId(),
      SphereSessionStore.generateSessionId(),
    };

    expect(ids, hasLength(3));
  });

  test('saídas BLEND e MAX não são contadas como frames da galeria', () async {
    final sessionStore = store();
    final directory = await sessionStore.sessionDirectory('derived_outputs');
    await File('${directory.path}/frame_1.jpg').writeAsBytes(const [1]);
    await File('${directory.path}/panorama.jpg').writeAsBytes(const [1]);
    await File('${directory.path}/panorama_blend.jpg').writeAsBytes(const [1]);
    await File('${directory.path}/panorama_max.jpg').writeAsBytes(const [1]);

    final sessions = await sessionStore.listSessions();

    expect(sessions.single.frameCount, 1);
    expect(sessions.single.panoramaPath, endsWith('/panorama.jpg'));
  });

  test('uma sessão não sobrescreve a outra após recriar o serviço', () async {
    final firstStore = store();
    await createSession(firstStore, 'session_a');
    await createSession(firstStore, 'session_b');

    final recreatedStore = store();
    final sessions = await recreatedStore.listSessions();

    expect(
      sessions.map((session) => session.id),
      containsAll(['session_a', 'session_b']),
    );
    expect(sessions.every((session) => session.frameCount == 1), isTrue);
  });

  test('remove somente a sessão solicitada', () async {
    final sessionStore = store();
    await createSession(sessionStore, 'keep');
    await createSession(sessionStore, 'remove');

    await sessionStore.deleteSession('remove');

    final sessions = await store().listSessions();
    expect(sessions.map((session) => session.id), ['keep']);
    expect(
      await Directory('${documents.path}/sphere_360/sessions/remove').exists(),
      isFalse,
    );
  });

  test(
    'recupera sessão incompleta e sessão antiga no diretório temporário',
    () async {
      final sessionStore = store();
      final incomplete = await createSession(sessionStore, 'incomplete');

      final legacyDirectory = Directory(
        '${temporary.path}/sphere_360/sessions/legacy',
      );
      await legacyDirectory.create(recursive: true);
      await File('${legacyDirectory.path}/frame_1.jpg')
          .writeAsBytes(const [0xff, 0xd8, 0xff]);

      final sessions = await store().listSessions();

      expect(sessions.map((session) => session.id), contains(incomplete.id));
      expect(sessions.map((session) => session.id), contains('legacy'));
    },
  );

  test('persiste e recupera quaternion e FOV da sessão', () async {
    final sessionStore = store();
    final directory = await sessionStore.sessionDirectory('with_metadata');
    final path = '${directory.path}/frame_1.jpg';
    await File(path).writeAsBytes(const [0xff, 0xd8, 0xff]);
    await sessionStore.saveSession(
      SphereCaptureSession(
        id: 'with_metadata',
        horizontalFov: 79.10,
        verticalFov: 95.51,
        sensorOrientation: 90,
        cameraId: '3',
        capturePlanId: 'compact13',
        frames: [
          SphereCapturedFrame(
            path: path,
            capturedAt: DateTime(2026, 1, 1),
            orientation: const SphereOrientation(
              w: 1,
              x: 0,
              y: 0,
              z: 0,
              timestampNanos: 123,
            ),
          ),
        ],
      ),
    );

    final loaded = await store().loadSession('with_metadata');

    expect(loaded, isNotNull);
    expect(loaded!.horizontalFov, 79.10);
    expect(loaded.verticalFov, 95.51);
    expect(loaded.frames.single.orientation!.w, 1);
    expect(loaded.frames.single.orientation!.timestampNanos, 123);
    expect(loaded.capturePlanId, 'compact13');
  });

  test(
    'deleteGeneratedPanoramas remove panoramas antigos e preserva frames',
    () async {
      final sessionStore = store();
      await createSession(sessionStore, 'regen');
      final directory = await sessionStore.sessionDirectory('regen');

      final frame = File('${directory.path}/frame_1.jpg');
      final panorama = File('${directory.path}/panorama.jpg');
      final enhanced = File('${directory.path}/panorama_ai.jpg');
      final report = File('${directory.path}/panorama_ai_report.json');
      final postDir = Directory('${directory.path}/post_processing');

      await panorama.writeAsBytes(const [1, 2, 3]);
      await enhanced.writeAsBytes(const [4, 5, 6]);
      await report.writeAsString('{"ok": true}');
      await postDir.create(recursive: true);
      await File('${postDir.path}/stage.jpg').writeAsBytes(const [7, 8]);

      await sessionStore.deleteGeneratedPanoramas('regen');

      expect(await frame.exists(), isTrue);
      expect(await panorama.exists(), isFalse);
      expect(await enhanced.exists(), isFalse);
      expect(await report.exists(), isFalse);
      expect(await postDir.exists(), isFalse);
    },
  );
}
