import AVFoundation
import Flutter
import UIKit

public class Sphere360Plugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private let panoramaQueue = DispatchQueue(label: "sphere_360.panorama", qos: .userInitiated)
  private let rotationHandler = RotationStreamHandler()
  private let opticsReader = CameraOpticsReader()
  private var progressSink: FlutterEventSink?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "sphere_360", binaryMessenger: registrar.messenger())
    let instance = Sphere360Plugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    FlutterEventChannel(name: "sphere_360/progress", binaryMessenger: registrar.messenger())
      .setStreamHandler(instance)
    FlutterEventChannel(name: "sphere_360/orientation", binaryMessenger: registrar.messenger())
      .setStreamHandler(instance.rotationHandler)
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    progressSink = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    progressSink = nil
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)

    case "requestCameraPermission":
      requestCameraPermission(result: result)

    case "getCameraOptics":
      let args = call.arguments as? [String: Any]
      let cameraId = (args?["cameraId"] as? String) ?? ""
      do {
        let optics = try opticsReader.read(cameraId: cameraId)
        result(optics)
      } catch {
        result(FlutterError(code: "CAMERA_OPTICS_ERROR", message: error.localizedDescription, details: nil))
      }

    case "listAdditionalCameras":
      // iOS uses the Flutter camera plugin backend directly; no Android Camera2 lenses.
      result([[String: Any]]())

    case "generatePanorama":
      guard let args = call.arguments as? [String: Any],
            let directory = args["sessionDirectory"] as? String,
            !directory.isEmpty else {
        result(FlutterError(code: "INVALID_SESSION_DIRECTORY", message: "Diretório da sessão não informado.", details: nil))
        return
      }
      let strategy = args["strategy"] as? String ?? "KOTLIN_REFERENCE_PDI"
      let refinement = args["poseRefinement"] as? String ?? "VISUAL_REFINEMENT"
      panoramaQueue.async {
        do {
          let response = try SpherePanoramaGenerator().generate(
            sessionDirectory: URL(fileURLWithPath: directory, isDirectory: true),
            requestedStrategy: strategy,
            requestedRefinement: refinement,
            progress: { [weak self] stage, fraction in
              DispatchQueue.main.async { self?.progressSink?(["stage": stage, "progress": fraction]) }
            }
          )
          DispatchQueue.main.async { result(response) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "PANORAMA_GENERATION_ERROR", message: error.localizedDescription, details: nil))
          }
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func requestCameraPermission(result: @escaping FlutterResult) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      result(true)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async { result(granted) }
      }
    case .denied, .restricted:
      result(false)
    @unknown default:
      result(false)
    }
  }
}
