import Foundation

// MARK: - Auto Roto Quality, Direction & Edge Refinement Models

/// Processing quality preset for Apple Vision Auto Roto Tracking.
/// Automatically adapts working resolution under high thermal states on iPhone 16 Pro Max.
public enum AutoRotoQuality: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case fast
    case balanced
    case highQuality

    public var id: String { rawValue }

    public var arabicLabel: String {
        switch self {
        case .fast: return "سريع"
        case .balanced: return "متوازن"
        case .highQuality: return "جودة عالية"
        }
    }

    public var baseMaxSide: UInt32 {
        switch self {
        case .fast: return 384
        case .balanced: return 576
        case .highQuality: return 896
        }
    }

    public var usesOpticalFlow: Bool {
        switch self {
        case .fast: return false
        case .balanced, .highQuality: return true
        }
    }

    public var rustQualityEnum: Int {
        self == .highQuality ? 1 : 0
    }

    /// Scales working resolution down cleanly when `ProcessInfo.ThermalState` rises
    /// (`0 = nominal`, `1 = fair`, `2 = serious`, `3 = critical`) to protect battery and thermals.
    public func effectiveMaxSide(thermalLevel: Int) -> UInt32 {
        switch thermalLevel {
        case ...0: return baseMaxSide
        case 1: return max(320, UInt32(Double(baseMaxSide) * 0.85))
        case 2: return max(256, UInt32(Double(baseMaxSide) * 0.65))
        default: return max(224, UInt32(Double(baseMaxSide) * 0.50))
        }
    }

    /// Inter-frame pacing delay in milliseconds when device thermal state is elevated.
    public func thermalPaceDelayMs(thermalLevel: Int) -> UInt64 {
        switch thermalLevel {
        case ...0: return 0
        case 1: return 4
        case 2: return 18
        default: return 45
        }
    }
}

public enum AutoRotoDirection: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case forward
    case backward
    case bidirectional

    public var id: String { rawValue }

    public var rustDirectionName: String {
        switch self {
        case .forward: return "forward"
        case .backward: return "backward"
        case .bidirectional: return "both"
        }
    }

    public var arabicLabel: String {
        switch self {
        case .forward: return "للأمام →"
        case .backward: return "← للخلف"
        case .bidirectional: return "↔ بالاتجاهين"
        }
    }
}

/// Real edge refinement settings mapped 1:1 to Rust `ec.matte.rotobrush` parameters.
public struct EdgeRefinementSettings: Codable, Equatable, Hashable, Sendable {
    public var feather: Double
    public var contrast: Double
    public var shiftEdge: Double
    /// Temporal edge stabilization (`rotoBrushMatte/reduceChatter` & `refineEdgeMatte/reduceChatter`).
    public var reduceChatter: Double
    /// Hair / fine-detail adaptive smoothing (`refineEdgeMatte/smooth`).
    public var refineSmooth: Double
    public var refineFeather: Double
    /// Background spill & edge halo removal (`refineEdgeMatte/decontaminateEdgeColors`).
    public var decontaminateColors: Bool
    public var decontaminationAmount: Double
    public var decontaminationRadius: Double
    /// Adaptive boundary band radius (in matte grid pixels) for hair & fine-detail matting.
    public var adaptiveBandRadius: Int
    /// Temporal matte stabilizer strength (`0.0` off .. `0.65` strong).
    public var temporalEdgeStabilization: Double

    public init(
        feather: Double = 2.0,
        contrast: Double = 10.0,
        shiftEdge: Double = 0.0,
        reduceChatter: Double = 35.0,
        refineSmooth: Double = 1.5,
        refineFeather: Double = 1.5,
        decontaminateColors: Bool = true,
        decontaminationAmount: Double = 85.0,
        decontaminationRadius: Double = 3.0,
        adaptiveBandRadius: Int = 3,
        temporalEdgeStabilization: Double = 0.30
    ) {
        self.feather = feather
        self.contrast = contrast
        self.shiftEdge = shiftEdge
        self.reduceChatter = reduceChatter
        self.refineSmooth = refineSmooth
        self.refineFeather = refineFeather
        self.decontaminateColors = decontaminateColors
        self.decontaminationAmount = decontaminationAmount
        self.decontaminationRadius = decontaminationRadius
        self.adaptiveBandRadius = adaptiveBandRadius
        self.temporalEdgeStabilization = temporalEdgeStabilization
    }
}

// MARK: - Normalized Geometry & Tracking Telemetry

/// Axis-aligned bounding box in normalized top-left layer space `[0, 1] x [0, 1]`.
public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { width * height }
    public var center: Vec2D { Vec2D(x + width * 0.5, y + height * 0.5) }

    public func contains(_ pt: Vec2D) -> Bool {
        pt.x >= minX && pt.x <= maxX && pt.y >= minY && pt.y <= maxY
    }

    public func iou(with other: NormalizedRect) -> Double {
        let ix0 = max(minX, other.minX)
        let iy0 = max(minY, other.minY)
        let ix1 = min(maxX, other.maxX)
        let iy1 = min(maxY, other.maxY)
        let inter = max(0.0, ix1 - ix0) * max(0.0, iy1 - iy0)
        let union = area + other.area - inter
        return union > 1e-9 ? inter / union : 0.0
    }

    public func clamped() -> NormalizedRect {
        let x0 = min(max(x, 0.0), 1.0)
        let y0 = min(max(y, 0.0), 1.0)
        let x1 = min(max(maxX, x0), 1.0)
        let y1 = min(max(maxY, y0), 1.0)
        return NormalizedRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

public struct ManualCorrectionStroke: Codable, Equatable, Hashable, Sendable {
    public var frame: Int
    public var isForeground: Bool
    /// Normalized points in `[0, 1] x [0, 1]` layer space.
    public var normalizedPoints: [Vec2D]
    /// Radius as a fraction of the layer's shortest side.
    public var normalizedRadius: Double

    public init(frame: Int, isForeground: Bool, normalizedPoints: [Vec2D], normalizedRadius: Double) {
        self.frame = frame
        self.isForeground = isForeground
        self.normalizedPoints = normalizedPoints
        self.normalizedRadius = max(0.002, normalizedRadius)
    }
}

public struct TrackedFrameMetrics: Codable, Equatable, Hashable, Sendable {
    public var frame: Int
    public var confidence: Double
    public var iouWithPrior: Double
    public var isOccluded: Bool
    public var isUserCorrected: Bool
    public var boundingBox: NormalizedRect?
    public var centroid: Vec2D?
    public var areaFraction: Double

    public init(
        frame: Int,
        confidence: Double,
        iouWithPrior: Double = 1.0,
        isOccluded: Bool = false,
        isUserCorrected: Bool = false,
        boundingBox: NormalizedRect? = nil,
        centroid: Vec2D? = nil,
        areaFraction: Double = 0.0
    ) {
        self.frame = frame
        self.confidence = min(max(confidence, 0.0), 1.0)
        self.iouWithPrior = min(max(iouWithPrior, 0.0), 1.0)
        self.isOccluded = isOccluded
        self.isUserCorrected = isUserCorrected
        self.boundingBox = boundingBox
        self.centroid = centroid
        self.areaFraction = max(0.0, areaFraction)
    }
}

public struct TrackingConfidenceSummary: Equatable, Sendable {
    public let totalFrames: Int
    public let occludedFrames: Int
    public let lowConfidenceFrames: Int
    public let userCorrectedFrames: Int
    public let averageConfidence: Double
    public let minimumConfidence: Double
    public let warningFrames: [Int]

    public var hasLostTrackingWarning: Bool {
        occludedFrames > 0 || lowConfidenceFrames > 0
    }

    public static func compute(from metrics: [Int: TrackedFrameMetrics], lowConfidenceThreshold: Double = 0.45) -> TrackingConfidenceSummary {
        guard !metrics.isEmpty else {
            return TrackingConfidenceSummary(
                totalFrames: 0,
                occludedFrames: 0,
                lowConfidenceFrames: 0,
                userCorrectedFrames: 0,
                averageConfidence: 0.0,
                minimumConfidence: 0.0,
                warningFrames: []
            )
        }
        let sorted = metrics.values.sorted { $0.frame < $1.frame }
        var sumConf = 0.0
        var minConf = 1.0
        var occ = 0
        var low = 0
        var corrected = 0
        var warnings: [Int] = []

        for m in sorted {
            sumConf += m.confidence
            minConf = min(minConf, m.confidence)
            if m.isOccluded { occ += 1 }
            if m.confidence < lowConfidenceThreshold { low += 1 }
            if m.isUserCorrected { corrected += 1 }
            if m.isOccluded || m.confidence < lowConfidenceThreshold {
                warnings.append(m.frame)
            }
        }
        return TrackingConfidenceSummary(
            totalFrames: sorted.count,
            occludedFrames: occ,
            lowConfidenceFrames: low,
            userCorrectedFrames: corrected,
            averageConfidence: sumConf / Double(sorted.count),
            minimumConfidence: minConf,
            warningFrames: warnings
        )
    }
}

// MARK: - Matte Geometry, Matching, Manual Correction & Edge Stabilization

public struct VisionInstanceMatch: Equatable, Sendable {
    public let candidateIndex: Int?
    public let confidence: Double
    public let iouWithPrior: Double
    public let isOccluded: Bool
}

public enum MatteGeometry {
    /// Computes binary Intersection-over-Union (IoU) between two equal-sized `UInt8` alpha mattes.
    public static func computeIoU(predicted: [UInt8], groundTruth: [UInt8], threshold: UInt8 = 128) -> Double {
        let n = min(predicted.count, groundTruth.count)
        guard n > 0 else { return 0.0 }
        var inter = 0
        var union = 0
        for i in 0..<n {
            let a = predicted[i] >= threshold
            let b = groundTruth[i] >= threshold
            if a && b { inter += 1 }
            if a || b { union += 1 }
        }
        return union > 0 ? Double(inter) / Double(union) : 1.0
    }

    /// Computes Dice similarity coefficient (`2 * TP / (2 * TP + FP + FN)`).
    public static func computeDice(predicted: [UInt8], groundTruth: [UInt8], threshold: UInt8 = 128) -> Double {
        let n = min(predicted.count, groundTruth.count)
        guard n > 0 else { return 0.0 }
        var tp = 0
        var sumA = 0
        var sumB = 0
        for i in 0..<n {
            let a = predicted[i] >= threshold
            let b = groundTruth[i] >= threshold
            if a { sumA += 1 }
            if b { sumB += 1 }
            if a && b { tp += 1 }
        }
        let denom = sumA + sumB
        return denom > 0 ? Double(2 * tp) / Double(denom) : 1.0
    }

    /// Computes Boundary F1 score within `tolerancePx` pixels to validate true matte edge accuracy.
    public static func computeBoundaryF1(
        predicted: [UInt8],
        groundTruth: [UInt8],
        width: Int,
        height: Int,
        tolerancePx: Int = 2,
        threshold: UInt8 = 128
    ) -> Double {
        guard width > 2, height > 2, predicted.count == width * height, groundTruth.count == width * height else {
            return 0.0
        }
        func boundaryMask(_ m: [UInt8]) -> [Bool] {
            var b = Array(repeating: false, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let fg = m[y * width + x] >= threshold
                    if !fg { continue }
                    let onBorder = x == 0 || y == 0 || x == width - 1 || y == height - 1
                    let touchesBg = onBorder
                        || m[y * width + (x - 1)] < threshold
                        || m[y * width + (x + 1)] < threshold
                        || m[(y - 1) * width + x] < threshold
                        || m[(y + 1) * width + x] < threshold
                    if touchesBg { b[y * width + x] = true }
                }
            }
            return b
        }

        let bPred = boundaryMask(predicted)
        let bGT = boundaryMask(groundTruth)
        let r = max(0, tolerancePx)

        func hasNearby(_ target: [Bool], x: Int, y: Int) -> Bool {
            let y0 = max(0, y - r)
            let y1 = min(height - 1, y + r)
            let x0 = max(0, x - r)
            let x1 = min(width - 1, x + r)
            for ny in y0...y1 {
                for nx in x0...x1 {
                    if target[ny * width + nx] { return true }
                }
            }
            return false
        }

        var predTotal = 0
        var predMatched = 0
        var gtTotal = 0
        var gtMatched = 0
        for y in 0..<height {
            for x in 0..<width {
                let idx = y * width + x
                if bPred[idx] {
                    predTotal += 1
                    if hasNearby(bGT, x: x, y: y) { predMatched += 1 }
                }
                if bGT[idx] {
                    gtTotal += 1
                    if hasNearby(bPred, x: x, y: y) { gtMatched += 1 }
                }
            }
        }
        if predTotal == 0 && gtTotal == 0 { return 1.0 }
        if predTotal == 0 || gtTotal == 0 { return 0.0 }
        let precision = Double(predMatched) / Double(predTotal)
        let recall = Double(gtMatched) / Double(gtTotal)
        return (precision + recall) > 1e-9 ? (2.0 * precision * recall) / (precision + recall) : 0.0
    }

    /// Computes normalized bounding box, normalized centroid, and foreground area fraction.
    public static func computeBoundingBoxAndCentroid(
        matte: [UInt8],
        width: Int,
        height: Int,
        threshold: UInt8 = 128
    ) -> (box: NormalizedRect, centroid: Vec2D, areaFraction: Double)? {
        guard width > 0, height > 0, matte.count == width * height else { return nil }
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var sumX = 0.0
        var sumY = 0.0
        var count = 0

        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                if matte[row + x] >= threshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    sumX += Double(x) + 0.5
                    sumY += Double(y) + 0.5
                    count += 1
                }
            }
        }
        guard count > 0, maxX >= minX, maxY >= minY else { return nil }
        let wf = Double(width)
        let hf = Double(height)
        let box = NormalizedRect(
            x: Double(minX) / wf,
            y: Double(minY) / hf,
            width: Double(maxX - minX + 1) / wf,
            height: Double(maxY - minY + 1) / hf
        )
        let centroid = Vec2D((sumX / Double(count)) / wf, (sumY / Double(count)) / hf)
        let frac = Double(count) / Double(width * height)
        return (box, centroid, frac)
    }

    /// Applies a manual Foreground (+) or Background (-) correction brush stroke directly to a matte.
    public static func applyManualStrokeCorrection(
        matte: inout [UInt8],
        width: Int,
        height: Int,
        stroke: ManualCorrectionStroke
    ) {
        guard width > 0, height > 0, matte.count == width * height, !stroke.normalizedPoints.isEmpty else { return }
        let rPx = max(1.5, stroke.normalizedRadius * Double(min(width, height)))
        let innerR = rPx * 0.72

        func stamp(cx: Double, cy: Double) {
            let x0 = max(0, Int(floor(cx - rPx)))
            let x1 = min(width - 1, Int(ceil(cx + rPx)))
            let y0 = max(0, Int(floor(cy - rPx)))
            let y1 = min(height - 1, Int(ceil(cy + rPx)))
            guard x0 <= x1 && y0 <= y1 else { return }
            for y in y0...y1 {
                let dy = (Double(y) + 0.5) - cy
                let row = y * width
                for x in x0...x1 {
                    let dx = (Double(x) + 0.5) - cx
                    let d = hypot(dx, dy)
                    guard d <= rPx else { continue }
                    let weight = d <= innerR ? 1.0 : max(0.0, 1.0 - (d - innerR) / max(0.5, rPx - innerR))
                    let cur = Double(matte[row + x]) / 255.0
                    let target = stroke.isForeground ? 1.0 : 0.0
                    let blended = stroke.isForeground ? max(cur, weight) : min(cur, 1.0 - weight)
                    let finalVal = cur * (1.0 - weight) + target * weight
                    let chosen = stroke.isForeground ? max(blended, finalVal) : min(blended, finalVal)
                    matte[row + x] = UInt8(min(255, max(0, Int((chosen * 255.0).rounded()))))
                }
            }
        }

        let pxPts = stroke.normalizedPoints.map { Vec2D($0.x * Double(width), $0.y * Double(height)) }
        if pxPts.count == 1 {
            stamp(cx: pxPts[0].x, cy: pxPts[0].y)
            return
        }
        for i in 0..<(pxPts.count - 1) {
            let a = pxPts[i]
            let b = pxPts[i + 1]
            let dist = a.distance(to: b)
            let steps = max(1, Int(ceil(dist / max(1.0, rPx * 0.35))))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                stamp(cx: a.x + (b.x - a.x) * t, cy: a.y + (b.y - a.y) * t)
            }
        }
    }

    /// Generates an adaptive boundary refinement band (`0` or `255`) around hair and subject edges
    /// so Rust guided-filter matting and edge color decontamination preserve fine detail.
    public static func generateAdaptiveRefineBand(matte: [UInt8], width: Int, height: Int, bandRadius: Int) -> [UInt8] {
        guard width > 2, height > 2, matte.count == width * height, bandRadius > 0 else {
            return Array(repeating: 0, count: max(0, width * height))
        }
        let r = min(bandRadius, 8)
        var band = Array(repeating: UInt8(0), count: width * height)
        for y in 0..<height {
            let y0 = max(0, y - r)
            let y1 = min(height - 1, y + r)
            for x in 0..<width {
                let idx = y * width + x
                let v = matte[idx]
                if v > 12 && v < 243 {
                    band[idx] = 255
                    continue
                }
                let isFg = v >= 128
                let x0 = max(0, x - r)
                let x1 = min(width - 1, x + r)
                var touchesOpposite = false
                outer: for ny in y0...y1 {
                    let row = ny * width
                    for nx in x0...x1 {
                        if (matte[row + nx] >= 128) != isFg {
                            touchesOpposite = true
                            break outer
                        }
                    }
                }
                if touchesOpposite { band[idx] = 255 }
            }
        }
        return band
    }

    /// IoU-gated temporal edge stabilization: smooths micro edge chatter across frames
    /// while automatically reducing blending when fast motion occurs to prevent motion ghosting.
    public static func temporalStabilizeEdge(
        current: [UInt8],
        previous: [UInt8],
        strength: Double
    ) -> [UInt8] {
        let clampedStrength = min(max(strength, 0.0), 0.65)
        guard clampedStrength > 0.01, current.count == previous.count, !current.isEmpty else {
            return current
        }
        let iou = computeIoU(predicted: current, groundTruth: previous)
        // Gate off temporal blending during rapid displacement / scene cuts so fast subjects never ghost
        guard iou >= 0.55 else { return current }
        let adaptiveAlpha = clampedStrength * min(1.0, (iou - 0.55) / 0.35)
        var out = current
        for i in 0..<current.count {
            let c = current[i]
            let p = previous[i]
            // Stabilize only edge / disagreement pixels, leaving solid interior & exterior untouched
            if abs(Int(c) - Int(p)) > 0 && (c > 8 || p > 8) && (c < 248 || p < 248 || abs(Int(c) - Int(p)) > 20) {
                let v = Double(c) * (1.0 - adaptiveAlpha) + Double(p) * adaptiveAlpha
                out[i] = UInt8(min(255, max(0, Int(v.rounded()))))
            }
        }
        return out
    }

    /// Selects the matching Apple Vision foreground instance across frames by combining
    /// prior-matte IoU, tracked bounding-box IoU, centroid proximity, and area continuity.
    /// Explicitly detects full occlusion (`isOccluded == true`) instead of jumping to a distractor.
    public static func selectBestVisionInstance(
        candidates: [[UInt8]],
        priorMatte: [UInt8]?,
        targetBox: NormalizedRect?,
        targetPoint: Vec2D?,
        expectedAreaFraction: Double?,
        width: Int,
        height: Int
    ) -> VisionInstanceMatch {
        guard !candidates.isEmpty, width > 0, height > 0 else {
            return VisionInstanceMatch(candidateIndex: nil, confidence: 0.0, iouWithPrior: 0.0, isOccluded: true)
        }

        // Initial tap-to-select mode: pick instance containing tapped point (or nearest centroid)
        if let pt = targetPoint, priorMatte == nil {
            let px = min(width - 1, max(0, Int((pt.x * Double(width)).rounded())))
            let py = min(height - 1, max(0, Int((pt.y * Double(height)).rounded())))
            let pIdx = py * width + px

            var containing: [(idx: Int, area: Double)] = []
            for (i, cand) in candidates.enumerated() where cand.count == width * height {
                if cand[pIdx] >= 96, let stats = computeBoundingBoxAndCentroid(matte: cand, width: width, height: height) {
                    containing.append((i, stats.areaFraction))
                }
            }
            // Prefer the tightest instance covering the tapped point (handles nested objects!)
            if let tightest = containing.min(by: { $0.area < $1.area }) {
                return VisionInstanceMatch(candidateIndex: tightest.idx, confidence: 0.96, iouWithPrior: 1.0, isOccluded: false)
            }

            // Fallback: nearest instance centroid within reasonable reach
            var bestIdx: Int?
            var bestDist = 0.25
            for (i, cand) in candidates.enumerated() where cand.count == width * height {
                if let stats = computeBoundingBoxAndCentroid(matte: cand, width: width, height: height) {
                    let d = stats.centroid.distance(to: pt)
                    if d < bestDist {
                        bestDist = d
                        bestIdx = i
                    }
                }
            }
            if let bestIdx {
                let conf = max(0.45, 1.0 - bestDist * 2.0)
                return VisionInstanceMatch(candidateIndex: bestIdx, confidence: conf, iouWithPrior: 1.0, isOccluded: false)
            }
            return VisionInstanceMatch(candidateIndex: nil, confidence: 0.0, iouWithPrior: 0.0, isOccluded: true)
        }

        // Temporal tracking mode: match candidates against warped prior matte + Vision tracked box
        var bestIdx: Int?
        var bestScore = 0.0
        var bestIoU = 0.0

        for (i, cand) in candidates.enumerated() where cand.count == width * height {
            guard let stats = computeBoundingBoxAndCentroid(matte: cand, width: width, height: height) else { continue }
            let maskIoU = priorMatte.map { computeIoU(predicted: cand, groundTruth: $0) } ?? 0.0
            let boxIoU = targetBox.map { stats.box.iou(with: $0) } ?? 0.0
            let centroidScore: Double = {
                if let tb = targetBox {
                    return max(0.0, 1.0 - stats.centroid.distance(to: tb.center) * 2.5)
                }
                return 0.5
            }()
            let areaScore: Double = {
                if let exp = expectedAreaFraction, exp > 1e-5 {
                    let r = stats.areaFraction / exp
                    return min(r, 1.0 / max(1e-4, r))
                }
                return 0.8
            }()

            let combined: Double
            if priorMatte != nil && targetBox != nil {
                combined = maskIoU * 0.50 + boxIoU * 0.25 + centroidScore * 0.15 + areaScore * 0.10
            } else if priorMatte != nil {
                combined = maskIoU * 0.70 + areaScore * 0.30
            } else {
                combined = boxIoU * 0.55 + centroidScore * 0.25 + areaScore * 0.20
            }

            if combined > bestScore {
                bestScore = combined
                bestIdx = i
                bestIoU = maskIoU
            }
        }

        // Anti-drift / occlusion gate: reject weak distractor matches as occluded
        if bestScore < 0.16 {
            return VisionInstanceMatch(candidateIndex: nil, confidence: bestScore, iouWithPrior: bestIoU, isOccluded: true)
        }
        return VisionInstanceMatch(
            candidateIndex: bestIdx,
            confidence: min(1.0, max(0.15, bestScore)),
            iouWithPrior: bestIoU,
            isOccluded: false
        )
    }
}
