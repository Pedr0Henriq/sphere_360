import AVFoundation
import CoreMedia
import Foundation

final class CameraOpticsReader {
  func read(cameraId: String) throws -> [String: Any] {
    guard let device = resolveDevice(cameraId: cameraId) else {
      throw NSError(
        domain: "Sphere360CameraOptics",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Câmera \(cameraId) não encontrada no iOS."]
      )
    }

    let format = device.activeFormat
    let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    let width = max(1, Int(dimensions.width))
    let height = max(1, Int(dimensions.height))
    let longEdge = Double(max(width, height))
    let shortEdge = Double(min(width, height))

    let horizontalFov = Double(format.videoFieldOfView)
    let verticalFov: Double
    if horizontalFov > 0 && horizontalFov < 179 {
      let halfRad = (horizontalFov * Double.pi / 180.0) / 2.0
      verticalFov = 2.0 * atan(tan(halfRad) * (shortEdge / longEdge)) * 180.0 / Double.pi
    } else {
      verticalFov = 50.0
    }

    return [
      "cameraId": device.uniqueID,
      "sensorWidthMm": NSNull(),
      "sensorHeightMm": NSNull(),
      "focalLengthsMm": [Double](),
      "estimatedHorizontalFovDeg": horizontalFov > 0 ? horizontalFov : 70.0,
      "estimatedVerticalFovDeg": verticalFov,
      "sensorOrientationDeg": 90,
      "intrinsicCalibration": [Double](),
      "isLogicalMultiCamera": device.isVirtualDevice,
      "physicalCameraIds": device.constituentDevices.map { $0.uniqueID },
      "distortionCorrectionAvailableModes": [Int](),
      "distortionCorrectionMode": "ios_avfoundation_default",
      "maxDigitalZoom": Double(format.videoMaxZoomFactor),
    ]
  }

  private func resolveDevice(cameraId: String) -> AVCaptureDevice? {
    if !cameraId.isEmpty, let direct = AVCaptureDevice(uniqueID: cameraId) {
      return direct
    }
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [
        .builtInWideAngleCamera,
        .builtInUltraWideCamera,
        .builtInDualCamera,
        .builtInDualWideCamera,
        .builtInTripleCamera,
      ],
      mediaType: .video,
      position: .back
    )
    if let match = discovery.devices.first(where: { $0.uniqueID == cameraId }) {
      return match
    }
    return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
      ?? discovery.devices.first
  }
}
