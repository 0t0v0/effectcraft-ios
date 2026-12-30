import SwiftUI

struct EffectsBrowserView: View {
    @EnvironmentObject private var engine: EffectCraftEngine

    @State private var searchText: String = ""
    @State private var selectedCategory: String = "All"

    private var categories: [String] {
        let unique = Set(engine.effectsCatalog.map(\.category)).sorted()
        return ["All"] + unique
    }

    private var filteredEffects: [EffectSpec] {
        engine.effectsCatalog.filter { fx in
            let matchesCategory = selectedCategory == "All" || fx.category == selectedCategory
            let matchesSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || fx.name.localizedCaseInsensitiveContains(searchText)
                || fx.category.localizedCaseInsensitiveContains(searchText)
                || fx.id.localizedCaseInsensitiveContains(searchText)
            return matchesCategory && matchesSearch
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            // Search input
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.white.opacity(0.5))
                TextField("Search \(engine.effectsCatalog.count) effects (Blur, Glow, Curves, Particles...)", text: $searchText)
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

            // Category chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(category)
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

            // Effects list
            if engine.selectedLayerId == nil {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Select a layer in Timeline first to apply an effect.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                }
                .padding(.horizontal, 12)
            }

            List {
                ForEach(filteredEffects) { fx in
                    Button {
                        Task { await engine.applyEffect(fx.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(fx.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("\(fx.category) · \(fx.params.count) params")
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
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.04))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}
