import Combine
import Foundation

/// Independent state manager and controller for the Advanced Keyframe Timeline Editor.
/// Maintains its own animation documents, playhead, playback loop, clipboard, selection,
/// zoom level, and undo/redo history without modifying or interfering with the existing
/// frame-based timeline (`AETimelineView`) or `EffectCraftEngine` state.
@MainActor
public final class KeyframeTimelineController: ObservableObject {

    // MARK: - Published Independent State

    @Published public private(set) var composition: AdapterCompDescriptor?
    @Published public private(set) var layers: [AdapterLayerDescriptor] = []
    @Published public var selectedLayerId: UInt64?

    /// Animation documents keyed by Layer ID (supports multi-layer & multi-property animation).
    @Published public private(set) var documentsByLayer: [UInt64: LayerAnimationDocument] = [:]

    /// Dedicated playhead & frame-accurate transport state.
    @Published public private(set) var currentTime: Double = 0.0
    @Published public private(set) var fps: Double = 30.0
    @Published public private(set) var duration: Double = 10.0
    @Published public private(set) var isPlaying: Bool = false
    @Published public var loopPlayback: Bool = true
    @Published public var snapToFrame: Bool = true
    @Published public var playbackRate: Double = 1.0

    /// Zoomable & scrollable timeline settings.
    @Published public var pixelsPerSecond: Double = 96.0
    @Published public var workspaceMode: KeyframeWorkspaceMode = .split

    /// Selection, multi-select, and clipboard.
    @Published public var selectedKeyframeIds: Set<UUID> = []
    @Published public var multiSelectMode: Bool = false
    @Published public private(set) var clipboard: KeyframeClipboardPayload?

    /// Independent undo/redo history stack (never collides with host frame timeline undo).
    @Published public private(set) var undoStack: [KeyframeEditorSnapshot] = []
    @Published public private(set) var redoStack: [KeyframeEditorSnapshot] = []

    @Published public var statusBanner: String?
    @Published public private(set) var isBaking: Bool = false

    // MARK: - Private Internals

    private weak var bridge: (any KeyframeEngineBridge)?
    private var playbackTimer: Timer?
    private var lastPlaybackTick: Date?
    private var previewTask: Task<Void, Never>?
    private var isInInteractiveTransaction: Bool = false
    private let maxUndoDepth: Int = 80

    public init(bridge: (any KeyframeEngineBridge)? = nil) {
        self.bridge = bridge
    }

    deinit {
        playbackTimer?.invalidate()
        previewTask?.cancel()
    }

    // MARK: - Computed Helpers

    public var currentFrame: Int {
        KeyframeCurveEvaluator.frameIndex(for: currentTime, fps: fps)
    }

    public var totalFrames: Int {
        max(1, KeyframeCurveEvaluator.frameIndex(for: duration, fps: fps))
    }

    public var formattedTimecode: String {
        KeyframeCurveEvaluator.formattedTimecode(time: currentTime, fps: fps)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var hasClipboard: Bool { !(clipboard?.items.isEmpty ?? true) }

    public var activeDocument: LayerAnimationDocument? {
        guard let lid = selectedLayerId else { return nil }
        return documentsByLayer[lid]
    }

    public var activeEvaluatedTransform: EvaluatedLayerTransform? {
        guard let doc = activeDocument else { return nil }
        return KeyframeCurveEvaluator.evaluate(document: doc, at: currentTime)
    }

    /// Returns all currently selected Transform keyframes in the active layer.
    public var selectedKeyframes: [(property: AnimatableProperty, keyframe: TimelineKeyframe)] {
        guard let doc = activeDocument else { return [] }
        var out: [(AnimatableProperty, TimelineKeyframe)] = []
        for prop in AnimatableProperty.allCases {
            for kf in doc.track(for: prop).keyframes where selectedKeyframeIds.contains(kf.id) {
                out.append((prop, kf))
            }
        }
        return out
    }

    /// Returns all currently selected Effect Parameter keyframes in the active layer.
    public var selectedEffectKeyframes: [(track: EffectParameterTrack, keyframe: TimelineKeyframe)] {
        guard let doc = activeDocument else { return [] }
        var out: [(EffectParameterTrack, TimelineKeyframe)] = []
        for track in doc.effectTracks {
            for kf in track.keyframes where selectedKeyframeIds.contains(kf.id) {
                out.append((track, kf))
            }
        }
        return out
    }

    // MARK: - Attachment & Non-Breaking Sync

    /// Attaches (or re-attaches) the controller to the non-breaking engine bridge and loads
    /// composition metadata, layer descriptors, and any saved sidecar animation tracks.
    public func attach(bridge: any KeyframeEngineBridge) {
        self.bridge = bridge
        syncMetadataFromBridge()
    }

    public func syncMetadataFromBridge() {
        guard let bridge else { return }
        let comp = bridge.readActiveComposition()
        let compChanged = (comp?.id != composition?.id) || (comp?.projectKey != composition?.projectKey)

        self.composition = comp
        if let comp {
            self.fps = max(1.0, comp.fps)
            self.duration = max(0.5, comp.duration)
            if compChanged {
                self.currentTime = min(max(0.0, comp.currentTime), self.duration)
                self.documentsByLayer = [:]
                self.selectedKeyframeIds = []
                self.undoStack = []
                self.redoStack = []
            }
        }

        let engineLayers = bridge.readLayers()
        self.layers = engineLayers

        if compChanged {
            loadSidecarIfAvailable()
        }

        // Ensure every layer has an independent animation document seeded non-destructively.
        for layer in engineLayers {
            let liveFxTracks = bridge.readEffectParameterTracks(layerId: layer.id)
            if var existing = documentsByLayer[layer.id] {
                existing.layerName = layer.name
                if !liveFxTracks.isEmpty {
                    existing.effectTracks = mergeEffectTracks(existing: existing.effectTracks, incoming: liveFxTracks)
                }
                documentsByLayer[layer.id] = existing
            } else {
                let initial = bridge.readInitialPropertyValues(layerId: layer.id)
                var doc = LayerAnimationDocument(
                    layerId: layer.id,
                    layerName: layer.name,
                    initialValues: initial,
                    effectTracks: liveFxTracks
                )
                let existingKeys = bridge.readExistingEngineKeyframes(layerId: layer.id)
                for (prop, keys) in existingKeys where !keys.isEmpty {
                    var track = doc.track(for: prop)
                    track.keyframes = keys.sorted { $0.time < $1.time }
                    doc.tracks[prop] = track
                }
                documentsByLayer[layer.id] = doc
            }
        }

        if let preferred = bridge.readSelectedLayerId(),
           engineLayers.contains(where: { $0.id == preferred })
        {
            if selectedLayerId == nil || compChanged {
                selectedLayerId = preferred
            }
        } else if selectedLayerId == nil || !engineLayers.contains(where: { $0.id == selectedLayerId }) {
            selectedLayerId = engineLayers.first?.id
        }
    }

    private func mergeEffectTracks(existing: [EffectParameterTrack], incoming: [EffectParameterTrack]) -> [EffectParameterTrack] {
        let existingByPath = Dictionary(uniqueKeysWithValues: existing.map { ($0.paramPath, $0) })
        var merged: [EffectParameterTrack] = []
        for var inc in incoming {
            if let prev = existingByPath[inc.paramPath] {
                // Preserve user-edited keyframes & Bezier handles if present
                if !prev.keyframes.isEmpty {
                    inc.keyframes = prev.keyframes
                }
                inc.isVisibleInGraph = prev.isVisibleInGraph
                inc.isMuted = prev.isMuted
            }
            merged.append(inc)
        }
        return merged
    }

    public func selectLayer(_ layerId: UInt64) {
        guard layers.contains(where: { $0.id == layerId }) else { return }
        selectedLayerId = layerId
        selectedKeyframeIds = []
    }

    // MARK: - Independent Undo / Redo Transactions

    public func beginInteractiveEdit(label: String) {
        guard !isInInteractiveTransaction else { return }
        pushUndoSnapshot(label: label)
        isInInteractiveTransaction = true
    }

    public func endInteractiveEdit() {
        isInInteractiveTransaction = false
        persistSidecar()
    }

    private func recordUndoableEdit(label: String, _ mutation: () -> Void) {
        if !isInInteractiveTransaction {
            pushUndoSnapshot(label: label)
        }
        mutation()
        if !isInInteractiveTransaction {
            persistSidecar()
        }
        scheduleLivePreviewSync()
    }

    private func pushUndoSnapshot(label: String) {
        let snap = KeyframeEditorSnapshot(
            label: label,
            documentsByLayer: documentsByLayer,
            selectedKeyframeIds: selectedKeyframeIds
        )
        undoStack.append(snap)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        let current = KeyframeEditorSnapshot(
            label: previous.label,
            documentsByLayer: documentsByLayer,
            selectedKeyframeIds: selectedKeyframeIds
        )
        redoStack.append(current)
        documentsByLayer = previous.documentsByLayer
        selectedKeyframeIds = previous.selectedKeyframeIds
        statusBanner = "تراجع: \(previous.label)"
        persistSidecar()
        scheduleLivePreviewSync()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        let current = KeyframeEditorSnapshot(
            label: next.label,
            documentsByLayer: documentsByLayer,
            selectedKeyframeIds: selectedKeyframeIds
        )
        undoStack.append(current)
        documentsByLayer = next.documentsByLayer
        selectedKeyframeIds = next.selectedKeyframeIds
        statusBanner = "إعادة: \(next.label)"
        persistSidecar()
        scheduleLivePreviewSync()
    }

    // MARK: - Frame-Accurate Navigation & Real-Time Playback

    public func scrub(toTime rawTime: Double, snap: Bool? = nil) {
        let shouldSnap = snap ?? snapToFrame
        let clamped = min(max(0.0, rawTime), duration)
        currentTime = shouldSnap ? KeyframeCurveEvaluator.snapToFrame(clamped, fps: fps, duration: duration) : clamped
        scheduleLivePreviewSync()
    }

    public func scrub(toFrame frame: Int) {
        let clampedFrame = min(max(0, frame), totalFrames)
        currentTime = min(KeyframeCurveEvaluator.time(forFrame: clampedFrame, fps: fps), duration)
        scheduleLivePreviewSync()
    }

    public func stepFrames(_ delta: Int) {
        stopPlayback()
        scrub(toFrame: currentFrame + delta)
    }

    public func jumpToStart() {
        stopPlayback()
        scrub(toTime: 0.0, snap: true)
    }

    public func jumpToEnd() {
        stopPlayback()
        scrub(toTime: duration, snap: true)
    }

    public func jumpToNextKeyframe() {
        guard let doc = activeDocument else { return }
        let allTimes = (
            doc.orderedTracks.flatMap { $0.keyframes.map(\.time) }
            + doc.effectTracks.flatMap { $0.keyframes.map(\.time) }
        ).sorted()
        let eps = 0.5 / max(1.0, fps)
        if let next = allTimes.first(where: { $0 > currentTime + eps }) {
            scrub(toTime: next, snap: false)
        }
    }

    public func jumpToPreviousKeyframe() {
        guard let doc = activeDocument else { return }
        let allTimes = (
            doc.orderedTracks.flatMap { $0.keyframes.map(\.time) }
            + doc.effectTracks.flatMap { $0.keyframes.map(\.time) }
        ).sorted()
        let eps = 0.5 / max(1.0, fps)
        if let prev = allTimes.last(where: { $0 < currentTime - eps }) {
            scrub(toTime: prev, snap: false)
        }
    }

    public func togglePlayback() {
        if isPlaying {
            stopPlayback()
        } else {
            startPlayback()
        }
    }

    public func startPlayback() {
        guard !isPlaying else { return }
        if currentTime >= duration - (1.0 / max(1.0, fps)) {
            currentTime = 0.0
        }
        isPlaying = true
        lastPlaybackTick = Date()
        let interval = 1.0 / max(15.0, min(fps, 60.0))
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.advancePlaybackTick()
            }
        }
    }

    public func stopPlayback() {
        isPlaying = false
        playbackTimer?.invalidate()
        playbackTimer = nil
        lastPlaybackTick = nil
    }

    private func advancePlaybackTick() {
        guard isPlaying else { return }
        let now = Date()
        let dt = now.timeIntervalSince(lastPlaybackTick ?? now) * playbackRate
        lastPlaybackTick = now
        let nextTime = currentTime + dt
        if nextTime >= duration {
            if loopPlayback {
                currentTime = 0.0
            } else {
                currentTime = duration
                stopPlayback()
            }
        } else {
            currentTime = nextTime
        }
        scheduleLivePreviewSync()
    }

    // MARK: - Keyframe CRUD (Add, Select, Move, Duplicate, Copy, Paste, Delete)

    public func keyframeAtPlayhead(for property: AnimatableProperty) -> TimelineKeyframe? {
        guard let doc = activeDocument else { return nil }
        let tol = 0.5 / max(1.0, fps)
        return doc.track(for: property).keyframes.first(where: { abs($0.time - currentTime) <= tol })
    }

    @discardableResult
    public func addKeyframe(
        property: AnimatableProperty,
        atTime rawTime: Double? = nil,
        value rawValue: Double? = nil,
        interpolation: KeyframeInterpolation = .easeInOut
    ) -> TimelineKeyframe? {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return nil }
        var track = doc.track(for: property)
        let t0 = rawTime ?? currentTime
        let targetTime = snapToFrame
            ? KeyframeCurveEvaluator.snapToFrame(t0, fps: fps, duration: duration)
            : min(max(0.0, t0), duration)
        let evaluated = rawValue ?? KeyframeCurveEvaluator.evaluate(track: track, at: targetTime)
        let clampedVal = property.clamp(evaluated)
        let tol = 0.45 / max(1.0, fps)

        var createdOrUpdated: TimelineKeyframe?
        recordUndoableEdit(label: "إضافة كي فريم \(property.shortCode)") {
            if let existingIdx = track.keyframes.firstIndex(where: { abs($0.time - targetTime) <= tol }) {
                track.keyframes[existingIdx].value = clampedVal
                createdOrUpdated = track.keyframes[existingIdx]
            } else {
                let kf = TimelineKeyframe(
                    time: targetTime,
                    value: clampedVal,
                    interpolation: interpolation
                )
                track.keyframes.append(kf)
                track.sortKeyframes()
                createdOrUpdated = kf
            }
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
            if let kf = createdOrUpdated {
                selectedKeyframeIds = [kf.id]
            }
        }
        return createdOrUpdated
    }

    public func toggleKeyframeAtPlayhead(for property: AnimatableProperty) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        let tol = 0.5 / max(1.0, fps)
        var track = doc.track(for: property)
        if let idx = track.keyframes.firstIndex(where: { abs($0.time - currentTime) <= tol }) {
            let removedId = track.keyframes[idx].id
            recordUndoableEdit(label: "حذف كي فريم \(property.shortCode)") {
                track.keyframes.remove(at: idx)
                doc.tracks[property] = track
                documentsByLayer[lid] = doc
                selectedKeyframeIds.remove(removedId)
            }
        } else {
            _ = addKeyframe(property: property, atTime: currentTime, value: nil, interpolation: .easeInOut)
        }
    }

    public func addKeyframesForAllVisibleTracks() {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        let targetTime = snapToFrame
            ? KeyframeCurveEvaluator.snapToFrame(currentTime, fps: fps, duration: duration)
            : currentTime
        let tol = 0.45 / max(1.0, fps)
        var newSelection: Set<UUID> = []

        recordUndoableEdit(label: "إضافة كي فريم لكل الخصائص") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                guard track.isVisibleInGraph else { continue }
                let val = KeyframeCurveEvaluator.evaluate(track: track, at: targetTime)
                if let idx = track.keyframes.firstIndex(where: { abs($0.time - targetTime) <= tol }) {
                    track.keyframes[idx].value = val
                    newSelection.insert(track.keyframes[idx].id)
                } else {
                    let kf = TimelineKeyframe(time: targetTime, value: val, interpolation: .easeInOut)
                    track.keyframes.append(kf)
                    track.sortKeyframes()
                    newSelection.insert(kf.id)
                }
                doc.tracks[prop] = track
            }
            documentsByLayer[lid] = doc
            selectedKeyframeIds = newSelection
        }
        statusBanner = "تمت إضافة كي فريم لـ \(newSelection.count) مسار"
    }

    /// Sets the live value of a property channel at the current playhead.
    /// If the track already has keyframes, updates/creates a keyframe at the playhead (auto-keyframe);
    /// otherwise updates the channel's base value.
    public func setLiveValue(for property: AnimatableProperty, value rawValue: Double) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        var track = doc.track(for: property)
        let clamped = property.clamp(rawValue)
        let tol = 0.5 / max(1.0, fps)

        recordUndoableEdit(label: "تعديل \(property.shortCode)") {
            if track.keyframes.isEmpty {
                track.baseValue = clamped
            } else if let idx = track.keyframes.firstIndex(where: { abs($0.time - currentTime) <= tol }) {
                track.keyframes[idx].value = clamped
            } else {
                let targetTime = snapToFrame
                    ? KeyframeCurveEvaluator.snapToFrame(currentTime, fps: fps, duration: duration)
                    : currentTime
                let kf = TimelineKeyframe(time: targetTime, value: clamped, interpolation: .easeInOut)
                track.keyframes.append(kf)
                track.sortKeyframes()
                selectedKeyframeIds = [kf.id]
            }
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
        }
    }

    public func selectKeyframe(_ id: UUID, additive: Bool? = nil) {
        let isAdditive = additive ?? multiSelectMode
        if isAdditive {
            if selectedKeyframeIds.contains(id) {
                selectedKeyframeIds.remove(id)
            } else {
                selectedKeyframeIds.insert(id)
            }
        } else {
            selectedKeyframeIds = [id]
        }
    }

    public func selectAllKeyframes(for property: AnimatableProperty? = nil) {
        guard let doc = activeDocument else { return }
        if let property {
            selectedKeyframeIds = Set(doc.track(for: property).keyframes.map(\.id))
        } else {
            let transformIds = doc.orderedTracks.flatMap { $0.keyframes.map(\.id) }
            let effectIds = doc.effectTracks.flatMap { $0.keyframes.map(\.id) }
            selectedKeyframeIds = Set(transformIds + effectIds)
        }
    }

    public func deselectAllKeyframes() {
        selectedKeyframeIds = []
    }

    public func toggleTrackVisibilityInGraph(_ property: AnimatableProperty) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        var track = doc.track(for: property)
        track.isVisibleInGraph.toggle()
        doc.tracks[property] = track
        documentsByLayer[lid] = doc
    }

    public func toggleTrackMute(_ property: AnimatableProperty) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        recordUndoableEdit(label: "كتم/تفعيل \(property.shortCode)") {
            var track = doc.track(for: property)
            track.isMuted.toggle()
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
        }
    }

    // MARK: - Effect Parameter Keyframe CRUD (Unified with Keyframe Timeline & Bezier Graph)

    public func effectKeyframeAtPlayhead(for paramPath: String) -> TimelineKeyframe? {
        guard let doc = activeDocument, let track = doc.effectTrack(for: paramPath) else { return nil }
        let tol = 0.5 / max(1.0, fps)
        return track.keyframes.first(where: { abs($0.time - currentTime) <= tol })
    }

    /// Registers or reveals a numeric effect parameter track on the active layer so it is
    /// immediately editable in the Dope Sheet and Bezier Graph Editor.
    public func ensureEffectTrack(_ track: EffectParameterTrack) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        if let idx = doc.effectTracks.firstIndex(where: { $0.paramPath == track.paramPath }) {
            doc.effectTracks[idx].isVisibleInGraph = true
        } else {
            var copy = track
            copy.isVisibleInGraph = true
            copy.colorIndex = doc.effectTracks.count
            doc.effectTracks.append(copy)
        }
        documentsByLayer[lid] = doc
    }

    @discardableResult
    public func addEffectKeyframe(
        paramPath: String,
        atTime rawTime: Double? = nil,
        value rawValue: Double? = nil,
        interpolation: KeyframeInterpolation = .easeInOut
    ) -> TimelineKeyframe? {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return nil }

        var track = doc.effectTracks[tIdx]
        let t0 = rawTime ?? currentTime
        let targetTime = snapToFrame
            ? KeyframeCurveEvaluator.snapToFrame(t0, fps: fps, duration: duration)
            : min(max(0.0, t0), duration)
        let evaluated = rawValue ?? KeyframeCurveEvaluator.evaluate(effectTrack: track, at: targetTime)
        let clampedVal = track.clamp(evaluated)
        let tol = 0.45 / max(1.0, fps)

        var created: TimelineKeyframe?
        recordUndoableEdit(label: "إضافة كي فريم \(track.paramName)") {
            if let existingIdx = track.keyframes.firstIndex(where: { abs($0.time - targetTime) <= tol }) {
                track.keyframes[existingIdx].value = clampedVal
                created = track.keyframes[existingIdx]
            } else {
                let kf = TimelineKeyframe(time: targetTime, value: clampedVal, interpolation: interpolation)
                track.keyframes.append(kf)
                track.sortKeyframes()
                created = kf
            }
            track.isVisibleInGraph = true
            doc.effectTracks[tIdx] = track
            documentsByLayer[lid] = doc
            if let kf = created {
                selectedKeyframeIds = [kf.id]
            }
        }
        return created
    }

    public func toggleEffectKeyframeAtPlayhead(paramPath: String) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }

        let tol = 0.5 / max(1.0, fps)
        var track = doc.effectTracks[tIdx]
        if let idx = track.keyframes.firstIndex(where: { abs($0.time - currentTime) <= tol }) {
            let removedId = track.keyframes[idx].id
            recordUndoableEdit(label: "حذف كي فريم \(track.paramName)") {
                track.keyframes.remove(at: idx)
                doc.effectTracks[tIdx] = track
                documentsByLayer[lid] = doc
                selectedKeyframeIds.remove(removedId)
            }
        } else {
            _ = addEffectKeyframe(paramPath: paramPath, atTime: currentTime, value: nil, interpolation: .easeInOut)
        }
    }

    public func setLiveEffectValue(paramPath: String, value rawValue: Double) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }

        var track = doc.effectTracks[tIdx]
        let clamped = track.clamp(rawValue)
        let tol = 0.5 / max(1.0, fps)

        recordUndoableEdit(label: "تعديل \(track.paramName)") {
            if track.keyframes.isEmpty {
                track.baseValue = clamped
            } else if let idx = track.keyframes.firstIndex(where: { abs($0.time - currentTime) <= tol }) {
                track.keyframes[idx].value = clamped
            } else {
                let targetTime = snapToFrame
                    ? KeyframeCurveEvaluator.snapToFrame(currentTime, fps: fps, duration: duration)
                    : currentTime
                let kf = TimelineKeyframe(time: targetTime, value: clamped, interpolation: .easeInOut)
                track.keyframes.append(kf)
                track.sortKeyframes()
                selectedKeyframeIds = [kf.id]
            }
            doc.effectTracks[tIdx] = track
            documentsByLayer[lid] = doc
        }
    }

    public func setEffectKeyframePosition(
        id: UUID,
        paramPath: String,
        time rawTime: Double,
        value rawValue: Double? = nil,
        snap: Bool? = nil
    ) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }

        var track = doc.effectTracks[tIdx]
        guard let idx = track.keyframes.firstIndex(where: { $0.id == id }) else { return }

        let shouldSnap = snap ?? snapToFrame
        let clampedT = min(max(0.0, rawTime), duration)
        let finalT = shouldSnap ? KeyframeCurveEvaluator.snapToFrame(clampedT, fps: fps, duration: duration) : clampedT

        recordUndoableEdit(label: "تعديل كي فريم \(track.paramName)") {
            track.keyframes[idx].time = finalT
            if let rawValue {
                track.keyframes[idx].value = track.clamp(rawValue)
            }
            track.sortKeyframes()
            doc.effectTracks[tIdx] = track
            documentsByLayer[lid] = doc
        }
    }

    public func updateEffectBezierHandles(
        keyframeId: UUID,
        paramPath: String,
        inTangent: BezierTangent? = nil,
        outTangent: BezierTangent? = nil
    ) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }

        var track = doc.effectTracks[tIdx]
        guard let idx = track.keyframes.firstIndex(where: { $0.id == keyframeId }) else { return }

        recordUndoableEdit(label: "تعديل مقابض Bezier \(track.paramName)") {
            var kf = track.keyframes[idx]
            kf.interpolation = .customBezier
            if let inT = inTangent {
                kf.inTangent = BezierTangent(dx: inT.dx, dy: inT.dy)
                if kf.tangentsLinked && outTangent == nil {
                    kf.outTangent = BezierTangent(dx: inT.dx, dy: inT.dy)
                }
            }
            if let outT = outTangent {
                kf.outTangent = BezierTangent(dx: outT.dx, dy: outT.dy)
                if kf.tangentsLinked && inTangent == nil {
                    kf.inTangent = BezierTangent(dx: outT.dx, dy: outT.dy)
                }
            }
            track.keyframes[idx] = kf
            doc.effectTracks[tIdx] = track
            documentsByLayer[lid] = doc
        }
    }

    public func toggleEffectTrackVisibility(_ paramPath: String) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let idx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }
        doc.effectTracks[idx].isVisibleInGraph.toggle()
        documentsByLayer[lid] = doc
    }

    public func toggleEffectTrackMute(_ paramPath: String) {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let idx = doc.effectTracks.firstIndex(where: { $0.paramPath == paramPath })
        else { return }
        recordUndoableEdit(label: "كتم/تفعيل \(doc.effectTracks[idx].paramName)") {
            doc.effectTracks[idx].isMuted.toggle()
            documentsByLayer[lid] = doc
        }
    }

    /// Moves all currently selected keyframes (Transform + Effect tracks) by `(deltaTime, deltaValue)`.
    public func moveSelectedKeyframes(
        deltaTime: Double,
        deltaValue: Double = 0.0,
        snap: Bool? = nil
    ) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid], !selectedKeyframeIds.isEmpty else { return }
        let shouldSnap = snap ?? snapToFrame

        recordUndoableEdit(label: "تحريك الكي فريم") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                var changed = false
                for idx in track.keyframes.indices where selectedKeyframeIds.contains(track.keyframes[idx].id) {
                    let rawT = min(max(0.0, track.keyframes[idx].time + deltaTime), duration)
                    track.keyframes[idx].time = shouldSnap
                        ? KeyframeCurveEvaluator.snapToFrame(rawT, fps: fps, duration: duration)
                        : rawT
                    if abs(deltaValue) > 1e-9 {
                        track.keyframes[idx].value = prop.clamp(track.keyframes[idx].value + deltaValue)
                    }
                    changed = true
                }
                if changed {
                    track.sortKeyframes()
                    doc.tracks[prop] = track
                }
            }
            for tIdx in doc.effectTracks.indices {
                var changed = false
                for kIdx in doc.effectTracks[tIdx].keyframes.indices where selectedKeyframeIds.contains(doc.effectTracks[tIdx].keyframes[kIdx].id) {
                    let rawT = min(max(0.0, doc.effectTracks[tIdx].keyframes[kIdx].time + deltaTime), duration)
                    doc.effectTracks[tIdx].keyframes[kIdx].time = shouldSnap
                        ? KeyframeCurveEvaluator.snapToFrame(rawT, fps: fps, duration: duration)
                        : rawT
                    if abs(deltaValue) > 1e-9 {
                        let clamped = doc.effectTracks[tIdx].clamp(doc.effectTracks[tIdx].keyframes[kIdx].value + deltaValue)
                        doc.effectTracks[tIdx].keyframes[kIdx].value = clamped
                    }
                    changed = true
                }
                if changed {
                    doc.effectTracks[tIdx].sortKeyframes()
                }
            }
            documentsByLayer[lid] = doc
        }
    }

    /// Moves a specific keyframe directly to an exact `(time, value)` (used by Dope Sheet & Graph Editor drag).
    public func setKeyframePosition(
        id: UUID,
        property: AnimatableProperty,
        time rawTime: Double,
        value rawValue: Double? = nil,
        snap: Bool? = nil
    ) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        var track = doc.track(for: property)
        guard let idx = track.keyframes.firstIndex(where: { $0.id == id }) else { return }

        let shouldSnap = snap ?? snapToFrame
        let clampedT = min(max(0.0, rawTime), duration)
        let finalT = shouldSnap ? KeyframeCurveEvaluator.snapToFrame(clampedT, fps: fps, duration: duration) : clampedT

        recordUndoableEdit(label: "تعديل موضع الكي فريم") {
            track.keyframes[idx].time = finalT
            if let rawValue {
                track.keyframes[idx].value = property.clamp(rawValue)
            }
            track.sortKeyframes()
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
        }
    }

    public func setInterpolationForSelected(_ interpolation: KeyframeInterpolation) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid], !selectedKeyframeIds.isEmpty else { return }
        recordUndoableEdit(label: "منحنى \(interpolation.arabicLabel)") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                var changed = false
                for idx in track.keyframes.indices where selectedKeyframeIds.contains(track.keyframes[idx].id) {
                    track.keyframes[idx].applyInterpolationPreset(interpolation)
                    changed = true
                }
                if changed {
                    doc.tracks[prop] = track
                }
            }
            for tIdx in doc.effectTracks.indices {
                for kIdx in doc.effectTracks[tIdx].keyframes.indices where selectedKeyframeIds.contains(doc.effectTracks[tIdx].keyframes[kIdx].id) {
                    doc.effectTracks[tIdx].keyframes[kIdx].applyInterpolationPreset(interpolation)
                }
            }
            documentsByLayer[lid] = doc
        }
        statusBanner = "تم تطبيق منحنى \(interpolation.arabicLabel)"
    }

    /// Updates editable Bezier handles for a specific keyframe in the Graph Editor.
    /// Automatically switches the keyframe to `.customBezier` and respects `tangentsLinked`.
    public func updateBezierHandles(
        keyframeId: UUID,
        property: AnimatableProperty,
        inTangent: BezierTangent? = nil,
        outTangent: BezierTangent? = nil
    ) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        var track = doc.track(for: property)
        guard let idx = track.keyframes.firstIndex(where: { $0.id == keyframeId }) else { return }

        recordUndoableEdit(label: "تعديل مقابض Bezier") {
            var kf = track.keyframes[idx]
            kf.interpolation = .customBezier
            if let inT = inTangent {
                kf.inTangent = BezierTangent(dx: inT.dx, dy: inT.dy)
                if kf.tangentsLinked && outTangent == nil {
                    kf.outTangent = BezierTangent(dx: inT.dx, dy: inT.dy)
                }
            }
            if let outT = outTangent {
                kf.outTangent = BezierTangent(dx: outT.dx, dy: outT.dy)
                if kf.tangentsLinked && inTangent == nil {
                    kf.inTangent = BezierTangent(dx: outT.dx, dy: outT.dy)
                }
            }
            track.keyframes[idx] = kf
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
        }
    }

    public func toggleTangentsLinkedForSelected() {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid], !selectedKeyframeIds.isEmpty else { return }
        recordUndoableEdit(label: "ربط/فصل مقابض Bezier") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                var changed = false
                for idx in track.keyframes.indices where selectedKeyframeIds.contains(track.keyframes[idx].id) {
                    track.keyframes[idx].tangentsLinked.toggle()
                    changed = true
                }
                if changed {
                    doc.tracks[prop] = track
                }
            }
            for tIdx in doc.effectTracks.indices {
                for kIdx in doc.effectTracks[tIdx].keyframes.indices where selectedKeyframeIds.contains(doc.effectTracks[tIdx].keyframes[kIdx].id) {
                    doc.effectTracks[tIdx].keyframes[kIdx].tangentsLinked.toggle()
                }
            }
            documentsByLayer[lid] = doc
        }
    }

    @discardableResult
    public func duplicateSelectedKeyframes(offsetFrames: Int = 5) -> Set<UUID> {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid], !selectedKeyframeIds.isEmpty else { return [] }
        let dt = Double(offsetFrames) / max(1.0, fps)
        var createdIds: Set<UUID> = []

        recordUndoableEdit(label: "تكرار الكي فريم") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                let toDuplicate = track.keyframes.filter { selectedKeyframeIds.contains($0.id) }
                guard !toDuplicate.isEmpty else { continue }
                for kf in toDuplicate {
                    let targetT = min(max(0.0, kf.time + dt), duration)
                    let snappedT = snapToFrame ? KeyframeCurveEvaluator.snapToFrame(targetT, fps: fps, duration: duration) : targetT
                    let copy = TimelineKeyframe(
                        id: UUID(),
                        time: snappedT,
                        value: kf.value,
                        interpolation: kf.interpolation,
                        inTangent: kf.inTangent,
                        outTangent: kf.outTangent,
                        tangentsLinked: kf.tangentsLinked
                    )
                    track.keyframes.append(copy)
                    createdIds.insert(copy.id)
                }
                track.sortKeyframes()
                doc.tracks[prop] = track
            }
            for tIdx in doc.effectTracks.indices {
                let toDuplicate = doc.effectTracks[tIdx].keyframes.filter { selectedKeyframeIds.contains($0.id) }
                guard !toDuplicate.isEmpty else { continue }
                for kf in toDuplicate {
                    let targetT = min(max(0.0, kf.time + dt), duration)
                    let snappedT = snapToFrame ? KeyframeCurveEvaluator.snapToFrame(targetT, fps: fps, duration: duration) : targetT
                    let copy = TimelineKeyframe(
                        id: UUID(),
                        time: snappedT,
                        value: kf.value,
                        interpolation: kf.interpolation,
                        inTangent: kf.inTangent,
                        outTangent: kf.outTangent,
                        tangentsLinked: kf.tangentsLinked
                    )
                    doc.effectTracks[tIdx].keyframes.append(copy)
                    createdIds.insert(copy.id)
                }
                doc.effectTracks[tIdx].sortKeyframes()
            }
            documentsByLayer[lid] = doc
            selectedKeyframeIds = createdIds
        }
        statusBanner = "تم تكرار \(createdIds.count) كي فريم"
        return createdIds
    }

    public func copySelectedKeyframes() {
        let selectedT = selectedKeyframes
        let selectedFx = selectedEffectKeyframes
        guard !selectedT.isEmpty || !selectedFx.isEmpty else { return }

        let allTimes = selectedT.map(\.keyframe.time) + selectedFx.map(\.keyframe.time)
        let anchorTime = allTimes.min() ?? 0.0
        var items: [CopiedKeyframeItem] = selectedT.map { pair in
            CopiedKeyframeItem(
                property: pair.property,
                effectParamPath: nil,
                relativeTime: pair.keyframe.time - anchorTime,
                value: pair.keyframe.value,
                interpolation: pair.keyframe.interpolation,
                inTangent: pair.keyframe.inTangent,
                outTangent: pair.keyframe.outTangent,
                tangentsLinked: pair.keyframe.tangentsLinked
            )
        }
        items.append(contentsOf: selectedFx.map { pair in
            CopiedKeyframeItem(
                property: nil,
                effectParamPath: pair.track.paramPath,
                relativeTime: pair.keyframe.time - anchorTime,
                value: pair.keyframe.value,
                interpolation: pair.keyframe.interpolation,
                inTangent: pair.keyframe.inTangent,
                outTangent: pair.keyframe.outTangent,
                tangentsLinked: pair.keyframe.tangentsLinked
            )
        })
        clipboard = KeyframeClipboardPayload(items: items)
        statusBanner = "تم نسخ \(items.count) كي فريم"
    }

    @discardableResult
    public func pasteKeyframesAtPlayhead(overrideProperty: AnimatableProperty? = nil) -> Set<UUID> {
        guard let lid = selectedLayerId,
              var doc = documentsByLayer[lid],
              let payload = clipboard,
              !payload.items.isEmpty
        else { return [] }

        var pastedIds: Set<UUID> = []
        let tol = 0.45 / max(1.0, fps)

        recordUndoableEdit(label: "لصق الكي فريم") {
            for item in payload.items {
                let rawT = min(max(0.0, currentTime + item.relativeTime), duration)
                let finalT = snapToFrame ? KeyframeCurveEvaluator.snapToFrame(rawT, fps: fps, duration: duration) : rawT

                if let targetProp = overrideProperty ?? item.property {
                    var track = doc.track(for: targetProp)
                    let val = targetProp.clamp(item.value)
                    if let existingIdx = track.keyframes.firstIndex(where: { abs($0.time - finalT) <= tol }) {
                        let updated = TimelineKeyframe(
                            id: track.keyframes[existingIdx].id,
                            time: finalT,
                            value: val,
                            interpolation: item.interpolation,
                            inTangent: item.inTangent,
                            outTangent: item.outTangent,
                            tangentsLinked: item.tangentsLinked
                        )
                        track.keyframes[existingIdx] = updated
                        pastedIds.insert(updated.id)
                    } else {
                        let fresh = TimelineKeyframe(
                            id: UUID(),
                            time: finalT,
                            value: val,
                            interpolation: item.interpolation,
                            inTangent: item.inTangent,
                            outTangent: item.outTangent,
                            tangentsLinked: item.tangentsLinked
                        )
                        track.keyframes.append(fresh)
                        pastedIds.insert(fresh.id)
                    }
                    track.sortKeyframes()
                    doc.tracks[targetProp] = track
                } else if let fxPath = item.effectParamPath,
                          let tIdx = doc.effectTracks.firstIndex(where: { $0.paramPath == fxPath })
                {
                    let val = doc.effectTracks[tIdx].clamp(item.value)
                    if let existingIdx = doc.effectTracks[tIdx].keyframes.firstIndex(where: { abs($0.time - finalT) <= tol }) {
                        let updated = TimelineKeyframe(
                            id: doc.effectTracks[tIdx].keyframes[existingIdx].id,
                            time: finalT,
                            value: val,
                            interpolation: item.interpolation,
                            inTangent: item.inTangent,
                            outTangent: item.outTangent,
                            tangentsLinked: item.tangentsLinked
                        )
                        doc.effectTracks[tIdx].keyframes[existingIdx] = updated
                        pastedIds.insert(updated.id)
                    } else {
                        let fresh = TimelineKeyframe(
                            id: UUID(),
                            time: finalT,
                            value: val,
                            interpolation: item.interpolation,
                            inTangent: item.inTangent,
                            outTangent: item.outTangent,
                            tangentsLinked: item.tangentsLinked
                        )
                        doc.effectTracks[tIdx].keyframes.append(fresh)
                        pastedIds.insert(fresh.id)
                    }
                    doc.effectTracks[tIdx].sortKeyframes()
                }
            }
            documentsByLayer[lid] = doc
            selectedKeyframeIds = pastedIds
        }
        statusBanner = "تم لصق \(pastedIds.count) كي فريم عند المؤشر"
        return pastedIds
    }

    public func deleteSelectedKeyframes() {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid], !selectedKeyframeIds.isEmpty else { return }
        let removedCount = selectedKeyframeIds.count

        recordUndoableEdit(label: "حذف الكي فريم") {
            for prop in AnimatableProperty.allCases {
                var track = doc.track(for: prop)
                track.keyframes.removeAll { selectedKeyframeIds.contains($0.id) }
                doc.tracks[prop] = track
            }
            for tIdx in doc.effectTracks.indices {
                doc.effectTracks[tIdx].keyframes.removeAll { selectedKeyframeIds.contains($0.id) }
            }
            documentsByLayer[lid] = doc
            selectedKeyframeIds = []
        }
        statusBanner = "تم حذف \(removedCount) كي فريم"
    }

    public func clearTrack(_ property: AnimatableProperty) {
        guard let lid = selectedLayerId, var doc = documentsByLayer[lid] else { return }
        var track = doc.track(for: property)
        guard !track.keyframes.isEmpty else { return }
        let idsToRemove = Set(track.keyframes.map(\.id))

        recordUndoableEdit(label: "مسح مسار \(property.shortCode)") {
            track.baseValue = KeyframeCurveEvaluator.evaluate(track: track, at: currentTime)
            track.keyframes.removeAll()
            doc.tracks[property] = track
            documentsByLayer[lid] = doc
            selectedKeyframeIds.subtract(idsToRemove)
        }
    }

    // MARK: - Zoom Helpers

    public func zoomIn() {
        pixelsPerSecond = min(320.0, pixelsPerSecond * 1.25)
    }

    public func zoomOut() {
        pixelsPerSecond = max(24.0, pixelsPerSecond / 1.25)
    }

    public func fitTimeline(viewportWidth: Double) {
        let usable = max(120.0, viewportWidth - 32.0)
        pixelsPerSecond = min(320.0, max(24.0, usable / max(1.0, duration)))
    }

    // MARK: - Real-Time Adapter Preview Sync & Explicit Engine Bake

    public func scheduleLivePreviewSync() {
        guard let bridge else { return }
        let t = currentTime
        var evaluated: [UInt64: EvaluatedLayerTransform] = [:]
        var fxEvaluated: [UInt64: [String: Double]] = [:]

        for (layerId, doc) in documentsByLayer where doc.hasAnyKeyframes || layerId == selectedLayerId {
            evaluated[layerId] = KeyframeCurveEvaluator.evaluate(document: doc, at: t)
            let fxParams = KeyframeCurveEvaluator.evaluateEffectParameters(document: doc, at: t)
            if !fxParams.isEmpty {
                fxEvaluated[layerId] = fxParams
            }
        }

        previewTask?.cancel()
        previewTask = Task { [weak bridge] in
            guard let bridge else { return }
            await bridge.applyLivePreview(time: t, transformsByLayer: evaluated, effectValuesByLayer: fxEvaluated)
        }
    }

    public func bakeActiveLayerToEngine() async {
        guard let bridge, let lid = selectedLayerId, let doc = documentsByLayer[lid] else { return }
        guard doc.hasAnyKeyframes else {
            statusBanner = "أضف كي فريم أولاً قبل المزامنة للتصدير"
            return
        }
        isBaking = true
        defer { isBaking = false }
        let ok = await bridge.bakeAnimationToEngine(layerId: lid, document: doc, fps: fps)
        statusBanner = ok ? "تمت مزامنة حركة الطبقة للمحرك والتصدير ✓" : "تعذرت المزامنة مع المحرك"
    }

    // MARK: - Non-Breaking Sidecar Persistence (Does Not Touch .ecproj)

    private func sidecarFileURL() -> URL? {
        guard let bridge, let comp = composition, let dir = bridge.sidecarDirectoryURL() else { return nil }
        let safeKey = comp.projectKey
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return dir.appendingPathComponent("\(safeKey)_comp\(comp.id).ecanim.json")
    }

    public func persistSidecar() {
        guard let url = sidecarFileURL(), let comp = composition else { return }
        let payload = AnimationSidecarFile(
            compositionId: comp.id,
            documents: Array(documentsByLayer.values).sorted { $0.layerId < $1.layerId }
        )
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal: sidecar persistence never blocks or corrupts the host project.
        }
    }

    public func loadSidecarIfAvailable() {
        guard let url = sidecarFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let sidecar = try? JSONDecoder().decode(AnimationSidecarFile.self, from: data)
        else { return }

        var loaded: [UInt64: LayerAnimationDocument] = [:]
        for doc in sidecar.documents {
            loaded[doc.layerId] = doc
        }
        documentsByLayer = loaded
    }
}
