import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Offline port of the pipeline that Android actually invokes through
/// SphereReferencePanoramaGenerator. It intentionally reports the stages that
/// are unavailable on iOS instead of claiming parity with OpenCV refinement.
final class SpherePanoramaGenerator {
  private struct Quaternion {
    var w: Double; var x: Double; var y: Double; var z: Double
    func normalized() -> Quaternion {
      let n = max(1e-12, sqrt(w*w + x*x + y*y + z*z))
      return Quaternion(w: w/n, x: x/n, y: y/n, z: z/n)
    }
    var conjugate: Quaternion { Quaternion(w: w, x: -x, y: -y, z: -z) }
    func rotate(_ v: V3) -> V3 {
      let t = V3(x: 2 * (y*v.z-z*v.y), y: 2 * (z*v.x-x*v.z), z: 2 * (x*v.y-y*v.x))
      return V3(x: v.x+w*t.x+y*t.z-z*t.y, y: v.y+w*t.y+z*t.x-x*t.z, z: v.z+w*t.z+x*t.y-y*t.x)
    }
  }
  private struct V3 { var x: Double; var y: Double; var z: Double }
  private struct Intrinsics { var fx: Double; var fy: Double; var cx: Double; var cy: Double }
  private struct Frame { let url: URL; let image: Raster; var q: Quaternion; let k: Intrinsics }
  private struct Raster { let width: Int; let height: Int; var rgba: [UInt8] }
  private struct Projection { var pixels: [UInt32]; var valid: [UInt8]; var score: [Float] }

  func generate(sessionDirectory: URL, requestedStrategy: String, requestedRefinement: String, progress: ((String, Double) -> Void)? = nil) throws -> [String: Any] {
    let start = Date()
    progress?("reading_frames", 0.02)
    let manifestURL = sessionDirectory.appendingPathComponent("session.json")
    let manifestData = try Data(contentsOf: manifestURL)
    guard let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
          let rawFrames = manifest["frames"] as? [[String: Any]] else {
      throw failure("session.json inválido ou sem frames.")
    }
    let calibration = manifest["cameraCalibration"] as? [String: Any]
    let fovH = (manifest["horizontalFov"] as? NSNumber)?.doubleValue ?? 0
    let fovV = (manifest["verticalFov"] as? NSNumber)?.doubleValue ?? 0
    guard fovH > 0, fovV > 0 else { throw failure("FOV horizontal/vertical ausente na sessão.") }

    var frames: [Frame] = []
    for raw in rawFrames {
      guard let pose = raw["orientation"] as? [String: Any],
            let w = (pose["w"] as? NSNumber)?.doubleValue,
            let x = (pose["x"] as? NSNumber)?.doubleValue,
            let y = (pose["y"] as? NSNumber)?.doubleValue,
            let z = (pose["z"] as? NSNumber)?.doubleValue,
            let path = raw["path"] as? String else { continue }
      let provided = URL(fileURLWithPath: path)
      let file = FileManager.default.fileExists(atPath: provided.path)
        ? provided : sessionDirectory.appendingPathComponent(provided.lastPathComponent)
      guard let raster = loadRaster(file) else { continue }
      let k = makeIntrinsics(calibration: calibration, imageURL: file, width: raster.width, height: raster.height, fovH: fovH, fovV: fovV)
      frames.append(Frame(url: file, image: raster, q: Quaternion(w: w, x: x, y: y, z: z).normalized(), k: k))
    }
    guard !frames.isEmpty else { throw failure("Nenhuma fotografia válida com orientação sincronizada.") }

    // Android's refinement is opt-in and defaults to DISABLED. Its enabled
    // implementation depends on OpenCV ORB/RANSAC; do not fake that on iOS.
    let refinementRequested = requestedRefinement.uppercased() != "DISABLED"
    let poseReport: [String: Any] = [
      "requested_mode": requestedRefinement,
      "executed_mode": "DISABLED",
      "status": refinementRequested ? "FALLBACK" : "DISABLED",
      "frames_total": frames.count,
      "pairs_evaluated": 0, "pairs_accepted": 0, "matches_total": 0, "inliers_total": 0,
      "processing_time_ms": 0,
      "fallback_reason": refinementRequested ? "opencv_pose_refiner_not_ported_to_ios" : "mode_disabled",
      "matching_strategy": "not_available_on_ios",
    ]

    let lowW = 1024, lowH = 512
    var projections: [Projection] = []
    projections.reserveCapacity(frames.count)
    for (index, frame) in frames.enumerated() {
      projections.append(project(frame, width: lowW, height: lowH))
      progress?("projecting", 0.05 + 0.35 * Double(index + 1) / Double(frames.count))
    }
    let labels = seamLabels(projections, width: lowW, height: lowH)
    progress?("optimizing_seams", 0.45)
    let gains = exposureGains(projections)
    let width = 2048, height = 1024
    var output = [UInt32](repeating: 0, count: width * height)
    var covered = [UInt8](repeating: 0, count: width * height)
    var overlaps = [UInt8](repeating: 0, count: width * height)

    // First build a low-resolution overlap-count map; this is also exported as
    // overlap_map.png for coverage diagnostics.
    for p in labels.indices {
      var count = 0
      for projection in projections where projection.valid[p] != 0 { count += 1 }
      let yy = p / lowW, xx = p % lowW
      for oy in 0..<2 { for ox in 0..<2 {
        let dst = (yy * 2 + oy) * width + xx * 2 + ox
        overlaps[dst] = UInt8(min(255, count * 64))
      }}
    }

    for y in 0..<height {
      let ly = min(lowH - 1, y * lowH / height)
      for x in 0..<width {
        let p = y * width + x
        let lx = min(lowW - 1, x * lowW / width)
        let label = labels[ly * lowW + lx]
        guard label >= 0, projections[label].valid[ly * lowW + lx] != 0 else { continue }
        output[p] = sample(frames[label], x: x, y: y, width: width, height: height, gain: gains[label])
        covered[p] = 255
      }
      if y % 64 == 0 { progress?("composing", 0.50 + 0.38 * Double(y) / Double(height)) }
    }
    // Fill only pixels missed by the coarse label map, choosing the best valid
    // source at that spherical location (same high-resolution fallback as Android).
    for y in 0..<height { for x in 0..<width {
      let p = y * width + x
      if covered[p] != 0 { continue }
      let ly = min(lowH - 1, y * lowH / height), lx = min(lowW - 1, x * lowW / width)
      var best = -1; var bestScore: Float = -1
      for i in projections.indices where projections[i].valid[ly * lowW + lx] != 0 {
        if projections[i].score[ly * lowW + lx] > bestScore { best = i; bestScore = projections[i].score[ly * lowW + lx] }
      }
      if best >= 0 { output[p] = sample(frames[best], x: x, y: y, width: width, height: height, gain: gains[best]); covered[p] = 255 }
    }}

    let seamStats = smoothSeams(&output, labels: labels, width: width, height: height, lowWidth: lowW, lowHeight: lowH)
    progress?("exporting", 0.91)
    let jpg = try encodeJPEG(output, width: width, height: height, quality: 0.95)
    let finalURL = sessionDirectory.appendingPathComponent("panorama.jpg")
    try injectGPano(into: jpg, output: finalURL, width: width, height: height)
    let maxURL = sessionDirectory.appendingPathComponent("panorama_max.jpg")
    let blendURL = sessionDirectory.appendingPathComponent("panorama_blend.jpg")
    let finalJPEG = try Data(contentsOf: finalURL)
    try finalJPEG.write(to: maxURL, options: .atomic)
    try finalJPEG.write(to: blendURL, options: .atomic)
    try encodeGrayPNG(covered, width: width, height: height).write(to: sessionDirectory.appendingPathComponent("coverage_mask.png"), options: .atomic)
    try encodeGrayPNG(overlaps, width: width, height: height).write(to: sessionDirectory.appendingPathComponent("overlap_map.png"), options: .atomic)

    let coverage = Double(covered.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }) / Double(covered.count) * 100
    let warnings = ["iOS port reproduz a composição de referência Android. ORB/RANSAC pose refinement está indisponível no iOS.", "Correção de distorção radial não é aplicada; a captura persiste apenas o modo de correção efetivo."]
    let elapsed = Int(Date().timeIntervalSince(start) * 1000)
    let report: [String: Any] = [
      "method": "ios_reference_pipeline_port",
      "requestedComposition": requestedStrategy,
      "executedComposition": "ICM_COLOR_GRAD_APPROX_PLUS_ADAPTIVE_PDI",
      "photosProcessed": frames.count, "width": width, "height": height,
      "projectedPixelPercent": coverage, "uncoveredPixelPercent": 100.0 - coverage,
      "lowResolution": "\(lowW)x\(lowH)", "exposureGains": gains,
      "pdiFractionPatched": seamStats.fraction, "pdiMeanAlpha": seamStats.meanAlpha,
      "gpano": true, "offline": true, "processingTimeMs": elapsed,
      "pose_refinement": poseReport,
      "warnings": warnings,
      "limitations": ["No Graph Cut / OpenCV DpSeamFinder on iOS; seam labels use the Android reference ICM approximation.", "No multiband blending.", "Radial lens distortion correction is not implemented on Android reference and is omitted here."]
    ]
    let reportURL = sessionDirectory.appendingPathComponent("panorama_report.json")
    let reportData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    try reportData.write(to: reportURL, options: .atomic)
    progress?("complete", 1)
    return ["path": finalURL.path, "maxPath": maxURL.path, "width": width, "height": height,
            "coveragePercent": coverage, "reportPath": reportURL.path, "warnings": warnings]
  }

  private func failure(_ message: String) -> NSError { NSError(domain: "Sphere360Panorama", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
  private func makeIntrinsics(calibration: [String: Any]?, imageURL: URL, width: Int, height: Int, fovH: Double, fovV: Double) -> Intrinsics {
    guard let values = calibration?["intrinsicCalibration"] as? [NSNumber], values.count >= 4 else {
      return Intrinsics(fx: Double(width)/(2*tan(fovH * .pi/360)), fy: Double(height)/(2*tan(fovV * .pi/360)), cx: Double(width-1)/2, cy: Double(height-1)/2)
    }
    var referenceWidth = (calibration?["jpegWidth"] as? NSNumber)?.doubleValue ?? 0
    var referenceHeight = (calibration?["jpegHeight"] as? NSNumber)?.doubleValue ?? 0
    if referenceWidth <= 0 || referenceHeight <= 0,
       let active = calibration?["activeArray"] as? [NSNumber], active.count >= 4 {
      referenceWidth = active[2].doubleValue - active[0].doubleValue
      referenceHeight = active[3].doubleValue - active[1].doubleValue
    }
    if referenceWidth <= 0 || referenceHeight <= 0 { referenceWidth = Double(width); referenceHeight = Double(height) }
    var fx=values[0].doubleValue, fy=values[1].doubleValue, cx=values[2].doubleValue, cy=values[3].doubleValue
    let exifOrientation: UInt32 = {
      guard let source=CGImageSourceCreateWithURL(imageURL as CFURL,nil),
            let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString: Any],
            let value=properties[kCGImagePropertyOrientation] as? NSNumber else { return 1 }
      return value.uint32Value
    }()
    if width < height && referenceWidth > referenceHeight {
      let oldFx=fx, oldCx=cx
      fx=fy; fy=oldFx
      if exifOrientation == 8 { cx=cy; cy=referenceWidth-1-oldCx }
      else { cx=referenceHeight-1-cy; cy=oldCx }
      swap(&referenceWidth,&referenceHeight)
    }
    let imageAspect=Double(width)/Double(height), referenceAspect=referenceWidth/referenceHeight
    if referenceAspect > imageAspect {
      let croppedWidth=referenceHeight*imageAspect
      cx -= (referenceWidth-croppedWidth)/2; referenceWidth=croppedWidth
    } else if referenceAspect < imageAspect {
      let croppedHeight=referenceWidth/imageAspect
      cy -= (referenceHeight-croppedHeight)/2; referenceHeight=croppedHeight
    }
    let sx=Double(width)/referenceWidth, sy=Double(height)/referenceHeight
    return Intrinsics(fx:fx*sx,fy:fy*sy,cx:cx*sx,cy:cy*sy)
  }
  private func loadRaster(_ url: URL) -> Raster? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
    let w = image.width, h = image.height, stride = w * 4
    let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: h * stride)
    defer { pointer.deallocate() }
    guard let ctx = CGContext(data: pointer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let bytes = Array(UnsafeBufferPointer(start: pointer, count: h * stride))
    return Raster(width: w, height: h, rgba: bytes)
  }
  private func project(_ frame: Frame, width: Int, height: Int) -> Projection {
    let n = width * height
    var pixels = [UInt32](repeating: 0, count: n), valid = [UInt8](repeating: 0, count: n), score = [Float](repeating: -1, count: n)
    let q = frame.q.conjugate
    for y in 0..<height { for x in 0..<width {
      let lon = 2 * Double.pi * (Double(x)+0.5)/Double(width) - Double.pi
      let lat = Double.pi/2 - Double.pi * (Double(y)+0.5)/Double(height), c = cos(lat)
      let local = q.rotate(V3(x: c*cos(lon), y: c*sin(lon), z: sin(lat))), depth = -local.z
      if depth <= 1e-4 { continue }
      let u = frame.k.cx + frame.k.fx * local.x/depth, v = frame.k.cy - frame.k.fy * local.y/depth
      if u < 0.5 || v < 0.5 || u >= Double(frame.image.width)-1.5 || v >= Double(frame.image.height)-1.5 { continue }
      let p = y*width+x
      pixels[p] = sampleImage(frame.image, u: u, v: v); valid[p] = 1
      let nx = abs((u-frame.k.cx)/max(frame.k.cx,1)), ny = abs((v-frame.k.cy)/max(frame.k.cy,1))
      score[p] = Float(sqrt(max(1-nx,0)*max(1-ny,0)))
    }}
    return Projection(pixels: pixels, valid: valid, score: score)
  }
  private func seamLabels(_ projections: [Projection], width: Int, height: Int) -> [Int] {
    var labels = [Int](repeating: -1, count: width*height)
    for p in labels.indices { for i in projections.indices where projections[i].valid[p] != 0 { if labels[p] < 0 || projections[i].score[p] > projections[labels[p]].score[p] { labels[p] = i } } }
    // Six deterministic ICM sweeps, with periodic horizontal neighbors.
    for _ in 0..<6 { for y in 0..<height { for x in 0..<width {
      let p=y*width+x
      let neighbors=[labels[y*width+(x == 0 ? width-1 : x-1)], labels[y*width+(x == width-1 ? 0 : x+1)], labels[max(0,y-1)*width+x], labels[min(height-1,y+1)*width+x]]
      var best=labels[p], bestCost=Double.infinity
      for i in projections.indices where projections[i].valid[p] != 0 {
        var cost=Double(1-projections[i].score[p]) * 0.45
        for n in neighbors where n >= 0 && n != i && projections[n].valid[p] != 0 { cost += 0.20 + colorDistance(projections[i].pixels[p], projections[n].pixels[p]) * 0.35 }
        if cost < bestCost { bestCost=cost; best=i }
      }
      labels[p]=best
    }}}
    return labels
  }
  private func exposureGains(_ projections: [Projection]) -> [Double] {
    var gains = [Double](repeating: 1, count: projections.count)
    guard let reference=projections.first else { return gains }
    for i in 1..<projections.count {
      var values=[Double](); let current=projections[i]
      for p in stride(from: 0, to: reference.valid.count, by: 7) where reference.valid[p] != 0 && current.valid[p] != 0 {
        let a=luma(reference.pixels[p]), b=luma(current.pixels[p])
        if (18...235).contains(a) && (18...235).contains(b) { values.append(log(a/b)) }
      }
      if values.count >= 32 { values.sort(); gains[i]=min(1.30,max(0.72,exp(values[values.count/2]))) }
    }
    let sorted=gains.sorted(), median=sorted[sorted.count/2]
    return gains.map { min(1.30,max(0.72,$0/median)) }
  }
  private func sample(_ frame: Frame, x: Int, y: Int, width: Int, height: Int, gain: Double) -> UInt32 {
    let lon=2*Double.pi*(Double(x)+0.5)/Double(width)-Double.pi
    let lat=Double.pi/2-Double.pi*(Double(y)+0.5)/Double(height), c=cos(lat)
    let local=frame.q.conjugate.rotate(V3(x:c*cos(lon),y:c*sin(lon),z:sin(lat))), d = -local.z
    guard d > 1e-4 else { return 0 }
    let u=frame.k.cx+frame.k.fx*local.x/d, v=frame.k.cy-frame.k.fy*local.y/d
    guard u >= 0.5, v >= 0.5, u < Double(frame.image.width)-1.5, v < Double(frame.image.height)-1.5 else { return 0 }
    return applyGain(sampleImage(frame.image,u:u,v:v),gain)
  }
  private func sampleImage(_ image: Raster, u: Double, v: Double) -> UInt32 {
    let x=Int(u), y=Int(v), dx=u-Double(x), dy=v-Double(y)
    func ch(_ pixel: Int, _ channel: Int) -> Double { Double(image.rgba[pixel*4+channel]) }
    func value(_ channel: Int) -> UInt32 {
      let a=y*image.width+x, b=a+1, c=a+image.width, d=c+1
      let top=ch(a,channel)*(1-dx)+ch(b,channel)*dx, bottom=ch(c,channel)*(1-dx)+ch(d,channel)*dx
      return UInt32(min(255,max(0,top*(1-dy)+bottom*dy)))
    }
    return (value(0)<<16) | (value(1)<<8) | value(2)
  }
  private func applyGain(_ c: UInt32, _ gain: Double) -> UInt32 {
    let r=min(255,Int(Double((c>>16)&255)*gain)), g=min(255,Int(Double((c>>8)&255)*gain)), b=min(255,Int(Double(c&255)*gain))
    return UInt32((r<<16)|(g<<8)|b)
  }
  private func luma(_ c: UInt32) -> Double { 0.299*Double((c>>16)&255)+0.587*Double((c>>8)&255)+0.114*Double(c&255) }
  private func colorDistance(_ a: UInt32,_ b: UInt32) -> Double {
    let r=Double(Int((a>>16)&255)-Int((b>>16)&255)), g=Double(Int((a>>8)&255)-Int((b>>8)&255)), bl=Double(Int(a&255)-Int(b&255))
    return sqrt(r*r+g*g+bl*bl)/441.6729559
  }
  private func smoothSeams(_ pixels: inout [UInt32], labels: [Int], width: Int, height: Int, lowWidth: Int, lowHeight: Int) -> (fraction: Double, meanAlpha: Double) {
    var boundary=[UInt8](repeating:0,count:labels.count), distance=[Float](repeating:999,count:labels.count)
    for y in 0..<lowHeight { for x in 0..<lowWidth {
      let p=y*lowWidth+x, l=labels[y*lowWidth+(x == 0 ? lowWidth-1 : x-1)], r=labels[y*lowWidth+(x == lowWidth-1 ? 0 : x+1)], u=labels[max(0,y-1)*lowWidth+x], d=labels[min(lowHeight-1,y+1)*lowWidth+x]
      if labels[p] != l || labels[p] != r || labels[p] != u || labels[p] != d { boundary[p]=1; distance[p]=0 }
    }}
    for _ in 0..<16 { for y in 0..<lowHeight { for x in 0..<lowWidth {
      let p=y*lowWidth+x
      distance[p]=min(distance[p], min(min(distance[y*lowWidth+(x == 0 ? lowWidth-1 : x-1)]+1,distance[y*lowWidth+(x == lowWidth-1 ? 0 : x+1)]+1),min(distance[max(0,y-1)*lowWidth+x]+1,distance[min(lowHeight-1,y+1)*lowWidth+x]+1)))
    }}}
    // Local seam leveling avoids allocating several full-sized float pyramids.
    var alphaSum=0.0, patched=0
    for y in 0..<height { for x in 0..<width {
      let lp=min(lowHeight-1,y*lowHeight/height)*lowWidth+min(lowWidth-1,x*lowWidth/width)
      let d=Double(distance[lp])*Double(width)/Double(lowWidth), t=min(1,max(0,d/32)), seam=1-(t*t*(3-2*t))
      guard seam > 0.01 else { continue }
      let p=y*width+x, c=pixels[p]
      var sum=[Double](repeating:0,count:3), n=0.0
      for oy in -2...2 { let yy=min(height-1,max(0,y+oy)); for ox in -2...2 { let xx=(x+ox+width)%width, q=pixels[yy*width+xx]; let weight=exp(Double(-(ox*ox+oy*oy))/4)
        sum[0]+=Double((q>>16)&255)*weight; sum[1]+=Double((q>>8)&255)*weight; sum[2]+=Double(q&255)*weight; n+=weight
      }}
      let a=min(0.9,seam*0.55); alphaSum+=a; if a > 0.1 { patched+=1 }
      let r=Int(Double((c>>16)&255)*(1-a)+sum[0]/n*a), g=Int(Double((c>>8)&255)*(1-a)+sum[1]/n*a), b=Int(Double(c&255)*(1-a)+sum[2]/n*a)
      pixels[p]=UInt32((r<<16)|(g<<8)|b)
    }}
    return (Double(patched)/Double(pixels.count),alphaSum/Double(pixels.count))
  }
  private func encodeJPEG(_ pixels: [UInt32], width: Int, height: Int, quality: CGFloat) throws -> Data {
    let rgba=UnsafeMutablePointer<UInt8>.allocate(capacity:pixels.count*4)
    defer { rgba.deallocate() }
    rgba.initialize(repeating:255,count:pixels.count*4)
    for i in pixels.indices { rgba[i*4]=UInt8((pixels[i]>>16)&255); rgba[i*4+1]=UInt8((pixels[i]>>8)&255); rgba[i*4+2]=UInt8(pixels[i]&255) }
    guard let ctx=CGContext(data:rgba,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue), let image=ctx.makeImage() else { throw failure("Não foi possível compor o JPEG.") }
    let data=NSMutableData()
    guard let destination=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else { throw failure("Não foi possível criar o JPEG.") }
    CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw failure("Falha ao codificar o JPEG.") }
    return data as Data
  }
  private func encodeGrayPNG(_ values: [UInt8], width: Int, height: Int) throws -> Data {
    let bytes=UnsafeMutablePointer<UInt8>.allocate(capacity:values.count)
    defer { bytes.deallocate() }
    bytes.initialize(from:values,count:values.count)
    guard let ctx=CGContext(data:bytes,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue), let image=ctx.makeImage() else { throw failure("Não foi possível criar o mapa PNG.") }
    let data=NSMutableData(); guard let dst=CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { throw failure("Falha ao criar PNG.") }
    CGImageDestinationAddImage(dst,image,nil); guard CGImageDestinationFinalize(dst) else { throw failure("Falha ao codificar PNG.") }; return data as Data
  }
  private func injectGPano(into jpeg: Data, output: URL, width: Int, height: Int) throws {
    let xml="<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:GPano=\"http://ns.google.com/photos/1.0/panorama/\" GPano:UsePanoramaViewer=\"True\" GPano:ProjectionType=\"equirectangular\" GPano:FullPanoWidthPixels=\"\(width)\" GPano:FullPanoHeightPixels=\"\(height)\" GPano:CroppedAreaImageWidthPixels=\"\(width)\" GPano:CroppedAreaImageHeightPixels=\"\(height)\" GPano:CroppedAreaLeftPixels=\"0\" GPano:CroppedAreaTopPixels=\"0\" /></rdf:RDF></x:xmpmeta>"
    var payload=Data("http://ns.adobe.com/xap/1.0/\0".utf8); payload.append(contentsOf: Data(xml.utf8))
    let length=payload.count+2; guard length < 65536, jpeg.count > 2 else { throw failure("Metadados GPano excedem o limite JPEG.") }
    var result=Data([0xff,0xd8,0xff,0xe1,UInt8((length>>8)&255),UInt8(length&255)]); result.append(contentsOf: payload); result.append(contentsOf: jpeg.dropFirst(2)); try result.write(to:output,options:.atomic)
  }
}
