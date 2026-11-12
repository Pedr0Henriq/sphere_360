import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'sphere_360_method_channel.dart';

abstract class Sphere360Platform extends PlatformInterface {
  /// Constructs a Sphere360Platform.
  Sphere360Platform() : super(token: _token);

  static final Object _token = Object();

  static Sphere360Platform _instance = MethodChannelSphere360();

  /// The default instance of [Sphere360Platform] to use.
  ///
  /// Defaults to [MethodChannelSphere360].
  static Sphere360Platform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [Sphere360Platform] when
  /// they register themselves.
  static set instance(Sphere360Platform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('platformVersion() has not been implemented.');
  }
}
