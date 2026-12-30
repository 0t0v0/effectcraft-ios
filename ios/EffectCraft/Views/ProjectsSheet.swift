import SwiftUI
import UniformTypeIdentifiers

struct ProjectsSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var projectFileName: String = "MyMotionProject"
    @State private var showOpenPicker: Bool = false

    private var comps: [ProjectItem] {
        (engine.snapshot?.summary.items ?? []).filter {
            let t = $0.type.lowercased()
            return t == "composition" || t == "comp"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // New Composition Presets
                Section("New Composition") {
                    ForEach(CompPreset.presets) { preset in
                        Button {
                            Task {
                                await engine.newComposition(preset: preset)
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: preset.icon)
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(preset.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // Active Project Compositions
                if !comps.isEmpty {
                    Section("Compositions in Project") {
                        ForEach(comps) { item in
                            Button {
                                Task {
                                    await engine.openComposition(id: item.id)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    Label(item.name, systemImage: "film.stack")
                                        .foregroundStyle(.white)
                                    Spacer()
                                    if engine.activeComp?.id == item.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }

                // Save / Delete / Open / Demo
                Section("Current Project") {
                    Button {
                        Task {
                            await engine.saveCurrentProject()
                            dismiss()
                        }
                    } label: {
                        Label("Save Project", systemImage: "square.and.arrow.down")
                    }

                    HStack {
                        TextField("Save As name...", text: $projectFileName)
                        Button("Save As") {
                            Task {
                                _ = await engine.saveProject(named: projectFileName)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button {
                        Task {
                            dismiss()
                            await engine.closeProjectToHome()
                        }
                    } label: {
                        Label("Back to My Projects", systemImage: "folder.fill")
                    }

                    Button(role: .destructive) {
                        Task {
                            dismiss()
                            await engine.deleteCurrentProject()
                        }
                    } label: {
                        Label("Delete Current Project", systemImage: "trash")
                    }
                }

                Section("Import Files (.ecproj / .aep / .lottie)") {
                    Button {
                        showOpenPicker = true
                    } label: {
                        Label("Open Project or Import .aep / .lottie...", systemImage: "folder.badge.plus")
                    }

                    Button {
                        Task {
                            await engine.openDemoProject()
                            dismiss()
                        }
                    } label: {
                        Label("Try Built-in Animated Demo", systemImage: "sparkles.tv")
                    }
                }

                // Engine Diagnostics
                if let caps = engine.snapshot?.capabilities {
                    Section("EffectCraft Engine Diagnostics") {
                        LabeledContent("Engine Version", value: "v\(caps.version)")
                        LabeledContent("Built-in Effects", value: "\(caps.effects.total) (\(caps.effects.gpu) GPU)")
                        LabeledContent("Commands", value: "\(caps.commands)")
                        LabeledContent("Renderer", value: engine.snapshot?.summary.renderer.adapter ?? engine.snapshot?.summary.renderer.renderer ?? "CPU")
                        LabeledContent("Color Bit Depth", value: engine.snapshot?.summary.bitDepth ?? "8 bpc")
                    }
                }
            }
            .navigationTitle("Projects & Comps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showOpenPicker,
                allowedContentTypes: [.json, .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        await engine.handleIncomingURL(url)
                        dismiss()
                    }
                }
            }
        }
    }
}
