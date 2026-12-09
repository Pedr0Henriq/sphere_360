import XCTest
import UIKit
@testable import sphere_360

final class SpherePanoramaGeneratorTests: XCTestCase {
  func testOfflineGenerationWritesEquirectangularArtifactsAndGPano() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 64))
    let image = renderer.image { context in
      UIColor(red: 0.25, green: 0.45, blue: 0.7, alpha: 1).setFill()
      context.cgContext.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
    }
    let frameURL = root.appendingPathComponent("frame_000.jpg")
    try XCTUnwrap(image.jpegData(compressionQuality: 0.95)).write(to: frameURL)
    let manifest: [String: Any] = [
      "id": "test-session", "horizontalFov": 70.0, "verticalFov": 50.0,
      "frames": [["path": frameURL.path, "orientation": ["w": 1.0, "x": 0.0, "y": 0.0, "z": 0.0]]]
    ]
    let manifestData = try JSONSerialization.data(withJSONObject: manifest)
    try manifestData.write(to: root.appendingPathComponent("session.json"))

    let response = try SpherePanoramaGenerator().generate(
      sessionDirectory: root,
      requestedStrategy: "KOTLIN_REFERENCE_PDI",
      requestedRefinement: "DISABLED"
    )
    let panorama = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(response["path"] as? String)))
    XCTAssertEqual(response["width"] as? Int, 2048)
    XCTAssertEqual(response["height"] as? Int, 1024)
    XCTAssertEqual(panorama.prefix(2), Data([0xff, 0xd8]))
    XCTAssertNotNil(panorama.range(of: Data("GPano:ProjectionType=\"equirectangular\"".utf8)))
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("coverage_mask.png").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("overlap_map.png").path))
    let reportData = try Data(contentsOf: root.appendingPathComponent("panorama_report.json"))
    let report = try XCTUnwrap(JSONSerialization.jsonObject(with: reportData) as? [String: Any])
    XCTAssertEqual(report["offline"] as? Bool, true)
    XCTAssertEqual(report["gpano"] as? Bool, true)
    XCTAssertEqual((report["pose_refinement"] as? [String: Any])?["status"] as? String, "DISABLED")
  }
}
