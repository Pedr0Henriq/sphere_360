import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import 'capture_launch_state.dart';

class CaptureLaunchCubit extends Cubit<CaptureLaunchState> {
  CaptureLaunchCubit({required this.cameraPermission})
    : super(const CaptureLaunchState());

  final SphereCameraPermissionService cameraPermission;
  Future<bool>? _permissionRequest;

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
      if (!isClosed) emit(const CaptureLaunchState());
    }
  }

  void finishLaunch() {
    if (_permissionRequest == null && !isClosed) {
      emit(const CaptureLaunchState());
    }
  }
}
