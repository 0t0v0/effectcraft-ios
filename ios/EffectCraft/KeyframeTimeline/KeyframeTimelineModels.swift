import Foundation

// MARK: - Independent Animation Property Channels

/// Independent animatable channels supported by the Advanced Keyframe Timeline Editor.
/// X and Y components of Position and Scale are tracked independently so each axis can
/// have its own keyframes, timing, and Bezier easing curves.
public enum AnimatableProperty: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case positionX
    case positionY
    case scaleX
    case scaleY
    case rotation
    case opacity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .positionX: return "الموقع X"
        case .positionY: return "الموقع Y"
        case .scaleX: return "الحجم X"
        case .scaleY: return "الحجم Y"
        case .rotation: return "الدوران"
        case .opacity: return "الشفافية"
        }
    }

    public var shortCode: String {
        switch self {
        case .positionX: return "Pos X"
        case .positionY: return "Pos Y"
        case .scaleX: return "Scale X"
        case .scaleY: return "Scale Y"
        case .rotation: return "Rot"
        case .opacity: return "Opac"
        }
    }

    public var unitSuffix: String {
        switch self {
        case .positionX, .positionY: return "px"
        case .scaleX, .scaleY, .opacity: return "%"
        case .rotation: return "°"
        }
    }

    public var defaultValue: Double {
        switch self {
        case .positionX: return 540.0
        case .positionY: return 960.0
        case .scaleX, .scaleY: return 100.0
        case .rotation: return 0.0
        case .opacity: return 100.0
        }
    }

    public var valueRange: ClosedRange<Double> {
        switch self {
        case .positionX: return -4000.0...4000.0
        case .positionY: return -4000.0...4000.0
        case .scaleX, .scaleY: return 0.0...600.0
        case .rotation: return -1440.0...1440.0
        case .opacity: return 0.0...100.0
        }
    }

    public var dragStep: Double {
        switch self {
        case .positionX, .positionY: return 2.0
        case .scaleX, .scaleY: return 0.5
        case .rotation: return 1.0
        case .opacity: return 0.5
        }
    }

    /// RGB color tuple in sRGB 0...1 for rendering track bars, diamonds, and graph curves.
    public var rgbColor: (Double, Double, Double) {
        switch self {
        case .positionX: return (0.98, 0.36, 0.38) // Red
        case .positionY: return (0.30, 0.85, 0.50) // Green
        case .scaleX: return (0.22, 0.74, 0.97)    // Cyan
        case .scaleY: return (0.38, 0.58, 0.98)    // Blue
        case .rotation: return (0.98, 0.76, 0.22)  // Amber
        case .opacity: return (0.76, 0.50, 0.98)   // Purple
        }
    }

    public func clamp(_ value: Double) -> Double {
        min(max(value, valueRange.lowerBound), valueRange.upperBound)
    }
}

// MARK: - Interpolation & Editable Bezier Tangents

/// Interpolation mode for a keyframe segment.
public enum KeyframeInterpolation: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case linear
    case easeIn
    case easeOut
    case easeInOut
    case customBezier
    case hold

    public var id: String { rawValue }

    public var arabicLabel: String {
        switch self {
        case .linear: return "خطي"
        case .easeIn: return "دخول ناعم"
        case .easeOut: return "خروج ناعم"
        case .easeInOut: return "ناعم (F9)"
        case .customBezier: return "مخصص Bezier"
        case .hold: return "تثبيت Hold"
        }
    }

    public var shortEnglishLabel: String {
        switch self {
        case .linear: return "Linear"
        case .easeIn: return "Ease In"
        case .easeOut: return "Ease Out"
        case .easeInOut: return "Ease In/Out"
        case .customBezier: return "Custom"
        case .hold: return "Hold"
        }
    }
}

/// Normalized cubic Bezier handle offset relative to its keyframe.
/// - `dx` is normalized time influence in `[0.01, 0.99]` of the segment duration (always positive magnitude).
/// - `dy` is normalized value offset relative to the segment delta `(v1 - v0)` (can overshoot beyond `[0, 1]`).
public struct BezierTangent: Codable, Equatable, Hashable, Sendable {
    public var dx: Double
    public var dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = min(max(dx, 0.01), 0.99)
        self.dy = dy
    }

    /// Standard After Effects 33% flat ease handle.
    public static let standardEase = BezierTangent(dx: 0.333, dy: 0.0)
    public static let linear = BezierTangent(dx: 0.333, dy: 0.333)
}

// MARK: - Keyframe & Track Models

/// A single keyframe on an independent property track.
public struct TimelineKeyframe: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var time: Double
    public var value: Double
    public var interpolation: KeyframeInterpolation
    /// Incoming tangent (approaching this keyframe from the previous keyframe).
    public var inTangent: BezierTangent
    /// Outgoing tangent (leaving this keyframe toward the next keyframe).
    public var outTangent: BezierTangent
    /// When true, dragging one handle mirrors its slope onto the opposite handle.
    public var tangentsLinked: Bool

    public init(
        id: UUID = UUID(),
        time: Double,
        value: Double,
        interpolation: KeyframeInterpolation = .easeInOut,
        inTangent: BezierTangent? = nil,
        outTangent: BezierTangent? = nil,
        tangentsLinked: Bool = true
    ) {
        self.id = id
        self.time = max(0.0, time)
        self.value = value
        self.interpolation = interpolation
        let defaults = Self.defaultTangents(for: interpolation)
        self.inTangent = inTangent ?? defaults.inTangent
        self.outTangent = outTangent ?? defaults.outTangent
        self.tangentsLinked = tangentsLinked
    }

    public static func defaultTangents(for interpolation: KeyframeInterpolation) -> (inTangent: BezierTangent, outTangent: BezierTangent) {
        switch interpolation {
        case .linear, .hold:
            return (BezierTangent(dx: 0.333, dy: 0.333), BezierTangent(dx: 0.333, dy: 0.333))
        case .easeIn:
            // Slow entry at start of segment, linear/fast exit into next key.
            return (BezierTangent(dx: 0.42, dy: 0.0), BezierTangent(dx: 0.42, dy: 0.0))
        case .easeOut:
            // Fast start, smooth deceleration landing into next key.
            return (BezierTangent(dx: 0.58, dy: 0.0), BezierTangent(dx: 0.15, dy: 0.35))
        case .easeInOut, .customBezier:
            // Classic smooth S-curve (33% flat handles on both sides).
            return (BezierTangent(dx: 0.38, dy: 0.0), BezierTangent(dx: 0.38, dy: 0.0))
        }
    }

    public mutating func applyInterpolationPreset(_ preset: KeyframeInterpolation) {
        interpolation = preset
        if preset != .customBezier {
            let defaults = Self.defaultTangents(for: preset)
            inTangent = defaults.inTangent
            outTangent = defaults.outTangent
        }
    }
}

/// An independent keyframe track for a single property channel.
public struct PropertyKeyframeTrack: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let property: AnimatableProperty
    public var baseValue: Double
    public var keyframes: [TimelineKeyframe]
    public var isVisibleInGraph: Bool
    public var isMuted: Bool

    public var id: AnimatableProperty { property }

    public init(
        property: AnimatableProperty,
        baseValue: Double? = nil,
        keyframes: [TimelineKeyframe] = [],
        isVisibleInGraph: Bool = true,
        isMuted: Bool = false
    ) {
        self.property = property
        self.baseValue = baseValue ?? property.defaultValue
        self.keyframes = keyframes.sorted { $0.time < $1.time }
        self.isVisibleInGraph = isVisibleInGraph
        self.isMuted = isMuted
    }

    public var isAnimated: Bool {
        !keyframes.isEmpty && !isMuted
    }

    public mutating func sortKeyframes() {
        keyframes.sort { lhs, rhs in
            if abs(lhs.time - rhs.time) < 1e-6 {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.time < rhs.time
        }
    }
}

/// Dynamic animatable track for any numeric parameter of an applied GPU/Rust effect
/// (e.g., Gaussian Blur Blurriness, Glow Intensity, Exposure, Wave Height, etc.).
public struct EffectParameterTrack: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let effectUid: UInt64
    public let effectName: String
    public let paramName: String
    /// Exact Rust engine property path (e.g. `"effects/Gaussian Blur/blurriness"`).
    public let paramPath: String
    public var minValue: Double
    public var maxValue: Double
    public var dragStep: Double
    public var unitSuffix: String
    public var baseValue: Double
    public var keyframes: [TimelineKeyframe]
    public var isVisibleInGraph: Bool
    public var isMuted: Bool
    public var colorIndex: Int

    public var id: String { paramPath }

    public var displayName: String {
        "\(effectName) · \(paramName)"
    }

    public var isAnimated: Bool {
        !keyframes.isEmpty && !isMuted
    }

    public var valueRange: ClosedRange<Double> {
        let safeHi = maxValue > minValue ? maxValue : minValue + 100.0
        return minValue...safeHi
    }

    public var rgbColor: (Double, Double, Double) {
        let palette: [(Double, Double, Double)] = [
            (0.99, 0.56, 0.24), // Vivid Orange
            (0.18, 0.92, 0.78), // Teal / Mint
            (0.96, 0.36, 0.72), // Magenta Pink
            (0.65, 0.88, 0.26), // Lime
            (0.56, 0.62, 0.99), // Periwinkle
            (0.98, 0.82, 0.28), // Gold
        ]
        return palette[abs(colorIndex) % palette.count]
    }

    public init(
        effectUid: UInt64,
        effectName: String,
        paramName: String,
        paramPath: String,
        minValue: Double = 0.0,
        maxValue: Double = 100.0,
        dragStep: Double = 0.5,
        unitSuffix: String = "",
        baseValue: Double = 0.0,
        keyframes: [TimelineKeyframe] = [],
        isVisibleInGraph: Bool = true,
        isMuted: Bool = false,
        colorIndex: Int = 0
    ) {
        self.effectUid = effectUid
        self.effectName = effectName
        self.paramName = paramName
        self.paramPath = paramPath
        self.minValue = minValue
        self.maxValue = maxValue > minValue ? maxValue : minValue + 100.0
        self.dragStep = dragStep
        self.unitSuffix = unitSuffix
        self.baseValue = baseValue
        self.keyframes = keyframes.sorted { $0.time < $1.time }
        self.isVisibleInGraph = isVisibleInGraph
        self.isMuted = isMuted
        self.colorIndex = colorIndex
    }

    public func clamp(_ value: Double) -> Double {
        let r = valueRange
        return min(max(value, r.lowerBound), r.upperBound)
    }

    public mutating func sortKeyframes() {
        keyframes.sort { lhs, rhs in
            if abs(lhs.time - rhs.time) < 1e-6 {
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return lhs.time < rhs.time
        }
    }
}

/// Independent multi-property animation state for a single layer (Transform + Effect Parameters).
public struct LayerAnimationDocument: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let layerId: UInt64
    public var layerName: String
    public var tracks: [AnimatableProperty: PropertyKeyframeTrack]
    public var effectTracks: [EffectParameterTrack]

    public var id: UInt64 { layerId }

    enum CodingKeys: String, CodingKey {
        case layerId, layerName, tracks, effectTracks
    }

    public init(
        layerId: UInt64,
        layerName: String,
        initialValues: [AnimatableProperty: Double] = [:],
        effectTracks: [EffectParameterTrack] = []
    ) {
        self.layerId = layerId
        self.layerName = layerName
        var map: [AnimatableProperty: PropertyKeyframeTrack] = [:]
        for prop in AnimatableProperty.allCases {
            map[prop] = PropertyKeyframeTrack(
                property: prop,
                baseValue: initialValues[prop] ?? prop.defaultValue,
                keyframes: [],
                isVisibleInGraph: prop == .positionX || prop == .positionY || prop == .scaleX || prop == .rotation || prop == .opacity
            )
        }
        self.tracks = map
        self.effectTracks = effectTracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.layerId = try c.decode(UInt64.self, forKey: .layerId)
        self.layerName = try c.decode(String.self, forKey: .layerName)
        self.tracks = try c.decode([AnimatableProperty: PropertyKeyframeTrack].self, forKey: .tracks)
        self.effectTracks = (try? c.decode([EffectParameterTrack].self, forKey: .effectTracks)) ?? []
    }

    public func track(for property: AnimatableProperty) -> PropertyKeyframeTrack {
        tracks[property] ?? PropertyKeyframeTrack(property: property)
    }

    public func effectTrack(for path: String) -> EffectParameterTrack? {
        effectTracks.first(where: { $0.paramPath == path })
    }

    public var orderedTracks: [PropertyKeyframeTrack] {
        AnimatableProperty.allCases.map { track(for: $0) }
    }

    public var hasAnyKeyframes: Bool {
        tracks.values.contains { !$0.keyframes.isEmpty }
            || effectTracks.contains { !$0.keyframes.isEmpty }
    }
}

/// Evaluated transform snapshot produced by the curve evaluator for a layer at a specific time.
public struct EvaluatedLayerTransform: Equatable, Sendable {
    public let positionX: Double
    public let positionY: Double
    public let scaleX: Double
    public let scaleY: Double
    public let rotation: Double
    public let opacity: Double

    public init(
        positionX: Double,
        positionY: Double,
        scaleX: Double,
        scaleY: Double,
        rotation: Double,
        opacity: Double
    ) {
        self.positionX = positionX
        self.positionY = positionY
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.rotation = rotation
        self.opacity = opacity
    }

    public func value(for property: AnimatableProperty) -> Double {
        switch property {
        case .positionX: return positionX
        case .positionY: return positionY
        case .scaleX: return scaleX
        case .scaleY: return scaleY
        case .rotation: return rotation
        case .opacity: return opacity
        }
    }
}

// MARK: - Clipboard & Independent Undo Snapshot

public struct CopiedKeyframeItem: Codable, Equatable, Sendable {
    public let property: AnimatableProperty?
    public let effectParamPath: String?
    public let relativeTime: Double
    public let value: Double
    public let interpolation: KeyframeInterpolation
    public let inTangent: BezierTangent
    public let outTangent: BezierTangent
    public let tangentsLinked: Bool

    public init(
        property: AnimatableProperty? = nil,
        effectParamPath: String? = nil,
        relativeTime: Double,
        value: Double,
        interpolation: KeyframeInterpolation,
        inTangent: BezierTangent,
        outTangent: BezierTangent,
        tangentsLinked: Bool
    ) {
        self.property = property
        self.effectParamPath = effectParamPath
        self.relativeTime = relativeTime
        self.value = value
        self.interpolation = interpolation
        self.inTangent = inTangent
        self.outTangent = outTangent
        self.tangentsLinked = tangentsLinked
    }
}

public struct KeyframeClipboardPayload: Codable, Equatable, Sendable {
    public let items: [CopiedKeyframeItem]
}

/// Immutable state snapshot stored on the Animation Workspace's independent undo/redo stack.
public struct KeyframeEditorSnapshot: Equatable, Sendable {
    public let label: String
    public let documentsByLayer: [UInt64: LayerAnimationDocument]
    public let selectedKeyframeIds: Set<UUID>
}

/// Sidecar persistence envelope stored independently of `.ecproj` files for backward compatibility.
public struct AnimationSidecarFile: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let compositionId: UInt64
    public let documents: [LayerAnimationDocument]

    public init(compositionId: UInt64, documents: [LayerAnimationDocument]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.compositionId = compositionId
        self.documents = documents
    }
}

/// Reference to a specific keyframe within a layer and property track.
public struct KeyframeAddress: Equatable, Hashable, Sendable {
    public let layerId: UInt64
    public let property: AnimatableProperty
    public let keyframeId: UUID

    public init(layerId: UInt64, property: AnimatableProperty, keyframeId: UUID) {
        self.layerId = layerId
        self.property = property
        self.keyframeId = keyframeId
    }
}

/// Display layout mode inside the dedicated Animation Workspace.
public enum KeyframeWorkspaceMode: String, CaseIterable, Identifiable, Sendable {
    case split = "مقسّم"
    case timelineOnly = "تايملاين"
    case graphOnly = "جراف إيديتور"

    public var id: String { rawValue }
}
