import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import 'capture_launch_state.dart';

class CaptureLaunchCubit extends Cubit<CaptureLaunchState> {
  CaptureLaunchCubit({required this.cameraDiscovery})
    : super(const CaptureLaunchState());

  final SphereCameraDiscoveryService cameraDiscovery;

  Future<List<SphereCameraOption>> discoverCameras() async {
    if (state.isDiscovering) return const [];

    emit(const CaptureLaunchState(isDiscovering: true));
    try {
      return await cameraDiscovery.discover();
    } catch (_) {
      emit(const CaptureLaunchState());
      rethrow;
    }
  }

  void finishLaunch() => emit(const CaptureLaunchState());
}
