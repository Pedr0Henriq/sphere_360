import 'dart:io';

import 'package:flutter/painting.dart';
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
      final loaded = await _loadSessions();
      emit(
        state.copyWith(
          status: SessionGalleryStatus.ready,
          sessions: loaded,
          operation: GalleryOperation.none,
          imageRevision: refreshing ? state.imageRevision + 1 : state.imageRevision,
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

  Future<void> _evictPanoramaCache(String sessionId) async {
    final match = state.sessions.where((item) => item.id == sessionId).firstOrNull ??
        (state.selectedSession?.id == sessionId ? state.selectedSession : null);
    for (final path in [match?.panoramaPath, match?.enhancedPanoramaPath]) {
      if (path != null && path.isNotEmpty) {
        await FileImage(File(path)).evict();
      }
    }
  }

  Future<void> generate(String sessionId) async {
    await _evictPanoramaCache(sessionId);
    emit(
      state.copyWith(
        operation: GalleryOperation.generating,
        showEnhanced: false,
        clearMessage: true,
      ),
    );
    try {
      await _generatePanorama(sessionId);
      await _evictPanoramaCache(sessionId);
      emit(state.copyWith(imageRevision: state.imageRevision + 1));
      await load(refreshing: true);
      await _evictPanoramaCache(sessionId);
      emit(state.copyWith(imageRevision: state.imageRevision + 1));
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
    await _evictPanoramaCache(sessionId);
    emit(
      state.copyWith(operation: GalleryOperation.enhancing, clearMessage: true),
    );
    try {
      await _enhancePanorama(
        sessionId: sessionId,
        backendUri: backendUri,
        replaceExisting: replaceExisting,
      );
      await _evictPanoramaCache(sessionId);
      emit(
        state.copyWith(
          showEnhanced: true,
          imageRevision: state.imageRevision + 1,
        ),
      );
      await load(refreshing: true);
      await _evictPanoramaCache(sessionId);
      emit(state.copyWith(imageRevision: state.imageRevision + 1));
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
      await _evictPanoramaCache(sessionId);
      await _discardEnhancement(sessionId);
      emit(
        state.copyWith(
          showEnhanced: false,
          imageRevision: state.imageRevision + 1,
        ),
      );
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
