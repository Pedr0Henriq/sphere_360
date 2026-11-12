import 'package:flutter/services.dart';

import 'sphere_orientation.dart';

class SphereOrientationService {
  static const EventChannel _channel = EventChannel('sphere_360/orientation');

  Stream<SphereOrientation> watch() {
    return _channel.receiveBroadcastStream().map(SphereOrientation.fromEvent);
  }
}
