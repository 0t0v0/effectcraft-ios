import Foundation

// MARK: - Minimal Assertion Harness (Runs directly with `swiftc` on macOS CI)

private var passedTests = 0
private var failedTests = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passedTests += 1
    } else {
        failedTests += 1
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
    }
}

private func expectApprox(_ a: Double, _ b: Double, tol: Double = 1e-3, _ message: String, file: String = #file, line: Int = #line) {
    expect(abs(a - b) <= tol, "\(message) (got \(a), expected \(b) ± \(tol))", file: file, line: line)
}

// MARK: - Mock Non-Breaking Engine Bridge

@MainActor
private final class MockKeyframeBridge: KeyframeEngineBridge {
    var comp = AdapterCompDescriptor(
        id: 1,
        name: "TestComp",
        width: 1920,
        height: 1080,
        fps: 30.0,
        duration: 10.0,
        currentTime: 0.0,
        projectKey: "UnitTestProject"
    )
    var mockLayers: [AdapterLayerDescriptor] = [
        AdapterLayerDescriptor(id: 10, index: 1, name: "Hero Text", type: "text", inPoint: 0, outPoint: 10, start: 0, stretch: 100),
        AdapterLayerDescriptor(id: 20, index: 2, name: "Null Controller", type: "null", inPoint: 0, outPoint: 10, start: 0, stretch: 100),
    ]
    var livePreviewCalls: [(Double, [UInt64: EvaluatedLayerTransform])] = []
    var bakedLayers: [UInt64] = []
    let tempSidecarDir: URL

    init() {
        tempSidecarDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ec_kf_tests_\(UUID().uuidString)", isDirectory: true)
    }

    func readActiveComposition() -> AdapterCompDescriptor? { comp }
    func readLayers() -> [AdapterLayerDescriptor] { mockLayers }
    func readSelectedLayerId() -> UInt64? { 10 }

    func readInitialPropertyValues(layerId: UInt64) -> [AnimatableProperty: Double] {
        [
            .positionX: 960,
            .positionY: 540,
            .scaleX: 100,
            .scaleY: 100,
            .rotation: 0,
            .opacity: 100,
        ]
    }

    func readExistingEngineKeyframes(layerId: UInt64) -> [AnimatableProperty: [TimelineKeyframe]] {
        [:]
    }

    func applyLivePreview(time: Double, transformsByLayer: [UInt64: EvaluatedLayerTransform]) async {
        livePreviewCalls.append((time, transformsByLayer))
    }

    func bakeAnimationToEngine(layerId: UInt64, document: LayerAnimationDocument, fps: Double) async -> Bool {
        bakedLayers.append(layerId)
        return true
    }

    func sidecarDirectoryURL() -> URL? { tempSidecarDir }
}

// MARK: - Test Cases

@MainActor
private func runAllTests() async {
    // 1. Frame-accurate timing helpers
    expect(KeyframeCurveEvaluator.frameIndex(for: 1.0, fps: 30.0) == 30, "1.0s at 30fps should be frame 30")
    expectApprox(KeyframeCurveEvaluator.time(forFrame: 15, fps: 30.0), 0.5, "Frame 15 at 30fps should be 0.5s")
    expect(KeyframeCurveEvaluator.formattedTimecode(time: 62.5, fps: 30.0) == "01:02:15", "Timecode formatting for 62.5s @ 30fps")

    // 2. Linear, Hold, Ease In, Ease Out, Ease In/Out, and Custom Bezier evaluation
    let kStartLinear = TimelineKeyframe(time: 0.0, value: 0.0, interpolation: .linear)
    let kEndLinear = TimelineKeyframe(time: 2.0, value: 100.0, interpolation: .linear)
    let linearTrack = PropertyKeyframeTrack(property: .opacity, baseValue: 0, keyframes: [kStartLinear, kEndLinear])
    expectApprox(KeyframeCurveEvaluator.evaluate(track: linearTrack, at: 0.0), 0.0, "Linear start")
    expectApprox(KeyframeCurveEvaluator.evaluate(track: linearTrack, at: 1.0), 50.0, "Linear midpoint")
    expectApprox(KeyframeCurveEvaluator.evaluate(track: linearTrack, at: 2.0), 100.0, "Linear end")

    let kHold = TimelineKeyframe(time: 0.0, value: 25.0, interpolation: .hold)
    let holdTrack = PropertyKeyframeTrack(property: .opacity, baseValue: 0, keyframes: [kHold, kEndLinear])
    expectApprox(KeyframeCurveEvaluator.evaluate(track: holdTrack, at: 1.99), 25.0, "Hold preserves start value until next key")
    expectApprox(KeyframeCurveEvaluator.evaluate(track: holdTrack, at: 2.0), 100.0, "Hold jumps at next key")

    let kEaseIn = TimelineKeyframe(time: 0.0, value: 0.0, interpolation: .easeIn)
    let kEaseInEnd = TimelineKeyframe(time: 1.0, value: 100.0, interpolation: .linear)
    let easeInTrack = PropertyKeyframeTrack(property: .opacity, baseValue: 0, keyframes: [kEaseIn, kEaseInEnd])
    let easeInQuarter = KeyframeCurveEvaluator.evaluate(track: easeInTrack, at: 0.25)
    expect(easeInQuarter < 25.0, "Ease In should start slower than linear at t=0.25 (got \(easeInQuarter))")

    let kEaseOutStart = TimelineKeyframe(time: 0.0, value: 0.0, interpolation: .easeOut)
    let kEaseOutEnd = TimelineKeyframe(time: 1.0, value: 100.0, interpolation: .easeOut)
    let easeOutTrack = PropertyKeyframeTrack(property: .opacity, baseValue: 0, keyframes: [kEaseOutStart, kEaseOutEnd])
    let easeOutQuarter = KeyframeCurveEvaluator.evaluate(track: easeOutTrack, at: 0.25)
    expect(easeOutQuarter > 25.0, "Ease Out should rise faster than linear at t=0.25 (got \(easeOutQuarter))")

    let kCustom0 = TimelineKeyframe(
        time: 0.0,
        value: 0.0,
        interpolation: .customBezier,
        inTangent: BezierTangent(dx: 0.3, dy: 0.0),
        outTangent: BezierTangent(dx: 0.2, dy: 1.4) // Overshoot custom Bezier!
    )
    let kCustom1 = TimelineKeyframe(
        time: 1.0,
        value: 100.0,
        interpolation: .customBezier,
        inTangent: BezierTangent(dx: 0.2, dy: 0.0),
        outTangent: BezierTangent(dx: 0.3, dy: 0.0)
    )
    let customTrack = PropertyKeyframeTrack(property: .rotation, baseValue: 0, keyframes: [kCustom0, kCustom1])
    let customMid = KeyframeCurveEvaluator.evaluate(track: customTrack, at: 0.5)
    expect(customMid > 75.0, "Custom Bezier overshoot tangent should pull midpoint high (got \(customMid))")

    // 3. Independent Controller Lifecycle, Multi-Property X/Y Separation & Frame Scrubbing
    let bridge = MockKeyframeBridge()
    let controller = KeyframeTimelineController()
    controller.attach(bridge: bridge)

    expect(controller.selectedLayerId == 10, "Should attach to selected layer 10")
    expect(controller.layers.count == 2, "Should expose both mock layers")

    // Animate Position X and Position Y independently on different frames!
    controller.scrub(toFrame: 0)
    let px0 = controller.addKeyframe(property: .positionX, atTime: 0.0, value: 100.0, interpolation: .linear)
    let px1 = controller.addKeyframe(property: .positionX, atTime: 1.0, value: 500.0, interpolation: .linear)
    let py0 = controller.addKeyframe(property: .positionY, atTime: 0.0, value: 200.0, interpolation: .linear)
    let py1 = controller.addKeyframe(property: .positionY, atTime: 2.0, value: 600.0, interpolation: .linear)
    _ = controller.addKeyframe(property: .scaleX, atTime: 0.0, value: 100.0, interpolation: .easeInOut)
    _ = controller.addKeyframe(property: .scaleX, atTime: 1.0, value: 150.0, interpolation: .easeInOut)
    _ = controller.addKeyframe(property: .rotation, atTime: 0.0, value: 0.0, interpolation: .linear)
    _ = controller.addKeyframe(property: .rotation, atTime: 1.0, value: 90.0, interpolation: .linear)
    expect(px0 != nil && px1 != nil && py0 != nil && py1 != nil, "Should create independent X and Y keyframes")

    controller.scrub(toFrame: 15) // 0.5s
    if let eval = controller.activeEvaluatedTransform {
        expectApprox(eval.positionX, 300.0, "Position X at 0.5s should be 300")
        expectApprox(eval.positionY, 300.0, "Position Y at 0.5s (halfway of 2s span -> quarter) should be 300")
        expectApprox(eval.rotation, 45.0, "Rotation at 0.5s should be 45°")
        expectApprox(eval.scaleY, 100.0, "Scale Y remains independent at 100%")
    } else {
        expect(false, "Expected activeEvaluatedTransform")
    }

    // Step frame navigation
    controller.stepFrames(1)
    expect(controller.currentFrame == 16, "stepFrames(+1) advances exactly 1 frame")
    controller.stepFrames(-2)
    expect(controller.currentFrame == 14, "stepFrames(-2) moves back exactly 2 frames")

    // 4. Select, Copy, Paste, Duplicate, Move, Bezier Handle Edit & Delete
    if let idX0 = px0?.id, let idX1 = px1?.id {
        controller.selectKeyframe(idX0, additive: false)
        controller.selectKeyframe(idX1, additive: true)
        expect(controller.selectedKeyframeIds.count == 2, "Additive multi-select should hold 2 keyframes")

        controller.copySelectedKeyframes()
        expect(controller.hasClipboard, "Clipboard should be populated after copy")

        controller.scrub(toFrame: 60) // 2.0s
        let pasted = controller.pasteKeyframesAtPlayhead()
        expect(pasted.count == 2, "Paste should create 2 keyframes at playhead")
        let xTrackAfterPaste = controller.activeDocument?.track(for: .positionX)
        expect(xTrackAfterPaste?.keyframes.count == 4, "Position X track should now have 4 keyframes")

        let dupIds = controller.duplicateSelectedKeyframes(offsetFrames: 10)
        expect(dupIds.count == 2, "Duplicate should create 2 more keyframes")
        expect(controller.activeDocument?.track(for: .positionX).keyframes.count == 6, "Position X should now have 6 keyframes")

        // Edit Bezier handles on a keyframe
        if let targetId = dupIds.first {
            controller.updateBezierHandles(
                keyframeId: targetId,
                property: .positionX,
                outTangent: BezierTangent(dx: 0.72, dy: 0.15)
            )
            let updatedKf = controller.activeDocument?.track(for: .positionX).keyframes.first(where: { $0.id == targetId })
            expect(updatedKf?.interpolation == .customBezier, "Updating handles switches interpolation to customBezier")
            expectApprox(updatedKf?.outTangent.dx ?? 0, 0.72, "Out tangent dx should update to 0.72")
        }

        // Delete selected keyframes
        controller.deleteSelectedKeyframes()
        expect(controller.activeDocument?.track(for: .positionX).keyframes.count == 4, "Delete should remove selected 2 keyframes")

        // 5. Independent Undo / Redo Stack
        expect(controller.canUndo, "Undo stack should be non-empty")
        controller.undo()
        expect(controller.activeDocument?.track(for: .positionX).keyframes.count == 6, "Undo should restore deleted keyframes")
        expect(controller.canRedo, "Redo stack should be available after undo")
        controller.redo()
        expect(controller.activeDocument?.track(for: .positionX).keyframes.count == 4, "Redo should re-apply deletion")
    }

    // 6. Sidecar persistence round-trip (strictly outside .ecproj)
    controller.persistSidecar()
    let secondController = KeyframeTimelineController()
    secondController.attach(bridge: bridge)
    expect(secondController.activeDocument?.track(for: .positionX).keyframes.count == 4, "Sidecar reload should restore saved Position X keyframes")
    expect(secondController.activeDocument?.track(for: .rotation).keyframes.count == 2, "Sidecar reload should restore saved Rotation keyframes")

    // 7. Explicit Bake to Engine
    await secondController.bakeActiveLayerToEngine()
    expect(bridge.bakedLayers == [10], "Explicit bake should invoke adapter for layer 10")

    // 8. Phase 2: Dynamic Effect Parameter Track Keyframing & Custom Bezier Curves
    let blurTrack = EffectParameterTrack(
        effectUid: 901,
        effectName: "Gaussian Blur",
        paramName: "Blurriness",
        paramPath: "effects/Gaussian Blur/blurriness",
        minValue: 0,
        maxValue: 200,
        dragStep: 1.0,
        baseValue: 0.0
    )
    secondController.ensureEffectTrack(blurTrack)
    let fxK0 = secondController.addEffectKeyframe(paramPath: blurTrack.paramPath, atTime: 0.0, value: 0.0, interpolation: .linear)
    let fxK1 = secondController.addEffectKeyframe(paramPath: blurTrack.paramPath, atTime: 1.0, value: 100.0, interpolation: .linear)
    expect(fxK0 != nil && fxK1 != nil, "Should add keyframes to dynamic EffectParameterTrack")

    if let doc = secondController.activeDocument, let savedFxTrack = doc.effectTrack(for: blurTrack.paramPath) {
        expectApprox(KeyframeCurveEvaluator.evaluate(effectTrack: savedFxTrack, at: 0.5), 50.0, "EffectParameterTrack linear midpoint should be 50.0")
    } else {
        expect(false, "Expected effect track in LayerAnimationDocument")
    }

    if let k0Id = fxK0?.id {
        secondController.updateEffectBezierHandles(
            keyframeId: k0Id,
            paramPath: blurTrack.paramPath,
            outTangent: BezierTangent(dx: 0.25, dy: 1.3)
        )
        let edited = secondController.activeDocument?.effectTrack(for: blurTrack.paramPath)?.keyframes.first(where: { $0.id == k0Id })
        expect(edited?.interpolation == .customBezier, "Effect Bezier handle edit switches to customBezier")
    }

    // Undo/Redo works safely on EffectParameterTracks too
    secondController.undo()
    let reverted = secondController.activeDocument?.effectTrack(for: blurTrack.paramPath)?.keyframes.first(where: { $0.id == fxK0?.id })
    expect(reverted?.interpolation == .linear, "Undo should restore effect keyframe interpolation")

    // 9. Phase 2: 14 Categories & 31 Priority Effects Registry
    expect(EffectCategory.allCases.count == 14, "Must expose all 14 Phase 2 effect categories")
    expect(PriorityEffectEntry.all.count == 31, "Must include all 31 Phase 2 priority effects")
    expect(EffectCategory.resolve(effectId: "ec.stylize.glow", name: "Glow", rawCategory: "Stylize") == .glowAndLighting, "Glow maps to Glow & Lighting")
    expect(EffectCategory.resolve(effectId: "ec.color.lumetri", name: "Color Grading", rawCategory: "Color Correction") == .colorGrading, "Color Grading maps to Color Grading")
    expect(EffectCategory.resolve(effectId: "ec.distort.transform", name: "Transform", rawCategory: "Distort") == .transform, "Transform maps to Transform")

    // 10. Phase 2: EffectPresetStore (Built-in + Custom Save + Export/Import + Delete)
    let presetTmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ec_preset_tests_\(UUID().uuidString)", isDirectory: true)
    let presetStore = EffectPresetStore(storageDirectory: presetTmpDir)
    expect(presetStore.builtInPresets.count >= 12, "Should provide at least 12 built-in professional presets")
    expect(presetStore.builtInPresets.contains(where: \.hasKeyframes), "Built-in presets should include animated keyframed presets")

    let customPreset = EffectPreset(
        name: "My Custom Glow Look",
        category: .glowAndLighting,
        description: "Test custom preset with keyframes",
        items: [
            EffectPresetItem(
                effectId: "ec.stylize.glow",
                displayName: "Glow",
                parameters: [
                    EffectPresetParameter(
                        matchPath: "intensity",
                        value: .number(1.5),
                        keyframes: [
                            EffectPresetKeyframe(time: 0.0, value: .number(0.5), interpolation: .easeInOut),
                            EffectPresetKeyframe(time: 1.0, value: .number(2.0), interpolation: .easeInOut),
                        ]
                    )
                ]
            )
        ]
    )
    let savedURL = presetStore.saveCustomPreset(customPreset)
    expect(savedURL != nil, "Custom preset should save to disk")
    expect(presetStore.customPresets.count == 1, "Custom presets list should reload with saved preset")

    if let exportedURL = presetStore.exportPresetToTempFile(customPreset) {
        presetStore.deleteCustomPreset(customPreset)
        expect(presetStore.customPresets.isEmpty, "Deleting custom preset removes it from store")
        let reimported = presetStore.importPreset(from: exportedURL)
        expect(reimported?.name == "My Custom Glow Look", "Importing exported .ecpreset.json restores preset name")
        expect(reimported?.hasKeyframes == true, "Imported preset preserves keyframes")
        try? FileManager.default.removeItem(at: exportedURL)
    } else {
        expect(false, "Expected exported preset URL")
    }

    // 11. Phase 3: LayerTransform2D exact layer <-> comp coordinate round-trip
    let xform = LayerTransform2D(
        anchor: Vec2D(200, 150),
        position: Vec2D(960, 540),
        scalePercent: Vec2D(150, 80),
        rotationDegrees: 37.5
    )
    let sampleLayerPt = Vec2D(125.5, 212.25)
    let compPt = xform.layerToComp(sampleLayerPt)
    let backLayerPt = xform.compToLayer(compPt)
    expectApprox(backLayerPt.x, sampleLayerPt.x, tol: 1e-6, "LayerTransform2D round-trip X")
    expectApprox(backLayerPt.y, sampleLayerPt.y, tol: 1e-6, "LayerTransform2D round-trip Y")

    // 12. Phase 3: MaskPathData cubic Bezier evaluation, closestSegment & vertex kind conversion
    let square = MaskPathData(
        vertices: [Vec2D(0, 0), Vec2D(100, 0), Vec2D(100, 100), Vec2D(0, 100)],
        closed: true
    )
    expect(square.segmentCount == 4, "Closed 4-vertex mask has 4 segments")
    let polyline = square.samplePolyline(stepsPerSegment: 10)
    expect(polyline.count == 41, "Polyline sampling should produce expected point count (got \(polyline.count))")
    if let hit = square.closestSegment(to: Vec2D(50, 2)) {
        expect(hit.segment == 0, "Point (50,2) should be closest to top segment 0")
        expectApprox(hit.t, 0.5, tol: 0.08, "Point (50,2) should project near t=0.5")
        expect(hit.distance < 3.0, "Distance to top edge should be ~2px")
    } else {
        expect(false, "closestSegment must find nearest segment")
    }

    expect(square.inferredKind(at: 1) == .corner, "Zero tangents infer as Corner")
    let (symIn, symOut) = square.convertedTangents(at: 1, to: .symmetric)
    expectApprox(symIn.x, -symOut.x, tol: 1e-5, "Symmetric tangents mirror X")
    expectApprox(symIn.y, -symOut.y, tol: 1e-5, "Symmetric tangents mirror Y")
    let symPath = MaskPathData(
        vertices: square.vertices,
        inTangents: [Vec2D(0, 0), symIn, Vec2D(0, 0), Vec2D(0, 0)],
        outTangents: [Vec2D(0, 0), symOut, Vec2D(0, 0), Vec2D(0, 0)],
        closed: true
    )
    expect(symPath.inferredKind(at: 1) == .symmetric, "Mirrored equal tangents infer as Symmetric")
    let (cornerIn, cornerOut) = symPath.convertedTangents(at: 1, to: .corner)
    expectApprox(hypot(cornerIn.x, cornerIn.y), 0.0, tol: 1e-6, "Corner conversion zeroes inTangent")
    expectApprox(hypot(cornerOut.x, cornerOut.y), 0.0, tol: 1e-6, "Corner conversion zeroes outTangent")

    // 13. Phase 3: Freehand stroke simplification (RDP) + Catmull-Rom smooth Bezier fitting
    var rawCircle: [Vec2D] = []
    for i in 0..<72 {
        let a = Double(i) * (2.0 * .pi / 72.0)
        rawCircle.append(Vec2D(500.0 + cos(a) * 120.0, 500.0 + sin(a) * 120.0))
    }
    let freehandMask = MaskPathData.fromFreehandStroke(rawCircle, tolerance: 8.0, closed: true)
    expect(freehandMask.closed == true, "Freehand mask should be closed")
    expect(freehandMask.vertices.count >= 6 && freehandMask.vertices.count < rawCircle.count, "RDP should simplify 72 points down to clean Bezier control points (got \(freehandMask.vertices.count))")
    expect(freehandMask.outTangents.contains(where: { hypot($0.x, $0.y) > 2.0 }), "Catmull-Rom fitting must generate smooth non-zero Bezier handles")

    // 14. Phase 3: Mask Opacity / Feather / Expansion animation inside KeyframeTimelineController
    let maskFeatherTrack = EffectParameterTrack(
        effectUid: 8801,
        effectName: "Mask 1",
        paramName: "Feather",
        paramPath: "masks/Mask 1/feather",
        minValue: 0,
        maxValue: 250,
        dragStep: 0.5,
        unitSuffix: "px",
        baseValue: 0,
        keyframes: []
    )
    secondController.ensureEffectTrack(maskFeatherTrack)
    let mf0 = secondController.addEffectKeyframe(paramPath: maskFeatherTrack.paramPath, atTime: 0.0, value: 0.0, interpolation: .easeInOut)
    let mf1 = secondController.addEffectKeyframe(paramPath: maskFeatherTrack.paramPath, atTime: 1.0, value: 48.0, interpolation: .easeInOut)
    expect(mf0 != nil && mf1 != nil, "Mask Feather keyframes should be created in KeyframeTimelineController")
    if let savedMaskTrack = secondController.activeDocument?.effectTrack(for: maskFeatherTrack.paramPath) {
        let evaluatedFeatherMid = KeyframeCurveEvaluator.evaluate(effectTrack: savedMaskTrack, at: 0.5)
        expectApprox(evaluatedFeatherMid, 24.0, tol: 1.5, "Animated Mask Feather evaluates smoothly at midpoint")
    } else {
        expect(false, "Expected Mask Feather track in LayerAnimationDocument")
    }
    expect(MaskBlendMode.allCases.count == 7, "All 7 Rust MaskBlendModes must be exposed")

    // 15. Phase A: Auto Roto Matte Geometry, Boundary F1, Vision Instance Matching, Occlusion & Thermal Scaling
    let mw = 40
    let mh = 40
    func makeBoxMatte(x0: Int, y0: Int, x1: Int, y1: Int) -> [UInt8] {
        var m = Array(repeating: UInt8(0), count: mw * mh)
        for y in max(0, y0)..<min(mh, y1) {
            for x in max(0, x0)..<min(mw, x1) {
                m[y * mw + x] = 255
            }
        }
        return m
    }

    let boxA = makeBoxMatte(x0: 8, y0: 8, x1: 24, y1: 24) // 16x16 subject
    let boxShifted = makeBoxMatte(x0: 10, y0: 8, x1: 26, y1: 24) // 2px shift
    let boxDistractor = makeBoxMatte(x0: 30, y0: 30, x1: 39, y1: 39) // far distractor
    expectApprox(MatteGeometry.computeIoU(predicted: boxA, groundTruth: boxA), 1.0, tol: 1e-6, "Identical matte IoU = 1.0")
    expectApprox(MatteGeometry.computeDice(predicted: boxA, groundTruth: boxA), 1.0, tol: 1e-6, "Identical matte Dice = 1.0")
    let shiftIoU = MatteGeometry.computeIoU(predicted: boxShifted, groundTruth: boxA)
    expect(shiftIoU > 0.70 && shiftIoU < 0.85, "2px shifted 16x16 box IoU should be ~0.77 (got \(shiftIoU))")
    let bf1 = MatteGeometry.computeBoundaryF1(predicted: boxShifted, groundTruth: boxA, width: mw, height: mh, tolerancePx: 2)
    expect(bf1 > 0.95, "Boundary F1 within 2px tolerance should be > 0.95 (got \(bf1))")

    // Tap-to-select picks the tightest instance containing the tap
    let tapMatch = MatteGeometry.selectBestVisionInstance(
        candidates: [boxDistractor, boxA],
        priorMatte: nil,
        targetBox: nil,
        targetPoint: Vec2D(0.4, 0.4),
        expectedAreaFraction: nil,
        width: mw,
        height: mh
    )
    expect(tapMatch.candidateIndex == 1 && !tapMatch.isOccluded, "Tap-to-select must pick matching foreground instance")

    // Temporal tracking picks shifted subject over distractor
    let statsA = MatteGeometry.computeBoundingBoxAndCentroid(matte: boxA, width: mw, height: mh)!
    let temporalMatch = MatteGeometry.selectBestVisionInstance(
        candidates: [boxDistractor, boxShifted],
        priorMatte: boxA,
        targetBox: statsA.box,
        targetPoint: nil,
        expectedAreaFraction: statsA.areaFraction,
        width: mw,
        height: mh
    )
    expect(temporalMatch.candidateIndex == 1 && !temporalMatch.isOccluded && temporalMatch.confidence > 0.65, "Temporal match must follow moving subject, not distractor")

    // Full occlusion (only distant distractor present) must flag isOccluded instead of jumping!
    let occMatch = MatteGeometry.selectBestVisionInstance(
        candidates: [boxDistractor],
        priorMatte: boxA,
        targetBox: statsA.box,
        targetPoint: nil,
        expectedAreaFraction: statsA.areaFraction,
        width: mw,
        height: mh
    )
    expect(occMatch.isOccluded && occMatch.candidateIndex == nil, "Occlusion must be detected instead of jumping to distant distractor")

    // Manual FG/BG correction brush & adaptive refine-edge band + temporal edge stabilization
    var editableMatte = boxA
    MatteGeometry.applyManualStrokeCorrection(
        matte: &editableMatte,
        width: mw,
        height: mh,
        stroke: ManualCorrectionStroke(frame: 0, isForeground: false, normalizedPoints: [Vec2D(0.4, 0.4)], normalizedRadius: 0.12)
    )
    expect(editableMatte[16 * mw + 16] == 0, "Background brush stroke must erase matte center")
    let refineBand = MatteGeometry.generateAdaptiveRefineBand(matte: boxA, width: mw, height: mh, bandRadius: 2)
    expect(refineBand[8 * mw + 8] == 255 && refineBand[16 * mw + 16] == 0 && refineBand[0] == 0, "Adaptive refine band must mark subject boundary only")
    let stabilized = MatteGeometry.temporalStabilizeEdge(current: boxShifted, previous: boxA, strength: 0.4)
    expect(stabilized.count == boxA.count, "Temporal stabilizer preserves matte dimensions")
    expect(AutoRotoQuality.highQuality.effectiveMaxSide(thermalLevel: 3) < AutoRotoQuality.highQuality.effectiveMaxSide(thermalLevel: 0), "Thermal throttling reduces working resolution under critical heat")

    let confSummary = TrackingConfidenceSummary.compute(from: [
        0: TrackedFrameMetrics(frame: 0, confidence: 0.95, isOccluded: false),
        1: TrackedFrameMetrics(frame: 1, confidence: 0.10, isOccluded: true),
        2: TrackedFrameMetrics(frame: 2, confidence: 0.90, isOccluded: false, isUserCorrected: true),
    ])
    expect(confSummary.hasLostTrackingWarning && confSummary.warningFrames == [1] && confSummary.userCorrectedFrames == 1, "TrackingConfidenceSummary flags occluded frame 1 and counts manual correction")

    // 16. Phase B: Atomic Project Save, Corruption Protection & Crash Recovery
    let recoveryTmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ec_recovery_tests_\(UUID().uuidString)", isDirectory: true)
    let recoveryMgr = ProjectRecoveryManager(projectsRoot: recoveryTmpRoot, maxCheckpointsPerProject: 3)
    let projectURL = recoveryTmpRoot.appendingPathComponent("MyEdit.ecproj")

    // Commit valid rev 1
    let stage1 = recoveryMgr.makeStagingURL(for: projectURL)
    try? "{\"version\":1,\"name\":\"MyEdit\",\"rev\":1}".write(to: stage1, atomically: true, encoding: .utf8)
    let res1 = try? recoveryMgr.atomicCommitStagedFile(stagedURL: stage1, to: projectURL, revision: 1, markClean: false)
    expect(res1 != nil, "Atomic commit rev 1 should succeed")
    expect(FileManager.default.fileExists(atPath: projectURL.path), "Target .ecproj should exist after atomic commit")

    // Attempt to commit a CORRUPTED / truncated staging file — MUST fail and leave valid rev 1 untouched!
    let stageCorrupt = recoveryMgr.makeStagingURL(for: projectURL)
    try? "{\"version\":1,\"broken".write(to: stageCorrupt, atomically: true, encoding: .utf8)
    var rejectedCorrupt = false
    do {
        _ = try recoveryMgr.atomicCommitStagedFile(stagedURL: stageCorrupt, to: projectURL, revision: 2, markClean: false)
    } catch {
        rejectedCorrupt = true
    }
    expect(rejectedCorrupt, "Corrupted staging file must be rejected")
    let intactAfterReject = (try? String(contentsOf: projectURL, encoding: .utf8)) ?? ""
    expect(intactAfterReject.contains("\"rev\":1"), "Valid .ecproj must never be overwritten by corrupted partial save")

    // Commit revs 2, 3, 4 -> verify rolling checkpoint cap (= 3)
    for rev in UInt64(2)...4 {
        let st = recoveryMgr.makeStagingURL(for: projectURL)
        try? "{\"version\":1,\"name\":\"MyEdit\",\"rev\":\(rev)}".write(to: st, atomically: true, encoding: .utf8)
        _ = try? recoveryMgr.atomicCommitStagedFile(stagedURL: st, to: projectURL, revision: rev, markClean: false)
    }
    expect(recoveryMgr.validCheckpoints(for: projectURL).count == 3, "Rolling checkpoints should retain latest 3 valid checkpoints")

    // Simulate crash (cleanShutdown == false) + corrupted main .ecproj -> scan & restore must recover rev 4!
    try? "TRUNCATED_CRASH_BYTES".write(to: projectURL, atomically: true, encoding: .utf8)
    let recoveredList = recoveryMgr.scanRecoverableSessions()
    expect(recoveredList.count == 1 && recoveredList[0].reason == .corruptedMainProject, "Corrupted main project must be detected as recoverable")
    if let session = recoveredList.first {
        let restoredURL = try? recoveryMgr.restoreCheckpoint(session)
        let restoredText = restoredURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        expect(restoredText.contains("\"rev\":4"), "Restoring checkpoint must recover latest valid revision 4")
    }

    // 17. Phase C: Segmented Export Recovery, SHA-256 Validation & Honest Restart Reporting
    let exportTmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ec_export_tests_\(UUID().uuidString)", isDirectory: true)
    let exportStore = ExportCheckpointStore(exportsRoot: exportTmpRoot)
    var job = exportStore.createJob(
        projectPath: projectURL.path,
        projectName: "MyEdit",
        projectRevision: 4,
        compId: 100,
        compName: "MainComp",
        formatRaw: "h264",
        fileExtension: "mp4",
        resolutionDiv: 1,
        startSec: 0.0,
        endSec: 12.0,
        fps: 30.0,
        segmentDurationSec: 4.0
    )
    expect(job.segments.count == 3, "12s video at 4s/segment should plan 3 frame-aligned segments")

    // Commit valid segments 0 and 1
    for i in 0..<2 {
        let st = exportStore.stagingSegmentURL(jobId: job.jobId, index: i, ext: "mp4")
        let fakeVideoBytes = Data(repeating: UInt8(0x41 + i), count: 1024)
        try? fakeVideoBytes.write(to: st)
        let ok = exportStore.commitSegment(job: &job, segmentIndex: i, stagingURL: st, renderedDurationSec: 4.0)
        expect(ok, "Segment \(i) commit should succeed")
    }

    // With matching project revision & intact segments 0..1 -> MUST resume at segment 2!
    let resumeOk = exportStore.evaluateResume(job: job, currentProjectPath: projectURL.path, currentRevision: 4)
    expect(resumeOk == .canResume(nextSegmentIndex: 2, validCompletedCount: 2, totalSegments: 3), "Valid interrupted export must resume at segment index 2")

    // If project revision changed -> MUST honestly refuse resume & require restart!
    let resumeEdited = exportStore.evaluateResume(job: job, currentProjectPath: projectURL.path, currentRevision: 5)
    if case .mustRestart(let why) = resumeEdited {
        expect(!why.isEmpty, "Modified project revision must honestly report restart reason")
    } else {
        expect(false, "Modified project revision must never pretend to resume")
    }

    // If segment 1 is corrupted on disk -> SHA-256 check MUST catch it and require restart!
    let seg1URL = exportStore.segmentURL(jobId: job.jobId, segment: job.segments[1])
    try? Data(repeating: 0xFF, count: 1024).write(to: seg1URL)
    let resumeCorrupt = exportStore.evaluateResume(job: job, currentProjectPath: projectURL.path, currentRevision: 4)
    if case .mustRestart(let why) = resumeCorrupt {
        expect(why.contains("SHA-256"), "Corrupted segment must be caught by SHA-256 validation")
    } else {
        expect(false, "Corrupted segment must never be resumed")
    }

    // Cleanup temp directories
    try? FileManager.default.removeItem(at: bridge.tempSidecarDir)
    try? FileManager.default.removeItem(at: presetTmpDir)
    try? FileManager.default.removeItem(at: recoveryTmpRoot)
    try? FileManager.default.removeItem(at: exportTmpRoot)

    print("KeyframeTimelineTests summary: \(passedTests) passed, \(failedTests) failed")
    if failedTests > 0 {
        exit(1)
    }
}

@main
struct KeyframeTimelineTestRunner {
    static func main() async {
        await runAllTests()
    }
}
