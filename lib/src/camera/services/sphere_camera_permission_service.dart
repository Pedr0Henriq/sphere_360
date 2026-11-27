import 'package:flutter/services.dart';

/// Requests camera permission before camera discovery or backend selection.
class SphereCameraPermissionService {
  const SphereCameraPermissionService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sphere_360');

  final MethodChannel _channel;

  Future<bool> request() async {
    try {
      return await _channel.invokeMethod<bool>('requestCameraPermission') ??
          false;
    } on MissingPluginException {
      // On platforms where this Android-specific method does not exist,
      // the platform camera plugin requests permission when it initializes.
      return true;
    }
  }
}
