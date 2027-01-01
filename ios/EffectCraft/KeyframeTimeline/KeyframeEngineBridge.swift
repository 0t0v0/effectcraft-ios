import Foundation

// MARK: - Non-Breaking Engine Bridge Protocol

/// Metadata describing an active composition read from the host engine.
public struct AdapterCompDescriptor: Equatable, Sendable {
    public let id: UInt64
    public let name: String
    public let width: Double
    public let height: Double
    public let fps: Double
    public let duration: Double
    public let currentTime: Double
    public let projectKey: String

    public init(
        id: UInt64,
        name: String,
        width: Double,
        height: Double,
        fps: Double,
        duration: Double,
        currentTime: Double,
        projectKey: String
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.fps = fps
        self.duration = duration
        self.currentTime = currentTime
        self.projectKey = projectKey
    }
}

/// Lightweight layer metadata read non-destructively from the host engine.
public struct AdapterLayerDescriptor: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let index: Int
    public let name: String
    public let type: String
    public let inPoint: Double
    public let outPoint: Double
    public let start: Double
    public let stretch: Double

    public init(
        id: UInt64,
        index: Int,
        name: String,
        type: String,
        inPoint: Double,
        outPoint: Double,
        start: Double,
        stretch: Double
    ) {
        self.id = id
        self.index = index
        self.name = name
        self.type = type
        self.inPoint = inPoint
        self.outPoint = outPoint
        self.start = start
        self.stretch = stretch
    }
}

/// Decoupled non-breaking adapter contract between the isolated Keyframe Timeline Editor
/// and the existing EffectCraft rendering engine.
@MainActor
public protocol KeyframeEngineBridge: AnyObject {
    func readActiveComposition() -> AdapterCompDescriptor?
    func readLayers() -> [AdapterLayerDescriptor]
    func readSelectedLayerId() -> UInt64?
    func readInitialPropertyValues(layerId: UInt64) -> [AnimatableProperty: Double]
    func readExistingEngineKeyframes(layerId: UInt64) -> [AnimatableProperty: [TimelineKeyframe]]

    /// Updates playhead time and applies evaluated transforms to the live Metal preview
    /// without corrupting the existing frame timeline's state or project schema.
    func applyLivePreview(
        time: Double,
        transformsByLayer: [UInt64: EvaluatedLayerTransform]
    ) async

    /// Optional explicit bake: writes sampled keyframes from a layer's advanced animation
    /// document into the host engine's native properties so video export includes them.
    func bakeAnimationToEngine(
        layerId: UInt64,
        document: LayerAnimationDocument,
        fps: Double
    ) async -> Bool

    /// Sidecar persistence location (strictly outside `.ecproj` files to preserve backward compatibility).
    func sidecarDirectoryURL() -> URL?

    /// Reads animatable numeric parameters of effects currently applied to `layerId`.
    func readEffectParameterTracks(layerId: UInt64) -> [EffectParameterTrack]

    /// Applies evaluated transforms AND animated effect parameter values to live Metal preview.
    func applyLivePreview(
        time: Double,
        transformsByLayer: [UInt64: EvaluatedLayerTransform],
        effectValuesByLayer: [UInt64: [String: Double]]
    ) async
}

public extension KeyframeEngineBridge {
    func readEffectParameterTracks(layerId: UInt64) -> [EffectParameterTrack] {
        []
    }

    func applyLivePreview(
        time: Double,
        transformsByLayer: [UInt64: EvaluatedLayerTransform],
        effectValuesByLayer: [UInt64: [String: Double]]
    ) async {
        await applyLivePreview(time: time, transformsByLayer: transformsByLayer)
    }
}
