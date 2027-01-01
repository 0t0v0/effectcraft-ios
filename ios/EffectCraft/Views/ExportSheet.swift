import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var exportRecovery: ExportRecoveryManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedFormat: ExportFormatOption = .h264
    @State private var resolutionDiv: UInt32 = 1
    @State private var useWorkArea: Bool = false
    @State private var exportedURL: URL?
    @State private var savedToPhotos: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                // Phase C: Interrupted Segmented Export Recovery Banner
                if let pending = exportRecovery.recoverableJob, !exportRecovery.isExporting {
                    Section("استئناف تصدير سابق (Export Recovery)") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "arrow.clockwise.circle.fill")
                                    .foregroundStyle(.orange)
                                Text("\(pending.compName) — \(pending.formatRaw.uppercased())")
                                    .font(.subheadline.weight(.bold))
                                Spacer()
                                Text("\(pending.completedSegmentCount)/\(pending.segments.count) أجزاء")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.orange)
                            }
                            ProgressView(value: pending.progressFraction)
                                .tint(.orange)
                            Text("توقف عند \(pending.updatedAt.formatted(date: .abbreviated, time: .shortened)) — سيتم التحقق من سلامة كل جزء بـ SHA-256 قبل الاستئناف.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button {
                                    Task { await runResume() }
                                } label: {
                                    Label("استئناف التصدير", systemImage: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)

                                Button(role: .destructive) {
                                    exportRecovery.discardRecoverableJob()
                                } label: {
                                    Text("تجاهل وحذف")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                // Honest Restart Notice (when validation detects modified project or corrupted/missing segment)
                if let notice = exportRecovery.restartNotice {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.yellow)
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                    }
                }

                if let comp = engine.activeComp {
                    Section("تفاصيل المشهد") {
                        LabeledContent("الاسم", value: comp.name)
                        LabeledContent("الأبعاد", value: "\(comp.width / resolutionDiv) × \(comp.height / resolutionDiv)")
                        LabeledContent("الفريمات", value: String(format: "%.2f فريم/ث", comp.frameRate))
                        LabeledContent("المدة", value: String(format: "%.2f ثانية", comp.duration))
                    }
                }

                Section("إعدادات التصدير (محرك Rust + حفظ الأجزاء)") {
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
                    if exportRecovery.isExporting {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                ProgressView()
                                    .tint(Color.accentColor)
                                Text(exportRecovery.statusText.isEmpty ? "جاري الرندر والتصدير..." : exportRecovery.statusText)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(Int((exportRecovery.progress * 100).rounded()))%")
                                    .font(.caption.monospaced().weight(.bold))
                            }
                            ProgressView(value: exportRecovery.progress)
                                .tint(Color.accentColor)

                            HStack(spacing: 10) {
                                Button {
                                    exportRecovery.requestPause()
                                } label: {
                                    Label("إيقاف مؤقت وحفظ التقدم", systemImage: "pause.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)

                                Button(role: .destructive) {
                                    exportRecovery.requestCancel()
                                } label: {
                                    Label("إلغاء", systemImage: "xmark")
                                        .font(.caption.weight(.bold))
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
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
                    Text("التصدير المجزّأ لصيغ الفيديو (H.264 / HEVC / ProRes) يحفظ التقدم بعد كل جزء مع تحقق SHA-256 واستمرار بالخلفية ضمن حدود iOS، والدمج النهائي يتم بدون إعادة ترميز.")
                }

                if let url = exportedURL ?? exportRecovery.completedOutputURL {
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
            .onAppear {
                exportRecovery.configure(exportsDirectory: engine.exportsDirectory())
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
        exportedURL = await exportRecovery.startExport(
            engine: engine,
            format: selectedFormat,
            resolutionDiv: resolutionDiv,
            startSec: start,
            endSec: end
        )
    }

    private func runResume() async {
        savedToPhotos = false
        exportedURL = await exportRecovery.resumeRecoverableJob(engine: engine)
    }
}
