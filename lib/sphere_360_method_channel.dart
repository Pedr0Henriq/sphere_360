import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'sphere_360_platform_interface.dart';

/// An implementation of [Sphere360Platform] that uses method channels.
class MethodChannelSphere360 extends Sphere360Platform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('sphere_360');

  @override
  Future<String?> getPlatformVersion() async {
    final version = await methodChannel.invokeMethod<String>(
      'getPlatformVersion',
    );
    return version;
  }
}
