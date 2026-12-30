import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var selectedFormat: ExportFormatOption = .h264
    @State private var resolutionDiv: UInt32 = 1
    @State private var useWorkArea: Bool = false
    @State private var exportedURL: URL?
    @State private var savedToPhotos: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                if let comp = engine.activeComp {
                    Section("Composition") {
                        LabeledContent("Name", value: comp.name)
                        LabeledContent("Dimensions", value: "\(comp.width / resolutionDiv) × \(comp.height / resolutionDiv)")
                        LabeledContent("Frame Rate", value: String(format: "%.2f fps", comp.frameRate))
                        LabeledContent("Duration", value: String(format: "%.2f s", comp.duration))
                    }
                }

                Section("Pure-Rust Encoder") {
                    Picker("Format", selection: $selectedFormat) {
                        ForEach(ExportFormatOption.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }

                    Picker("Resolution", selection: $resolutionDiv) {
                        Text("Full (100%)").tag(UInt32(1))
                        Text("Half (50%)").tag(UInt32(2))
                        Text("Quarter (25%)").tag(UInt32(4))
                    }
                    .pickerStyle(.segmented)

                    Toggle("Export Work Area Only", isOn: $useWorkArea)
                        .tint(Color.accentColor)
                }

                Section {
                    if engine.isExporting {
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(Color.accentColor)
                            Text("Rendering with EffectCraft engine...")
                                .font(.subheadline)
                        }
                        .padding(.vertical, 6)
                    } else {
                        Button {
                            Task { await runExport() }
                        } label: {
                            Label("Render & Export", systemImage: "film.stack")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } footer: {
                    Text("Uses EffectCraft's built-in pure-Rust encoders (H.264, HEVC, AV1, ProRes, VP9, GIF, Lottie) — no FFmpeg required.")
                }

                if let url = exportedURL {
                    Section("Export Complete") {
                        Label(url.lastPathComponent, systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)

                        if selectedFormat.isVideoForPhotos || selectedFormat == .gif || selectedFormat == .png {
                            Button {
                                Task {
                                    savedToPhotos = await engine.saveExportToPhotos(
                                        url: url,
                                        isVideo: selectedFormat.isVideoForPhotos
                                    )
                                }
                            } label: {
                                Label(
                                    savedToPhotos ? "Saved to Photos" : "Save to iPhone Photos",
                                    systemImage: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down"
                                )
                            }
                            .disabled(savedToPhotos)
                        }

                        ShareLink(item: url) {
                            Label("Share or Save to Files", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("Render Queue Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func runExport() async {
        savedToPhotos = false
        var start = -1.0
        var end = -1.0
        if useWorkArea, let wa = engine.activeComp?.workArea, wa.count == 2 {
            start = wa[0]
            end = wa[1]
        }
        exportedURL = await engine.exportComposition(
            format: selectedFormat,
            resolutionDiv: resolutionDiv,
            startSec: start,
            endSec: end
        )
    }
}
