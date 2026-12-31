import SwiftUI

struct EffectsBrowserView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onApplied: () -> Void

    @State private var searchText: String = ""
    @State private var selectedCategory: String = "الكل"

    private var categories: [String] {
        let unique = Set(engine.effectsCatalog.map(\.category)).sorted()
        return ["الكل"] + unique
    }

    private var filteredEffects: [EffectSpec] {
        engine.effectsCatalog.filter { fx in
            let matchesCategory = selectedCategory == "الكل" || fx.category == selectedCategory
            let matchesSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || fx.name.localizedCaseInsensitiveContains(searchText)
                || fx.category.localizedCaseInsensitiveContains(searchText)
                || fx.id.localizedCaseInsensitiveContains(searchText)
            return matchesCategory && matchesSearch
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            // شريط البحث المصغر مثل After Effects Effects & Presets
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(AETheme.textSecondary)
                TextField("بحث في \(engine.effectsCatalog.count) تأثير...", text: $searchText)
                    .font(.system(size: 11))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AETheme.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(AETheme.panelDark, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(AETheme.hairline, lineWidth: 0.7))
            .padding(.horizontal, 6)
            .padding(.top, 6)

            // تصنيفات التأثيرات
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(categories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(arabicCategoryName(category))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : AETheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(isSelected ? AETheme.blue : AETheme.panelDark, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                .padding(.horizontal, 6)
            }

            if engine.selectedLayerId == nil {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("اختر طبقة أو أضف طبقة تعديل FX لتطبيق التأثير.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 6)
            }

            List {
                ForEach(filteredEffects) { fx in
                    Button {
                        Task {
                            await engine.applyEffect(fx.id, displayName: fx.name)
                            onApplied()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10))
                                .foregroundStyle(AETheme.blue)
                                .frame(width: 14)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(fx.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(AETheme.textPrimary)
                                    .lineLimit(1)
                                Text("\(arabicCategoryName(fx.category)) · \(fx.params.count)")
                                    .font(.system(size: 9))
                                    .foregroundStyle(AETheme.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 2)

                            if fx.gpu {
                                Text("GPU")
                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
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
        .background(AETheme.panel)
    }

    private func arabicCategoryName(_ cat: String) -> String {
        switch cat {
        case "الكل": return "الكل"
        case "Blur & Sharpen": return "التمويه والحدة (Blur)"
        case "Color Correction": return "تصحيح الألوان (Color)"
        case "Distort": return "التشويه والحركة (Distort)"
        case "Generate": return "توليد وإضاءة (Generate)"
        case "Stylize": return "تأثيرات فنية (Stylize)"
        case "Simulation": return "محاكاة وبارتكلز (Simulation)"
        case "Transition": return "انتقالات (Transition)"
        case "Keying": return "عزل الكروما (Keying)"
        case "Matte": return "الماسك والعزل (Matte)"
        case "Noise & Grain": return "الضوضاء والتحبيب (Noise)"
        case "Perspective": return "المنظور 3D (Perspective)"
        case "Time": return "الزمن والسرعة (Time)"
        case "Audio": return "الصوت (Audio)"
        case "Channel": return "القنوات (Channel)"
        case "Expression Controls": return "تحكم التعبيرات (Controls)"
        case "Text": return "النصوص (Text)"
        case "Utility": return "أدوات مساعدة (Utility)"
        default: return cat
        }
    }
}
