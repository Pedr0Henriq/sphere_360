import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import 'capture_launch_state.dart';

class CaptureLaunchCubit extends Cubit<CaptureLaunchState> {
  CaptureLaunchCubit({
    required this.cameraDiscovery,
    required this.cameraPermission,
  }) : super(const CaptureLaunchState());

  final SphereCameraDiscoveryService cameraDiscovery;
  final SphereCameraPermissionService cameraPermission;
  Future<bool>? _permissionRequest;
  Future<List<SphereCameraOption>>? _discoveryRequest;

  Future<bool> requestCameraPermission() async {
    final pending = _permissionRequest;
    if (pending != null) return pending;

    emit(const CaptureLaunchState(isBusy: true));
    final request = cameraPermission.request();
    _permissionRequest = request;
    try {
      return await request;
    } finally {
      if (identical(_permissionRequest, request)) _permissionRequest = null;
      if (_discoveryRequest == null) emit(const CaptureLaunchState());
    }
  }

  Future<List<SphereCameraOption>> discoverCameras() async {
    final pending = _discoveryRequest;
    if (pending != null) return pending;

    emit(const CaptureLaunchState(isBusy: true));
    final request = cameraDiscovery.discover();
    _discoveryRequest = request;
    try {
      return await request;
    } finally {
      if (identical(_discoveryRequest, request)) _discoveryRequest = null;
      if (_permissionRequest == null) emit(const CaptureLaunchState());
    }
  }

  void finishLaunch() {
    if (_permissionRequest == null && _discoveryRequest == null) {
      emit(const CaptureLaunchState());
    }
  }
}
