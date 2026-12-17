import 'package:sphere_360/sphere_360.dart';

enum SessionGalleryStatus { loading, ready, refreshing, error }

enum GalleryOperation { none, generating, enhancing, deleting }

class SessionGalleryState {
  const SessionGalleryState({
    this.status = SessionGalleryStatus.loading,
    this.sessions = const [],
    this.message,
    this.selectedSession,
    this.operation = GalleryOperation.none,
    this.showEnhanced = false,
    this.imageRevision = 0,
  });

  final SessionGalleryStatus status;
  final List<SphereStoredSession> sessions;
  final String? message;
  final SphereStoredSession? selectedSession;
  final GalleryOperation operation;
  final bool showEnhanced;
  final int imageRevision;

  SessionGalleryState copyWith({
    SessionGalleryStatus? status,
    List<SphereStoredSession>? sessions,
    String? message,
    bool clearMessage = false,
    SphereStoredSession? selectedSession,
    GalleryOperation? operation,
    bool? showEnhanced,
    int? imageRevision,
  }) => SessionGalleryState(
    status: status ?? this.status,
    sessions: sessions ?? this.sessions,
    message: clearMessage ? null : message ?? this.message,
    selectedSession: selectedSession ?? this.selectedSession,
    operation: operation ?? this.operation,
    showEnhanced: showEnhanced ?? this.showEnhanced,
    imageRevision: imageRevision ?? this.imageRevision,
  );
}
