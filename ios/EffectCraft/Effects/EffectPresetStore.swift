import Combine
import Foundation

// MARK: - Serializable Preset Data Models (Preserves Parameters + Keyframes)

public enum PresetParamValue: Codable, Equatable, Hashable, Sendable {
    case number(Double)
    case bool(Bool)
    case vector([Double])
    case string(String)

    public func toFoundation() -> Any {
        switch self {
        case .number(let n): return n
        case .bool(let b): return b
        case .vector(let arr): return arr
        case .string(let s): return s
        }
    }
}

public struct EffectPresetKeyframe: Codable, Equatable, Hashable, Sendable {
    public let time: Double
    public let value: PresetParamValue
    public let interpolation: KeyframeInterpolation

    public init(time: Double, value: PresetParamValue, interpolation: KeyframeInterpolation = .easeInOut) {
        self.time = max(0.0, time)
        self.value = value
        self.interpolation = interpolation
    }
}

public struct EffectPresetParameter: Codable, Equatable, Hashable, Sendable {
    /// Relative parameter match ID or sub-path within the effect (e.g. `"blurriness"`, `"tweaking/intensity"`).
    public let matchPath: String
    public let value: PresetParamValue
    public let keyframes: [EffectPresetKeyframe]

    public init(matchPath: String, value: PresetParamValue, keyframes: [EffectPresetKeyframe] = []) {
        self.matchPath = matchPath
        self.value = value
        self.keyframes = keyframes
    }
}

public struct EffectPresetItem: Codable, Equatable, Hashable, Sendable {
    public let effectId: String
    public let displayName: String
    public let enabled: Bool
    public let parameters: [EffectPresetParameter]

    public init(effectId: String, displayName: String, enabled: Bool = true, parameters: [EffectPresetParameter] = []) {
        self.effectId = effectId
        self.displayName = displayName
        self.enabled = enabled
        self.parameters = parameters
    }
}

public struct EffectPreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: UUID
    public var name: String
    public var category: EffectCategory
    public var description: String
    public var thumbnailGradient: [String]
    public var isBuiltIn: Bool
    public var createdAt: Date
    public var items: [EffectPresetItem]

    public init(
        id: UUID = UUID(),
        name: String,
        category: EffectCategory,
        description: String,
        thumbnailGradient: [String] = ["#1e3a8a", "#06b6d4"],
        isBuiltIn: Bool = false,
        createdAt: Date = Date(),
        items: [EffectPresetItem]
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = name
        self.category = category
        self.description = description
        self.thumbnailGradient = thumbnailGradient
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
        self.items = items
    }

    public var hasKeyframes: Bool {
        items.contains { item in item.parameters.contains { !$0.keyframes.isEmpty } }
    }
}

// MARK: - Effect Preset Store (Built-in + Custom + JSON Import/Export)

@MainActor
public final class EffectPresetStore: ObservableObject {
    @Published public private(set) var builtInPresets: [EffectPreset]
    @Published public private(set) var customPresets: [EffectPreset] = []

    private let storageDirectory: URL

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = docs.appendingPathComponent("EffectCraftPresets", isDirectory: true)
        }
        self.builtInPresets = Self.makeBuiltInPresets()
        reloadCustomPresets()
    }

    public var allPresets: [EffectPreset] {
        customPresets + builtInPresets
    }

    public func reloadCustomPresets() {
        let fm = FileManager.default
        try? fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        guard let urls = try? fm.contentsOfDirectory(at: storageDirectory, includingPropertiesForKeys: nil) else {
            customPresets = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [EffectPreset] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               var preset = try? decoder.decode(EffectPreset.self, from: data)
            {
                preset.isBuiltIn = false
                loaded.append(preset)
            }
        }
        customPresets = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func saveCustomPreset(_ preset: EffectPreset) -> URL? {
        var copy = preset
        copy.isBuiltIn = false
        let fm = FileManager.default
        try? fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let url = presetFileURL(for: copy.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(copy) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            reloadCustomPresets()
            return url
        } catch {
            return nil
        }
    }

    public func deleteCustomPreset(_ preset: EffectPreset) {
        guard !preset.isBuiltIn else { return }
        let url = presetFileURL(for: preset.id)
        try? FileManager.default.removeItem(at: url)
        reloadCustomPresets()
    }

    public func exportPresetToTempFile(_ preset: EffectPreset) -> URL? {
        let safeName = preset.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeName).ecpreset.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(preset) else { return nil }
        do {
            try data.write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    @discardableResult
    public func importPreset(from url: URL) -> EffectPreset? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var decoded = try? decoder.decode(EffectPreset.self, from: data) else { return nil }
        decoded.isBuiltIn = false
        _ = saveCustomPreset(decoded)
        return decoded
    }

    public func presetFileURL(for id: UUID) -> URL {
        storageDirectory.appendingPathComponent("\(id.uuidString).ecpreset.json")
    }

    // MARK: - Built-In Professional After Effects–Inspired Presets

    public static func makeBuiltInPresets() -> [EffectPreset] {
        [
            EffectPreset(
                name: "تلوين سينمائي (Cinematic Teal & Orange)",
                category: .colorGrading,
                description: "تباين سينمائي مع تظليل حواف ناعم وتحبيب فيلم.",
                thumbnailGradient: ["#0f766e", "#ea580c"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.color.lumetri", displayName: "Color Grading", parameters: []),
                    EffectPresetItem(effectId: "ec.stylize.ccvignette", displayName: "Vignette", parameters: []),
                    EffectPresetItem(effectId: "ec.noise.addgrain", displayName: "Add Grain", parameters: []),
                ]
            ),
            EffectPreset(
                name: "بلوم وتوهج ناعم (Dreamy Bloom)",
                category: .glowAndLighting,
                description: "توهج سينمائي ناعم للإضاءة مع لمسة تمويه خفيفة.",
                thumbnailGradient: ["#f59e0b", "#ec4899"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.stylize.glow", displayName: "Glow", parameters: []),
                    EffectPresetItem(effectId: "ec.blur.gaussian", displayName: "Gaussian Blur", parameters: [
                        EffectPresetParameter(matchPath: "blurriness", value: .number(4.0)),
                    ]),
                ]
            ),
            EffectPreset(
                name: "نبض توهج متحرك (Animated Pulse Glow)",
                category: .glowAndLighting,
                description: "بريسيت متحرك جاهز بكي فريم للتوهج يشتغل فوراً بالتايملاين.",
                thumbnailGradient: ["#eab308", "#7c3aed"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.stylize.glow", displayName: "Glow", parameters: [
                        EffectPresetParameter(
                            matchPath: "intensity",
                            value: .number(1.0),
                            keyframes: [
                                EffectPresetKeyframe(time: 0.0, value: .number(0.4), interpolation: .easeInOut),
                                EffectPresetKeyframe(time: 0.5, value: .number(2.4), interpolation: .easeInOut),
                                EffectPresetKeyframe(time: 1.0, value: .number(0.4), interpolation: .easeInOut),
                            ]
                        ),
                    ]),
                ]
            ),
            EffectPreset(
                name: "تشتت عدسة سينمائي (Anamorphic RGB)",
                category: .glowAndLighting,
                description: "أشعة ضوء مع تشتت لوني RGB وتوهج للقطات الأكشن.",
                thumbnailGradient: ["#2563eb", "#06b6d4"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.generate.cclightrays", displayName: "Light Rays", parameters: []),
                    EffectPresetItem(effectId: "ec.vr.chromaticaberrations", displayName: "VR Chromatic Aberrations", parameters: []),
                    EffectPresetItem(effectId: "ec.stylize.glow", displayName: "Glow", parameters: []),
                ]
            ),
            EffectPreset(
                name: "ريترو VHS وجلتش (VHS Glitch)",
                category: .stylize,
                description: "تموج شاشة + تشتت ألوان RGB + ضوضاء شريط قديم.",
                thumbnailGradient: ["#9333ea", "#ef4444"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.distort.wavewarp", displayName: "Wave Warp", parameters: []),
                    EffectPresetItem(effectId: "ec.vr.chromaticaberrations", displayName: "VR Chromatic Aberrations", parameters: []),
                    EffectPresetItem(effectId: "ec.noise.noise", displayName: "Noise", parameters: []),
                ]
            ),
            EffectPreset(
                name: "دخول بتمويه ناعم (Animated Focus Blur)",
                category: .blurAndSharpen,
                description: "بريسيت متحرك بكي فريم: يبدأ مموّهاً ويصبح حاداً بنعومة.",
                thumbnailGradient: ["#0284c7", "#38bdf8"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.blur.gaussian", displayName: "Gaussian Blur", parameters: [
                        EffectPresetParameter(
                            matchPath: "blurriness",
                            value: .number(0.0),
                            keyframes: [
                                EffectPresetKeyframe(time: 0.0, value: .number(45.0), interpolation: .easeOut),
                                EffectPresetKeyframe(time: 0.75, value: .number(0.0), interpolation: .easeOut),
                            ]
                        ),
                    ]),
                ]
            ),
            EffectPreset(
                name: "تصحيح تجاري حاد (Crisp Commercial)",
                category: .colorCorrection,
                description: "حيوية ألوان + منحنيات + زيادة حدة واضحة للفيديوهات.",
                thumbnailGradient: ["#059669", "#10b981"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.color.vibrance", displayName: "Vibrance", parameters: []),
                    EffectPresetItem(effectId: "ec.color.curves", displayName: "Curves", parameters: []),
                    EffectPresetItem(effectId: "ec.blur.sharpen", displayName: "Sharpen", parameters: []),
                ]
            ),
            EffectPreset(
                name: "سرعة أكشن (Action Speed Whip)",
                category: .blurAndSharpen,
                description: "تمويه اتجاهي سريع مع تشتت ألوان للانتقالات القوية.",
                thumbnailGradient: ["#dc2626", "#f97316"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.blur.directional", displayName: "Directional Blur", parameters: []),
                    EffectPresetItem(effectId: "ec.vr.chromaticaberrations", displayName: "VR Chromatic Aberrations", parameters: []),
                ]
            ),
            EffectPreset(
                name: "حرارة وموجة سائل (Liquid Heat Warp)",
                category: .distortion,
                description: "تشويه مضطرب مع تموجات مائية وتوهج ناعم.",
                thumbnailGradient: ["#0ea5e9", "#6366f1"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.distort.turbulentdisplace", displayName: "Turbulent Displace", parameters: []),
                    EffectPresetItem(effectId: "ec.distort.ripple", displayName: "Ripple", parameters: []),
                ]
            ),
            EffectPreset(
                name: "حواف نيون فنية (Neon Comic Edges)",
                category: .stylize,
                description: "كشف الحواف مع توهج نيون وتعديل ألوان ساطع.",
                thumbnailGradient: ["#ec4899", "#06b6d4"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.stylize.findedges", displayName: "Find Edges", parameters: []),
                    EffectPresetItem(effectId: "ec.stylize.glow", displayName: "Glow", parameters: []),
                    EffectPresetItem(effectId: "ec.color.huesaturation", displayName: "Hue/Saturation", parameters: []),
                ]
            ),
            EffectPreset(
                name: "مظهر فيلم داكن (Moody Film Noir)",
                category: .colorGrading,
                description: "تعريض متوازن + مستويات + تظليل حواف + تحبيب فيلم.",
                thumbnailGradient: ["#334155", "#0f172a"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.color.exposure", displayName: "Exposure", parameters: []),
                    EffectPresetItem(effectId: "ec.color.levels", displayName: "Levels", parameters: []),
                    EffectPresetItem(effectId: "ec.stylize.ccvignette", displayName: "Vignette", parameters: []),
                    EffectPresetItem(effectId: "ec.noise.addgrain", displayName: "Add Grain", parameters: []),
                ]
            ),
            EffectPreset(
                name: "بكسل آرت (Retro Pixel Mosaic)",
                category: .stylize,
                description: "تحويل المشهد إلى فن بكسل مع تقليص الألوان.",
                thumbnailGradient: ["#8b5cf6", "#ec4899"],
                isBuiltIn: true,
                items: [
                    EffectPresetItem(effectId: "ec.stylize.mosaic", displayName: "Mosaic", parameters: []),
                    EffectPresetItem(effectId: "ec.stylize.posterize", displayName: "Posterize", parameters: []),
                ]
            ),
        ]
    }
}
