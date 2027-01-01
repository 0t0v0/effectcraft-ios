import Foundation

/// The 14 professional After Effects–inspired effect categories exposed in Phase 2.
public enum EffectCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case colorCorrection = "Color Correction"
    case colorGrading = "Color Grading"
    case blurAndSharpen = "Blur & Sharpen"
    case distortion = "Distortion"
    case stylize = "Stylize"
    case keying = "Keying"
    case noiseAndGrain = "Noise & Grain"
    case glowAndLighting = "Glow & Lighting"
    case generate = "Generate"
    case perspective = "Perspective"
    case timeEffects = "Time Effects"
    case transform = "Transform"
    case simulation = "Simulation"
    case compositing = "Compositing"

    public var id: String { rawValue }

    public var arabicName: String {
        switch self {
        case .colorCorrection: return "تصحيح الألوان"
        case .colorGrading: return "التلوين السينمائي"
        case .blurAndSharpen: return "التمويه والحدة"
        case .distortion: return "التشويه والحركة"
        case .stylize: return "تأثيرات فنية"
        case .keying: return "عزل الكروما"
        case .noiseAndGrain: return "الضوضاء والتحبيب"
        case .glowAndLighting: return "التوهج والإضاءة"
        case .generate: return "توليد ومؤثرات"
        case .perspective: return "المنظور 3D"
        case .timeEffects: return "الزمن والسرعة"
        case .transform: return "التحويل"
        case .simulation: return "المحاكاة"
        case .compositing: return "الدمج والماسك"
        }
    }

    public var systemIcon: String {
        switch self {
        case .colorCorrection: return "slider.horizontal.3"
        case .colorGrading: return "paintpalette.fill"
        case .blurAndSharpen: return "drop.halffull"
        case .distortion: return "water.waves"
        case .stylize: return "wand.and.stars"
        case .keying: return "checkerboard.rectangle"
        case .noiseAndGrain: return "aqi.medium"
        case .glowAndLighting: return "sun.max.fill"
        case .generate: return "sparkles"
        case .perspective: return "cube.transparent"
        case .timeEffects: return "clock.arrow.circlepath"
        case .transform: return "arrow.up.left.and.arrow.down.right"
        case .simulation: return "wind"
        case .compositing: return "square.2.layers.3d"
        }
    }

    /// Maps any of EffectCraft's 308 native Rust + Metal effects into the 14 professional categories.
    public static func resolve(effectId: String, name: String, rawCategory: String) -> EffectCategory {
        let idLow = effectId.lowercased()
        let nameLow = name.lowercased()
        let catLow = rawCategory.lowercased()

        // Explicit priority mappings for exact Phase 2 taxonomy
        if idLow == "ec.distort.transform" || nameLow == "transform" {
            return .transform
        }
        if idLow == "ec.color.lumetri"
            || idLow == "ec.color.vibrance"
            || idLow == "ec.utility.applylut"
            || idLow.contains("ocio")
            || idLow == "ec.color.curves"
            || idLow == "ec.color.colorbalance"
            || idLow == "ec.color.colorbalancehls"
            || nameLow.contains("grading")
            || nameLow.contains("lut")
        {
            return .colorGrading
        }
        if idLow == "ec.stylize.glow"
            || idLow == "ec.vr.glow"
            || idLow == "ec.stylize.ccvignette"
            || idLow == "ec.generate.cclightrays"
            || idLow == "ec.generate.cclightburst"
            || idLow == "ec.generate.cclightsweep"
            || idLow == "ec.generate.lensflare"
            || idLow == "ec.perspective.ccspotlight"
            || nameLow.contains("glow")
            || nameLow.contains("bloom")
            || nameLow.contains("vignette")
            || nameLow.contains("light ray")
            || nameLow.contains("lens flare")
        {
            return .glowAndLighting
        }

        // Category-based mapping for remaining 308 effects
        if catLow.contains("blur") || catLow.contains("sharpen") { return .blurAndSharpen }
        if catLow.contains("color") { return .colorCorrection }
        if catLow.contains("distort") { return .distortion }
        if catLow.contains("keying") { return .keying }
        if catLow.contains("noise") || catLow.contains("grain") { return .noiseAndGrain }
        if catLow.contains("generate") { return .generate }
        if catLow.contains("perspective") || catLow.contains("3d") { return .perspective }
        if catLow.contains("time") { return .timeEffects }
        if catLow.contains("sim") { return .simulation }
        if catLow.contains("stylize") || catLow.contains("vr") || catLow.contains("text") { return .stylize }
        if catLow.contains("matte") || catLow.contains("channel") || catLow.contains("transition") || catLow.contains("utility") {
            return .compositing
        }
        return .stylize
    }
}

/// Curated registry of the 31 Phase 2 priority effects with their real Rust + Metal effect IDs.
public struct PriorityEffectEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let arabicName: String
    public let category: EffectCategory
    public let searchKeywords: String

    public init(id: String, displayName: String, arabicName: String, category: EffectCategory, searchKeywords: String = "") {
        self.id = id
        self.displayName = displayName
        self.arabicName = arabicName
        self.category = category
        self.searchKeywords = searchKeywords
    }

    public static let all: [PriorityEffectEntry] = [
        // COLOR
        PriorityEffectEntry(id: "ec.color.exposure", displayName: "Exposure", arabicName: "التعريض (Exposure)", category: .colorCorrection),
        PriorityEffectEntry(id: "ec.color.brightnesscontrast", displayName: "Brightness & Contrast", arabicName: "السطوع والتباين", category: .colorCorrection),
        PriorityEffectEntry(id: "ec.color.levels", displayName: "Levels", arabicName: "المستويات (Levels)", category: .colorCorrection),
        PriorityEffectEntry(id: "ec.color.curves", displayName: "Curves", arabicName: "المنحنيات (Curves)", category: .colorGrading),
        PriorityEffectEntry(id: "ec.color.huesaturation", displayName: "Hue & Saturation", arabicName: "درجة اللون والتشبع", category: .colorCorrection),
        PriorityEffectEntry(id: "ec.color.colorbalance", displayName: "Color Balance", arabicName: "توازن الألوان", category: .colorGrading),
        PriorityEffectEntry(id: "ec.color.lumetri", displayName: "Temperature & Tint / Color Grading", arabicName: "حرارة اللون والتلوين السينمائي", category: .colorGrading, searchKeywords: "temperature tint lumetri grade"),
        PriorityEffectEntry(id: "ec.color.vibrance", displayName: "Vibrance", arabicName: "حيوية الألوان (Vibrance)", category: .colorGrading),
        PriorityEffectEntry(id: "ec.utility.applylut", displayName: "Apply Color LUT", arabicName: "ملف ألوان LUT", category: .colorGrading, searchKeywords: "lut cube 3dl look"),

        // BLUR & SHARPEN
        PriorityEffectEntry(id: "ec.blur.gaussian", displayName: "Gaussian Blur", arabicName: "تمويه غاوسي (Gaussian)", category: .blurAndSharpen),
        PriorityEffectEntry(id: "ec.blur.directional", displayName: "Directional Blur", arabicName: "تمويه اتجاهي (Directional)", category: .blurAndSharpen),
        PriorityEffectEntry(id: "ec.blur.radial", displayName: "Radial Blur", arabicName: "تمويه دائري (Radial)", category: .blurAndSharpen),
        PriorityEffectEntry(id: "ec.time.ccforcemotionblur", displayName: "Motion Blur", arabicName: "تمويه الحركة (Motion Blur)", category: .blurAndSharpen, searchKeywords: "motion blur shutter"),
        PriorityEffectEntry(id: "ec.blur.sharpen", displayName: "Sharpen", arabicName: "زيادة الحدة (Sharpen)", category: .blurAndSharpen),

        // GLOW & LIGHTING
        PriorityEffectEntry(id: "ec.stylize.glow", displayName: "Glow", arabicName: "توهج (Glow)", category: .glowAndLighting),
        PriorityEffectEntry(id: "ec.vr.glow", displayName: "Bloom / Soft Glow", arabicName: "بلوم إضاءة ناعمة (Bloom)", category: .glowAndLighting, searchKeywords: "bloom soft glow"),
        PriorityEffectEntry(id: "ec.stylize.ccvignette", displayName: "Vignette", arabicName: "تظليل الحواف (Vignette)", category: .glowAndLighting),
        PriorityEffectEntry(id: "ec.generate.cclightrays", displayName: "Light Rays", arabicName: "أشعة الضوء (Light Rays)", category: .glowAndLighting),
        PriorityEffectEntry(id: "ec.generate.lensflare", displayName: "Lens Flare", arabicName: "توهج العدسة (Lens Flare)", category: .glowAndLighting),

        // DISTORTION & TRANSFORM
        PriorityEffectEntry(id: "ec.distort.displacementmap", displayName: "Displacement Map", arabicName: "خريطة الإزاحة (Displacement)", category: .distortion),
        PriorityEffectEntry(id: "ec.distort.wavewarp", displayName: "Wave Warp", arabicName: "تموج (Wave Warp)", category: .distortion),
        PriorityEffectEntry(id: "ec.distort.turbulentdisplace", displayName: "Turbulent Displace", arabicName: "تشويه مضطرب (Turbulent)", category: .distortion),
        PriorityEffectEntry(id: "ec.distort.ripple", displayName: "Ripple", arabicName: "تموجات مائية (Ripple)", category: .distortion),
        PriorityEffectEntry(id: "ec.distort.cclens", displayName: "Lens Distortion", arabicName: "تشويه العدسة (Lens)", category: .distortion),
        PriorityEffectEntry(id: "ec.distort.transform", displayName: "Transform", arabicName: "التحويل المتقدم (Transform)", category: .transform),

        // STYLIZE & NOISE
        PriorityEffectEntry(id: "ec.stylize.posterize", displayName: "Posterize", arabicName: "تقليص الألوان (Posterize)", category: .stylize),
        PriorityEffectEntry(id: "ec.stylize.mosaic", displayName: "Mosaic", arabicName: "بكسل / فسيفساء (Mosaic)", category: .stylize),
        PriorityEffectEntry(id: "ec.stylize.findedges", displayName: "Edge Detection", arabicName: "كشف الحواف (Find Edges)", category: .stylize, searchKeywords: "edge detection outline"),
        PriorityEffectEntry(id: "ec.noise.noise", displayName: "Noise", arabicName: "ضوضاء رقمية (Noise)", category: .noiseAndGrain),
        PriorityEffectEntry(id: "ec.noise.addgrain", displayName: "Film Grain", arabicName: "تحبيب سينمائي (Film Grain)", category: .noiseAndGrain, searchKeywords: "film grain addgrain"),
        PriorityEffectEntry(id: "ec.vr.chromaticaberrations", displayName: "Chromatic Aberration", arabicName: "تشتت لوني RGB (Chromatic)", category: .stylize, searchKeywords: "chromatic aberration rgb split glitch"),
    ]

    public static let priorityIdSet: Set<String> = Set(all.map(\.id))
    public static let byId: [String: PriorityEffectEntry] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}
