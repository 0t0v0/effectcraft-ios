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
                    Section("تفاصيل المشهد") {
                        LabeledContent("الاسم", value: comp.name)
                        LabeledContent("الأبعاد", value: "\(comp.width / resolutionDiv) × \(comp.height / resolutionDiv)")
                        LabeledContent("الفريمات", value: String(format: "%.2f فريم/ث", comp.frameRate))
                        LabeledContent("المدة", value: String(format: "%.2f ثانية", comp.duration))
                    }
                }

                Section("إعدادات التصدير (محرك Rust)") {
                    Picker("الصيغة", selection: $selectedFormat) {
                        ForEach(ExportFormatOption.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }

                    Picker("الدقة", selection: $resolutionDiv) {
                        Text("كاملة (100%)").tag(UInt32(1))
                        Text("نصف (50%)").tag(UInt32(2))
                        Text("ربع (25%)").tag(UInt32(4))
                    }
                    .pickerStyle(.segmented)

                    Toggle("تصدير منطقة العمل فقط (Work Area)", isOn: $useWorkArea)
                        .tint(Color.accentColor)
                }

                Section {
                    if engine.isExporting {
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(Color.accentColor)
                            Text("جاري الرندر والتصدير بمحرك EffectCraft...")
                                .font(.subheadline)
                        }
                        .padding(.vertical, 6)
                    } else {
                        Button {
                            Task { await runExport() }
                        } label: {
                            Label("بدء الرندر والتصدير", systemImage: "film.stack")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } footer: {
                    Text("يستخدم مشفّرات EffectCraft المدمجة (H.264, HEVC, AV1, ProRes, VP9, GIF, Lottie) بدون الحاجة لـ FFmpeg.")
                }

                if let url = exportedURL {
                    Section("اكتمل التصدير بنجاح") {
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
                                    savedToPhotos ? "تم الحفظ في ألبوم الصور" : "حفظ في ألبوم صور الآيفون",
                                    systemImage: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down"
                                )
                            }
                            .disabled(savedToPhotos)
                        }

                        ShareLink(item: url) {
                            Label("مشاركة أو حفظ في الملفات", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("تصدير المشروع")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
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
