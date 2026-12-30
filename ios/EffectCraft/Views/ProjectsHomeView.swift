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

    private let bg = Color(red: 0.055, green: 0.06, blue: 0.08)
    private let cardBg = Color(red: 0.105, green: 0.11, blue: 0.145)
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        newProjectHeroCard
                        myProjectsSection
                        optionalTemplatesSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("EffectCraft")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImportPicker = true
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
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
                "Rename Project",
                isPresented: Binding(
                    get: { projectToRename != nil },
                    set: { if !$0 { projectToRename = nil } }
                )
            ) {
                TextField("Project name", text: $renameDraft)
                Button("Cancel", role: .cancel) { projectToRename = nil }
                Button("Save") {
                    if let project = projectToRename {
                        engine.renameSavedProject(project, newName: renameDraft)
                    }
                    projectToRename = nil
                }
            }
            .alert(
                "Delete Project?",
                isPresented: Binding(
                    get: { projectToDelete != nil },
                    set: { if !$0 { projectToDelete = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) { projectToDelete = nil }
                Button("Delete", role: .destructive) {
                    if let project = projectToDelete {
                        Task { await engine.deleteSavedProject(project) }
                    }
                    projectToDelete = nil
                }
            } message: {
                Text("This permanently deletes \"\(projectToDelete?.name ?? "")\" from your iPhone.")
            }
        }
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
                    Text("New Project")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("9:16 Reels · 16:9 HD · 4K · 308+ Metal Effects")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }

                Spacer()

                Image(systemName: "chevron.right")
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
                Text("My Projects (\(engine.savedProjects.count))")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if !engine.savedProjects.isEmpty {
                    Text("Tap ··· to delete or rename")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            if engine.savedProjects.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 38))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("No Projects Yet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Tap New Project above to create your own composition, or import .ecproj / .aep / .lottie files.")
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
            // Thumbnail area
            ZStack(alignment: .topTrailing) {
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

                // Actions menu (Rename, Duplicate, Share, Delete)
                Menu {
                    Button {
                        Task { await engine.openSavedProject(project) }
                    } label: {
                        Label("Open", systemImage: "play.fill")
                    }

                    Button {
                        renameDraft = project.name
                        projectToRename = project
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }

                    Button {
                        engine.duplicateSavedProject(project)
                    } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                    }

                    ShareLink(item: project.url) {
                        Label("Share (.ecproj)", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button(role: .destructive) {
                        projectToDelete = project
                    } label: {
                        Label("Delete Project", systemImage: "trash")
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

            // Metadata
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
                Label("Open", systemImage: "play.fill")
            }
            Button {
                renameDraft = project.name
                projectToRename = project
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                engine.duplicateSavedProject(project)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            Button(role: .destructive) {
                projectToDelete = project
            } label: {
                Label("Delete Project", systemImage: "trash")
            }
        }
    }

    // MARK: - Optional Quick Actions

    private var optionalTemplatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Start")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white.opacity(0.7))

            HStack(spacing: 10) {
                Button {
                    showImportPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus")
                        Text("Import .ecproj / .aep")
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
                        Text("Try Demo")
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

    @State private var projectName: String = "My Project"
    @State private var selectedPresetIndex: Int = 0
    @State private var durationSeconds: Double = 10.0
    @State private var frameRate: Double = 30.0
    @State private var backgroundHex: String = "#0e1018"

    private let bgSwatches = ["#0e1018", "#000000", "#111827", "#1e1b4b", "#18181b", "#ffffff"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Project Name") {
                    TextField("Enter project name...", text: $projectName)
                }

                Section("Canvas Size & Aspect Ratio") {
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

                Section("Timeline Settings") {
                    Picker("Frame Rate", selection: $frameRate) {
                        Text("24 fps").tag(24.0)
                        Text("30 fps").tag(30.0)
                        Text("60 fps").tag(60.0)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text("Duration: \(Int(durationSeconds))s")
                            .font(.subheadline)
                        Slider(value: $durationSeconds, in: 3...120, step: 1)
                            .tint(Color.accentColor)
                    }
                }

                Section("Background Color") {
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
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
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
