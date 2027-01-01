import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// Parsed metadata returned by Rust `ec_roto_layer_info`.
struct RotoLayerInfoPayload: Decodable {
    let layer: UInt64
    let size: [Double]
    let grid: [Int]
    let fps: Double
    let frameLimits: [Int]
    let currentFrame: Int
    let effectUid: UInt64?
    let frozen: Bool
    let span: [Int]?
    let trackedFrames: [String: RotoFrameTrustPayload]?
}

struct RotoFrameTrustPayload: Decodable {
    let confidence: Double
    let occluded: Bool
}

/// Cached per-frame matte held in memory for fast timeline scrubbing, manual brush refinement,
/// and bidirectional re-tracking without re-running Vision on unchanged anchor frames.
struct CachedRotoFrame {
    let width: Int
    let height: Int
    var matte: [UInt8]
    var metrics: TrackedFrameMetrics
}

/// Professional Apple Vision Automatic Roto Tracking & Temporal Refinement controller.
///
/// Combines:
/// - `VNGenerateForegroundInstanceMaskRequest` (iOS 17+ Neural Engine foreground instance segmentation)
/// - `VNTrackObjectRequest` (`VNSequenceRequestHandler`) for bounding-box motion & scale tracking
/// - `VNGenerateOpticalFlowRequest` for dense pixel-motion warping across rotation/deformation
/// - `MatteGeometry` IoU/confidence/occlusion matching, temporal edge stabilization, and manual FG/BG anchor correction
/// - Direct injection into EffectCraft's native Rust `ec.matte.rotobrush` `TrackCache` so Metal/CPU
///   Refine Edge matting, Reduce Chatter, Color Decontamination, `.ecproj` persistence, and MP4 export stay 100% unified.
@MainActor
final class VisionAutoRotoTracker: ObservableObject {
    @Published var quality: AutoRotoQuality = .balanced
    @Published var edgeSettings: EdgeRefinementSettings = EdgeRefinementSettings()
    @Published var frameSpanRadius: Int = 30

    @Published var isTracking: Bool = false
    @Published var progress: Double = 0.0
    @Published var progressLabel: String = ""
    @Published var lastEngineBackend: String = "Apple Vision"

    @Published var activeLayerId: UInt64?
    @Published var activeAnchorFrame: Int?
    @Published var lastSeedPointLayer: Vec2D?
    @Published var frameMetrics: [Int: TrackedFrameMetrics] = [:]
    @Published var userCorrections: [Int: [ManualCorrectionStroke]] = [:]

    /// Bounded in-memory matte cache (LRU-evicted if frame count exceeds limit to stay iOS Jetsam-safe).
    private var matteCache: [Int: CachedRotoFrame] = [:]
    private var matteCacheOrder: [Int] = []
    private let maxCachedFrames: Int = 240

    private var activeTask: Task<Void, Never>?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    var confidenceSummary: TrackingConfidenceSummary {
        TrackingConfidenceSummary.compute(from: frameMetrics)
    }

    func metrics(for frame: Int) -> TrackedFrameMetrics? {
        frameMetrics[frame]
    }

    func cancelTracking() {
        activeTask?.cancel()
        activeTask = nil
        isTracking = false
        progressLabel = "تم إيقاف التتبع"
    }

    func resetTrackingState(for layerId: UInt64?) {
        cancelTracking()
        activeLayerId = layerId
        activeAnchorFrame = nil
        lastSeedPointLayer = nil
        frameMetrics.removeAll()
        userCorrections.removeAll()
        matteCache.removeAll()
        matteCacheOrder.removeAll()
        progress = 0.0
        progressLabel = ""
    }

    /// Syncs saved per-frame confidence & occlusion telemetry from Rust `ec_roto_layer_info`
    /// (for example immediately after reopening a saved `.ecproj` project).
    func syncFromEngine(engine: EffectCraftEngine, layerId: UInt64) async {
        guard let info = await engine.fetchRotoLayerInfo(layerId: layerId) else { return }
        if activeLayerId != layerId {
            frameMetrics.removeAll()
            matteCache.removeAll()
            matteCacheOrder.removeAll()
            userCorrections.removeAll()
            activeLayerId = layerId
        }
        if let tracked = info.trackedFrames {
            for (k, v) in tracked {
                guard let f = Int(k) else { continue }
                if var existing = frameMetrics[f] {
                    existing.confidence = v.confidence
                    existing.isOccluded = v.occluded
                    frameMetrics[f] = existing
                } else {
                    frameMetrics[f] = TrackedFrameMetrics(
                        frame: f,
                        confidence: v.confidence,
                        iouWithPrior: v.confidence,
                        isOccluded: v.occluded
                    )
                }
            }
        }
    }

    // MARK: - 1. Tap-to-Select Object directly on Video Preview (Apple Vision + Fallback)

    func selectObjectOnPreview(
        engine: EffectCraftEngine,
        layerId: UInt64,
        layerPoint: Vec2D
    ) async {
        guard !isTracking else { return }
        guard let info = await engine.fetchRotoLayerInfo(layerId: layerId) else {
            engine.errorMessage = "اختر طبقة فيديو أو صورة أو لون صلب لاستخدام التحديد التلقائي"
            return
        }

        let lw = max(1.0, info.size.first ?? 1080.0)
        let lh = max(1.0, info.size.count > 1 ? info.size[1] : 1920.0)
        let normPt = Vec2D(
            min(max(layerPoint.x / lw, 0.0), 1.0),
            min(max(layerPoint.y / lh, 0.0), 1.0)
        )
        let frame = info.currentFrame
        let thermal = currentThermalLevel()
        let maxSide = quality.effectiveMaxSide(thermalLevel: thermal)

        isTracking = true
        progress = 0.2
        progressLabel = "تحليل العنصر عبر Apple Vision..."
        defer { isTracking = false }

        if activeLayerId != layerId {
            resetTrackingState(for: layerId)
            isTracking = true
        }
        activeAnchorFrame = frame
        lastSeedPointLayer = layerPoint

        guard let sourceCG = await engine.renderLayerSourceFrame(layerId: layerId, frameIndex: frame, maxSide: maxSide) else {
            engine.errorMessage = "تعذّر استخراج إطار الطبقة للتحليل"
            return
        }

        let w = sourceCG.width
        let h = sourceCG.height

        // Run real Apple Vision VNGenerateForegroundInstanceMaskRequest
        let visionCandidates = await Task.detached(priority: .userInitiated) {
            Self.extractVisionForegroundInstances(from: sourceCG)
        }.value

        let match = MatteGeometry.selectBestVisionInstance(
            candidates: visionCandidates,
            priorMatte: nil,
            targetBox: nil,
            targetPoint: normPt,
            expectedAreaFraction: nil,
            width: w,
            height: h
        )

        if let bestIdx = match.candidateIndex {
            lastEngineBackend = "Apple Vision (Neural Engine)"
            let chosenMatte = visionCandidates[bestIdx]
            let stats = MatteGeometry.computeBoundingBoxAndCentroid(matte: chosenMatte, width: w, height: h)
            let metrics = TrackedFrameMetrics(
                frame: frame,
                confidence: match.confidence,
                iouWithPrior: 1.0,
                isOccluded: false,
                isUserCorrected: false,
                boundingBox: stats?.box,
                centroid: stats?.centroid,
                areaFraction: stats?.areaFraction ?? 0.0
            )
            storeCachedFrame(frame: frame, width: w, height: h, matte: chosenMatte, metrics: metrics)

            let band = MatteGeometry.generateAdaptiveRefineBand(
                matte: chosenMatte,
                width: w,
                height: h,
                bandRadius: edgeSettings.adaptiveBandRadius
            )
            let ok = await engine.applyTrackedRotoMattes(
                layerId: layerId,
                width: w,
                height: h,
                baseFrame: frame,
                spanStart: frame,
                spanEnd: frame,
                seedPoint: layerPoint.array,
                replaceAll: false,
                frames: [
                    (frame: frame, matte: chosenMatte, refine: band, confidence: metrics.confidence, occluded: false)
                ]
            )
            if ok {
                await applyEdgeRefinementToEngine(engine: engine, layerId: layerId)
                progress = 1.0
                progressLabel = "تم تحديد العنصر تلقائياً (\(Int(metrics.confidence * 100))%)"
                engine.statusMessage = "تم عزل العنصر عبر Apple Vision — اضغط «تتبع» للمتابعة عبر الفيديو"
            }
        } else {
            // Honest fallback for non-photographic synthetic graphics / solids where Vision has no semantic foreground instance
            lastEngineBackend = "Color + Motion Tracker (Fallback)"
            let ok = await engine.runRustAutoRotoTrack(
                layerId: layerId,
                point: layerPoint.array,
                frame: frame,
                startFrame: frame,
                endFrame: frame,
                direction: "both"
            )
            if ok {
                await applyEdgeRefinementToEngine(engine: engine, layerId: layerId)
                await syncFromEngine(engine: engine, layerId: layerId)
                progress = 1.0
                progressLabel = "تم التحديد بالمحرك اللوني (عنصر جرافيكي)"
                engine.statusMessage = "تم تحديد العنصر (لم يكتشف Vision كائناً فوتوغرافياً فتم استخدام التتبع اللوني)"
            }
        }
    }

    // MARK: - 2. Bidirectional Temporal Video Object Tracking (Forward / Backward / Both)

    func trackAcrossFrames(
        engine: EffectCraftEngine,
        layerId: UInt64,
        direction: AutoRotoDirection,
        fullLayer: Bool = false
    ) {
        cancelTracking()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.performTracking(engine: engine, layerId: layerId, direction: direction, fullLayer: fullLayer)
        }
    }

    private func performTracking(
        engine: EffectCraftEngine,
        layerId: UInt64,
        direction: AutoRotoDirection,
        fullLayer: Bool
    ) async {
        guard let info = await engine.fetchRotoLayerInfo(layerId: layerId) else {
            engine.errorMessage = "لا توجد طبقة صالحة للتتبع"
            return
        }
        let lo = info.frameLimits.first ?? 0
        let hi = info.frameLimits.count > 1 ? info.frameLimits[1] : lo
        let anchorFrame = min(max(activeAnchorFrame ?? info.currentFrame, lo), hi)

        let spanStart = fullLayer ? lo : max(lo, anchorFrame - frameSpanRadius)
        let spanEnd = fullLayer ? hi : min(hi, anchorFrame + frameSpanRadius)

        // If we don't have a cached anchor matte yet, try selecting via seed point or Rust fallback
        if matteCache[anchorFrame] == nil {
            if let seed = lastSeedPointLayer {
                await selectObjectOnPreview(engine: engine, layerId: layerId, layerPoint: seed)
            } else {
                let center = Vec2D((info.size.first ?? 1080) * 0.5, (info.size.count > 1 ? info.size[1] : 1920) * 0.5)
                await selectObjectOnPreview(engine: engine, layerId: layerId, layerPoint: center)
            }
        }

        // If Vision didn't cache an anchor matte (e.g. non-photographic graphic), delegate cleanly to Rust tracker
        guard let anchorEntry = matteCache[anchorFrame] else {
            isTracking = true
            progress = 0.25
            progressLabel = "جاري التتبع الزمني..."
            let seed = lastSeedPointLayer ?? Vec2D((info.size.first ?? 1080) * 0.5, (info.size.count > 1 ? info.size[1] : 1920) * 0.5)
            let ok = await engine.runRustAutoRotoTrack(
                layerId: layerId,
                point: seed.array,
                frame: anchorFrame,
                startFrame: spanStart,
                endFrame: spanEnd,
                direction: direction.rustDirectionName
            )
            if ok {
                await applyEdgeRefinementToEngine(engine: engine, layerId: layerId)
                await syncFromEngine(engine: engine, layerId: layerId)
                progress = 1.0
                progressLabel = "اكتمل التتبع"
            }
            isTracking = false
            return
        }

        isTracking = true
        progress = 0.02
        progressLabel = "بدء التتبع التلقائي (\(direction.arabicLabel))..."
        defer { isTracking = false }

        var passes: [[Int]] = []
        if (direction == .forward || direction == .bidirectional) && anchorFrame < spanEnd {
            passes.append(Array((anchorFrame + 1)...spanEnd))
        }
        if (direction == .backward || direction == .bidirectional) && anchorFrame > spanStart {
            passes.append(Array((spanStart..<anchorFrame).reversed()))
        }

        let totalSteps = max(1, passes.reduce(0) { $0 + $1.count })
        var completedSteps = 0

        let trackWidth = anchorEntry.width
        let trackHeight = anchorEntry.height
        let seedArr = (lastSeedPointLayer ?? Vec2D((info.size.first ?? 1080) * 0.5, (info.size.count > 1 ? info.size[1] : 1920) * 0.5)).array

        // Stream completed frames into Rust in compact batches so playback cache updates progressively & memory stays low
        var pendingBatch: [(frame: Int, matte: [UInt8], refine: [UInt8], confidence: Double, occluded: Bool)] = []
        func flushBatch(_ batch: inout [(frame: Int, matte: [UInt8], refine: [UInt8], confidence: Double, occluded: Bool)]) async {
            guard !batch.isEmpty else { return }
            let toSend = batch
            batch.removeAll(keepingCapacity: true)
            _ = await engine.applyTrackedRotoMattes(
                layerId: layerId,
                width: trackWidth,
                height: trackHeight,
                baseFrame: anchorFrame,
                spanStart: spanStart,
                spanEnd: spanEnd,
                seedPoint: seedArr,
                replaceAll: false,
                frames: toSend
            )
        }

        for sequence in passes {
            guard !Task.isCancelled else { break }
            let seqHandler = VNSequenceRequestHandler()
            var prevMatte = anchorEntry.matte
            var prevBox = anchorEntry.metrics.boundingBox
            var expectedArea = anchorEntry.metrics.areaFraction > 1e-4 ? anchorEntry.metrics.areaFraction : nil
            var prevCG = await engine.renderLayerSourceFrame(layerId: layerId, frameIndex: anchorFrame, maxSide: UInt32(max(trackWidth, trackHeight)))
            var occludedStreak = 0

            for f in sequence {
                if Task.isCancelled { break }

                // Thermal & battery awareness for iPhone 16 Pro Max
                let thermal = currentThermalLevel()
                let paceMs = quality.thermalPaceDelayMs(thermalLevel: thermal)
                if paceMs > 0 {
                    try? await Task.sleep(nanoseconds: paceMs * 1_000_000)
                }

                guard let curCG = await engine.renderLayerSourceFrame(
                    layerId: layerId,
                    frameIndex: f,
                    maxSide: UInt32(max(trackWidth, trackHeight))
                ) else {
                    completedSteps += 1
                    continue
                }

                let w = curCG.width
                let h = curCG.height

                // Respect and preserve previously user-corrected anchor frames!
                if let cached = matteCache[f], cached.metrics.isUserCorrected, cached.width == w, cached.height == h {
                    prevMatte = cached.matte
                    prevBox = cached.metrics.boundingBox
                    if cached.metrics.areaFraction > 1e-4 { expectedArea = cached.metrics.areaFraction }
                    prevCG = curCG
                    occludedStreak = 0
                    completedSteps += 1
                    progress = Double(completedSteps) / Double(totalSteps)
                    progressLabel = "فريم \(f) (محفوظ بتصحيحك اليدوي)"
                    continue
                }

                // Step A: Vision Object Tracking for bounding-box translation & scale prediction
                var predictedBox = prevBox
                if let box = prevBox {
                    let vnRect = CGRect(x: box.x, y: 1.0 - box.maxY, width: box.width, height: box.height)
                    let obs = VNDetectedObjectObservation(boundingBox: vnRect)
                    let trackReq = VNTrackObjectRequest(detectedObjectObservation: obs)
                    trackReq.trackingLevel = (quality == .highQuality) ? .accurate : .fast
                    try? seqHandler.perform([trackReq], on: curCG)
                    if let res = trackReq.results?.first as? VNDetectedObjectObservation, res.confidence > 0.25 {
                        let rb = res.boundingBox
                        predictedBox = NormalizedRect(
                            x: rb.origin.x,
                            y: 1.0 - (rb.origin.y + rb.height),
                            width: rb.width,
                            height: rb.height
                        ).clamped()
                    }
                }

                // Step B: Dense Optical Flow warping of prior matte (Balanced / High Quality)
                var warpedPrior = prevMatte
                if quality.usesOpticalFlow,
                   let pCG = prevCG,
                   prevMatte.count == w * h,
                   occludedStreak == 0
                {
                    let flowAcc: VNGenerateOpticalFlowRequest.ComputationAccuracy = (quality == .highQuality) ? .high : .medium
                    if let warped = await Task.detached(priority: .userInitiated, operation: {
                        Self.warpMatteWithOpticalFlow(priorMatte: prevMatte, from: pCG, to: curCG, width: w, height: h, accuracy: flowAcc)
                    }).value {
                        warpedPrior = warped
                    }
                }

                // Step C: Apple Vision Foreground Instance Segmentation on current frame
                let candidates = await Task.detached(priority: .userInitiated) {
                    Self.extractVisionForegroundInstances(from: curCG)
                }.value

                // When recovering from occlusion, relax prior mask and rely on appearance/box/area re-acquisition
                let priorForMatch: [UInt8]? = (occludedStreak > 0 || warpedPrior.count != w * h) ? nil : warpedPrior
                let match = MatteGeometry.selectBestVisionInstance(
                    candidates: candidates,
                    priorMatte: priorForMatch,
                    targetBox: predictedBox,
                    targetPoint: nil,
                    expectedAreaFraction: expectedArea,
                    width: w,
                    height: h
                )

                var frameMatte: [UInt8]
                let conf: Double
                let occluded: Bool

                if let idx = match.candidateIndex, !match.isOccluded {
                    var raw = candidates[idx]
                    // Apply any saved manual strokes on this frame
                    if let strokes = userCorrections[f] {
                        for st in strokes {
                            MatteGeometry.applyManualStrokeCorrection(matte: &raw, width: w, height: h, stroke: st)
                        }
                    }
                    // Temporal edge stabilization against previous frame (gated by IoU to avoid ghosting)
                    if occludedStreak == 0 && prevMatte.count == raw.count {
                        raw = MatteGeometry.temporalStabilizeEdge(
                            current: raw,
                            previous: prevMatte,
                            strength: edgeSettings.temporalEdgeStabilization
                        )
                    }
                    frameMatte = raw
                    conf = match.confidence
                    occluded = false
                    occludedStreak = 0
                } else {
                    // Subject temporarily occluded or lost — emit transparent matte & flag low-confidence warning
                    frameMatte = Array(repeating: UInt8(0), count: w * h)
                    conf = match.confidence
                    occluded = true
                    occludedStreak += 1
                }

                let stats = MatteGeometry.computeBoundingBoxAndCentroid(matte: frameMatte, width: w, height: h)
                let metrics = TrackedFrameMetrics(
                    frame: f,
                    confidence: conf,
                    iouWithPrior: match.iouWithPrior,
                    isOccluded: occluded,
                    isUserCorrected: !(userCorrections[f]?.isEmpty ?? true),
                    boundingBox: stats?.box,
                    centroid: stats?.centroid,
                    areaFraction: stats?.areaFraction ?? 0.0
                )
                storeCachedFrame(frame: f, width: w, height: h, matte: frameMatte, metrics: metrics)

                if !occluded {
                    prevMatte = frameMatte
                    prevBox = stats?.box ?? predictedBox
                    if let af = stats?.areaFraction, af > 1e-4 {
                        expectedArea = expectedArea.map { $0 * 0.85 + af * 0.15 } ?? af
                    }
                }
                prevCG = curCG

                let band = MatteGeometry.generateAdaptiveRefineBand(
                    matte: frameMatte,
                    width: w,
                    height: h,
                    bandRadius: edgeSettings.adaptiveBandRadius
                )
                pendingBatch.append((frame: f, matte: frameMatte, refine: band, confidence: conf, occluded: occluded))
                if pendingBatch.count >= 8 {
                    await flushBatch(&pendingBatch)
                }

                completedSteps += 1
                progress = Double(completedSteps) / Double(totalSteps)
                let pct = Int((progress * 100).rounded())
                progressLabel = occluded
                    ? "فريم \(f) — تحذير: العنصر مخفي (\(pct)%)"
                    : "جاري تتبع فريم \(f) — دقة \(Int(conf * 100))% (\(pct)%)"
            }
        }

        await flushBatch(&pendingBatch)
        await applyEdgeRefinementToEngine(engine: engine, layerId: layerId)

        let summary = confidenceSummary
        if summary.hasLostTrackingWarning {
            progressLabel = "اكتمل التتبع مع \(summary.warningFrames.count) فريم يحتاج مراجعة"
            engine.statusMessage = "اكتمل التتبع (\(summary.totalFrames) فريم) — راجع الفريمات منخفضة الثقة"
        } else {
            progressLabel = "اكتمل التتبع بدقة \(Int(summary.averageConfidence * 100))%"
            engine.statusMessage = "اكتمل التتبع التلقائي بنجاح (\(summary.totalFrames) فريم)"
        }
    }

    // MARK: - 3. Manual Correction Brush + Recalculate from Corrected Frame

    func applyManualCorrectionStroke(
        engine: EffectCraftEngine,
        layerId: UInt64,
        pointsLayer: [Vec2D],
        radiusLayer: Double,
        isForeground: Bool
    ) async {
        guard !pointsLayer.isEmpty, let info = await engine.fetchRotoLayerInfo(layerId: layerId) else { return }
        let lw = max(1.0, info.size.first ?? 1080.0)
        let lh = max(1.0, info.size.count > 1 ? info.size[1] : 1920.0)
        let frame = info.currentFrame

        let normPts = pointsLayer.map { Vec2D(min(max($0.x / lw, 0), 1), min(max($0.y / lh, 0), 1)) }
        let normRadius = max(0.004, radiusLayer / max(1.0, min(lw, lh)))
        let stroke = ManualCorrectionStroke(
            frame: frame,
            isForeground: isForeground,
            normalizedPoints: normPts,
            normalizedRadius: normRadius
        )
        userCorrections[frame, default: []].append(stroke)
        activeAnchorFrame = frame
        activeLayerId = layerId

        // If we have a cached matte for this frame, edit it directly & push cleanly into Rust TrackCache;
        // otherwise delegate to native `roto.stroke` and refresh.
        if var entry = matteCache[frame] {
            MatteGeometry.applyManualStrokeCorrection(matte: &entry.matte, width: entry.width, height: entry.height, stroke: stroke)
            let stats = MatteGeometry.computeBoundingBoxAndCentroid(matte: entry.matte, width: entry.width, height: entry.height)
            entry.metrics.isUserCorrected = true
            entry.metrics.isOccluded = (stats == nil)
            entry.metrics.confidence = 1.0
            entry.metrics.boundingBox = stats?.box
            entry.metrics.centroid = stats?.centroid
            entry.metrics.areaFraction = stats?.areaFraction ?? 0.0
            storeCachedFrame(frame: frame, width: entry.width, height: entry.height, matte: entry.matte, metrics: entry.metrics)

            let band = MatteGeometry.generateAdaptiveRefineBand(
                matte: entry.matte,
                width: entry.width,
                height: entry.height,
                bandRadius: edgeSettings.adaptiveBandRadius
            )
            let seed = pointsLayer.first?.array ?? [lw * 0.5, lh * 0.5]
            _ = await engine.applyTrackedRotoMattes(
                layerId: layerId,
                width: entry.width,
                height: entry.height,
                baseFrame: frame,
                spanStart: frame,
                spanEnd: frame,
                seedPoint: seed,
                replaceAll: false,
                frames: [(frame: frame, matte: entry.matte, refine: band, confidence: 1.0, occluded: entry.metrics.isOccluded)]
            )
            engine.statusMessage = isForeground
                ? "تم تصحيح المقدمة في فريم \(frame) — اضغط «إعادة التتبع» لنشر التصحيح"
                : "تم تصحيح الخلفية في فريم \(frame) — اضغط «إعادة التتبع» لنشر التصحيح"
        } else {
            await engine.paintRotoStroke(
                layerId: layerId,
                kind: isForeground ? "fg" : "bg",
                points: pointsLayer.map(\.array),
                radius: radiusLayer
            )
            await syncFromEngine(engine: engine, layerId: layerId)
        }
    }

    // MARK: - 4. Sync Edge Refinement Settings into Rust `ec.matte.rotobrush`

    func applyEdgeRefinementToEngine(engine: EffectCraftEngine, layerId: UInt64) async {
        await engine.updateRotoEdgeRefinement(
            layerId: layerId,
            settings: edgeSettings,
            qualityEnum: quality.rustQualityEnum
        )
    }

    // MARK: - Private Cache & Apple Vision Kernels

    private func storeCachedFrame(frame: Int, width: Int, height: Int, matte: [UInt8], metrics: TrackedFrameMetrics) {
        matteCache[frame] = CachedRotoFrame(width: width, height: height, matte: matte, metrics: metrics)
        frameMetrics[frame] = metrics
        matteCacheOrder.removeAll(where: { $0 == frame })
        matteCacheOrder.append(frame)
        while matteCacheOrder.count > maxCachedFrames {
            let evicted = matteCacheOrder.removeFirst()
            if !(frameMetrics[evicted]?.isUserCorrected ?? false) {
                matteCache.removeValue(forKey: evicted)
            }
        }
    }

    private func currentThermalLevel() -> Int {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        @unknown default: return 0
        }
    }

    /// Runs `VNGenerateForegroundInstanceMaskRequest` on `cgImage` and returns one `UInt8` alpha matte
    /// (`width * height`) per detected foreground instance.
    private nonisolated static func extractVisionForegroundInstances(from cgImage: CGImage) -> [[UInt8]] {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return [] }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let obs = request.results?.first else { return [] }
        let instances = obs.allInstances
        guard !instances.isEmpty else { return [] }

        var results: [[UInt8]] = []
        for idx in instances {
            let set = IndexSet(integer: idx)
            guard let maskBuf = try? obs.generateScaledMaskForImage(forInstances: set, from: handler) else {
                continue
            }
            if let plane = extractLumaPlaneU8(from: maskBuf, targetWidth: width, targetHeight: height) {
                results.append(plane)
            }
        }
        return results
    }

    /// Extracts an 8-bit alpha plane from a Vision `CVPixelBuffer` (`OneComponent32Float` or `OneComponent8`).
    private nonisolated static func extractLumaPlaneU8(
        from pixelBuffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int
    ) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let bw = CVPixelBufferGetWidth(pixelBuffer)
        let bh = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard bw > 0, bh > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        var out = Array(repeating: UInt8(0), count: targetWidth * targetHeight)

        if fmt == kCVPixelFormatType_OneComponent32Float {
            let floatsPerRow = bpr / MemoryLayout<Float>.stride
            let ptr = base.assumingMemoryBound(to: Float.self)
            for y in 0..<targetHeight {
                let sy = min(bh - 1, max(0, (y * bh) / targetHeight))
                let rowOff = sy * floatsPerRow
                let dstRow = y * targetWidth
                for x in 0..<targetWidth {
                    let sx = min(bw - 1, max(0, (x * bw) / targetWidth))
                    let v = ptr[rowOff + sx]
                    out[dstRow + x] = UInt8(min(255, max(0, Int((v * 255.0).rounded()))))
                }
            }
            return out
        } else if fmt == kCVPixelFormatType_OneComponent8 {
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<targetHeight {
                let sy = min(bh - 1, max(0, (y * bh) / targetHeight))
                let rowOff = sy * bpr
                let dstRow = y * targetWidth
                for x in 0..<targetWidth {
                    let sx = min(bw - 1, max(0, (x * bw) / targetWidth))
                    out[dstRow + x] = ptr[rowOff + sx]
                }
            }
            return out
        }
        return nil
    }

    /// Computes dense optical flow from `targetImage` back to `sourceImage` using Apple Vision
    /// `VNGenerateOpticalFlowRequest` and backward-warps `priorMatte` to predict subject deformation.
    private nonisolated static func warpMatteWithOpticalFlow(
        priorMatte: [UInt8],
        from prevImage: CGImage,
        to curImage: CGImage,
        width: Int,
        height: Int,
        accuracy: VNGenerateOpticalFlowRequest.ComputationAccuracy
    ) -> [UInt8]? {
        guard priorMatte.count == width * height, width > 0, height > 0 else { return nil }
        // Request flow mapping curImage -> prevImage so we can cleanly backward-sample priorMatte
        let req = VNGenerateOpticalFlowRequest(targetedCGImage: prevImage, orientation: .up, options: [:])
        req.computationAccuracy = accuracy
        req.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        let handler = VNImageRequestHandler(cgImage: curImage, orientation: .up, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return nil
        }
        guard let obs = req.results?.first as? VNPixelBufferObservation else { return nil }
        let flowBuf = obs.pixelBuffer
        CVPixelBufferLockBaseAddress(flowBuf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(flowBuf, .readOnly) }

        let fw = CVPixelBufferGetWidth(flowBuf)
        let fh = CVPixelBufferGetHeight(flowBuf)
        let bpr = CVPixelBufferGetBytesPerRow(flowBuf)
        guard fw > 0, fh > 0, let base = CVPixelBufferGetBaseAddress(flowBuf) else { return nil }

        let floatsPerRow = bpr / MemoryLayout<Float>.stride
        let ptr = base.assumingMemoryBound(to: Float.self)
        let scaleX = Double(width) / Double(fw)
        let scaleY = Double(height) / Double(fh)

        var warped = Array(repeating: UInt8(0), count: width * height)
        for y in 0..<height {
            let fy = min(fh - 1, max(0, (y * fh) / height))
            let flowRow = fy * floatsPerRow
            let dstRow = y * width
            for x in 0..<width {
                let fx = min(fw - 1, max(0, (x * fw) / width))
                let dx = Double(ptr[flowRow + fx * 2]) * scaleX
                let dy = Double(ptr[flowRow + fx * 2 + 1]) * scaleY
                let sx = Int((Double(x) + dx).rounded())
                let sy = Int((Double(y) + dy).rounded())
                if sx >= 0 && sx < width && sy >= 0 && sy < height {
                    warped[dstRow + x] = priorMatte[sy * width + sx]
                }
            }
        }
        return warped
    }
}
