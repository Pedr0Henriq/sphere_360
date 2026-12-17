import 'package:talker_flutter/talker_flutter.dart';

export 'package:talker_flutter/talker_flutter.dart';

/// Centraliza os logs do plugin `sphere_360` usando [Talker].
///
/// Aplicativos hospedeiros podem reutilizar a instância padrão via
/// [SphereLogger.talker] ou injetar sua própria instância com
/// [SphereLogger.configure].
class SphereLogger {
  SphereLogger._();

  static Talker? _talker;

  /// Instância ativa do [Talker] utilizada pelo plugin.
  static Talker get talker => _talker ??= TalkerFlutter.init(
    settings: TalkerSettings(
      maxHistoryItems: 1000,
      useConsoleLogs: true,
    ),
  );

  /// Permite substituir a instância padrão do [Talker] pela do app hospedeiro.
  static void configure(Talker talker) {
    _talker = talker;
  }

  static String _format(String message, {String? tag}) {
    if (tag == null || tag.isEmpty) return '[Sphere360] $message';
    return '[Sphere360][$tag] $message';
  }

  static void debug(String message, {String? tag}) {
    talker.debug(_format(message, tag: tag));
  }

  static void info(String message, {String? tag}) {
    talker.info(_format(message, tag: tag));
  }

  static void warning(String message, {String? tag}) {
    talker.warning(_format(message, tag: tag));
  }

  static void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    String? tag,
  }) {
    if (error != null) {
      talker.handle(error, stackTrace, _format(message, tag: tag));
    } else {
      talker.error(_format(message, tag: tag), null, stackTrace);
    }
  }

  static void handle(
    Object exception, [
    StackTrace? stackTrace,
    String? message,
    String? tag,
  ]) {
    talker.handle(
      exception,
      stackTrace,
      message == null ? null : _format(message, tag: tag),
    );
  }
}
