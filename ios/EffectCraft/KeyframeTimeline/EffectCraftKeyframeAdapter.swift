import Foundation

/// Non-breaking adapter connecting the isolated `KeyframeTimelineController` to the
/// existing `EffectCraftEngine` rendering pipeline.
///
/// Guarantees:
/// - Does NOT modify existing frame-timeline APIs or views.
/// - Does NOT duplicate or corrupt `.ecproj` project files (sidecars live in a dedicated subfolder).
/// - Uses a dedicated merge key (`"kf-editor-preview"`) when syncing live preview transforms.
@MainActor
final class EffectCraftKeyframeAdapter: KeyframeEngineBridge {
    private unowned let engine: EffectCraftEngine

    init(engine: EffectCraftEngine) {
        self.engine = engine
    }

    func readActiveComposition() -> AdapterCompDescriptor? {
        guard let comp = engine.activeComp else { return nil }
        let projectKey = engine.currentProjectURL?.deletingPathExtension().lastPathComponent
            ?? comp.name
        return AdapterCompDescriptor(
            id: comp.id,
            name: comp.name,
            width: Double(comp.width),
            height: Double(comp.height),
            fps: max(1.0, comp.frameRate),
            duration: max(0.5, comp.duration),
            currentTime: engine.currentTime,
            projectKey: projectKey
        )
    }

    func readLayers() -> [AdapterLayerDescriptor] {
        guard let comp = engine.activeComp else { return [] }
        return comp.layers.map { l in
            AdapterLayerDescriptor(
                id: l.id,
                index: l.index,
                name: l.name,
                type: l.type,
                inPoint: l.inPoint,
                outPoint: l.outPoint,
                start: l.start,
                stretch: l.stretch
            )
        }
    }

    func readSelectedLayerId() -> UInt64? {
        engine.selectedLayerId
    }

    func readInitialPropertyValues(layerId: UInt64) -> [AnimatableProperty: Double] {
        let compW = Double(engine.activeComp?.width ?? 1080)
        let compH = Double(engine.activeComp?.height ?? 1920)
        var values: [AnimatableProperty: Double] = [
            .positionX: compW / 2.0,
            .positionY: compH / 2.0,
            .scaleX: 100.0,
            .scaleY: 100.0,
            .rotation: 0.0,
            .opacity: 100.0,
        ]

        guard let tree = engine.snapshot?.selectedLayerTree, tree.id == layerId else {
            return values
        }

        if let pos = tree.properties.find(path: "transform/position")?.value?.doubleArray, pos.count >= 2 {
            values[.positionX] = pos[0]
            values[.positionY] = pos[1]
        }
        if let scale = tree.properties.find(path: "transform/scale")?.value?.doubleArray, scale.count >= 2 {
            values[.scaleX] = scale[0]
            values[.scaleY] = scale[1]
        }
        if let rot = tree.properties.find(path: "transform/rotation")?.value?.doubleValue {
            values[.rotation] = rot
        }
        if let op = tree.properties.find(path: "transform/opacity")?.value?.doubleValue {
            values[.opacity] = op
        }
        return values
    }

    func readExistingEngineKeyframes(layerId: UInt64) -> [AnimatableProperty: [TimelineKeyframe]] {
        guard let tree = engine.snapshot?.selectedLayerTree,
              tree.id == layerId,
              let layer = engine.activeComp?.layers.first(where: { $0.id == layerId })
        else { return [:] }

        var result: [AnimatableProperty: [TimelineKeyframe]] = [:]
        let stretchFactor = layer.stretch / 100.0

        func mapInterp(_ k: KeyframeInfo) -> KeyframeInterpolation {
            let i = k.inInterp.lowercased()
            let o = k.outInterp.lowercased()
            if o.contains("hold") { return .hold }
            if i.contains("bezier") || o.contains("bezier") { return .easeInOut }
            return .linear
        }

        if let posKeys = tree.properties.find(path: "transform/position")?.keys, !posKeys.isEmpty {
            var kx: [TimelineKeyframe] = []
            var ky: [TimelineKeyframe] = []
            for k in posKeys {
                guard let arr = k.value.doubleArray, arr.count >= 2 else { continue }
                let t = max(0.0, layer.start + k.time * stretchFactor)
                let interp = mapInterp(k)
                kx.append(TimelineKeyframe(time: t, value: arr[0], interpolation: interp))
                ky.append(TimelineKeyframe(time: t, value: arr[1], interpolation: interp))
            }
            if !kx.isEmpty { result[.positionX] = kx }
            if !ky.isEmpty { result[.positionY] = ky }
        }

        if let scaleKeys = tree.properties.find(path: "transform/scale")?.keys, !scaleKeys.isEmpty {
            var sx: [TimelineKeyframe] = []
            var sy: [TimelineKeyframe] = []
            for k in scaleKeys {
                guard let arr = k.value.doubleArray, arr.count >= 2 else { continue }
                let t = max(0.0, layer.start + k.time * stretchFactor)
                let interp = mapInterp(k)
                sx.append(TimelineKeyframe(time: t, value: arr[0], interpolation: interp))
                sy.append(TimelineKeyframe(time: t, value: arr[1], interpolation: interp))
            }
            if !sx.isEmpty { result[.scaleX] = sx }
            if !sy.isEmpty { result[.scaleY] = sy }
        }

        if let rotKeys = tree.properties.find(path: "transform/rotation")?.keys, !rotKeys.isEmpty {
            let kr = rotKeys.compactMap { k -> TimelineKeyframe? in
                guard let val = k.value.doubleValue else { return nil }
                let t = max(0.0, layer.start + k.time * stretchFactor)
                return TimelineKeyframe(time: t, value: val, interpolation: mapInterp(k))
            }
            if !kr.isEmpty { result[.rotation] = kr }
        }

        if let opKeys = tree.properties.find(path: "transform/opacity")?.keys, !opKeys.isEmpty {
            let ko = opKeys.compactMap { k -> TimelineKeyframe? in
                guard let val = k.value.doubleValue else { return nil }
                let t = max(0.0, layer.start + k.time * stretchFactor)
                return TimelineKeyframe(time: t, value: val, interpolation: mapInterp(k))
            }
            if !ko.isEmpty { result[.opacity] = ko }
        }

        return result
    }

    func readEffectParameterTracks(layerId: UInt64) -> [EffectParameterTrack] {
        guard let tree = engine.snapshot?.selectedLayerTree,
              tree.id == layerId,
              let layer = engine.activeComp?.layers.first(where: { $0.id == layerId })
        else { return [] }

        let stretchFactor = layer.stretch / 100.0
        var tracks: [EffectParameterTrack] = []
        var colorIdx = 0

        func mapInterp(_ k: KeyframeInfo) -> KeyframeInterpolation {
            if k.outInterp.lowercased().contains("hold") {
                return .hold
            } else if k.inInterp.lowercased().contains("bezier") || k.outInterp.lowercased().contains("bezier") {
                return .easeInOut
            }
            return .linear
        }

        if let fxGroup = tree.properties.findGroup(named: "effects"),
           let applied = fxGroup.children
        {
            for fx in applied {
                let spec = fx.effect.flatMap { engine.effectsById[$0] }
                let paramsById = Dictionary(uniqueKeysWithValues: (spec?.params ?? []).map { ($0.id, $0) })

                for leaf in fx.flattenedLeaves() {
                    guard let currentNum = leaf.value?.doubleValue else { continue }
                    let paramSpec = leaf.matchId.flatMap { paramsById[$0] }
                    let lo = paramSpec?.sliderMin ?? paramSpec?.min ?? min(0.0, currentNum - 100.0)
                    let hi = paramSpec?.sliderMax ?? paramSpec?.max ?? max(100.0, abs(currentNum) * 2.0 + 10.0)
                    let safeHi = hi > lo ? hi : lo + 100.0
                    let step = max(0.05, (safeHi - lo) / 200.0)

                    let keys: [TimelineKeyframe] = (leaf.keys ?? []).compactMap { k in
                        guard let kv = k.value.doubleValue else { return nil }
                        let t = max(0.0, layer.start + k.time * stretchFactor)
                        return TimelineKeyframe(time: t, value: kv, interpolation: mapInterp(k))
                    }

                    tracks.append(EffectParameterTrack(
                        effectUid: fx.uid,
                        effectName: fx.name,
                        paramName: leaf.name,
                        paramPath: leaf.path,
                        minValue: lo,
                        maxValue: safeHi,
                        dragStep: step,
                        unitSuffix: "",
                        baseValue: currentNum,
                        keyframes: keys,
                        isVisibleInGraph: !keys.isEmpty || colorIdx < 3,
                        isMuted: false,
                        colorIndex: colorIdx
                    ))
                    colorIdx += 1
                }
            }
        }

        // Phase 3: Expose animatable Mask Opacity, Feather, and Expansion tracks in the unified Keyframe Timeline & Graph Editor
        if let masksGroup = tree.properties.findGroup(named: "masks"),
           let masks = masksGroup.children
        {
            for maskNode in masks {
                for child in maskNode.children ?? [] {
                    let lowerMatch = (child.matchId ?? "").lowercased()
                    let lowerPath = child.path.lowercased()

                    if lowerMatch == "opacity" || lowerPath.hasSuffix("/opacity") {
                        let cur = child.value?.doubleValue ?? 100.0
                        let keys: [TimelineKeyframe] = (child.keys ?? []).compactMap { k in
                            guard let kv = k.value.doubleValue else { return nil }
                            let t = max(0.0, layer.start + k.time * stretchFactor)
                            return TimelineKeyframe(time: t, value: kv, interpolation: mapInterp(k))
                        }
                        tracks.append(EffectParameterTrack(
                            effectUid: maskNode.uid,
                            effectName: maskNode.name,
                            paramName: "Opacity",
                            paramPath: child.path,
                            minValue: 0.0,
                            maxValue: 100.0,
                            dragStep: 0.5,
                            unitSuffix: "%",
                            baseValue: cur,
                            keyframes: keys,
                            isVisibleInGraph: !keys.isEmpty || colorIdx < 4,
                            isMuted: false,
                            colorIndex: colorIdx
                        ))
                        colorIdx += 1
                    } else if lowerMatch == "feather" || lowerPath.hasSuffix("/feather") {
                        let cur = child.value?.doubleArray?.first ?? child.value?.doubleValue ?? 0.0
                        let keys: [TimelineKeyframe] = (child.keys ?? []).compactMap { k in
                            guard let kv = k.value.doubleArray?.first ?? k.value.doubleValue else { return nil }
                            let t = max(0.0, layer.start + k.time * stretchFactor)
                            return TimelineKeyframe(time: t, value: kv, interpolation: mapInterp(k))
                        }
                        tracks.append(EffectParameterTrack(
                            effectUid: maskNode.uid,
                            effectName: maskNode.name,
                            paramName: "Feather",
                            paramPath: child.path,
                            minValue: 0.0,
                            maxValue: 250.0,
                            dragStep: 0.5,
                            unitSuffix: "px",
                            baseValue: cur,
                            keyframes: keys,
                            isVisibleInGraph: !keys.isEmpty || colorIdx < 4,
                            isMuted: false,
                            colorIndex: colorIdx
                        ))
                        colorIdx += 1
                    } else if lowerMatch == "expansion" || lowerPath.hasSuffix("/expansion") {
                        let cur = child.value?.doubleValue ?? 0.0
                        let keys: [TimelineKeyframe] = (child.keys ?? []).compactMap { k in
                            guard let kv = k.value.doubleValue else { return nil }
                            let t = max(0.0, layer.start + k.time * stretchFactor)
                            return TimelineKeyframe(time: t, value: kv, interpolation: mapInterp(k))
                        }
                        tracks.append(EffectParameterTrack(
                            effectUid: maskNode.uid,
                            effectName: maskNode.name,
                            paramName: "Expansion",
                            paramPath: child.path,
                            minValue: -200.0,
                            maxValue: 200.0,
                            dragStep: 0.5,
                            unitSuffix: "px",
                            baseValue: cur,
                            keyframes: keys,
                            isVisibleInGraph: !keys.isEmpty || colorIdx < 4,
                            isMuted: false,
                            colorIndex: colorIdx
                        ))
                        colorIdx += 1
                    }
                }
            }
        }

        return tracks
    }

    func applyLivePreview(
        time: Double,
        transformsByLayer: [UInt64: EvaluatedLayerTransform]
    ) async {
        await applyLivePreview(time: time, transformsByLayer: transformsByLayer, effectValuesByLayer: [:])
    }

    func applyLivePreview(
        time: Double,
        transformsByLayer: [UInt64: EvaluatedLayerTransform],
        effectValuesByLayer: [UInt64: [String: Double]]
    ) async {
        let clamped = max(0.0, time)
        engine.currentTime = clamped
        _ = await engine.execute("time.set", params: ["time": clamped], refresh: false)

        for (layerId, xform) in transformsByLayer {
            let merge = "kf-editor-live-\(layerId)"
            _ = await engine.execute(
                "prop.set",
                params: [
                    "layer": layerId,
                    "path": "transform/position",
                    "value": [xform.positionX, xform.positionY],
                    "merge": merge,
                ],
                refresh: false
            )
            _ = await engine.execute(
                "prop.set",
                params: [
                    "layer": layerId,
                    "path": "transform/scale",
                    "value": [xform.scaleX, xform.scaleY],
                    "merge": merge,
                ],
                refresh: false
            )
            _ = await engine.execute(
                "prop.set",
                params: [
                    "layer": layerId,
                    "path": "transform/rotation",
                    "value": xform.rotation,
                    "merge": merge,
                ],
                refresh: false
            )
            _ = await engine.execute(
                "prop.set",
                params: [
                    "layer": layerId,
                    "path": "transform/opacity",
                    "value": xform.opacity,
                    "merge": merge,
                ],
                refresh: false
            )
        }

        for (layerId, paramMap) in effectValuesByLayer {
            let merge = "kf-editor-fx-\(layerId)"
            for (path, val) in paramMap {
                let encodedValue: Any = path.lowercased().hasSuffix("/feather") ? [val, val] : val
                _ = await engine.execute(
                    "prop.set",
                    params: [
                        "layer": layerId,
                        "path": path,
                        "value": encodedValue,
                        "merge": merge,
                    ],
                    refresh: false
                )
            }
        }

        await engine.renderCurrentFrame()
    }

    func bakeAnimationToEngine(
        layerId: UInt64,
        document: LayerAnimationDocument,
        fps: Double
    ) async -> Bool {
        let transformKeyTimes = document.orderedTracks.flatMap { $0.keyframes.map(\.time) }
        let effectKeyTimes = document.effectTracks.flatMap { $0.keyframes.map(\.time) }
        let allKeyTimes = transformKeyTimes + effectKeyTimes
        guard let minT = allKeyTimes.min(), let maxT = allKeyTimes.max() else { return false }

        let safeFps = max(1.0, fps)
        let startFrame = KeyframeCurveEvaluator.frameIndex(for: minT, fps: safeFps)
        let endFrame = max(startFrame, KeyframeCurveEvaluator.frameIndex(for: maxT, fps: safeFps))

        let spanFrames = endFrame - startFrame
        let strideFrames = max(1, spanFrames / 120)

        let posAnimated = document.track(for: .positionX).isAnimated || document.track(for: .positionY).isAnimated
        let scaleAnimated = document.track(for: .scaleX).isAnimated || document.track(for: .scaleY).isAnimated
        let rotAnimated = document.track(for: .rotation).isAnimated
        let opAnimated = document.track(for: .opacity).isAnimated
        let animatedEffectTracks = document.effectTracks.filter(\.isAnimated)

        let originalTime = engine.currentTime
        var sampleFrames: [Int] = Array(stride(from: startFrame, through: endFrame, by: strideFrames))
        if sampleFrames.last != endFrame {
            sampleFrames.append(endFrame)
        }

        for frame in sampleFrames {
            let t = KeyframeCurveEvaluator.time(forFrame: frame, fps: safeFps)
            let xform = KeyframeCurveEvaluator.evaluate(document: document, at: t)

            if posAnimated {
                _ = await engine.execute(
                    "prop.addKey",
                    params: [
                        "layer": layerId,
                        "path": "transform/position",
                        "time": t,
                        "timeBase": "comp",
                        "value": [xform.positionX, xform.positionY],
                    ],
                    refresh: false
                )
            }
            if scaleAnimated {
                _ = await engine.execute(
                    "prop.addKey",
                    params: [
                        "layer": layerId,
                        "path": "transform/scale",
                        "time": t,
                        "timeBase": "comp",
                        "value": [xform.scaleX, xform.scaleY],
                    ],
                    refresh: false
                )
            }
            if rotAnimated {
                _ = await engine.execute(
                    "prop.addKey",
                    params: [
                        "layer": layerId,
                        "path": "transform/rotation",
                        "time": t,
                        "timeBase": "comp",
                        "value": xform.rotation,
                    ],
                    refresh: false
                )
            }
            if opAnimated {
                _ = await engine.execute(
                    "prop.addKey",
                    params: [
                        "layer": layerId,
                        "path": "transform/opacity",
                        "time": t,
                        "timeBase": "comp",
                        "value": xform.opacity,
                    ],
                    refresh: false
                )
            }

            for fxTrack in animatedEffectTracks {
                let val = KeyframeCurveEvaluator.evaluate(effectTrack: fxTrack, at: t)
                let encodedValue: Any = fxTrack.paramPath.lowercased().hasSuffix("/feather") ? [val, val] : val
                _ = await engine.execute(
                    "prop.addKey",
                    params: [
                        "layer": layerId,
                        "path": fxTrack.paramPath,
                        "time": t,
                        "timeBase": "comp",
                        "value": encodedValue,
                    ],
                    refresh: false
                )
            }
        }

        _ = await engine.execute("time.set", params: ["time": originalTime], refresh: true)
        return true
    }

    func sidecarDirectoryURL() -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return docs?.appendingPathComponent("EffectCraftAnimationTimelines", isDirectory: true)
    }
}
