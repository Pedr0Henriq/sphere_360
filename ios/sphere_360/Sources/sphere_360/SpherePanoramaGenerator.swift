import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Offline port of the Android SphereReferencePanoramaGenerator pipeline:
/// 4K equirectangular output, global pairwise exposure gains, coarse-to-fine
/// parallax-aware seam finder (Dijkstra + symmetric COLOR_GRAD), and
/// color-gated overlap seam feathering.
final class SpherePanoramaGenerator {
  struct Projection {
    var pixels: [UInt32]
    var valid: [UInt8]
    var score: [Float]
  }

  private struct Quaternion {
    var w: Double; var x: Double; var y: Double; var z: Double
    func normalized() -> Quaternion {
      let n = max(1e-12, sqrt(w * w + x * x + y * y + z * z))
      return Quaternion(w: w / n, x: x / n, y: y / n, z: z / n)
    }
    var conjugate: Quaternion { Quaternion(w: w, x: -x, y: -y, z: -z) }
    func rotate(_ v: V3) -> V3 {
      let t = V3(x: 2 * (y * v.z - z * v.y), y: 2 * (z * v.x - x * v.z), z: 2 * (x * v.y - y * v.x))
      return V3(x: v.x + w * t.x + y * t.z - z * t.y, y: v.y + w * t.y + z * t.x - x * t.z, z: v.z + w * t.z + x * t.y - y * t.x)
    }
  }
  private struct V3 { var x: Double; var y: Double; var z: Double }
  private struct Intrinsics { var fx: Double; var fy: Double; var cx: Double; var cy: Double }
  private struct Frame { let url: URL; let width: Int; let height: Int; var q: Quaternion; let k: Intrinsics }
  private struct Raster { let width: Int; let height: Int; var rgba: [UInt8] }
  private struct SeamBand { let neighborLabel: [Int]; let neighborWeight: [Float] }

  private struct MinHeap {
    struct Entry { let pixel: Int; let label: Int; let cost: Float }
    private var storage: [Entry] = []
    var isEmpty: Bool { storage.isEmpty }

    mutating func push(_ entry: Entry) {
      storage.append(entry)
      var i = storage.count - 1
      while i > 0 {
        let parent = (i - 1) / 2
        if storage[i].cost < storage[parent].cost {
          storage.swapAt(i, parent)
          i = parent
        } else {
          break
        }
      }
    }

    mutating func pop() -> Entry? {
      guard !storage.isEmpty else { return nil }
      if storage.count == 1 { return storage.removeLast() }
      let top = storage[0]
      storage[0] = storage.removeLast()
      var i = 0
      let n = storage.count
      while true {
        let left = 2 * i + 1
        let right = left + 1
        var smallest = i
        if left < n && storage[left].cost < storage[smallest].cost { smallest = left }
        if right < n && storage[right].cost < storage[smallest].cost { smallest = right }
        if smallest == i { break }
        storage.swapAt(i, smallest)
        i = smallest
      }
      return top
    }
  }

  func generate(
    sessionDirectory: URL,
    requestedStrategy: String,
    requestedRefinement: String,
    progress: ((String, Double) -> Void)? = nil
  ) throws -> [String: Any] {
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
      guard let (wImg, hImg) = imageDimensions(file) else { continue }
      let k = makeIntrinsics(calibration: calibration, imageURL: file, width: wImg, height: hImg, fovH: fovH, fovV: fovV)
      frames.append(Frame(url: file, width: wImg, height: hImg, q: Quaternion(w: w, x: x, y: y, z: z).normalized(), k: k))
    }
    guard !frames.isEmpty else { throw failure("Nenhuma fotografia válida com orientação sincronizada.") }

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

    let lowW = frames.count > 20 ? 512 : 1024
    let lowH = frames.count > 20 ? 256 : 512
    let (labels, gains, overlaps): ([Int], [Double], [UInt8]) = {
      var projections: [Projection] = []
      projections.reserveCapacity(frames.count)
      for (index, frame) in frames.enumerated() {
        autoreleasepool {
          if let raster = loadRaster(frame.url) {
            projections.append(project(frame, image: raster, width: lowW, height: lowH))
          } else {
            let n = lowW * lowH
            projections.append(Projection(pixels: [UInt32](repeating: 0, count: n), valid: [UInt8](repeating: 0, count: n), score: [Float](repeating: -1, count: n)))
          }
        }
        progress?("projecting", 0.05 + 0.30 * Double(index + 1) / Double(frames.count))
      }
      progress?("optimizing_seams", 0.38)
      let seamLabelsResult = seamLabels(projections, width: lowW, height: lowH)
      let exposureGainsResult = exposureGains(projections)
      var overlapMap = [UInt8](repeating: 0, count: lowW * lowH)
      for p in seamLabelsResult.indices {
        var count = 0
        for projection in projections where projection.valid[p] != 0 { count += 1 }
        overlapMap[p] = UInt8(min(255, count * 64))
      }
      return (seamLabelsResult, exposureGainsResult, overlapMap)
    }()

    let seamBand = computeSeamBand(labels: labels, lowW: lowW, lowH: lowH, radius: frames.count > 20 ? 3 : 6)

    let width = 4096, height = 2048
    var output = [UInt32](repeating: 0, count: width * height)
    var covered = [UInt8](repeating: 0, count: width * height)
    var secondary = [UInt32](repeating: 0, count: width * height)
    var secondaryValid = [UInt8](repeating: 0, count: width * height)

    let lonCos = (0..<width).map { cos(Double.pi - 2.0 * Double.pi * (Double($0) + 0.5) / Double(width)) }
    let lonSin = (0..<width).map { sin(Double.pi - 2.0 * Double.pi * (Double($0) + 0.5) / Double(width)) }
    let latCos = (0..<height).map { cos(Double.pi / 2.0 - Double.pi * (Double($0) + 0.5) / Double(height)) }
    let latSin = (0..<height).map { sin(Double.pi / 2.0 - Double.pi * (Double($0) + 0.5) / Double(height)) }

    // Composição 4K sob demanda: decodifica 1 frame por vez dentro de autoreleasepool
    // para manter o pico de RAM baixo (~120 MB) e evitar Jetsam kill no iOS.
    for (i, frame) in frames.enumerated() {
      autoreleasepool {
        guard let raster = loadRaster(frame.url) else { return }
        let qConj = frame.q.conjugate
        let gain = gains[i]
        for y in 0..<height {
          let lowRow = min(lowH - 1, y * lowH / height) * lowW
          let outRow = y * width
          let cl = latCos[y]
          let sl = latSin[y]
          for x in 0..<width {
            let lp = lowRow + min(lowW - 1, x * lowW / width)
            let isPrimary = labels[lp] == i
            let isSecondary = seamBand.neighborLabel[lp] == i
            if !isPrimary && !isSecondary { continue }
            guard let color = sampleRay(frame, image: raster, qConj: qConj, vx: cl * lonCos[x], vy: cl * lonSin[x], vz: sl, gain: gain) else {
              continue
            }
            let p = outRow + x
            if isPrimary {
              output[p] = color
              covered[p] = 255
            } else {
              secondary[p] = color
              secondaryValid[p] = 1
            }
          }
        }
      }
      progress?("composing", 0.45 + 0.40 * Double(i + 1) / Double(frames.count))
    }

    // Feathering em espaço linear na banda de emenda.
    for y in 0..<height {
      let lowRow = min(lowH - 1, y * lowH / height) * lowW
      let outRow = y * width
      for x in 0..<width {
        let p = outRow + x
        if covered[p] == 0 || secondaryValid[p] == 0 { continue }
        let lp = lowRow + min(lowW - 1, x * lowW / width)
        let w = seamBand.neighborWeight[lp]
        if w <= 0 { continue }
        let primary = output[p]
        let sec = secondary[p]
        let diff = Float(colorDistance(primary, sec))
        let gate = min(1.0, max(0.0, (0.22 - diff) / 0.14))
        let effectiveW = w * gate
        if effectiveW > 0 {
          let inv = 1.0 - effectiveW
          let rLin = Self.srgbToLinear[Int((primary >> 16) & 255)] * inv + Self.srgbToLinear[Int((sec >> 16) & 255)] * effectiveW
          let gLin = Self.srgbToLinear[Int((primary >> 8) & 255)] * inv + Self.srgbToLinear[Int((sec >> 8) & 255)] * effectiveW
          let bLin = Self.srgbToLinear[Int(primary & 255)] * inv + Self.srgbToLinear[Int(sec & 255)] * effectiveW
          output[p] = (Self.linearToSrgbByte(rLin) << 16) | (Self.linearToSrgbByte(gLin) << 8) | Self.linearToSrgbByte(bLin)
        }
      }
    }

    progress?("exporting", 0.91)
    let jpg = try encodeJPEG(output, width: width, height: height, quality: 0.95)
    let finalURL = sessionDirectory.appendingPathComponent("panorama.jpg")
    try injectGPano(into: jpg, output: finalURL, width: width, height: height)
    try encodeGrayPNG(covered, width: width, height: height).write(to: sessionDirectory.appendingPathComponent("coverage_mask.png"), options: .atomic)
    try encodeGrayPNG(overlaps, width: lowW, height: lowH).write(to: sessionDirectory.appendingPathComponent("overlap_map.png"), options: .atomic)

    let coverage = Double(covered.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }) / Double(covered.count) * 100.0
    let warnings = [
      "iOS port reproduz a composição 4K com seam finder e feathering do Android. ORB/RANSAC pose refinement está indisponível no iOS.",
      "Correção de distorção radial não é aplicada; a captura persiste apenas o modo de correção efetivo.",
    ]
    let elapsed = Int(Date().timeIntervalSince(start) * 1000)
    let report: [String: Any] = [
      "method": "ios_reference_pipeline_port",
      "requestedComposition": requestedStrategy,
      "executedComposition": "COARSE_TO_FINE_COLOR_GRAD_SEAM_FINDER_PLUS_COLOR_GATED_FEATHER_4K",
      "photosProcessed": frames.count, "width": width, "height": height,
      "projectedPixelPercent": coverage, "uncoveredPixelPercent": 100.0 - coverage,
      "lowResolution": "\(lowW)x\(lowH)", "exposureGains": gains,
      "gpano": true, "offline": true, "processingTimeMs": elapsed,
      "pose_refinement": poseReport,
      "warnings": warnings,
    ]
    let reportURL = sessionDirectory.appendingPathComponent("panorama_report.json")
    let reportData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    try reportData.write(to: reportURL, options: .atomic)
    progress?("complete", 1.0)
    return [
      "path": finalURL.path,
      "width": width, "height": height,
      "coveragePercent": coverage, "reportPath": reportURL.path, "warnings": warnings,
    ]
  }

  static func solveGlobalExposureGains(count: Int, pairLogRatios: [(Int, Int, Double)]) -> [Double] {
    if count <= 0 { return [] }
    if count == 1 || pairLogRatios.isEmpty { return [Double](repeating: 1.0, count: count) }
    var logGains = [Double](repeating: 0.0, count: count)
    for _ in 0..<24 {
      var sum = [Double](repeating: 0.0, count: count)
      var weight = [Double](repeating: 0.05, count: count)
      for (i, j, logRatio) in pairLogRatios {
        if i < 0 || i >= count || j < 0 || j >= count || i == j { continue }
        sum[j] += logGains[i] + logRatio
        weight[j] += 1.0
        sum[i] += logGains[j] - logRatio
        weight[i] += 1.0
      }
      for k in 0..<count {
        logGains[k] = sum[k] / weight[k]
      }
    }
    let median = logGains.sorted()[count / 2]
    return logGains.map { min(1.33, max(0.75, exp($0 - median))) }
  }

  func computeCoarseSeamLabels(_ projections: [Projection], width: Int, height: Int) -> [Int] {
    let count = width * height
    var labels = [Int](repeating: -1, count: count)
    guard !projections.isEmpty else { return labels }
    let gradients = projections.map { computeGradientMap($0, width: width, height: height) }
    var dist = [Float](repeating: Float.infinity, count: count)

    var disagreement = [Float](repeating: 0, count: count)
    for p in 0..<count {
      var firstColor: UInt32 = 0
      var hasFirst = false
      var maxDiff: Float = 0
      for i in projections.indices {
        if projections[i].valid[p] == 0 { continue }
        let c = projections[i].pixels[p]
        if !hasFirst {
          firstColor = c
          hasFirst = true
        } else {
          let d = Float(colorDistance(firstColor, c))
          if d > maxDiff { maxDiff = d }
        }
      }
      disagreement[p] = maxDiff
    }

    var queue = MinHeap()
    for i in projections.indices {
      let frame = projections[i]
      var seed = -1
      var bestScore: Float = -1
      for p in 0..<count {
        if frame.valid[p] != 0 && frame.score[p] > bestScore {
          bestScore = frame.score[p]
          seed = p
        }
      }
      if seed >= 0 {
        dist[seed] = 0
        labels[seed] = i
        queue.push(MinHeap.Entry(pixel: seed, label: i, cost: 0))
      }
    }

    while let current = queue.pop() {
      if current.cost > dist[current.pixel] { continue }
      let frame = projections[current.label]
      let gradMap = gradients[current.label]
      let p = current.pixel
      let x = p % width
      let y = p / width
      let n0 = y * width + (x == 0 ? width - 1 : x - 1)
      let n1 = y * width + (x == width - 1 ? 0 : x + 1)
      let n2 = max(0, y - 1) * width + x
      let n3 = min(height - 1, y + 1) * width + x
      for n in [n0, n1, n2, n3] {
        if n == p || frame.valid[n] == 0 { continue }
        let edgeActivity = 20.0 * disagreement[n] + 6.0 * gradMap[n]
        let step = (1.0 + 0.35 * (1.0 - frame.score[n])) / (1.0 + edgeActivity)
        let nextCost = current.cost + step
        if nextCost < dist[n] {
          dist[n] = nextCost
          labels[n] = current.label
          queue.push(MinHeap.Entry(pixel: n, label: current.label, cost: nextCost))
        }
      }
    }

    for p in 0..<count where labels[p] < 0 {
      var best = -1
      var bestScore: Float = -1
      for i in projections.indices where projections[i].valid[p] != 0 {
        if projections[i].score[p] > bestScore {
          best = i
          bestScore = projections[i].score[p]
        }
      }
      labels[p] = best
    }
    return labels
  }

  func refineSeamLabels(_ projections: [Projection], labels: inout [Int], width: Int, height: Int, iterations: Int) {
    let gradients = projections.map { computeGradientMap($0, width: width, height: height) }
    var candidates = [Int](repeating: -1, count: 5)
    for iter in 0..<iterations {
      let reverse = iter % 2 == 1
      let yIndices: [Int] = reverse ? Array((0..<height).reversed()) : Array(0..<height)
      let xIndices: [Int] = reverse ? Array((0..<width).reversed()) : Array(0..<width)
      for y in yIndices {
        let row = y * width
        let upRow = max(0, y - 1) * width
        let downRow = min(height - 1, y + 1) * width
        for x in xIndices {
          let p = row + x
          let current = labels[p]
          if current < 0 { continue }
          let p0 = row + (x == 0 ? width - 1 : x - 1)
          let p1 = row + (x == width - 1 ? 0 : x + 1)
          let p2 = upRow + x
          let p3 = downRow + x
          let n0 = labels[p0], n1 = labels[p1], n2 = labels[p2], n3 = labels[p3]
          if n0 == current && n1 == current && n2 == current && n3 == current { continue }

          var candidateCount = 0
          func addCandidate(_ id: Int) {
            if id < 0 || projections[id].valid[p] == 0 { return }
            for k in 0..<candidateCount where candidates[k] == id { return }
            candidates[candidateCount] = id
            candidateCount += 1
          }
          addCandidate(current); addCandidate(n0); addCandidate(n1); addCandidate(n2); addCandidate(n3)
          if candidateCount <= 1 { continue }

          var best = current
          var bestCost: Float = Float.infinity
          for c in 0..<candidateCount {
            let i = candidates[c]
            let frame = projections[i]
            let gradI = gradients[i][p]
            var cost: Float = (1.0 - frame.score[p]) * 0.22
            func neighborPenalty(_ neighborPixel: Int, _ n: Int) {
              if n >= 0 && n != i {
                let other = projections[n]
                let diffP: Float = other.valid[p] != 0 ? Float(colorDistance(frame.pixels[p], other.pixels[p])) : 0
                let diffQ: Float = (frame.valid[neighborPixel] != 0 && other.valid[neighborPixel] != 0)
                  ? Float(colorDistance(frame.pixels[neighborPixel], other.pixels[neighborPixel])) : diffP
                let gradP = gradI + (other.valid[p] != 0 ? gradients[n][p] : 0)
                let gradQ = (frame.valid[neighborPixel] != 0 ? gradients[i][neighborPixel] : gradI) +
                  (other.valid[neighborPixel] != 0 ? gradients[n][neighborPixel] : 0)
                cost += 0.18 + (diffP + diffQ) * 0.70 + (gradP + gradQ) * 0.325
              }
            }
            neighborPenalty(p0, n0)
            neighborPenalty(p1, n1)
            neighborPenalty(p2, n2)
            neighborPenalty(p3, n3)
            if cost < bestCost {
              bestCost = cost
              best = i
            }
          }
          labels[p] = best
        }
      }
    }
  }

  private func seamLabels(_ projections: [Projection], width: Int, height: Int) -> [Int] {
    let coarseW = max(16, width / 4)
    let coarseH = max(8, height / 4)
    let coarseProjections = projections.map { downsampleProjection($0, width: width, height: height, targetW: coarseW, targetH: coarseH) }
    var coarseLabels = computeCoarseSeamLabels(coarseProjections, width: coarseW, height: coarseH)
    refineSeamLabels(coarseProjections, labels: &coarseLabels, width: coarseW, height: coarseH, iterations: 4)

    var labels = [Int](repeating: -1, count: width * height)
    for y in 0..<height {
      let cy = min(coarseH - 1, y * coarseH / height)
      let coarseRow = cy * coarseW
      let row = y * width
      for x in 0..<width {
        let p = row + x
        let candidate = coarseLabels[coarseRow + min(coarseW - 1, x * coarseW / width)]
        if candidate >= 0 && candidate < projections.count && projections[candidate].valid[p] != 0 {
          labels[p] = candidate
        } else {
          var best = -1
          var bestScore: Float = -1
          for i in projections.indices where projections[i].valid[p] != 0 {
            if projections[i].score[p] > bestScore {
              best = i
              bestScore = projections[i].score[p]
            }
          }
          labels[p] = best
        }
      }
    }
    refineSeamLabels(projections, labels: &labels, width: width, height: height, iterations: 4)
    return labels
  }

  private func downsampleProjection(_ source: Projection, width: Int, height: Int, targetW: Int, targetH: Int) -> Projection {
    let count = targetW * targetH
    var pixels = [UInt32](repeating: 0, count: count)
    var valid = [UInt8](repeating: 0, count: count)
    var score = [Float](repeating: -1, count: count)
    for ty in 0..<targetH {
      let sy = min(height - 1, (ty * height + height / 2) / targetH)
      let sRow = sy * width
      let tRow = ty * targetW
      for tx in 0..<targetW {
        let sx = min(width - 1, (tx * width + width / 2) / targetW)
        let sp = sRow + sx
        let tp = tRow + tx
        if source.valid[sp] != 0 {
          pixels[tp] = source.pixels[sp]
          valid[tp] = 1
          score[tp] = source.score[sp]
        }
      }
    }
    return Projection(pixels: pixels, valid: valid, score: score)
  }

  private func computeGradientMap(_ frame: Projection, width: Int, height: Int) -> [Float] {
    var grad = [Float](repeating: 0, count: width * height)
    for y in 0..<height {
      let row = y * width
      let upRow = max(0, y - 1) * width
      let downRow = min(height - 1, y + 1) * width
      for x in 0..<width {
        let p = row + x
        if frame.valid[p] == 0 { continue }
        let xl = row + (x == 0 ? width - 1 : x - 1)
        let xr = row + (x == width - 1 ? 0 : x + 1)
        let yu = upRow + x
        let yd = downRow + x
        let gx = (frame.valid[xl] != 0 && frame.valid[xr] != 0) ? abs(luma(frame.pixels[xr]) - luma(frame.pixels[xl])) : 0.0
        let gy = (frame.valid[yu] != 0 && frame.valid[yd] != 0) ? abs(luma(frame.pixels[yd]) - luma(frame.pixels[yu])) : 0.0
        grad[p] = min(1.0, max(0.0, Float((gx + gy) / 510.0)))
      }
    }
    return grad
  }

  private func computeSeamBand(labels: [Int], lowW: Int, lowH: Int, radius: Int) -> SeamBand {
    let count = lowW * lowH
    var neighbor = [Int](repeating: -1, count: count)
    var dist = [Int](repeating: radius + 1, count: count)
    for y in 0..<lowH {
      let row = y * lowW
      for x in 0..<lowW {
        let p = row + x
        let owner = labels[p]
        if owner < 0 { continue }
        let left = labels[row + (x == 0 ? lowW - 1 : x - 1)]
        let right = labels[row + (x == lowW - 1 ? 0 : x + 1)]
        let up = labels[max(0, y - 1) * lowW + x]
        let down = labels[min(lowH - 1, y + 1) * lowW + x]
        let other: Int
        if left >= 0 && left != owner { other = left }
        else if right >= 0 && right != owner { other = right }
        else if up >= 0 && up != owner { other = up }
        else if down >= 0 && down != owner { other = down }
        else { other = -1 }
        if other >= 0 {
          neighbor[p] = other
          dist[p] = 0
        }
      }
    }
    for _ in 0..<radius {
      for y in 0..<lowH {
        let row = y * lowW
        for x in 0..<lowW {
          let p = row + x
          let owner = labels[p]
          if owner < 0 || dist[p] == 0 { continue }
          let nLeft = row + (x == 0 ? lowW - 1 : x - 1)
          let nRight = row + (x == lowW - 1 ? 0 : x + 1)
          let nUp = max(0, y - 1) * lowW + x
          let nDown = min(lowH - 1, y + 1) * lowW + x
          var bestDist = dist[p]
          var bestNeighbor = neighbor[p]
          for cand in [nLeft, nRight, nUp, nDown] {
            if labels[cand] == owner && neighbor[cand] >= 0 && dist[cand] + 1 < bestDist {
              bestDist = dist[cand] + 1
              bestNeighbor = neighbor[cand]
            }
          }
          dist[p] = bestDist
          neighbor[p] = bestNeighbor
        }
      }
    }
    var weight = [Float](repeating: 0, count: count)
    let denom = Float(radius + 1)
    for p in 0..<count {
      let d = dist[p]
      if d <= radius && neighbor[p] >= 0 {
        let t = Float(d) / denom
        let smooth = 1.0 - t * t * (3.0 - 2.0 * t)
        weight[p] = 0.5 * smooth
      }
    }
    return SeamBand(neighborLabel: neighbor, neighborWeight: weight)
  }

  private func exposureGains(_ projections: [Projection]) -> [Double] {
    var pairLogRatios: [(Int, Int, Double)] = []
    for i in 0..<projections.count {
      let first = projections[i]
      for j in (i + 1)..<projections.count {
        let second = projections[j]
        var values: [Double] = []
        for p in stride(from: 0, to: first.valid.count, by: 7) where first.valid[p] != 0 && second.valid[p] != 0 {
          let aSrgb = luma(first.pixels[p])
          let bSrgb = luma(second.pixels[p])
          if (25.0...225.0).contains(aSrgb) && (25.0...225.0).contains(bSrgb) {
            let aLin = max(1e-5, linearLuma(first.pixels[p]))
            let bLin = max(1e-5, linearLuma(second.pixels[p]))
            values.append(log(aLin / bLin))
          }
        }
        if values.count >= 32 {
          values.sort()
          pairLogRatios.append((i, j, values[values.count / 2]))
        }
      }
    }
    return Self.solveGlobalExposureGains(count: projections.count, pairLogRatios: pairLogRatios)
  }

  private func failure(_ message: String) -> NSError {
    NSError(domain: "Sphere360Panorama", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }

  private func makeIntrinsics(calibration: [String: Any]?, imageURL: URL, width: Int, height: Int, fovH: Double, fovV: Double) -> Intrinsics {
    guard let values = calibration?["intrinsicCalibration"] as? [NSNumber], values.count >= 4 else {
      let fy = Double(height) / (2.0 * tan(fovV * .pi / 360.0))
      let fxFromSession = Double(width) / (2.0 * tan(fovH * .pi / 360.0))
      let fx = abs(fxFromSession - fy) / max(fy, 1.0) > 0.03 ? fy : fxFromSession
      return Intrinsics(
        fx: fx,
        fy: fy,
        cx: Double(width - 1) / 2.0,
        cy: Double(height - 1) / 2.0
      )
    }
    var referenceWidth = 0.0
    var referenceHeight = 0.0
    if let preCorr = calibration?["preCorrectionActiveArray"] as? [NSNumber], preCorr.count >= 4 {
      referenceWidth = preCorr[2].doubleValue - preCorr[0].doubleValue
      referenceHeight = preCorr[3].doubleValue - preCorr[1].doubleValue
    }
    if referenceWidth <= 0 || referenceHeight <= 0,
       let active = calibration?["activeArray"] as? [NSNumber], active.count >= 4 {
      referenceWidth = active[2].doubleValue - active[0].doubleValue
      referenceHeight = active[3].doubleValue - active[1].doubleValue
    }
    if referenceWidth <= 0 || referenceHeight <= 0 {
      referenceWidth = (calibration?["jpegWidth"] as? NSNumber)?.doubleValue ?? 0
      referenceHeight = (calibration?["jpegHeight"] as? NSNumber)?.doubleValue ?? 0
    }
    if referenceWidth <= 0 || referenceHeight <= 0 {
      referenceWidth = Double(width)
      referenceHeight = Double(height)
    }
    var fx = values[0].doubleValue, fy = values[1].doubleValue
    var cx = values[2].doubleValue, cy = values[3].doubleValue
    let exifOrientation: UInt32 = {
      guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let value = properties[kCGImagePropertyOrientation] as? NSNumber else { return 1 }
      return value.uint32Value
    }()
    if width < height && referenceWidth > referenceHeight {
      let oldFx = fx, oldCx = cx
      fx = fy; fy = oldFx
      if exifOrientation == 8 { cx = cy; cy = referenceWidth - 1.0 - oldCx }
      else { cx = referenceHeight - 1.0 - cy; cy = oldCx }
      swap(&referenceWidth, &referenceHeight)
    }
    let imageAspect = Double(width) / Double(height)
    let referenceAspect = referenceWidth / referenceHeight
    if referenceAspect > imageAspect {
      let croppedWidth = referenceHeight * imageAspect
      cx -= (referenceWidth - croppedWidth) / 2.0
      referenceWidth = croppedWidth
    } else if referenceAspect < imageAspect {
      let croppedHeight = referenceWidth / imageAspect
      cy -= (referenceHeight - croppedHeight) / 2.0
      referenceHeight = croppedHeight
    }
    let sx = Double(width) / referenceWidth
    let sy = Double(height) / referenceHeight
    return Intrinsics(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy)
  }

  private func imageDimensions(_ url: URL) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          rawW > 0, rawH > 0 else { return nil }
    let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    let swapped = orientation == 5 || orientation == 6 || orientation == 7 || orientation == 8
    var w = swapped ? rawH : rawW
    var h = swapped ? rawW : rawH
    let longEdge = max(w, h)
    if longEdge > 2048 {
      let scale = 2048.0 / Double(longEdge)
      w = max(1, Int((Double(w) * scale).rounded()))
      h = max(1, Int((Double(h) * scale).rounded()))
    }
    return (w, h)
  }

  private func loadRaster(_ url: URL) -> Raster? {
    autoreleasepool {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
              source,
              0,
              [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary
            ) else { return nil }
      let w = image.width, h = image.height, stride = w * 4
      let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: h * stride)
      defer { pointer.deallocate() }
      guard let ctx = CGContext(
        data: pointer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      ) else { return nil }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      let bytes = Array(UnsafeBufferPointer(start: pointer, count: h * stride))
      return Raster(width: w, height: h, rgba: bytes)
    }
  }

  private func project(_ frame: Frame, image: Raster, width: Int, height: Int) -> Projection {
    let n = width * height
    var pixels = [UInt32](repeating: 0, count: n)
    var valid = [UInt8](repeating: 0, count: n)
    var score = [Float](repeating: -1, count: n)
    let q = frame.q.conjugate
    let lonCos = (0..<width).map { cos(Double.pi - 2.0 * Double.pi * (Double($0) + 0.5) / Double(width)) }
    let lonSin = (0..<width).map { sin(Double.pi - 2.0 * Double.pi * (Double($0) + 0.5) / Double(width)) }
    for y in 0..<height {
      let lat = Double.pi / 2.0 - Double.pi * (Double(y) + 0.5) / Double(height)
      let cl = cos(lat), sl = sin(lat)
      let rowOffset = y * width
      for x in 0..<width {
        let local = q.rotate(V3(x: cl * lonCos[x], y: cl * lonSin[x], z: sl))
        let depth = -local.z
        if depth <= 1e-4 { continue }
        let u = frame.k.cx + frame.k.fx * local.x / depth
        let v = frame.k.cy - frame.k.fy * local.y / depth
        if u < 0.5 || v < 0.5 || u >= Double(image.width) - 1.5 || v >= Double(image.height) - 1.5 { continue }
        let p = rowOffset + x
        pixels[p] = sampleImage(image, u: u, v: v)
        valid[p] = 1
        let nx = abs((u - frame.k.cx) / max(frame.k.cx, 1.0))
        let ny = abs((v - frame.k.cy) / max(frame.k.cy, 1.0))
        score[p] = Float(sqrt(max(1.0 - nx, 0.0) * max(1.0 - ny, 0.0)))
      }
    }
    return Projection(pixels: pixels, valid: valid, score: score)
  }

  private func sampleRay(_ frame: Frame, image: Raster, qConj: Quaternion, vx: Double, vy: Double, vz: Double, gain: Double) -> UInt32? {
    let local = qConj.rotate(V3(x: vx, y: vy, z: vz))
    let d = -local.z
    guard d > 1e-4 else { return nil }
    let u = frame.k.cx + frame.k.fx * local.x / d
    let v = frame.k.cy - frame.k.fy * local.y / d
    guard u >= 0.5, v >= 0.5, u < Double(image.width) - 1.5, v < Double(image.height) - 1.5 else { return nil }
    return applyGain(sampleImage(image, u: u, v: v), gain)
  }

  private func sampleImage(_ image: Raster, u: Double, v: Double) -> UInt32 {
    let x = Int(u), y = Int(v)
    let dx = u - Double(x), dy = v - Double(y)
    let w00 = (1.0 - dx) * (1.0 - dy)
    let w10 = dx * (1.0 - dy)
    let w01 = (1.0 - dx) * dy
    let w11 = dx * dy
    let a = (y * image.width + x) * 4
    let b = a + 4
    let c = a + image.width * 4
    let d = c + 4
    let r = UInt32(min(255, max(0, Int(Double(image.rgba[a]) * w00 + Double(image.rgba[b]) * w10 + Double(image.rgba[c]) * w01 + Double(image.rgba[d]) * w11))))
    let g = UInt32(min(255, max(0, Int(Double(image.rgba[a + 1]) * w00 + Double(image.rgba[b + 1]) * w10 + Double(image.rgba[c + 1]) * w01 + Double(image.rgba[d + 1]) * w11))))
    let bl = UInt32(min(255, max(0, Int(Double(image.rgba[a + 2]) * w00 + Double(image.rgba[b + 2]) * w10 + Double(image.rgba[c + 2]) * w01 + Double(image.rgba[d + 2]) * w11))))
    return (r << 16) | (g << 8) | bl
  }

  private static let srgbToLinear: [Float] = (0..<256).map { i in
    let v = Double(i) / 255.0
    return Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
  }

  private static let linearLutSize = 4096
  private static let linearToSrgb: [UInt32] = (0...linearLutSize).map { i in
    let v = Double(i) / Double(linearLutSize)
    let s = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055
    return UInt32(min(255, max(0, Int(s * 255.0 + 0.5))))
  }

  private static func linearToSrgbByte(_ linear: Float) -> UInt32 {
    let clamped = min(1.0, max(0.0, linear))
    let idx = min(linearLutSize, max(0, Int(clamped * Float(linearLutSize) + 0.5)))
    return linearToSrgb[idx]
  }

  private func applyGain(_ c: UInt32, _ gain: Double) -> UInt32 {
    if abs(gain - 1.0) < 1e-4 { return c }
    let g = Float(gain)
    let r = Self.linearToSrgbByte(Self.srgbToLinear[Int((c >> 16) & 255)] * g)
    let gr = Self.linearToSrgbByte(Self.srgbToLinear[Int((c >> 8) & 255)] * g)
    let b = Self.linearToSrgbByte(Self.srgbToLinear[Int(c & 255)] * g)
    return (r << 16) | (gr << 8) | b
  }

  private func linearLuma(_ c: UInt32) -> Double {
    0.2126 * Double(Self.srgbToLinear[Int((c >> 16) & 255)])
      + 0.7152 * Double(Self.srgbToLinear[Int((c >> 8) & 255)])
      + 0.0722 * Double(Self.srgbToLinear[Int(c & 255)])
  }

  private func luma(_ c: UInt32) -> Double {
    0.299 * Double((c >> 16) & 255) + 0.587 * Double((c >> 8) & 255) + 0.114 * Double(c & 255)
  }

  private func colorDistance(_ a: UInt32, _ b: UInt32) -> Double {
    let r = Double(Int((a >> 16) & 255) - Int((b >> 16) & 255))
    let g = Double(Int((a >> 8) & 255) - Int((b >> 8) & 255))
    let bl = Double(Int(a & 255) - Int(b & 255))
    return sqrt(r * r + g * g + bl * bl) / 441.6729559
  }

  private func encodeJPEG(_ pixels: [UInt32], width: Int, height: Int, quality: CGFloat) throws -> Data {
    let rgba = UnsafeMutablePointer<UInt8>.allocate(capacity: pixels.count * 4)
    defer { rgba.deallocate() }
    rgba.initialize(repeating: 255, count: pixels.count * 4)
    for i in pixels.indices {
      rgba[i * 4] = UInt8((pixels[i] >> 16) & 255)
      rgba[i * 4 + 1] = UInt8((pixels[i] >> 8) & 255)
      rgba[i * 4 + 2] = UInt8(pixels[i] & 255)
    }
    guard let ctx = CGContext(
      data: rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ), let image = ctx.makeImage() else {
      throw failure("Não foi possível compor o JPEG.")
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
      throw failure("Não foi possível criar o JPEG.")
    }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw failure("Falha ao codificar o JPEG.")
    }
    return data as Data
  }

  private func encodeGrayPNG(_ values: [UInt8], width: Int, height: Int) throws -> Data {
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: values.count)
    defer { bytes.deallocate() }
    bytes.initialize(from: values, count: values.count)
    guard let ctx = CGContext(
      data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ), let image = ctx.makeImage() else {
      throw failure("Não foi possível criar o mapa PNG.")
    }
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      throw failure("Não foi possível criar PNG.")
    }
    CGImageDestinationAddImage(dst, image, nil)
    guard CGImageDestinationFinalize(dst) else {
      throw failure("Falha ao codificar PNG.")
    }
    return data as Data
  }

  private func injectGPano(into jpeg: Data, output: URL, width: Int, height: Int) throws {
    let xml = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:GPano=\"http://ns.google.com/photos/1.0/panorama/\" GPano:UsePanoramaViewer=\"True\" GPano:ProjectionType=\"equirectangular\" GPano:FullPanoWidthPixels=\"\(width)\" GPano:FullPanoHeightPixels=\"\(height)\" GPano:CroppedAreaImageWidthPixels=\"\(width)\" GPano:CroppedAreaImageHeightPixels=\"\(height)\" GPano:CroppedAreaLeftPixels=\"0\" GPano:CroppedAreaTopPixels=\"0\" /></rdf:RDF></x:xmpmeta>"
    var payload = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
    payload.append(contentsOf: Data(xml.utf8))
    let length = payload.count + 2
    guard length < 65536, jpeg.count > 2 else { throw failure("Metadados GPano excedem o limite JPEG.") }
    var result = Data([0xff, 0xd8, 0xff, 0xe1, UInt8((length >> 8) & 255), UInt8(length & 255)])
    result.append(contentsOf: payload)
    result.append(contentsOf: jpeg.dropFirst(2))
    try result.write(to: output, options: .atomic)
  }
}
