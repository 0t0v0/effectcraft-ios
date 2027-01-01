import SwiftUI

private enum AEWorkspaceLayout: String, CaseIterable, Identifiable {
    case standard = "قياسي (4 لوحات)"
    case viewerFocus = "شاشة كبيرة"
    case timelineFocus = "تايملاين كبير"

    var id: String { rawValue }
}

private enum AELeftPanelTab: String, CaseIterable, Identifiable {
    case effectControls = "التأثيرات FX"
    case masks = "الماسك/روتو"
    case layerProps = "الطبقة"
    case project = "المشروع"

    var id: String { rawValue }
}

private enum AERightPanelTab: String, CaseIterable, Identifiable {
    case effects = "التأثيرات"
    case quickTools = "إضافة سريعة"

    var id: String { rawValue }
}

struct StudioView: View {
    @EnvironmentObject private var engine: EffectCraftEngine

    @State private var workspace: AEWorkspaceLayout = .standard
    @State private var leftTab: AELeftPanelTab = .effectControls
    @State private var rightTab: AERightPanelTab = .effects
    @State private var showLeftPanel: Bool = true
    @State private var showRightPanel: Bool = true

    @State private var showAddLayer = false
    @State private var showExport = false
    @State private var showProjects = false
    @State private var showGraphEditor = false
    @State private var showKeyframeWorkspace = false
    @StateObject private var keyframeController = KeyframeTimelineController()
    @StateObject private var presetStore = EffectPresetStore()
    @StateObject private var maskState = MaskEditorState()
    @StateObject private var autoRotoTracker = VisionAutoRotoTracker()

    var body: some View {
        GeometryReader { geo in
            let upperRatio: CGFloat = {
                switch workspace {
                case .standard: return 0.53
                case .viewerFocus: return 0.68
                case .timelineFocus: return 0.36
                }
            }()
            let topBarHeight: CGFloat = 34
            let bodyHeight = max(200, geo.size.height - topBarHeight)
            let upperHeight = bodyHeight * upperRatio
            let lowerHeight = bodyHeight - upperHeight - 2

            ZStack(alignment: .top) {
                AETheme.chrome.ignoresSafeArea()

                VStack(spacing: 0) {
                    // ROW 1: Authentic After Effects Menu & Tools Bar
                    aeTopMenuAndToolsBar
                        .frame(height: topBarHeight)

                    Rectangle().fill(AETheme.border).frame(height: 1)

                    // ROW 2: Upper Docked 3-Panel Row (Project/Effect Controls | Composition Viewer | Effects & Presets)
                    HStack(spacing: 2) {
                        if showLeftPanel && workspace != .viewerFocus {
                            leftDockedPanel
                                .frame(width: max(195, geo.size.width * 0.27))
                        }

                        centerCompositionPanel
                            .frame(maxWidth: .infinity)

                        if showRightPanel && workspace != .viewerFocus {
                            rightDockedPanel
                                .frame(width: max(185, geo.size.width * 0.25))
                        }
                    }
                    .frame(height: upperHeight)

                    Rectangle().fill(AETheme.border).frame(height: 2)

                    // ROW 3: Full-Width Authentic After Effects Timeline
                    AETimelineView(
                        onOpenAddLayer: { showAddLayer = true },
                        onOpenGraphEditor: { showGraphEditor = true },
                        onOpenEffectControls: {
                            showLeftPanel = true
                            leftTab = .effectControls
                            if workspace == .viewerFocus { workspace = .standard }
                        }
                    )
                    .frame(height: lowerHeight)
                }

                // Compact Floating Toast Notification
                if let err = engine.errorMessage {
                    toastBanner(text: err, isError: true) { engine.errorMessage = nil }
                } else if let msg = engine.statusMessage {
                    toastBanner(text: msg, isError: false) { engine.statusMessage = nil }
                }
            }
        }
        .sheet(isPresented: $showAddLayer) {
            AddLayerSheet().environmentObject(engine)
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(exportRecovery: engine.exportRecovery).environmentObject(engine)
        }
        .sheet(isPresented: $showProjects) {
            ProjectsSheet().environmentObject(engine)
        }
        .sheet(isPresented: $showGraphEditor) {
            GraphEditorSheet().environmentObject(engine)
        }
        .fullScreenCover(isPresented: $showKeyframeWorkspace) {
            KeyframeWorkspaceView(controller: keyframeController)
                .environmentObject(engine)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }

    // MARK: - ROW 1: Top After Effects Menu Bar + Tools Strip

    private var aeTopMenuAndToolsBar: some View {
        HStack(spacing: 6) {
            // Back to My Projects (auto-saves)
            Button {
                Task { await engine.closeProjectToHome() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                    Text("مشاريعي")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(AETheme.blue)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(AETheme.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            }

            // AE Desktop-Style Dropdown Menus + Tools Strip (horizontally scrollable on narrow iPhones)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Menu("ملف") {
                        Button { Task { await engine.saveCurrentProject() } } label: { Label("حفظ المشروع", systemImage: "square.and.arrow.down") }
                        Button { showProjects = true } label: { Label("إعدادات والمشاهد...", systemImage: "folder") }
                        Button { showAddLayer = true } label: { Label("استيراد ميديا / AEP / Lottie...", systemImage: "doc.badge.plus") }
                        Divider()
                        Button { showExport = true } label: { Label("تصدير (Render Queue)...", systemImage: "film.stack") }
                        Divider()
                        Button(role: .destructive) {
                            Task { await engine.deleteCurrentProject() }
                        } label: {
                            Label("حذف المشروع الحالي", systemImage: "trash")
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("تحرير") {
                        Button { Task { await engine.undo() } } label: { Label("تراجع (Undo)", systemImage: "arrow.uturn.backward") }
                        Button { Task { await engine.redo() } } label: { Label("إعادة (Redo)", systemImage: "arrow.uturn.forward") }
                        Divider()
                        Button { Task { await engine.splitSelectedLayer() } } label: { Label("تقطيع الطبقة عند المؤشر ✂️", systemImage: "scissors") }
                        Button { Task { await engine.trimInToPlayhead() } } label: { Label("قص وحذف قبل المؤشر", systemImage: "arrow.right.to.line") }
                        Button { Task { await engine.trimOutToPlayhead() } } label: { Label("قص وحذف بعد المؤشر", systemImage: "arrow.left.to.line") }
                        Divider()
                        Button { Task { await engine.setWorkAreaStart() } } label: { Label("تحديد بداية الجزء [ (B)", systemImage: "chevron.right.to.line") }
                        Button { Task { await engine.setWorkAreaEnd() } } label: { Label("تحديد نهاية الجزء ] (N)", systemImage: "chevron.left.to.line") }
                        Button(role: .destructive) { Task { await engine.extractWorkArea(selectedOnly: true) } } label: { Label("حذف الجزء المحدد وضم الفيديو (Extract)", systemImage: "scissors.badge.ellipsis") }
                        Button(role: .destructive) { Task { await engine.liftWorkArea(selectedOnly: true) } } label: { Label("حذف الجزء مع ترك فراغ (Lift)", systemImage: "rectangle.split.3x1") }
                        Divider()
                        Button { Task { await engine.cutSelectedLayers() } } label: { Label("قص (Cut)", systemImage: "scissors") }
                        Button { Task { await engine.copySelectedLayers() } } label: { Label("نسخ (Copy)", systemImage: "doc.on.doc") }
                        Button { Task { await engine.pasteClipboard() } } label: { Label("لصق (Paste)", systemImage: "doc.on.clipboard") }
                        Button { Task { await engine.duplicateSelectedLayers() } } label: { Label("تكرار (Duplicate)", systemImage: "plus.square.on.square") }
                        Button { Task { await engine.selectAllLayers() } } label: { Label("تحديد الكل", systemImage: "checklist") }
                        Divider()
                        Button(role: .destructive) { Task { await engine.deleteSelectedLayers() } } label: { Label("حذف الطبقة", systemImage: "trash") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("طبقة") {
                        Button { Task { await engine.addNullLayer() } } label: { Label("جديد ◂ كائن نول (Null Object)", systemImage: "viewfinder") }
                        Button {
                            Task {
                                await engine.addAdjustmentLayer()
                                showLeftPanel = true
                                leftTab = .effectControls
                            }
                        } label: { Label("جديد ◂ طبقة تعديل (Adjustment Layer)", systemImage: "circle.lefthalf.filled") }
                        Divider()
                        Button { showAddLayer = true } label: { Label("جديد ◂ نص / شكل / لون / ميديا...", systemImage: "plus") }
                        Button { Task { await engine.addCameraLayer() } } label: { Label("جديد ◂ كاميرا 3D", systemImage: "video") }
                        Button { Task { await engine.addLightLayer() } } label: { Label("جديد ◂ إضاءة 3D", systemImage: "lightbulb") }
                        Divider()
                        Button { Task { await engine.precomposeSelectedLayer() } } label: { Label("تجميع في مشهد (Pre-compose)", systemImage: "square.stack.3d.up") }
                        Button { Task { await engine.unprecomposeSelectedLayer() } } label: { Label("فك التجميع (Un-precompose)", systemImage: "square.stack.3d.down.right") }
                        Button { Task { await engine.addMarker(onLayer: true) } } label: { Label("إضافة علامة (Marker)", systemImage: "bookmark.fill") }
                        Divider()
                        Button { Task { await engine.addLayerMask(shape: "rect", label: "ماسك مستطيل") } } label: { Label("ماسك ◂ مستطيل", systemImage: "rectangle.dashed") }
                        Button { Task { await engine.addLayerMask(shape: "ellipse", label: "ماسك دائري") } } label: { Label("ماسك ◂ دائري", systemImage: "circle.dashed") }
                        Button { Task { await engine.invertLayerMask() } } label: { Label("ماسك ◂ عكس الماسك", systemImage: "circle.lefthalf.filled") }
                        Button(role: .destructive) { Task { await engine.removeAllMasks() } } label: { Label("ماسك ◂ حذف الماسكات", systemImage: "trash") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("تحويل") {
                        Button { Task { await engine.applyLayerTransformOp("center", message: "تم توسيط الطبقة") } } label: { Label("توسيط بالمشهد (Center)", systemImage: "align.horizontal.center") }
                        Button { Task { await engine.applyLayerTransformOp("fit", message: "تم ملء الشاشة") } } label: { Label("ملء الشاشة (Fit to Comp)", systemImage: "arrow.up.left.and.arrow.down.right") }
                        Button { Task { await engine.applyLayerTransformOp("fitWidth", message: "تم ملء العرض") } } label: { Label("ملء العرض (Fit Width)", systemImage: "arrow.left.and.right") }
                        Button { Task { await engine.applyLayerTransformOp("fitHeight", message: "تم ملء الطول") } } label: { Label("ملء الطول (Fit Height)", systemImage: "arrow.up.and.down") }
                        Divider()
                        Button { Task { await engine.applyLayerTransformOp("flipH", message: "تم القلب الأفقي") } } label: { Label("قلب أفقي (Flip Horizontal)", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                        Button { Task { await engine.applyLayerTransformOp("flipV", message: "تم القلب العمودي") } } label: { Label("قلب عمودي (Flip Vertical)", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                        Divider()
                        Button { Task { await engine.applyLayerTransformOp("reset", message: "تمت إعادة الضبط") } } label: { Label("إعادة ضبط التحويلات", systemImage: "arrow.counterclockwise") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("زمن") {
                        Button("سرعة 2× (50%)") { Task { await engine.setLayerStretch(percent: 50) } }
                        Button("سرعة عادية 1× (100%)") { Task { await engine.setLayerStretch(percent: 100) } }
                        Button("بطيء 0.5× (200%)") { Task { await engine.setLayerStretch(percent: 200) } }
                        Divider()
                        Button { Task { await engine.reverseLayerTime() } } label: { Label("عكس الفيديو (Reverse)", systemImage: "arrow.triangle.2.circlepath") }
                        Button { Task { await engine.freezeLayerFrame() } } label: { Label("تجميد اللقطة (Freeze Frame)", systemImage: "snowflake") }
                        Button { Task { await engine.enableTimeRemap() } } label: { Label("تحريك السرعة بالكي فريم (Time Remap)", systemImage: "gauge.with.needle") }
                        Divider()
                        Button { Task { await engine.trimCompToWorkArea() } } label: { Label("قص المشهد على منطقة العمل", systemImage: "crop") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("تأثير") {
                        Button {
                            showRightPanel = true
                            rightTab = .effects
                            if workspace == .viewerFocus { workspace = .standard }
                        } label: { Label("مكتبة 308 تأثير (Effects & Presets)", systemImage: "sparkles") }
                        Button {
                            showLeftPanel = true
                            leftTab = .effectControls
                            if workspace == .viewerFocus { workspace = .standard }
                        } label: { Label("التحكم بالتأثيرات (Effect Controls)", systemImage: "slider.horizontal.3") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    Menu("تحريك") {
                        Button { showKeyframeWorkspace = true } label: { Label("استوديو الكي فريم المتقدم (Animation)", systemImage: "diamond.fill") }
                        Divider()
                        Button { showGraphEditor = true } label: { Label("محرر المنحنيات السريع (Graph)", systemImage: "chart.xyaxis.line") }
                        Button { Task { await engine.applyEasyEase(which: "both") } } label: { Label("حركة ناعمة (Easy Ease F9)", systemImage: "diamond") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AETheme.textPrimary)

                    // Dedicated Animation / Keyframes Workspace Launcher
                    Button {
                        showKeyframeWorkspace = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "diamond.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(AETheme.keyYellow)
                            Text("الكي فريم")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(AETheme.keyYellow.opacity(0.20), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(AETheme.keyYellow.opacity(0.6), lineWidth: 0.8))
                    }

                    // Dedicated Mask & Roto Brush Workspace Launcher
                    Button {
                        showLeftPanel = true
                        leftTab = .masks
                        if workspace == .viewerFocus { workspace = .standard }
                        maskState.isMaskEditMode.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pencil.tip")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(maskState.isMaskEditMode ? .black : .cyan)
                            Text("الماسك/روتو")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(maskState.isMaskEditMode ? .black : .white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            (maskState.isMaskEditMode ? Color.cyan : Color.cyan.opacity(0.18)),
                            in: RoundedRectangle(cornerRadius: 4)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.cyan.opacity(0.65), lineWidth: 0.8))
                    }

                    Divider().frame(height: 16).overlay(AETheme.hairline)

                    // AE Compact Tools Strip (Cut, Trim, Delete, Add, Null, FX, Undo/Redo)
                    HStack(spacing: 4) {
                        aeToolIcon("scissors", tint: engine.selectedLayerId != nil ? AETheme.blue : .white.opacity(0.25)) {
                            Task { await engine.splitSelectedLayer() }
                        }
                        aeToolIcon("trash", tint: engine.selectedLayerId != nil ? .red.opacity(0.9) : .white.opacity(0.25)) {
                            Task { await engine.deleteSelectedLayers() }
                        }
                        aeToolIcon("textformat", tint: AETheme.textPrimary) { showAddLayer = true }
                        aeToolIcon("viewfinder", tint: .purple) { Task { await engine.addNullLayer() } }
                        aeToolIcon("circle.lefthalf.filled", tint: .orange) {
                            Task {
                                await engine.addAdjustmentLayer()
                                showLeftPanel = true
                                leftTab = .effectControls
                            }
                        }
                        aeToolIcon("arrow.uturn.backward", tint: (engine.snapshot?.canUndo ?? false) ? AETheme.textPrimary : .white.opacity(0.25)) {
                            Task { await engine.undo() }
                        }
                        aeToolIcon("arrow.uturn.forward", tint: (engine.snapshot?.canRedo ?? false) ? AETheme.textPrimary : .white.opacity(0.25)) {
                            Task { await engine.redo() }
                        }
                    }
                }
            }

            // Panel show/hide toggles & Workspace switcher
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if workspace == .viewerFocus { workspace = .standard }
                        showLeftPanel.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 11))
                        .foregroundStyle(showLeftPanel && workspace != .viewerFocus ? AETheme.blue : AETheme.textSecondary)
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if workspace == .viewerFocus { workspace = .standard }
                        showRightPanel.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 11))
                        .foregroundStyle(showRightPanel && workspace != .viewerFocus ? AETheme.blue : AETheme.textSecondary)
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }

                Menu {
                    ForEach(AEWorkspaceLayout.allCases) { ws in
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { workspace = ws }
                        } label: {
                            if workspace == ws {
                                Label(ws.rawValue, systemImage: "checkmark")
                            } else {
                                Text(ws.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("مساحة العمل")
                            .font(.system(size: 10, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5))
                    }
                    .foregroundStyle(AETheme.textPrimary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            // Phase B: Live Auto-Save Status Pill & Verified Checkpoints Menu
            autoSaveStatusMenu

            // Export Button
            Button {
                showExport = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 10, weight: .bold))
                    Text("تصدير")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(AETheme.blue, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 8)
        .background(AETheme.header)
    }

    private var autoSaveStatusMenu: some View {
        let checkpoints = engine.validCheckpointsForCurrentProject()
        let tint: Color = {
            switch engine.saveStatus {
            case .saved, .recovered: return .green
            case .saving: return .cyan
            case .unsavedChanges: return .orange
            case .failed: return .red
            case .idle: return AETheme.textSecondary
            }
        }()
        let icon: String = {
            switch engine.saveStatus {
            case .saved, .recovered: return "checkmark.shield.fill"
            case .saving: return "arrow.triangle.2.circlepath"
            case .unsavedChanges: return "circle.fill"
            case .failed: return "exclamationmark.triangle.fill"
            case .idle: return "shield"
            }
        }()

        return Menu {
            Button {
                Task { await engine.saveCurrentProject() }
            } label: {
                Label("حفظ نقطة استعادة الآن", systemImage: "square.and.arrow.down")
            }

            if !checkpoints.isEmpty {
                Divider()
                Section("نقاط الاستعادة السليمة (SHA-256)") {
                    ForEach(checkpoints, id: \.record.id) { item in
                        Button {
                            Task { await engine.restoreCheckpointFromHistory(url: item.url, record: item.record) }
                        } label: {
                            Text("استعادة \(item.record.savedAt.formatted(date: .omitted, time: .shortened)) (rev \(item.record.revision))")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(tint)
                Text(engine.saveStatus.arabicLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private func aeToolIcon(_ systemName: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 22)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    // MARK: - LEFT DOCKED PANEL (Project & Effect Controls)

    private var leftDockedPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(AELeftPanelTab.allCases) { tab in
                    let active = leftTab == tab
                    Button {
                        leftTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 10.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : AETheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(active ? AETheme.panel : AETheme.header)
                            .overlay(alignment: .top) {
                                if active { Rectangle().fill(AETheme.blue).frame(height: 2) }
                            }
                    }
                }
            }
            .background(AETheme.header)

            Divider().overlay(AETheme.border)

            switch leftTab {
            case .effectControls:
                EffectControlsPanelView(
                    presetStore: presetStore,
                    onOpenEffectsBrowser: {
                        showRightPanel = true
                        rightTab = .effects
                        if workspace == .viewerFocus { workspace = .standard }
                    },
                    onOpenInKeyframeEditor: { track in
                        let bridge = EffectCraftKeyframeAdapter(engine: engine)
                        keyframeController.attach(bridge: bridge)
                        if let track {
                            keyframeController.ensureEffectTrack(track)
                        }
                        showKeyframeWorkspace = true
                    }
                )
            case .masks:
                MaskWorkspacePanelView(
                    maskState: maskState,
                    autoTracker: autoRotoTracker,
                    onOpenInKeyframeEditor: { track in
                        let bridge = EffectCraftKeyframeAdapter(engine: engine)
                        keyframeController.attach(bridge: bridge)
                        if let track {
                            keyframeController.ensureEffectTrack(track)
                        }
                        showKeyframeWorkspace = true
                    }
                )
            case .layerProps:
                LayerInspectorView(
                    onOpenEffects: {
                        showRightPanel = true
                        rightTab = .effects
                    },
                    onOpenGraphEditor: { showGraphEditor = true }
                )
            case .project:
                projectItemsPanel
            }
        }
        .background(AETheme.panel)
        .overlay(Rectangle().stroke(AETheme.border, lineWidth: 1))
    }

    private var projectItemsPanel: some View {
        let items = engine.snapshot?.summary.items ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    showAddLayer = true
                } label: {
                    Label("استيراد", systemImage: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(AETheme.blue.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                }
                Button {
                    showProjects = true
                } label: {
                    Label("إعدادات", systemImage: "gearshape")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AETheme.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                Text(engine.snapshot?.summary.bitDepth ?? "8 bpc")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(AETheme.blue)
            }
            .padding(6)
            .background(AETheme.panelDark)

            Divider().overlay(AETheme.hairline)

            List {
                ForEach(items) { item in
                    Button {
                        let t = item.type.lowercased()
                        if t == "composition" || t == "comp" {
                            Task { await engine.openComposition(id: item.id) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: iconForProjectItem(item.type))
                                .font(.system(size: 10))
                                .foregroundStyle(AETheme.blue)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(AETheme.textPrimary)
                                    .lineLimit(1)
                                Text(item.type)
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(AETheme.textSecondary)
                            }
                            Spacer()
                            if engine.activeComp?.id == item.id {
                                Circle().fill(AETheme.blue).frame(width: 6, height: 6)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func iconForProjectItem(_ type: String) -> String {
        switch type.lowercased() {
        case "composition", "comp": return "film.stack"
        case "folder": return "folder.fill"
        case "solid": return "square.fill"
        default: return "photo"
        }
    }

    // MARK: - CENTER DOCKED PANEL (Composition Viewport + AE Viewer Bar)

    private var centerCompositionPanel: some View {
        VStack(spacing: 0) {
            // AE Composition Tab Header
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "film")
                        .font(.system(size: 10))
                        .foregroundStyle(AETheme.blue)
                    Text("المشهد: \(engine.activeComp?.name ?? "—")")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(AETheme.panel)
                .overlay(alignment: .top) {
                    Rectangle().fill(AETheme.blue).frame(height: 2)
                }

                Spacer()

                if let comp = engine.activeComp {
                    Text("\(comp.width)×\(comp.height)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
            }
            .padding(.horizontal, 4)
            .background(AETheme.header)

            Divider().overlay(AETheme.border)

            // Live Metal Viewport (with interactive Mask & Apple Vision Auto Roto overlay when active)
            ViewportCanvasView(maskState: maskState, autoTracker: autoRotoTracker)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(AETheme.border)

            // AE Bottom Viewer Strip (Play/Pause, Frame Step, Resolution, Transparency)
            HStack(spacing: 10) {
                // Resolution picker (Full / Half / Quarter)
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
                } label: {
                    HStack(spacing: 2) {
                        Text(engine.previewResolution.shortLabel)
                            .font(.system(size: 10, weight: .bold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7))
                    }
                    .foregroundStyle(AETheme.textPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 3))
                }

                // Transparency grid toggle
                Button {
                    engine.showTransparencyGrid.toggle()
                } label: {
                    Image(systemName: "checkerboard.rectangle")
                        .font(.system(size: 11))
                        .foregroundStyle(engine.showTransparencyGrid ? AETheme.blue : AETheme.textSecondary)
                }

                Spacer()

                // Compact Transport Controls
                HStack(spacing: 12) {
                    Button { Task { await engine.stepFrames(-1) } } label: {
                        Image(systemName: "backward.frame.fill").font(.system(size: 11))
                    }
                    Button { engine.togglePlayback() } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(engine.isPlaying ? AETheme.blue : .white)
                    }
                    Button { Task { await engine.stepFrames(1) } } label: {
                        Image(systemName: "forward.frame.fill").font(.system(size: 11))
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .foregroundStyle(AETheme.textPrimary)

                Spacer()

                // Metal badge
                HStack(spacing: 4) {
                    Circle()
                        .fill(engine.usedGpu ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(String(format: "%.1fms", engine.renderMs))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AETheme.header)
        }
        .background(AETheme.panelDark)
        .overlay(Rectangle().stroke(AETheme.border, lineWidth: 1))
    }

    // MARK: - RIGHT DOCKED PANEL (Effects & Presets 308 + Quick Add)

    private var rightDockedPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(AERightPanelTab.allCases) { tab in
                    let active = rightTab == tab
                    Button {
                        rightTab = tab
                    } label: {
                        Text(tab == .effects && !engine.effectsCatalog.isEmpty
                             ? "التأثيرات (\(engine.effectsCatalog.count))"
                             : tab.rawValue)
                            .font(.system(size: 10.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : AETheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(active ? AETheme.panel : AETheme.header)
                            .overlay(alignment: .top) {
                                if active { Rectangle().fill(AETheme.blue).frame(height: 2) }
                            }
                    }
                }
            }
            .background(AETheme.header)

            Divider().overlay(AETheme.border)

            switch rightTab {
            case .effects:
                EffectsBrowserView(presetStore: presetStore) {
                    showLeftPanel = true
                    leftTab = .effectControls
                }
            case .quickTools:
                quickToolsPanel
            }
        }
        .background(AETheme.panel)
        .overlay(Rectangle().stroke(AETheme.border, lineWidth: 1))
    }

    private var quickToolsPanel: some View {
        ScrollView {
            VStack(spacing: 8) {
                quickActionTile("الماسك والروتو (Masks & Roto)", subtitle: "أداة القلم Bezier وفرشاة الروتو على الشاشة", icon: "pencil.tip", color: .cyan) {
                    showLeftPanel = true
                    leftTab = .masks
                    if workspace == .viewerFocus { workspace = .standard }
                    maskState.isMaskEditMode = true
                }
                quickActionTile("إضافة نول (Null)", subtitle: "ربط وتحريك الطبقات معاً", icon: "viewfinder", color: .purple) {
                    Task {
                        await engine.addNullLayer()
                        showLeftPanel = true
                        leftTab = .effectControls
                    }
                }
                quickActionTile("طبقة تعديل (FX)", subtitle: "تطبيق التأثيرات على كل ما تحتها", icon: "circle.lefthalf.filled", color: .orange) {
                    Task {
                        await engine.addAdjustmentLayer()
                        showLeftPanel = true
                        leftTab = .effectControls
                    }
                }
                quickActionTile("إضافة نص / صورة / فيديو", subtitle: "استيراد أو إنشاء طبقة جديدة", icon: "plus.rectangle.on.folder", color: AETheme.blue) {
                    showAddLayer = true
                }
                quickActionTile("محرر المنحنيات (Graph)", subtitle: "تعديل سرعة ونعومة الكي فريم", icon: "chart.xyaxis.line", color: AETheme.keyYellow) {
                    showGraphEditor = true
                }
                quickActionTile("كاميرا 3D", subtitle: "منظور وحركة ثلاثية الأبعاد", icon: "video.fill", color: .cyan) {
                    Task { await engine.addCameraLayer() }
                }
                quickActionTile("إضاءة 3D", subtitle: "إضاءة وظلال للمشهد", icon: "lightbulb.fill", color: .yellow) {
                    Task { await engine.addLightLayer() }
                }
            }
            .padding(8)
        }
    }

    private func quickActionTile(_ title: String, subtitle: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(color)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.system(size: 9))
                        .foregroundStyle(AETheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(8)
            .background(AETheme.panelDark, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.35), lineWidth: 0.8))
        }
    }

    // MARK: - Toast Notification

    private func toastBanner(text: String, isError: Bool, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(isError ? .yellow : .green)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.82), in: Capsule())
        .overlay(Capsule().stroke(isError ? Color.red.opacity(0.7) : AETheme.blue.opacity(0.6), lineWidth: 1))
        .padding(.top, 38)
    }
}
