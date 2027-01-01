import Foundation
import SwiftUI

// MARK: - Generic FFI Envelope

struct ECEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
}

// MARK: - Dynamic JSON Value

enum JSONValue: Codable, Equatable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .number(let n):
            try container.encode(n)
        case .string(let s):
            try container.encode(s)
        case .array(let a):
            try container.encode(a)
        case .object(let o):
            try container.encode(o)
        }
    }

    var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    var intValue: Int? {
        if case .number(let n) = self { return Int(n.rounded()) }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var doubleArray: [Double]? {
        guard case .array(let arr) = self else { return nil }
        let nums = arr.compactMap(\.doubleValue)
        return nums.count == arr.count ? nums : nil
    }

    func toFoundation() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.toFoundation() }
        case .object(let o): return o.mapValues { $0.toFoundation() }
        }
    }
}

// MARK: - Studio Snapshot

struct MaskExtraMeta: Decodable, Equatable {
    let locked: Bool
    let color: [Int]
    let rotoBezier: Bool
}

struct MaskMetaPayload: Decodable, Equatable {
    let mode: String
    let inverted: Bool
}

struct StudioSnapshot: Decodable {
    let revision: UInt64
    let canUndo: Bool
    let canRedo: Bool
    let summary: ProjectSummary
    let comp: CompInfo?
    let selectedLayerTree: LayerTree?
    let maskMeta: [String: MaskExtraMeta]?
    let selectedLayerSize: [Double]?
    let rotoStatus: JSONValue?
    let capabilities: CapabilitiesInfo?
    let renderProgress: RenderProgressInfo?
}

struct ProjectSummary: Decodable {
    let path: String?
    let dirty: Bool
    let bitDepth: String
    let renderer: RendererStatus
    let items: [ProjectItem]
    let activeComp: UInt64?
    let time: Double
    let selectedLayers: [UInt64]
    let undo: [String]
}

struct RendererStatus: Decodable {
    let renderer: String
    let gpuAcceleration: Bool
    let adapter: String?
    let active: String
    let why: String?
}

struct ProjectItem: Decodable, Identifiable {
    let id: UInt64
    let name: String
    let type: String
    let label: String?
    let parent: UInt64?
    let size: [UInt32]?
    let duration: Double?
    let layers: Int?
    let frameRate: Double?
    let missing: Bool?
}

struct CompInfo: Decodable, Identifiable {
    let id: UInt64
    let name: String
    let width: UInt32
    let height: UInt32
    let frameRate: Double
    let duration: Double
    let workArea: [Double]
    let background: [Double]
    let resolution: String?
    let layers: [LayerInfo]
}

struct LayerInfo: Decodable, Identifiable {
    let id: UInt64
    let index: Int
    let name: String
    let type: String
    let label: String
    let inPoint: Double
    let outPoint: Double
    let start: Double
    let stretch: Double
    let blendMode: String
    let parent: UInt64?
    let switches: LayerSwitches

    enum CodingKeys: String, CodingKey {
        case id, index, name, type, label, start, stretch, blendMode, parent, switches
        case inPoint = "in"
        case outPoint = "out"
    }

    var accentColor: Color {
        switch type.lowercased() {
        case "text": return Color(red: 0.94, green: 0.34, blue: 0.56)
        case "shape": return Color(red: 0.38, green: 0.68, blue: 0.98)
        case "solid": return Color(red: 0.62, green: 0.45, blue: 0.96)
        case "footage": return Color(red: 0.24, green: 0.78, blue: 0.62)
        case "comp", "precomp": return Color(red: 0.95, green: 0.65, blue: 0.22)
        case "adjustment": return Color(red: 0.96, green: 0.42, blue: 0.28)
        case "camera": return Color(red: 0.85, green: 0.52, blue: 0.92)
        case "light": return Color(red: 0.98, green: 0.84, blue: 0.32)
        default: return Color(red: 0.55, green: 0.60, blue: 0.70)
        }
    }

    var systemIcon: String {
        switch type.lowercased() {
        case "text": return "textformat"
        case "shape": return "pentagon.fill"
        case "solid": return "square.fill"
        case "footage": return "film"
        case "comp", "precomp": return "square.stack.3d.up.fill"
        case "adjustment": return "circle.lefthalf.filled"
        case "null": return "viewfinder"
        case "camera": return "video.fill"
        case "light": return "lightbulb.fill"
        default: return "square.3.layers.3d"
        }
    }
}

struct LayerSwitches: Decodable {
    let video: Bool
    let audio: Bool
    let solo: Bool
    let lock: Bool
    let shy: Bool
    let collapse: Bool
    let fx: Bool
    let motionBlur: Bool?
    let adjustment: Bool
    let threeD: Bool
    let guide: Bool

    enum CodingKeys: String, CodingKey {
        case video, audio, solo, shy, collapse, adjustment, guide
        case lock = "locked"
        case fx = "effects"
        case motionBlur = "motion_blur"
        case threeD = "three_d"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        video = (try? c.decode(Bool.self, forKey: .video)) ?? true
        audio = (try? c.decode(Bool.self, forKey: .audio)) ?? true
        solo = (try? c.decode(Bool.self, forKey: .solo)) ?? false
        lock = (try? c.decode(Bool.self, forKey: .lock)) ?? false
        shy = (try? c.decode(Bool.self, forKey: .shy)) ?? false
        collapse = (try? c.decode(Bool.self, forKey: .collapse)) ?? false
        fx = (try? c.decode(Bool.self, forKey: .fx)) ?? true
        motionBlur = try? c.decode(Bool.self, forKey: .motionBlur)
        adjustment = (try? c.decode(Bool.self, forKey: .adjustment)) ?? false
        threeD = (try? c.decode(Bool.self, forKey: .threeD)) ?? false
        guide = (try? c.decode(Bool.self, forKey: .guide)) ?? false
    }
}

// MARK: - Layer Property Tree

struct LayerTree: Decodable {
    let id: UInt64
    let name: String
    let type: String
    let time: Double
    let properties: PropNode
}

struct PopupOption: Decodable, Identifiable, Hashable {
    let value: Int
    let label: String

    var id: Int { value }

    enum CodingKeys: String, CodingKey {
        case value, label
    }

    init(value: Int, label: String) {
        self.value = value
        self.label = label
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let text = try? single.decode(String.self)
        {
            self.value = 0
            self.label = text
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.value = (try? c.decode(Int.self, forKey: .value)) ?? 0
        self.label = (try? c.decode(String.self, forKey: .label)) ?? ""
    }
}

struct PropNode: Decodable, Identifiable {
    let path: String
    let uid: UInt64
    let matchId: String?
    let name: String
    let type: String?
    let value: JSONValue?
    let keys: [KeyframeInfo]?
    let expression: String?
    let options: [PopupOption]?
    let enabled: Bool?
    let effect: String?
    let mask: MaskMetaPayload?
    let children: [PropNode]?

    var id: UInt64 { uid }
    var isGroup: Bool { children != nil }
    var isAnimated: Bool { !(keys ?? []).isEmpty }

    enum CodingKeys: String, CodingKey {
        case path, uid, name, type, value, keys, expression, options, enabled, effect, mask, children
        case matchId = "match"
    }

    func find(path target: String) -> PropNode? {
        if path.caseInsensitiveCompare(target) == .orderedSame {
            return self
        }
        for child in children ?? [] {
            if let hit = child.find(path: target) {
                return hit
            }
        }
        return nil
    }

    func findGroup(named groupName: String) -> PropNode? {
        if isGroup && (path.caseInsensitiveCompare(groupName) == .orderedSame || name.caseInsensitiveCompare(groupName) == .orderedSame) {
            return self
        }
        for child in children ?? [] {
            if let hit = child.findGroup(named: groupName) {
                return hit
            }
        }
        return nil
    }

    func flattenedLeaves() -> [PropNode] {
        if !isGroup { return [self] }
        return (children ?? []).flatMap { $0.flattenedLeaves() }
    }
}

struct KeyframeInfo: Decodable, Identifiable {
    let time: Double
    let value: JSONValue
    let inInterp: String
    let outInterp: String

    var id: String { "\(time)-\(inInterp)-\(outInterp)" }

    enum CodingKeys: String, CodingKey {
        case time, value
        case inInterp = "in"
        case outInterp = "out"
    }
}

// MARK: - Effects Catalog (308+ Built-in Effects)

struct EffectSpec: Decodable, Identifiable {
    let id: String
    let name: String
    let category: String
    let gpu: Bool
    let float: Bool?
    let params: [EffectParamSpec]
}

struct EffectParamSpec: Decodable, Identifiable {
    let id: String
    let name: String
    let type: String
    let defaultValue: JSONValue?
    let options: [PopupOption]?
    let min: Double?
    let max: Double?
    let sliderMin: Double?
    let sliderMax: Double?
    let decimals: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, type, options, min, max, sliderMin, sliderMax, decimals
        case defaultValue = "default"
    }
}

// MARK: - Capabilities & Render Progress

struct CapabilitiesInfo: Decodable {
    let version: String
    let commands: Int
    let effects: EffectCounts
    let export: [String]
    let gpu: Bool

    struct EffectCounts: Decodable {
        let total: Int
        let gpu: Int
        let float: Int
    }
}

struct RenderProgressInfo: Decodable {
    let rendering: Bool?
    let stage: String?
    let framesDone: UInt64?
    let framesTotal: UInt64?
    let percent: Double?
    let compName: String?
}

// MARK: - Studio Presets & Formats

enum PreviewResolution: String, CaseIterable, Identifiable {
    case quarter = "ربع الدقة (1/4)"
    case half = "نصف الدقة (1/2)"
    case full = "دقة كاملة (Full)"

    var id: String { rawValue }

    var maxSide: UInt32 {
        switch self {
        case .quarter: return 480
        case .half: return 960
        case .full: return 0
        }
    }

    var shortLabel: String {
        switch self {
        case .quarter: return "1/4"
        case .half: return "1/2"
        case .full: return "كامل"
        }
    }
}

struct CompPreset: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let width: Int
    let height: Int
    let fps: Double
    let duration: Double
    let icon: String

    static let presets: [CompPreset] = [
        CompPreset(name: "ريلز / تيك توك (9:16)", subtitle: "1080 × 1920 · 30 فريم · عمودي", width: 1080, height: 1920, fps: 30, duration: 10, icon: "iphone"),
        CompPreset(name: "فيديو يوتيوب HD (16:9)", subtitle: "1920 × 1080 · 30 فريم · أفقي", width: 1920, height: 1080, fps: 30, duration: 10, icon: "tv"),
        CompPreset(name: "فيديو 4K فائق الدقة", subtitle: "3840 × 2160 · 60 فريم · 16:9", width: 3840, height: 2160, fps: 60, duration: 10, icon: "4k.tv"),
        CompPreset(name: "انستغرام مربع (1:1)", subtitle: "1080 × 1080 · 30 فريم · مربع", width: 1080, height: 1080, fps: 30, duration: 8, icon: "square"),
        CompPreset(name: "سينمائي 24 فريم", subtitle: "1920 × 1080 · 24 فريم · Film", width: 1920, height: 1080, fps: 24, duration: 15, icon: "film"),
    ]
}

enum ExportFormatOption: String, CaseIterable, Identifiable {
    case h264 = "h264"
    case hevc = "hevc"
    case av1 = "av1"
    case prores = "prores"
    case webm = "webm"
    case gif = "gif"
    case png = "png"
    case lottie = "lottie"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .h264: return "فيديو H.264 (.mp4)"
        case .hevc: return "فيديو HEVC / H.265 (.mp4)"
        case .av1: return "فيديو AV1 (.mp4)"
        case .prores: return "أبل ProRes (.mov)"
        case .webm: return "فيديو WebM VP9 (.webm)"
        case .gif: return "صورة متحركة GIF (.gif)"
        case .png: return "تسلسل صور PNG"
        case .lottie: return "حركة Lottie (.json)"
        }
    }

    var fileExtension: String {
        switch self {
        case .h264, .hevc, .av1: return "mp4"
        case .prores: return "mov"
        case .webm: return "webm"
        case .gif: return "gif"
        case .png: return "png"
        case .lottie: return "json"
        }
    }

    var isVideoForPhotos: Bool {
        switch self {
        case .h264, .hevc, .prores: return true
        default: return false
        }
    }
}

enum StudioBlendMode: String, CaseIterable, Identifiable {
    case normal = "Normal"
    case multiply = "Multiply"
    case screen = "Screen"
    case overlay = "Overlay"
    case add = "Add"
    case darken = "Darken"
    case lighten = "Lighten"
    case colorDodge = "Color Dodge"
    case colorBurn = "Color Burn"
    case softLight = "Soft Light"
    case hardLight = "Hard Light"
    case difference = "Difference"
    case exclusion = "Exclusion"
    case hue = "Hue"
    case saturation = "Saturation"
    case color = "Color"
    case luminosity = "Luminosity"

    var id: String { rawValue }

    var arabicName: String {
        switch self {
        case .normal: return "عادي (Normal)"
        case .multiply: return "تغميق/ضرب (Multiply)"
        case .screen: return "تفتيح/شاشة (Screen)"
        case .overlay: return "تراكب (Overlay)"
        case .add: return "إضافة/توهج (Add)"
        case .darken: return "تعتيم (Darken)"
        case .lighten: return "إضاءة (Lighten)"
        case .colorDodge: return "تفتيح لوني (Color Dodge)"
        case .colorBurn: return "حرق لوني (Color Burn)"
        case .softLight: return "ضوء ناعم (Soft Light)"
        case .hardLight: return "ضوء قوي (Hard Light)"
        case .difference: return "فرق (Difference)"
        case .exclusion: return "استبعاد (Exclusion)"
        case .hue: return "درجة اللون (Hue)"
        case .saturation: return "التشبع (Saturation)"
        case .color: return "اللون (Color)"
        case .luminosity: return "السطوع (Luminosity)"
        }
    }
}

// MARK: - Saved Local Projects

struct SavedProject: Identifiable, Hashable {
    let url: URL
    let name: String
    let modifiedAt: Date
    let fileSizeBytes: Int64
    let thumbnailURL: URL?

    var id: URL { url }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

