import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import 'session_gallery_state.dart';

class SessionGalleryCubit extends Cubit<SessionGalleryState> {
  SessionGalleryCubit({
    required SphereGalleryRepository repository,
    SphereStoredSession? initialSession,
  }) : _loadSessions = LoadSphereSessions(repository),
       _generatePanorama = GenerateSpherePanorama(repository),
       _enhancePanorama = EnhanceSpherePanorama(repository),
       _discardEnhancement = DiscardSphereEnhancement(repository),
       _deleteSession = DeleteSphereSession(repository),
       super(SessionGalleryState(selectedSession: initialSession));

  final LoadSphereSessions _loadSessions;
  final GenerateSpherePanorama _generatePanorama;
  final EnhanceSpherePanorama _enhancePanorama;
  final DiscardSphereEnhancement _discardEnhancement;
  final DeleteSphereSession _deleteSession;

  void setShowEnhanced(bool value) => emit(state.copyWith(showEnhanced: value));

  Future<void> load({bool refreshing = false}) async {
    emit(
      state.copyWith(
        status: refreshing
            ? SessionGalleryStatus.refreshing
            : SessionGalleryStatus.loading,
        clearMessage: true,
      ),
    );
    try {
      emit(
        state.copyWith(
          status: SessionGalleryStatus.ready,
          sessions: await _loadSessions(),
          operation: GalleryOperation.none,
        ),
      );
      final selectedId = state.selectedSession?.id;
      if (selectedId != null) {
        final match = state.sessions.where((item) => item.id == selectedId);
        if (match.isNotEmpty) {
          emit(state.copyWith(selectedSession: match.first));
        }
      }
    } catch (error) {
      emit(
        state.copyWith(
          status: SessionGalleryStatus.error,
          message: error.toString(),
        ),
      );
    }
  }

  Future<void> generate(String sessionId) async {
    emit(
      state.copyWith(
        operation: GalleryOperation.generating,
        clearMessage: true,
      ),
    );
    try {
      await _generatePanorama(sessionId);
      await load(refreshing: true);
    } catch (error) {
      emit(
        state.copyWith(
          status: SessionGalleryStatus.ready,
          operation: GalleryOperation.none,
          message: error.toString(),
        ),
      );
    }
  }

  Future<void> enhance(
    String sessionId,
    Uri backendUri, {
    required bool replaceExisting,
  }) async {
    emit(
      state.copyWith(operation: GalleryOperation.enhancing, clearMessage: true),
    );
    try {
      await _enhancePanorama(
        sessionId: sessionId,
        backendUri: backendUri,
        replaceExisting: replaceExisting,
      );
      emit(state.copyWith(showEnhanced: true));
      await load(refreshing: true);
    } catch (error) {
      emit(
        state.copyWith(
          status: SessionGalleryStatus.ready,
          operation: GalleryOperation.none,
          message: error.toString(),
        ),
      );
    }
  }

  Future<void> discard(String sessionId) async {
    try {
      await _discardEnhancement(sessionId);
      emit(state.copyWith(showEnhanced: false));
      await load(refreshing: true);
    } catch (error) {
      emit(state.copyWith(message: error.toString()));
    }
  }

  Future<void> delete(String sessionId) async {
    emit(
      state.copyWith(operation: GalleryOperation.deleting, clearMessage: true),
    );
    try {
      await _deleteSession(sessionId);
      await load(refreshing: true);
    } catch (error) {
      emit(
        state.copyWith(
          status: SessionGalleryStatus.ready,
          operation: GalleryOperation.none,
          message: error.toString(),
        ),
      );
    }
  }
}
