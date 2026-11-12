import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/sphere_stored_session.dart';

/// Persiste e consulta as fotografias capturadas pelo plugin.
class SphereSessionStore {
  const SphereSessionStore();

  Future<Directory> sessionsDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory('${documents.path}/sphere_360/sessions');
    await directory.create(recursive: true);
    return directory;
  }

  Future<Directory> sessionDirectory(String sessionId) async {
    final sessions = await sessionsDirectory();
    final directory = Directory('${sessions.path}/$sessionId');
    await directory.create(recursive: true);
    return directory;
  }

  Future<List<SphereStoredSession>> listSessions() async {
    final result = <SphereStoredSession>[];
    final seenIds = <String>{};

    for (final sessions in await _knownSessionDirectories()) {
      final entries = await sessions.list().toList();
      for (final entry in entries.whereType<Directory>()) {
        final id = entry.uri.pathSegments.isEmpty
            ? entry.path
            : entry.uri.pathSegments.last;
        if (seenIds.contains(id)) continue;

        final files = await entry.list().toList();
        final frames =
            files
                .whereType<File>()
                .where((file) => file.path.toLowerCase().endsWith('.jpg'))
                .map((file) => file.path)
                .toList()
              ..sort();

        if (frames.isEmpty) continue;
        seenIds.add(id);

        final modifiedAt = await _latestModification(files, entry);
        result.add(
          SphereStoredSession(
            id: id,
            framePaths: List.unmodifiable(frames),
            modifiedAt: modifiedAt,
          ),
        );
      }
    }

    result.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return List.unmodifiable(result);
  }

  Future<List<Directory>> _knownSessionDirectories() async {
    final documents = await sessionsDirectory();
    final temporary = await getTemporaryDirectory();
    final legacy = Directory('${temporary.path}/sphere_360/sessions');
    final directories = <Directory>[documents];
    if (await legacy.exists() && legacy.path != documents.path) {
      directories.add(legacy);
    }
    return directories;
  }

  Future<DateTime> _latestModification(
    List<FileSystemEntity> files,
    Directory fallback,
  ) async {
    var latest = await fallback.stat();
    for (final file in files) {
      final stat = await file.stat();
      if (stat.modified.isAfter(latest.modified)) latest = stat;
    }
    return latest.modified;
  }
}
