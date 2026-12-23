import CoreMotion
import Flutter
import Foundation

final class RotationStreamHandler: NSObject, FlutterStreamHandler {
  private let motionManager = CMMotionManager()
  private let motionQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "sphere_360.orientation"
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInteractive
    return queue
  }()
  private var eventSink: FlutterEventSink?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stopUpdates()

    guard motionManager.isDeviceMotionAvailable else {
      return FlutterError(
        code: "SENSOR_UNAVAILABLE",
        message: "Sensor de orientação indisponível.",
        details: nil
      )
    }

    let availableFrames = CMMotionManager.availableAttitudeReferenceFrames()
    let referenceFrame: CMAttitudeReferenceFrame
    // Prioriza xArbitraryZVertical (giroscópio + gravidade, sem magnetômetro)
    // para evitar interferência magnética em ambientes internos.
    if availableFrames.contains(.xArbitraryZVertical) {
      referenceFrame = .xArbitraryZVertical
    } else if availableFrames.contains(.xArbitraryCorrectedZVertical) {
      referenceFrame = .xArbitraryCorrectedZVertical
    } else {
      referenceFrame = .xMagneticNorthZVertical
    }

    eventSink = events
    motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
    motionManager.startDeviceMotionUpdates(using: referenceFrame, to: motionQueue) { [weak self] motion, error in
      guard let self = self else { return }
      if let error = error {
        DispatchQueue.main.async {
          self.eventSink?(
            FlutterError(
              code: "SENSOR_ERROR",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
        return
      }
      guard let motion = motion else { return }

      let q = motion.attitude.quaternion
      let r = motion.rotationRate
      let radiansPerSecond = sqrt(r.x * r.x + r.y * r.y + r.z * r.z)
      let degreesPerSecond = radiansPerSecond * 180.0 / Double.pi
      let timestampNanos = Int64((motion.timestamp * 1_000_000_000.0).rounded())

      let payload: [String: Any] = [
        "w": q.w,
        "x": q.x,
        "y": q.y,
        "z": q.z,
        "timestampNanos": timestampNanos,
        "angularVelocityDegreesPerSecond": degreesPerSecond,
      ]
      DispatchQueue.main.async {
        self.eventSink?(payload)
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopUpdates()
    return nil
  }

  func dispose() {
    stopUpdates()
  }

  private func stopUpdates() {
    if motionManager.isDeviceMotionActive {
      motionManager.stopDeviceMotionUpdates()
    }
    eventSink = nil
  }
}
