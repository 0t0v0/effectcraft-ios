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

    // Cleanup temp directories
    try? FileManager.default.removeItem(at: bridge.tempSidecarDir)
    try? FileManager.default.removeItem(at: presetTmpDir)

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
