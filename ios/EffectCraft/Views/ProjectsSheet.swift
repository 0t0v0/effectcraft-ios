import SwiftUI
import UniformTypeIdentifiers

struct ProjectsSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var projectFileName: String = "مشروعي"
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
                // المشروع الحالي
                Section("المشروع الحالي") {
                    Button {
                        Task {
                            await engine.saveCurrentProject()
                            dismiss()
                        }
                    } label: {
                        Label("حفظ المشروع", systemImage: "square.and.arrow.down")
                    }

                    HStack {
                        TextField("حفظ باسم جديد...", text: $projectFileName)
                        Button("حفظ باسم") {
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
                        Label("الرجوع إلى مشاريعي", systemImage: "folder.fill")
                    }

                    Button(role: .destructive) {
                        Task {
                            dismiss()
                            await engine.deleteCurrentProject()
                        }
                    } label: {
                        Label("حذف المشروع الحالي", systemImage: "trash")
                    }
                }

                // المشاهد داخل المشروع
                if !comps.isEmpty {
                    Section("المشاهد (Compositions) في المشروع") {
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

                // إنشاء مشروع جديد سريع
                Section("إنشاء مشروع جديد") {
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

                Section("استيراد ملفات (.ecproj / .aep / .lottie)") {
                    Button {
                        showOpenPicker = true
                    } label: {
                        Label("فتح مشروع أو استيراد .aep / .lottie...", systemImage: "folder.badge.plus")
                    }

                    Button {
                        Task {
                            await engine.openDemoProject()
                            dismiss()
                        }
                    } label: {
                        Label("فتح المشروع التجريبي", systemImage: "sparkles.tv")
                    }
                }

                if let caps = engine.snapshot?.capabilities {
                    Section("معلومات محرك EffectCraft") {
                        LabeledContent("إصدار المحرك", value: "v\(caps.version)")
                        LabeledContent("التأثيرات المدمجة", value: "\(caps.effects.total) (\(caps.effects.gpu) Metal)")
                        LabeledContent("الأوامر", value: "\(caps.commands)")
                        LabeledContent("معالج الرندر", value: engine.snapshot?.summary.renderer.adapter ?? engine.snapshot?.summary.renderer.renderer ?? "CPU")
                        LabeledContent("عمق الألوان", value: engine.snapshot?.summary.bitDepth ?? "8 bpc")
                    }
                }
            }
            .navigationTitle("إعدادات المشروع")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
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
