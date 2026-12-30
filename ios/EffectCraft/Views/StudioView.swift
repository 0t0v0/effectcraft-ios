import SwiftUI

enum StudioDeckTab: String, CaseIterable, Identifiable {
    case timeline = "Timeline"
    case inspector = "Inspector"
    case effects = "Effects"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .timeline: return "slider.horizontal.below.rectangle"
        case .inspector: return "dial.medium.fill"
        case .effects: return "sparkles"
        }
    }
}

struct StudioView: View {
    @EnvironmentObject private var engine: EffectCraftEngine

    @State private var selectedTab: StudioDeckTab = .timeline
    @State private var showAddLayer = false
    @State private var showExport = false
    @State private var showProjects = false
    @State private var showGraphEditor = false

    private let studioBg = Color(red: 0.06, green: 0.065, blue: 0.085)
    private let panelBg = Color(red: 0.10, green: 0.105, blue: 0.135)

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack(alignment: .top) {
                studioBg.ignoresSafeArea()

                if isLandscape {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            topToolbar
                            ViewportCanvasView()
                            transportBar
                        }
                        .frame(width: geo.size.width * 0.56)

                        Divider().overlay(Color.white.opacity(0.08))

                        VStack(spacing: 0) {
                            deckTabBar
                            deckContent
                        }
                        .background(panelBg)
                    }
                } else {
                    VStack(spacing: 0) {
                        topToolbar
                        ViewportCanvasView()
                            .frame(height: max(220, geo.size.height * 0.36))
                        transportBar
                        deckTabBar
                        deckContent
                            .frame(maxHeight: .infinity)
                            .background(panelBg)
                    }
                }

                // Floating Status / Error Pill
                if let err = engine.errorMessage {
                    toastBanner(text: err, isError: true) {
                        engine.errorMessage = nil
                    }
                } else if let msg = engine.statusMessage {
                    toastBanner(text: msg, isError: false) {
                        engine.statusMessage = nil
                    }
                }
            }
        }
        .sheet(isPresented: $showAddLayer) {
            AddLayerSheet()
                .environmentObject(engine)
        }
        .sheet(isPresented: $showExport) {
            ExportSheet()
                .environmentObject(engine)
        }
        .sheet(isPresented: $showProjects) {
            ProjectsSheet()
                .environmentObject(engine)
        }
        .sheet(isPresented: $showGraphEditor) {
            GraphEditorSheet()
                .environmentObject(engine)
        }
    }

    // MARK: - Top Studio Bar

    private var topToolbar: some View {
        HStack(spacing: 8) {
            // Back to My Projects (auto-saves current project)
            Button {
                Task { await engine.closeProjectToHome() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.09), in: Circle())
            }

            Button {
                showProjects = true
            } label: {
                HStack(spacing: 5) {
                    Text(engine.currentProjectURL?.deletingPathExtension().lastPathComponent ?? engine.activeComp?.name ?? "EffectCraft")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.09), in: Capsule())
            }

            Spacer()

            // Undo / Redo
            HStack(spacing: 4) {
                Button {
                    Task { await engine.undo() }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .disabled(!(engine.snapshot?.canUndo ?? false))

                Button {
                    Task { await engine.redo() }
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .disabled(!(engine.snapshot?.canRedo ?? false))
            }
            .foregroundStyle(.white)

            // Graph Editor shortcut
            Button {
                showGraphEditor = true
            } label: {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }

            // Export button
            Button {
                showExport = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .bold))
                    Text("Export")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.accentColor, in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.45))
    }

    // MARK: - Transport & Playback Bar

    private var transportBar: some View {
        VStack(spacing: 4) {
            if let comp = engine.activeComp, comp.duration > 0 {
                Slider(
                    value: Binding(
                        get: { min(max(0, engine.currentTime), comp.duration) },
                        set: { newTime in
                            Task { await engine.seek(to: newTime) }
                        }
                    ),
                    in: 0...comp.duration
                )
                .tint(Color.accentColor)
                .padding(.horizontal, 12)
                .padding(.top, 4)
            }

            HStack(spacing: 12) {
                // Timecode readout
                Text(formattedTimecode)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                Spacer()

                // Frame step & play controls
                HStack(spacing: 16) {
                    Button {
                        Task { await engine.stepFrames(-1) }
                    } label: {
                        Image(systemName: "backward.frame.fill")
                            .font(.system(size: 15))
                    }

                    Button {
                        engine.togglePlayback()
                    } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.accentColor, in: Circle())
                    }

                    Button {
                        Task { await engine.stepFrames(1) }
                    } label: {
                        Image(systemName: "forward.frame.fill")
                            .font(.system(size: 15))
                    }
                }
                .foregroundStyle(.white)

                Spacer()

                // Preview resolution cycle
                Menu {
                    ForEach(PreviewResolution.allCases) { res in
                        Button {
                            engine.previewResolution = res
                        } label: {
                            if engine.previewResolution == res {
                                Label(res.rawValue, systemImage: "checkmark")
                            } else {
                                Text(res.rawValue)
                            }
                        }
                    }
                    Divider()
                    Toggle("Transparency Grid", isOn: $engine.showTransparencyGrid)
                } label: {
                    Text(engine.previewResolution.shortLabel)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }

                // Add Layer (+) button
                Button {
                    showAddLayer = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(red: 0.085, green: 0.09, blue: 0.115))
    }

    // MARK: - Lower Deck Tab Switcher

    private var deckTabBar: some View {
        HStack(spacing: 0) {
            ForEach(StudioDeckTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.caption.weight(.semibold))
                        Text(tab == .effects && !engine.effectsCatalog.isEmpty
                             ? "\(tab.rawValue) (\(engine.effectsCatalog.count))"
                             : tab.rawValue)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(isSelected ? Color.white.opacity(0.09) : Color.clear)
                    .overlay(alignment: .bottom) {
                        if isSelected {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(height: 2)
                        }
                    }
                }
            }
        }
        .background(Color.black.opacity(0.35))
    }

    @ViewBuilder
    private var deckContent: some View {
        switch selectedTab {
        case .timeline:
            StudioTimelineView(onOpenInspector: { selectedTab = .inspector })
        case .inspector:
            LayerInspectorView(onOpenEffects: { selectedTab = .effects })
        case .effects:
            EffectsBrowserView()
        }
    }

    private var formattedTimecode: String {
        let fps = max(engine.activeComp?.frameRate ?? 30.0, 1.0)
        let totalSeconds = max(0.0, engine.currentTime)
        let mins = Int(totalSeconds) / 60
        let secs = Int(totalSeconds) % 60
        let frames = Int((totalSeconds - floor(totalSeconds)) * fps)
        return String(format: "%02d:%02d:%02d", mins, secs, frames)
    }

    private func toastBanner(text: String, isError: Bool, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .yellow : .green)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(isError ? Color.red.opacity(0.6) : Color.white.opacity(0.15), lineWidth: 1))
        .padding(.top, 52)
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
