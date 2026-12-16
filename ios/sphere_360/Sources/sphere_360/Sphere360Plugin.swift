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

    case "resizeJpeg":
      handleResizeJpeg(call: call, result: result)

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

  private func handleResizeJpeg(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let sourcePath = args["sourcePath"] as? String, !sourcePath.isEmpty,
          let targetWidth = args["width"] as? Int, targetWidth > 0,
          let targetHeight = args["height"] as? Int, targetHeight > 0 else {
      result(FlutterError(code: "INVALID_RESIZE_ARGS", message: "Parâmetros inválidos para redimensionamento JPEG.", details: nil))
      return
    }
    let qualityInt = min(100, max(50, (args["quality"] as? Int) ?? 94))
    let quality = CGFloat(qualityInt) / 100.0

    panoramaQueue.async {
      guard let sourceImage = UIImage(contentsOfFile: sourcePath) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "RESIZE_JPEG_ERROR", message: "Não foi possível decodificar \(sourcePath).", details: nil))
        }
        return
      }
      let targetSize = CGSize(width: targetWidth, height: targetHeight)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      format.opaque = true
      let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
      let scaled = renderer.image { _ in
        sourceImage.draw(in: CGRect(origin: .zero, size: targetSize))
      }
      guard let jpegData = scaled.jpegData(compressionQuality: quality) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "RESIZE_JPEG_ERROR", message: "Falha ao codificar JPEG redimensionado.", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: jpegData))
      }
    }
  }
}
