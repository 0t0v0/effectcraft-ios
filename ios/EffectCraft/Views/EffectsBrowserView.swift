import SwiftUI
import UniformTypeIdentifiers

private enum EffectsBrowserMode: String, CaseIterable, Identifiable {
    case effects = "التأثيرات"
    case presets = "البريسيتات"

    var id: String { rawValue }
}

private enum EffectsCategoryFilter: Hashable {
    case featured
    case all
    case category(EffectCategory)

    var label: String {
        switch self {
        case .featured: return "الأساسية (31)"
        case .all: return "الكل"
        case .category(let c): return c.arabicName
        }
    }
}

/// Professional searchable Effects & Presets Browser with all 14 Phase 2 categories,
/// curated priority effects, Metal GPU badges, built-in & custom presets, thumbnails,
/// and `.ecpreset.json` import/export.
struct EffectsBrowserView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var presetStore: EffectPresetStore
    var onApplied: () -> Void

    @State private var mode: EffectsBrowserMode = .effects
    @State private var searchText: String = ""
    @State private var selectedFilter: EffectsCategoryFilter = .featured
    @State private var showImportPresetPicker: Bool = false
    @State private var showSavePresetSheet: Bool = false
    @State private var presetNameDraft: String = ""
    @State private var presetDescDraft: String = ""
    @State private var presetCategoryDraft: EffectCategory = .colorGrading

    private var filteredEffects: [EffectSpec] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [EffectSpec]
        switch selectedFilter {
        case .featured:
            let ordered = PriorityEffectEntry.all.compactMap { entry in
                engine.effectsById[entry.id]
            }
            base = ordered.isEmpty ? engine.effectsCatalog : ordered
        case .all:
            base = engine.effectsCatalog
        case .category(let cat):
            base = engine.effectsCatalog.filter {
                EffectCategory.resolve(effectId: $0.id, name: $0.name, rawCategory: $0.category) == cat
            }
        }

        guard !q.isEmpty else { return base }
        return engine.effectsCatalog.filter { fx in
            let resolved = EffectCategory.resolve(effectId: fx.id, name: fx.name, rawCategory: fx.category)
            let priority = PriorityEffectEntry.byId[fx.id]
            return fx.name.lowercased().contains(q)
                || fx.id.lowercased().contains(q)
                || fx.category.lowercased().contains(q)
                || resolved.rawValue.lowercased().contains(q)
                || resolved.arabicName.contains(q)
                || (priority?.arabicName.lowercased().contains(q) ?? false)
                || (priority?.searchKeywords.lowercased().contains(q) ?? false)
        }
    }

    private var filteredPresets: [EffectPreset] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return presetStore.allPresets }
        return presetStore.allPresets.filter { preset in
            preset.name.lowercased().contains(q)
                || preset.description.lowercased().contains(q)
                || preset.category.rawValue.lowercased().contains(q)
                || preset.category.arabicName.contains(q)
                || preset.items.contains { $0.displayName.lowercased().contains(q) }
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            // Mode Switcher: Effects (308) | Presets
            HStack(spacing: 3) {
                ForEach(EffectsBrowserMode.allCases) { tab in
                    let active = mode == tab
                    Button {
                        mode = tab
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: tab == .effects ? "sparkles" : "square.grid.2x2.fill")
                                .font(.system(size: 8.5))
                            Text(tab == .effects
                                 ? "التأثيرات (\(engine.effectsCatalog.count))"
                                 : "البريسيتات (\(presetStore.allPresets.count))")
                                .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? .white : AETheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(active ? AETheme.blue.opacity(0.35) : AETheme.panelDark, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 5)

            // Search Bar
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(AETheme.textSecondary)
                TextField(
                    mode == .effects ? "ابحث في \(engine.effectsCatalog.count) تأثير..." : "ابحث في البريسيتات...",
                    text: $searchText
                )
                .font(.system(size: 10.5))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AETheme.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(AETheme.panelDark, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(AETheme.hairline, lineWidth: 0.7))
            .padding(.horizontal, 6)

            if engine.selectedLayerId == nil {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                    Text("اختر طبقة (أو أضف طبقة تعديل FX) لتطبيق التأثير.")
                        .font(.system(size: 9))
                        .foregroundStyle(AETheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 6)
            }

            switch mode {
            case .effects:
                effectsListSection
            case .presets:
                presetsListSection
            }
        }
        .background(AETheme.panel)
        .fileImporter(
            isPresented: $showImportPresetPicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                if let imported = presetStore.importPreset(from: url) {
                    engine.statusMessage = "تم استيراد بريسيت «\(imported.name)»"
                } else {
                    engine.errorMessage = "تعذر قراءة ملف البريسيت"
                }
            }
        }
        .sheet(isPresented: $showSavePresetSheet) {
            savePresetSheet
        }
    }

    // MARK: - 14 Categories + 308 Real Effects List

    private var effectsListSection: some View {
        VStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    categoryChip(.featured)
                    categoryChip(.all)
                    ForEach(EffectCategory.allCases) { cat in
                        categoryChip(.category(cat))
                    }
                }
                .padding(.horizontal, 6)
            }

            List {
                ForEach(filteredEffects) { fx in
                    let priority = PriorityEffectEntry.byId[fx.id]
                    let resolvedCat = EffectCategory.resolve(effectId: fx.id, name: fx.name, rawCategory: fx.category)

                    Button {
                        Task {
                            await engine.applyEffect(fx.id, displayName: priority?.arabicName ?? fx.name)
                            onApplied()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: resolvedCat.systemIcon)
                                .font(.system(size: 10))
                                .foregroundStyle(priority != nil ? AETheme.keyYellow : AETheme.blue)
                                .frame(width: 15)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(priority?.arabicName ?? fx.name)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(AETheme.textPrimary)
                                    .lineLimit(1)
                                Text("\(fx.name) · \(resolvedCat.arabicName)")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(AETheme.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 2)

                            if fx.gpu {
                                Text("GPU")
                                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                            }

                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(AETheme.blue.opacity(0.85))
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func categoryChip(_ filter: EffectsCategoryFilter) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
            selectedFilter = filter
        } label: {
            Text(filter.label)
                .font(.system(size: 9, weight: isSelected ? .bold : .semibold))
                .foregroundStyle(isSelected ? .white : AETheme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(isSelected ? AETheme.blue : AETheme.panelDark, in: RoundedRectangle(cornerRadius: 4))
        }
    }

    // MARK: - Presets Browser (Built-in + Custom + Thumbnails + Import/Export)

    private var presetsListSection: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    presetNameDraft = "\(engine.selectedLayer?.name ?? "تأثيري") Preset"
                    presetDescDraft = ""
                    showSavePresetSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus.square.on.square").font(.system(size: 9))
                        Text("حفظ الحالي").font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                }

                Button {
                    showImportPresetPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "square.and.arrow.down").font(.system(size: 9))
                        Text("استيراد").font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 6)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filteredPresets) { preset in
                        presetCard(preset)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
    }

    private func presetCard(_ preset: EffectPreset) -> some View {
        let colors = preset.thumbnailGradient.map { Self.color(fromHex: $0) }
        let safeColors = colors.count >= 2 ? colors : [AETheme.blue, Color.purple]

        return HStack(spacing: 7) {
            // Visual Preset Thumbnail
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: safeColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 42, height: 34)
                Image(systemName: preset.category.systemIcon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(preset.name)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if preset.hasKeyframes {
                        Image(systemName: "diamond.fill")
                            .font(.system(size: 7.5))
                            .foregroundStyle(AETheme.keyYellow)
                    }
                }
                Text("\(preset.items.count) FX · \(preset.category.arabicName)")
                    .font(.system(size: 8.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            Button {
                Task {
                    await engine.applyEffectPreset(preset)
                    onApplied()
                }
            } label: {
                Text("تطبيق")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(AETheme.blue, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(5)
        .background(AETheme.panelDark, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.hairline, lineWidth: 0.7))
        .contextMenu {
            Button {
                Task {
                    await engine.applyEffectPreset(preset)
                    onApplied()
                }
            } label: { Label("تطبيق البريسيت", systemImage: "sparkles") }

            if let exportURL = presetStore.exportPresetToTempFile(preset) {
                ShareLink(item: exportURL) {
                    Label("تصدير / مشاركة (.ecpreset.json)", systemImage: "square.and.arrow.up")
                }
            }

            if !preset.isBuiltIn {
                Divider()
                Button(role: .destructive) {
                    presetStore.deleteCustomPreset(preset)
                } label: {
                    Label("حذف البريسيت", systemImage: "trash")
                }
            }
        }
    }

    private var savePresetSheet: some View {
        NavigationStack {
            Form {
                Section("حفظ تأثيرات الطبقة كـ Preset") {
                    TextField("اسم البريسيت...", text: $presetNameDraft)
                    TextField("وصف قصير (اختياري)", text: $presetDescDraft)
                    Picker("التصنيف", selection: $presetCategoryDraft) {
                        ForEach(EffectCategory.allCases) { cat in
                            Text(cat.arabicName).tag(cat)
                        }
                    }
                }
            }
            .navigationTitle("بريسيت مخصص جديد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { showSavePresetSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        if let captured = engine.captureEffectPreset(
                            name: presetNameDraft,
                            category: presetCategoryDraft,
                            description: presetDescDraft
                        ) {
                            _ = presetStore.saveCustomPreset(captured)
                            engine.statusMessage = "تم حفظ البريسيت «\(captured.name)»"
                        } else {
                            engine.errorMessage = "أضف تأثيراً واحداً على الأقل للطبقة قبل الحفظ"
                        }
                        showSavePresetSheet = false
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }

    private static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
