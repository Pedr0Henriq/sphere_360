import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360_platform_interface.dart';
import 'package:sphere_360/sphere_360_method_channel.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockSphere360Platform
    with MockPlatformInterfaceMixin
    implements Sphere360Platform {
  @override
  Future<String?> getPlatformVersion() => Future.value('42');
}

void main() {
  final Sphere360Platform initialPlatform = Sphere360Platform.instance;

  test('$MethodChannelSphere360 is the default instance', () {
    expect(initialPlatform, isInstanceOf<MethodChannelSphere360>());
  });

  test('getPlatformVersion uses the platform interface', () async {
    final fakePlatform = MockSphere360Platform();
    Sphere360Platform.instance = fakePlatform;

    expect(await Sphere360Platform.instance.getPlatformVersion(), '42');
  });
}
