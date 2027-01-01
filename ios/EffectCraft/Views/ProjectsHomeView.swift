import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ProjectsHomeView: View {
    @EnvironmentObject private var engine: EffectCraftEngine

    @State private var showNewProjectSheet = false
    @State private var showImportPicker = false
    @State private var projectToRename: SavedProject?
    @State private var renameDraft: String = ""
    @State private var projectToDelete: SavedProject?

    private let bg = AETheme.chrome
    private let cardBg = AETheme.panel
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !engine.recoverableSessions.isEmpty {
                            recoverySessionsBanner
                        }
                        newProjectHeroCard
                        myProjectsSection
                        optionalTemplatesSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("مشاريعي — EffectCraft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImportPicker = true
                    } label: {
                        Label("استيراد", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .onAppear {
                engine.refreshSavedProjects()
            }
            .sheet(isPresented: $showNewProjectSheet) {
                NewProjectSheet()
                    .environmentObject(engine)
            }
            .fileImporter(
                isPresented: $showImportPicker,
                allowedContentTypes: [.json, .data, .movie, .image],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task { await engine.handleIncomingURL(url) }
                }
            }
            .alert(
                "إعادة تسمية المشروع",
                isPresented: Binding(
                    get: { projectToRename != nil },
                    set: { if !$0 { projectToRename = nil } }
                )
            ) {
                TextField("اسم المشروع", text: $renameDraft)
                Button("إلغاء", role: .cancel) { projectToRename = nil }
                Button("حفظ") {
                    if let project = projectToRename {
                        engine.renameSavedProject(project, newName: renameDraft)
                    }
                    projectToRename = nil
                }
            }
            .alert(
                "حذف المشروع؟",
                isPresented: Binding(
                    get: { projectToDelete != nil },
                    set: { if !$0 { projectToDelete = nil } }
                )
            ) {
                Button("إلغاء", role: .cancel) { projectToDelete = nil }
                Button("حذف نهائي", role: .destructive) {
                    if let project = projectToDelete {
                        Task { await engine.deleteSavedProject(project) }
                    }
                    projectToDelete = nil
                }
            } message: {
                Text("سيتم حذف المشروع «\(projectToDelete?.name ?? "")» نهائياً من آيفونك.")
            }
        }
    }

    // MARK: - Phase B: Crash & Auto-Save Recovery Banner

    private var recoverySessionsBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("استعادة مشروع بعد إغلاق غير متوقع")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("تم العثور على نسخ حفظ تلقائي سليمة وموثّقة بـ SHA-256.")
                        .font(.caption2)
                        .foregroundStyle(AETheme.textSecondary)
                }
                Spacer()
            }

            ForEach(engine.recoverableSessions) { session in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.projectName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                        Text(session.reason.arabicDescription)
                            .font(.caption2)
                            .foregroundStyle(.orange.opacity(0.92))
                        Text("نقطة حفظ: \(session.checkpoint.savedAt.formatted(date: .abbreviated, time: .shortened)) • rev \(session.checkpoint.revision)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(AETheme.textSecondary)
                    }
                    Spacer()
                    Button {
                        Task { await engine.restoreRecoverableSession(session) }
                    } label: {
                        Text("استعادة")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 6))
                    }
                    Button {
                        engine.dismissRecoverableSession(session)
                    } label: {
                        Text("تجاهل")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AETheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(10)
                .background(AETheme.panelDark, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.55), lineWidth: 1))
    }

    // MARK: - New Project Hero Button

    private var newProjectHeroCard: some View {
        Button {
            showNewProjectSheet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 48, height: 48)
                    Image(systemName: "plus")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("مشروع جديد")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("ريلز 9:16 · يوتيوب 16:9 · 4K · نول وكي فريم و308 تأثير")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.88))
                }

                Spacer()

                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(16)
            .background(
                LinearGradient(
                    colors: [Color.accentColor, Color(red: 0.56, green: 0.19, blue: 0.72)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .shadow(color: Color.accentColor.opacity(0.32), radius: 14, y: 6)
        }
    }

    // MARK: - My Projects Grid

    private var myProjectsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("مشاريعي المحفوظة (\(engine.savedProjects.count))")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if !engine.savedProjects.isEmpty {
                    Text("اضغط ··· للحذف أو التسمية")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            if engine.savedProjects.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 38))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("لا توجد مشاريع بعد")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("اضغط «مشروع جديد» بالأعلى لإنشاء مشروعك الخاص، أو استورد ملفات .ecproj أو .aep أو .lottie.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .padding(.horizontal, 20)
                .background(cardBg, in: RoundedRectangle(cornerRadius: 16))
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(engine.savedProjects) { project in
                        projectCard(project)
                    }
                }
            }
        }
    }

    private func projectCard(_ project: SavedProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                Button {
                    Task { await engine.openSavedProject(project) }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.black.opacity(0.45))

                        if let thumbURL = project.thumbnailURL,
                           let uiImg = UIImage(contentsOfFile: thumbURL.path)
                        {
                            Image(uiImage: uiImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 108)
                                .clipped()
                        } else {
                            Image(systemName: "sparkles.tv")
                                .font(.title)
                                .foregroundStyle(Color.accentColor.opacity(0.75))
                        }
                    }
                    .frame(height: 108)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Menu {
                    Button {
                        Task { await engine.openSavedProject(project) }
                    } label: {
                        Label("فتح المشروع", systemImage: "play.fill")
                    }

                    Button {
                        renameDraft = project.name
                        projectToRename = project
                    } label: {
                        Label("إعادة تسمية", systemImage: "pencil")
                    }

                    Button {
                        engine.duplicateSavedProject(project)
                    } label: {
                        Label("تكرار المشروع", systemImage: "plus.square.on.square")
                    }

                    ShareLink(item: project.url) {
                        Label("مشاركة (.ecproj)", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button(role: .destructive) {
                        projectToDelete = project
                    } label: {
                        Label("حذف المشروع", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .padding(6)
                }
            }

            Button {
                Task { await engine.openSavedProject(project) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(project.modifiedAt, style: .relative)
                        Text("·")
                        Text(project.formattedSize)
                    }
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
        .contextMenu {
            Button {
                Task { await engine.openSavedProject(project) }
            } label: {
                Label("فتح المشروع", systemImage: "play.fill")
            }
            Button {
                renameDraft = project.name
                projectToRename = project
            } label: {
                Label("إعادة تسمية", systemImage: "pencil")
            }
            Button {
                engine.duplicateSavedProject(project)
            } label: {
                Label("تكرار المشروع", systemImage: "plus.square.on.square")
            }
            Button(role: .destructive) {
                projectToDelete = project
            } label: {
                Label("حذف المشروع", systemImage: "trash")
            }
        }
    }

    // MARK: - Optional Quick Actions

    private var optionalTemplatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("خيارات إضافية")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white.opacity(0.7))

            HStack(spacing: 10) {
                Button {
                    showImportPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus")
                        Text("استيراد .ecproj / .aep")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(cardBg, in: RoundedRectangle(cornerRadius: 12))
                }

                Button {
                    Task { await engine.openDemoProject() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color.accentColor)
                        Text("المشروع التجريبي")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(cardBg, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}

// MARK: - New Project Sheet

struct NewProjectSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    @State private var projectName: String = "مشروعي"
    @State private var selectedPresetIndex: Int = 0
    @State private var durationSeconds: Double = 10.0
    @State private var frameRate: Double = 30.0
    @State private var backgroundHex: String = "#0e1018"

    private let bgSwatches = ["#0e1018", "#000000", "#111827", "#1e1b4b", "#18181b", "#ffffff"]

    var body: some View {
        NavigationStack {
            Form {
                Section("اسم المشروع") {
                    TextField("اكتب اسم المشروع...", text: $projectName)
                }

                Section("المقاس ونسبة العرض") {
                    ForEach(Array(CompPreset.presets.enumerated()), id: \.offset) { idx, preset in
                        Button {
                            selectedPresetIndex = idx
                            frameRate = preset.fps
                            durationSeconds = preset.duration
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: preset.icon)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(preset.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedPresetIndex == idx {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }

                Section("إعدادات التايملاين") {
                    Picker("معدل الفريمات", selection: $frameRate) {
                        Text("24 فريم").tag(24.0)
                        Text("30 فريم").tag(30.0)
                        Text("60 فريم").tag(60.0)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("المدة: \(Int(durationSeconds)) ثانية")
                            .font(.subheadline)
                        Slider(value: $durationSeconds, in: 3...120, step: 1)
                            .tint(Color.accentColor)
                    }
                }

                Section("لون الخلفية") {
                    HStack(spacing: 10) {
                        ForEach(bgSwatches, id: \.self) { hex in
                            Circle()
                                .fill(colorFromHex(hex))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .stroke(backgroundHex == hex ? Color.accentColor : Color.white.opacity(0.25), lineWidth: backgroundHex == hex ? 3 : 1)
                                )
                                .onTapGesture {
                                    backgroundHex = hex
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("مشروع جديد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إنشاء") {
                        let preset = CompPreset.presets[selectedPresetIndex]
                        Task {
                            await engine.createNewProject(
                                name: projectName,
                                width: preset.width,
                                height: preset.height,
                                fps: frameRate,
                                duration: durationSeconds,
                                backgroundHex: backgroundHex
                            )
                            dismiss()
                        }
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }

    private func colorFromHex(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
