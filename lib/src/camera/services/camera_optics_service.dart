import 'package:flutter/services.dart';

import '../models/camera_optics.dart';

class CameraOpticsService {
  static const MethodChannel _channel = MethodChannel('sphere_360');

  Future<CameraOptics> getCameraOptics({required String cameraId}) async {
    final response = await _channel.invokeMapMethod<String, dynamic>(
      'getCameraOptics',
      {'cameraId': cameraId},
    );

    if (response == null) {
      throw StateError('O Android não retornou informações da câmera.');
    }

    return CameraOptics.fromMap(response);
  }
}
