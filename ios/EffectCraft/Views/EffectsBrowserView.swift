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
        VStack(spacing: 8) {
            // شريط البحث
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.white.opacity(0.5))
                TextField("ابحث في \(engine.effectsCatalog.count) تأثير (Blur, Glow, Curves, Shake...)", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            .padding(.top, 8)

            // تصنيفات التأثيرات
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(arabicCategoryName(category))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(isSelected ? Color.accentColor : Color.white.opacity(0.08), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 12)
            }

            if engine.selectedLayerId == nil {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("اختر طبقة أولاً (أو أضف طبقة تعديل FX) لتطبيق التأثير عليها.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
                .padding(.horizontal, 12)
            }

            List {
                ForEach(filteredEffects) { fx in
                    Button {
                        Task {
                            await engine.applyEffect(fx.id, displayName: fx.name)
                            onApplied()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(fx.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("\(arabicCategoryName(fx.category)) · \(fx.params.count) خاصية قابلة للكي فريم")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }

                            Spacer()

                            if fx.gpu {
                                Text("Metal")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.16), in: Capsule())
                            }

                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.04))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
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
