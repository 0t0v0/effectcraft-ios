import SwiftUI

struct AETimelineView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenAddLayer: () -> Void
    var onOpenGraphEditor: () -> Void
    var onOpenEffectControls: () -> Void

    @State private var pixelsPerSecond: CGFloat = 58
    @State private var expandedLayerIds: Set<UInt64> = []
    @State private var layerSearch: String = ""

    // Rename layer alert
    @State private var layerToRename: LayerInfo?
    @State private var renameDraft: String = ""

    // Direct clip drag / trim handle state
    @State private var dragBaseIn: Double?
    @State private var dragBaseOut: Double?
    @State private var lastSlideDelta: Double = 0

    private let layerRowHeight: CGFloat = 30
    private let propRowHeight: CGFloat = 25

    var body: some View {
        GeometryReader { geo in
            let leftTableWidth = max(295, min(geo.size.width * 0.48, 435))

            VStack(spacing: 0) {
                timelineTopBar
                Divider().overlay(AETheme.border)

                if let comp = engine.activeComp {
                    let duration = max(comp.duration, 1.0)
                    let trackWidth = max(geo.size.width - leftTableWidth, CGFloat(duration) * pixelsPerSecond + 40)
                    let layersById = Dictionary(uniqueKeysWithValues: comp.layers.map { ($0.id, $0) })
                    let filteredLayers = comp.layers.filter {
                        layerSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || $0.name.localizedCaseInsensitiveContains(layerSearch)
                    }

                    unifiedTimelineBody(
                        comp: comp,
                        layers: filteredLayers,
                        layersById: layersById,
                        duration: duration,
                        leftTableWidth: leftTableWidth,
                        trackWidth: trackWidth
                    )
                } else {
                    emptyNoCompView
                }
            }
            .background(AETheme.panel)
        }
        .alert(
            "إعادة تسمية الطبقة",
            isPresented: Binding(
                get: { layerToRename != nil },
                set: { if !$0 { layerToRename = nil } }
            )
        ) {
            TextField("اسم الطبقة الجديد", text: $renameDraft)
            Button("إلغاء", role: .cancel) { layerToRename = nil }
            Button("حفظ") {
                if let l = layerToRename {
                    let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        Task { await engine.renameLayer(layerId: l.id, name: trimmed) }
                    }
                }
                layerToRename = nil
            }
        }
    }

    // MARK: - Unified Synchronized AE Timeline Body

    private func unifiedTimelineBody(
        comp: CompInfo,
        layers: [LayerInfo],
        layersById: [UInt64: LayerInfo],
        duration: Double,
        leftTableWidth: CGFloat,
        trackWidth: CGFloat
    ) -> some View {
        let rows = buildTimelineRows(layers: layers)
        let totalRowsHeight = rows.reduce(CGFloat(0)) { acc, row in
            acc + (row.isLayer ? layerRowHeight : propRowHeight) + 1
        }
        let headerHeight: CGFloat = 30
        let ctiX = CGFloat(min(max(0, engine.currentTime), duration)) * pixelsPerSecond

        let waStart = comp.workArea.count >= 2 ? max(0, min(comp.workArea[0], duration)) : 0
        let waEnd = comp.workArea.count >= 2 ? max(waStart, min(comp.workArea[1], duration)) : duration
        let waX = CGFloat(waStart) * pixelsPerSecond
        let waW = max(6, CGFloat(waEnd - waStart) * pixelsPerSecond)

        return ScrollView(.vertical, showsIndicators: true) {
            HStack(alignment: .top, spacing: 0) {
                // LEFT SIDE: Pinned AE Column Header + Layer & Property Rows
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        if layers.isEmpty {
                            emptyLayersPrompt
                                .frame(height: 120)
                        } else {
                            ForEach(rows) { row in
                                switch row {
                                case .layer(let layer, let rowIndex):
                                    aeLayerLeftRow(layer: layer, rowIndex: rowIndex, allLayers: comp.layers, layersById: layersById)
                                        .frame(height: layerRowHeight)
                                case .property(let layer, let prop, let label):
                                    aePropLeftRow(layer: layer, prop: prop, label: label)
                                        .frame(height: propRowHeight)
                                }
                                Divider().overlay(AETheme.hairline)
                            }
                        }
                    } header: {
                        VStack(spacing: 0) {
                            leftColumnHeader
                                .frame(height: headerHeight)
                                .background(AETheme.header)
                            Divider().overlay(AETheme.border)
                        }
                    }
                }
                .frame(width: leftTableWidth)
                .background(AETheme.panel)

                Rectangle()
                    .fill(AETheme.border)
                    .frame(width: 2)

                // RIGHT SIDE: Horizontally Scrollable Ruler + Work Area Bar + Green RAM Bar + Draggable Layer Bars + Keyframe Diamonds + CTI
                ScrollView(.horizontal, showsIndicators: true) {
                    ZStack(alignment: .topLeading) {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Section {
                                if layers.isEmpty {
                                    Color.clear.frame(width: trackWidth, height: 120)
                                } else {
                                    ForEach(rows) { row in
                                        switch row {
                                        case .layer(let layer, let rowIndex):
                                            aeLayerTrackBar(layer: layer, rowIndex: rowIndex, duration: duration, width: trackWidth)
                                                .frame(width: trackWidth, height: layerRowHeight)
                                        case .property(let layer, let prop, _):
                                            aePropKeyframeTrack(layer: layer, prop: prop, duration: duration, width: trackWidth)
                                                .frame(width: trackWidth, height: propRowHeight)
                                        }
                                        Divider().overlay(AETheme.hairline)
                                    }
                                }
                            } header: {
                                ZStack(alignment: .topLeading) {
                                    VStack(spacing: 0) {
                                        aeTimeRuler(duration: duration, width: trackWidth)
                                            .frame(width: trackWidth, height: 21)
                                            .background(AETheme.header)

                                        // Work Area Highlight Bar ([ B ... N ])
                                        ZStack(alignment: .leading) {
                                            Rectangle()
                                                .fill(Color.black.opacity(0.45))
                                                .frame(width: trackWidth, height: 5)
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(AETheme.blue.opacity(0.75))
                                                .frame(width: waW, height: 5)
                                                .offset(x: waX)
                                        }

                                        // Iconic AE Green RAM Preview Bar
                                        Rectangle()
                                            .fill(AETheme.greenBar)
                                            .frame(width: trackWidth, height: 3)

                                        Divider().overlay(AETheme.border)
                                    }
                                    .contentShape(Rectangle())
                                    .highPriorityGesture(scrubGesture(duration: duration, width: trackWidth))

                                    // Blue AE CTI Handle sitting on the ruler
                                    AEPlayheadHandle()
                                        .fill(AETheme.blue)
                                        .frame(width: 11, height: 13)
                                        .offset(x: ctiX - 5.5, y: 12)
                                        .allowsHitTesting(false)
                                }
                            }
                        }

                        // Playhead vertical line spanning full height of tracks below ruler
                        Rectangle()
                            .fill(AETheme.blue)
                            .frame(width: 1.5, height: max(120, totalRowsHeight))
                            .offset(x: ctiX, y: headerHeight + 1)
                            .allowsHitTesting(false)
                    }
                    .frame(width: trackWidth, alignment: .topLeading)
                }
                .environment(\.layoutDirection, .leftToRight)
                .background(AETheme.panelDark)
            }
        }
    }

    // MARK: - Top Timeline Bar (Complete Editing Controls: Cut, Split, Trim, Delete Part, Speed, Transform, Mask, Layer)

    private var timelineTopBar: some View {
        let hasSel = engine.selectedLayerId != nil

        return HStack(spacing: 6) {
            // AE Blue Timecode + FPS
            HStack(spacing: 3) {
                Text(formattedTimecode)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(AETheme.blue)
                if let fps = engine.activeComp?.frameRate {
                    Text(String(format: "%.0ff", fps))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 4))

            // Complete Horizontally Scrollable Editing Buttons Bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    // 1) PRIMARY CUT / SPLIT / TRIM / DELETE PART BUTTONS (Always prominent!)
                    aeMiniButton("تقطيع", icon: "scissors", tint: hasSel ? AETheme.blue : .gray) {
                        Task { await engine.splitSelectedLayer() }
                    }

                    aeMiniButton("قص قبل", icon: "arrow.right.to.line", tint: hasSel ? .orange : .gray) {
                        Task { await engine.trimInToPlayhead() }
                    }

                    aeMiniButton("قص بعد", icon: "arrow.left.to.line", tint: hasSel ? .orange : .gray) {
                        Task { await engine.trimOutToPlayhead() }
                    }

                    // Delete Middle Part / Work Area Cut Menu (Lift & Extract!)
                    Menu {
                        Section("تحديد الجزء المراد حذفه [ بداية .. نهاية ]") {
                            Button {
                                Task { await engine.setWorkAreaStart() }
                            } label: {
                                Label("تحديد بداية الجزء [ عند المؤشر (B)", systemImage: "chevron.right.to.line")
                            }
                            Button {
                                Task { await engine.setWorkAreaEnd() }
                            } label: {
                                Label("تحديد نهاية الجزء ] عند المؤشر (N)", systemImage: "chevron.left.to.line")
                            }
                        }
                        Section("حذف الجزء المحدد") {
                            Button(role: .destructive) {
                                Task { await engine.extractWorkArea(selectedOnly: true) }
                            } label: {
                                Label("حذف الجزء وضم الفيديو (Extract)", systemImage: "scissors.badge.ellipsis")
                            }
                            Button(role: .destructive) {
                                Task { await engine.liftWorkArea(selectedOnly: true) }
                            } label: {
                                Label("حذف الجزء مع ترك فراغ (Lift)", systemImage: "rectangle.split.3x1")
                            }
                            Button(role: .destructive) {
                                Task { await engine.extractWorkArea(selectedOnly: false) }
                            } label: {
                                Label("حذف الجزء من كل الطبقات وضمها", systemImage: "timeline.selection")
                            }
                        }
                        Section("قص المشهد") {
                            Button {
                                Task { await engine.trimCompToWorkArea() }
                            } label: {
                                Label("قص طول المشهد على المنطقة المحددة", systemImage: "crop")
                            }
                        }
                    } label: {
                        aeMiniMenuLabel("حذف جزء", icon: "rectangle.split.3x1", tint: .red)
                    }

                    // Delete Layer button (now fixed via edit.clear!)
                    aeMiniButton("حذف", icon: "trash", tint: hasSel ? .red : .gray) {
                        Task { await engine.deleteSelectedLayers() }
                    }

                    Divider().frame(height: 16).overlay(AETheme.hairline)

                    // 2) SPEED & TIME MENU
                    Menu {
                        Section("سرعة التشغيل (Speed)") {
                            Button("سريع جداً 4× (25%)") { Task { await engine.setLayerStretch(percent: 25) } }
                            Button("سريع 2× (50%)") { Task { await engine.setLayerStretch(percent: 50) } }
                            Button("سريع 1.5× (67%)") { Task { await engine.setLayerStretch(percent: 66.67) } }
                            Button("سرعة عادية 1× (100%)") { Task { await engine.setLayerStretch(percent: 100) } }
                            Button("بطيء 0.5× (200%)") { Task { await engine.setLayerStretch(percent: 200) } }
                            Button("بطيء جداً 0.25× (400%)") { Task { await engine.setLayerStretch(percent: 400) } }
                        }
                        Section("أدوات الزمن (Time)") {
                            Button { Task { await engine.reverseLayerTime() } } label: {
                                Label("عكس الفيديو (Reverse)", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Button { Task { await engine.freezeLayerFrame() } } label: {
                                Label("تجميد اللقطة (Freeze Frame)", systemImage: "snowflake")
                            }
                            Button { Task { await engine.enableTimeRemap() } } label: {
                                Label("تغيير السرعة بالكي فريم (Time Remap)", systemImage: "gauge.with.needle")
                            }
                        }
                        Section("تحريك توقيت الطبقة") {
                            Button { Task { await engine.moveLayerInToPlayhead() } } label: {
                                Label("سحب بداية الطبقة للمؤشر", systemImage: "arrow.right.to.line.compact")
                            }
                            Button { Task { await engine.moveLayerOutToPlayhead() } } label: {
                                Label("سحب نهاية الطبقة للمؤشر", systemImage: "arrow.left.to.line.compact")
                            }
                            Button { Task { await engine.nudgeLayerFrames(-1) } } label: {
                                Label("إزاحة فريم للخلف", systemImage: "chevron.backward")
                            }
                            Button { Task { await engine.nudgeLayerFrames(1) } } label: {
                                Label("إزاحة فريم للأمام", systemImage: "chevron.forward")
                            }
                        }
                    } label: {
                        aeMiniMenuLabel("السرعة", icon: "speedometer", tint: .cyan)
                    }

                    // 3) TRANSFORM & MASK QUICK MENU
                    Menu {
                        Section("محاذاة وقلب سريع") {
                            Button { Task { await engine.applyLayerTransformOp("center", message: "تم توسيط الطبقة") } } label: {
                                Label("توسيط بالمشهد (Center)", systemImage: "align.horizontal.center")
                            }
                            Button { Task { await engine.applyLayerTransformOp("fit", message: "تم ملء الشاشة") } } label: {
                                Label("ملء الشاشة (Fit to Comp)", systemImage: "arrow.up.left.and.arrow.down.right")
                            }
                            Button { Task { await engine.applyLayerTransformOp("flipH", message: "تم القلب الأفقي") } } label: {
                                Label("قلب أفقي (Flip H)", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            }
                            Button { Task { await engine.applyLayerTransformOp("flipV", message: "تم القلب العمودي") } } label: {
                                Label("قلب عمودي (Flip V)", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                            }
                            Button { Task { await engine.applyLayerTransformOp("reset", message: "تمت إعادة الضبط") } } label: {
                                Label("إعادة ضبط التحويلات", systemImage: "arrow.counterclockwise")
                            }
                        }
                        Section("الماسك (Mask)") {
                            Button { Task { await engine.addLayerMask(shape: "rect", label: "ماسك مستطيل") } } label: {
                                Label("إضافة ماسك مستطيل", systemImage: "rectangle.dashed")
                            }
                            Button { Task { await engine.addLayerMask(shape: "ellipse", label: "ماسك دائري") } } label: {
                                Label("إضافة ماسك دائري", systemImage: "circle.dashed")
                            }
                            Button { Task { await engine.addLayerMask(shape: "star", label: "ماسك نجمة") } } label: {
                                Label("إضافة ماسك نجمة", systemImage: "star")
                            }
                            Button { Task { await engine.invertLayerMask() } } label: {
                                Label("عكس الماسك (Invert)", systemImage: "circle.lefthalf.filled")
                            }
                            Button(role: .destructive) { Task { await engine.removeAllMasks() } } label: {
                                Label("حذف كل الماسكات", systemImage: "trash")
                            }
                        }
                    } label: {
                        aeMiniMenuLabel("تحويل/ماسك", icon: "crop.rotate", tint: .mint)
                    }

                    // 4) CLIPBOARD, PRE-COMP, MARKERS, RENAME MENU
                    Menu {
                        Section("الحافظة") {
                            Button { Task { await engine.copySelectedLayers() } } label: { Label("نسخ الطبقة (Copy)", systemImage: "doc.on.doc") }
                            Button { Task { await engine.cutSelectedLayers() } } label: { Label("قص الطبقة (Cut)", systemImage: "scissors") }
                            Button { Task { await engine.pasteClipboard() } } label: { Label("لصق (Paste)", systemImage: "doc.on.clipboard") }
                            Button { Task { await engine.duplicateSelectedLayers() } } label: { Label("تكرار الطبقة (Duplicate)", systemImage: "plus.square.on.square") }
                        }
                        Section("تنظيم الطبقة") {
                            if let sel = engine.selectedLayer {
                                Button {
                                    renameDraft = sel.name
                                    layerToRename = sel
                                } label: {
                                    Label("إعادة تسمية الطبقة", systemImage: "pencil")
                                }
                            }
                            Button { Task { await engine.precomposeSelectedLayer() } } label: {
                                Label("تجميع في مشهد (Pre-compose)", systemImage: "square.stack.3d.up")
                            }
                            Button { Task { await engine.unprecomposeSelectedLayer() } } label: {
                                Label("فك التجميع (Un-precompose)", systemImage: "square.stack.3d.down.right")
                            }
                            Button { Task { await engine.addMarker(onLayer: true) } } label: {
                                Label("إضافة علامة (Marker)", systemImage: "bookmark.fill")
                            }
                        }
                        Section("الترتيب والتحديد") {
                            if let selId = engine.selectedLayerId {
                                Button { Task { await engine.moveLayerOrder(layerId: selId, up: true) } } label: { Label("رفع الطبقة للأعلى", systemImage: "arrow.up") }
                                Button { Task { await engine.moveLayerOrder(layerId: selId, up: false) } } label: { Label("إنزال الطبقة للأسفل", systemImage: "arrow.down") }
                            }
                            Button { Task { await engine.selectAllLayers() } } label: { Label("تحديد كل الطبقات", systemImage: "checklist") }
                        }
                    } label: {
                        aeMiniMenuLabel("المزيد", icon: "ellipsis.circle", tint: .white)
                    }

                    Divider().frame(height: 16).overlay(AETheme.hairline)

                    // 5) DUPLICATE / LAYER REORDER / KEYFRAME & CREATION TOOLS
                    if let selId = engine.selectedLayerId {
                        aeSquareIcon("plus.square.on.square") {
                            Task { await engine.duplicateSelectedLayers() }
                        }
                        aeSquareIcon("arrow.up") {
                            Task { await engine.moveLayerOrder(layerId: selId, up: true) }
                        }
                        aeSquareIcon("arrow.down") {
                            Task { await engine.moveLayerOrder(layerId: selId, up: false) }
                        }
                    }

                    aeMiniButton("المنحنيات", icon: "chart.xyaxis.line", tint: AETheme.keyYellow) {
                        onOpenGraphEditor()
                    }
                    aeMiniButton("+ نول", icon: "viewfinder", tint: .purple) {
                        Task { await engine.addNullLayer() }
                    }
                    aeMiniButton("+ تعديل FX", icon: "circle.lefthalf.filled", tint: .orange) {
                        Task {
                            await engine.addAdjustmentLayer()
                            onOpenEffectControls()
                        }
                    }
                    aeMiniButton("+ طبقة", icon: "plus", tint: AETheme.blue) {
                        onOpenAddLayer()
                    }
                }
            }

            // Timeline zoom slider
            HStack(spacing: 2) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 8.5))
                    .foregroundStyle(AETheme.textSecondary)
                Slider(value: $pixelsPerSecond, in: 22...180)
                    .frame(width: 56)
                    .tint(AETheme.blue)
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 8.5))
                    .foregroundStyle(AETheme.textSecondary)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AETheme.header)
    }

    private func aeMiniButton(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            aeMiniMenuLabel(title, icon: icon, tint: tint)
        }
    }

    private func aeMiniMenuLabel(_ title: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .bold))
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(tint.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint.opacity(0.55), lineWidth: 0.7))
    }

    private func aeSquareIcon(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(AETheme.textPrimary)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    // MARK: - Left Table Column Header (Matches AE CC Columns: Video · Audio · Solo · Lock · # · Name · Mode · Parent)

    private var leftColumnHeader: some View {
        HStack(spacing: 3) {
            Image(systemName: "eye")
                .font(.system(size: 8.5))
                .frame(width: 16)
            Image(systemName: "speaker.wave.2")
                .font(.system(size: 8.5))
                .frame(width: 16)
            Image(systemName: "smallcircle.filled.circle")
                .font(.system(size: 8.5))
                .frame(width: 14)
            Image(systemName: "lock")
                .font(.system(size: 8.5))
                .frame(width: 14)
            Spacer().frame(width: 23)
            Text("#")
                .frame(width: 14)
            Text("اسم الطبقة")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("الدمج")
                .frame(width: 56, alignment: .leading)
            Text("الربط")
                .frame(width: 68, alignment: .leading)
        }
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(AETheme.textSecondary)
        .padding(.horizontal, 6)
    }

    // MARK: - AE Layer Row (Left Table)

    private func aeLayerLeftRow(
        layer: LayerInfo,
        rowIndex: Int,
        allLayers: [LayerInfo],
        layersById: [UInt64: LayerInfo]
    ) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        let isExpanded = expandedLayerIds.contains(layer.id)
        let parentName = layer.parent.flatMap { layersById[$0]?.name }
        let otherLayers = allLayers.filter { $0.id != layer.id }.sorted { a, b in
            let aNull = a.type.lowercased() == "null"
            let bNull = b.type.lowercased() == "null"
            if aNull != bNull { return aNull }
            return a.index < b.index
        }

        return HStack(spacing: 3) {
            // Eye (Video)
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "video") }
            } label: {
                Image(systemName: layer.switches.video ? "eye.fill" : "eye.slash")
                    .font(.system(size: 9.5))
                    .foregroundStyle(layer.switches.video ? AETheme.textPrimary : .white.opacity(0.22))
                    .frame(width: 16, height: 22)
            }

            // Speaker (Audio Mute/Unmute)
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "audio") }
            } label: {
                Image(systemName: layer.switches.audio ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 9))
                    .foregroundStyle(layer.switches.audio ? AETheme.textPrimary.opacity(0.85) : .white.opacity(0.22))
                    .frame(width: 16, height: 22)
            }

            // Solo
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "solo") }
            } label: {
                Circle()
                    .fill(layer.switches.solo ? AETheme.blue : Color.white.opacity(0.15))
                    .frame(width: 6.5, height: 6.5)
                    .frame(width: 14, height: 22)
            }

            // Lock
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "lock") }
            } label: {
                Image(systemName: layer.switches.lock ? "lock.fill" : "lock.open")
                    .font(.system(size: 8.5))
                    .foregroundStyle(layer.switches.lock ? .orange : .white.opacity(0.22))
                    .frame(width: 14, height: 22)
            }

            // Twirl open arrow (▸ / ▾) to reveal Transform & Keyframe properties right in the Timeline!
            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    if isExpanded {
                        expandedLayerIds.remove(layer.id)
                    } else {
                        expandedLayerIds.insert(layer.id)
                    }
                }
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.left")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isExpanded ? AETheme.blue : AETheme.textSecondary)
                    .frame(width: 14, height: 22)
            }

            // Color label + index + icon + name
            RoundedRectangle(cornerRadius: 2)
                .fill(layer.accentColor)
                .frame(width: 6, height: 14)

            Text("\(layer.index)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(AETheme.textSecondary)
                .frame(width: 14)

            HStack(spacing: 3) {
                Image(systemName: layer.systemIcon)
                    .font(.system(size: 9))
                    .foregroundStyle(layer.accentColor)
                Text(layer.name)
                    .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(AETheme.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                Task { await engine.selectLayer(id: layer.id) }
            }

            // Mode column
            Menu {
                ForEach(StudioBlendMode.allCases) { mode in
                    Button(mode.arabicName) {
                        Task { await engine.setBlendMode(layerId: layer.id, mode: mode.rawValue) }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Text(layer.blendMode)
                        .font(.system(size: 9))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5))
                }
                .foregroundStyle(AETheme.textPrimary.opacity(0.85))
                .frame(width: 56, alignment: .leading)
            }

            // Parent / Null column
            Menu {
                Button("بدون ربط (None)") {
                    Task { await engine.setLayerParent(layerId: layer.id, parentId: nil) }
                }
                if !otherLayers.isEmpty {
                    Divider()
                    ForEach(otherLayers) { candidate in
                        Button {
                            Task { await engine.setLayerParent(layerId: layer.id, parentId: candidate.id) }
                        } label: {
                            let tag = candidate.type.lowercased() == "null" ? "🎯 " : ""
                            Text("\(tag)\(candidate.name)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "link")
                        .font(.system(size: 8))
                        .foregroundStyle(parentName != nil ? .purple : AETheme.textSecondary)
                    Text(parentName ?? "بدون")
                        .font(.system(size: 9, weight: parentName != nil ? .bold : .regular))
                        .foregroundStyle(parentName != nil ? .purple : AETheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: 68, alignment: .leading)
            }
        }
        .padding(.horizontal, 6)
        .background(isSelected ? AETheme.selection : (rowIndex.isMultiple(of: 2) ? AETheme.panel : AETheme.rowAlt))
        .contextMenu {
            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.splitSelectedLayer()
                }
            } label: { Label("تقطيع عند المؤشر ✂️", systemImage: "scissors") }

            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.trimInToPlayhead()
                }
            } label: { Label("قص وحذف قبل المؤشر", systemImage: "arrow.right.to.line") }

            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.trimOutToPlayhead()
                }
            } label: { Label("قص وحذف بعد المؤشر", systemImage: "arrow.left.to.line") }

            Divider()

            Button {
                renameDraft = layer.name
                layerToRename = layer
            } label: { Label("إعادة تسمية", systemImage: "pencil") }

            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.duplicateSelectedLayers()
                }
            } label: { Label("تكرار الطبقة", systemImage: "plus.square.on.square") }

            Button {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.precomposeSelectedLayer()
                }
            } label: { Label("تجميع (Pre-compose)", systemImage: "square.stack.3d.up") }

            Divider()

            Button(role: .destructive) {
                Task {
                    await engine.selectLayer(id: layer.id)
                    await engine.deleteSelectedLayers()
                }
            } label: { Label("حذف الطبقة", systemImage: "trash") }
        }
    }

    // MARK: - Twirled-Open AE Property Row (Left Table: Stopwatch + Keyframe + Blue Scrubbable Values!)

    private func aePropLeftRow(layer: LayerInfo, prop: PropNode, label: String) -> some View {
        let compW = Double(engine.activeComp?.width ?? 1080)
        let compH = Double(engine.activeComp?.height ?? 1920)

        return HStack(spacing: 5) {
            Spacer().frame(width: 22)

            // Stopwatch / Keyframe diamond toggle
            Button {
                Task { await engine.smartToggleKeyframe(layerId: layer.id, node: prop) }
            } label: {
                Image(systemName: prop.isAnimated ? "stopwatch.fill" : "stopwatch")
                    .font(.system(size: 10.5))
                    .foregroundStyle(prop.isAnimated ? AETheme.blue : AETheme.textSecondary)
                    .frame(width: 18, height: 20)
            }

            // Explicit Keyframe Diamond (+ / toggle at current time)
            Button {
                Task { await engine.smartToggleKeyframe(layerId: layer.id, node: prop) }
            } label: {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(prop.isAnimated ? AETheme.keyYellow : .white.opacity(0.32))
                    .frame(width: 16, height: 20)
            }

            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AETheme.textPrimary.opacity(0.85))
                .lineLimit(1)

            Spacer(minLength: 4)

            // AE Blue Draggable Values
            if let vals = prop.value?.doubleArray, vals.count >= 2 {
                let isScale = prop.path.lowercased().contains("scale")
                let lo = isScale ? 0.0 : -compW * 2
                let hi = isScale ? 600.0 : compW * 3
                let step = isScale ? 0.5 : 2.0
                let suffix = isScale ? "%" : ""

                HStack(spacing: 3) {
                    AEDragNumber(value: vals[0], range: lo...hi, step: step, suffix: suffix, decimals: 1) { newX in
                        Task { await engine.setProperty(layerId: layer.id, path: prop.path, value: [newX, vals[1]], merge: true) }
                    }
                    Text(",")
                        .font(.system(size: 10))
                        .foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(value: vals[1], range: lo...max(hi, compH * 3), step: step, suffix: suffix, decimals: 1) { newY in
                        Task { await engine.setProperty(layerId: layer.id, path: prop.path, value: [vals[0], newY], merge: true) }
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
            } else if let num = prop.value?.doubleValue {
                let isOpacity = prop.path.lowercased().contains("opacity")
                let isRotation = prop.path.lowercased().contains("rotation")
                let range: ClosedRange<Double> = isOpacity ? 0...100 : (isRotation ? -720...720 : -5000...5000)
                let suffix = isOpacity ? "%" : (isRotation ? "°" : "")
                let step = isOpacity ? 0.5 : 1.0

                AEDragNumber(value: num, range: range, step: step, suffix: suffix, decimals: 1) { newVal in
                    Task { await engine.setProperty(layerId: layer.id, path: prop.path, value: newVal, merge: true) }
                }
                .environment(\.layoutDirection, .leftToRight)
            }

            if prop.isAnimated {
                Button {
                    Task { await engine.applyInterpolation(layerId: layer.id, path: prop.path, mode: "both") }
                } label: {
                    Text("F9")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(AETheme.keyYellow)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(AETheme.keyYellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                }
            }
        }
        .padding(.horizontal, 6)
        .background(Color.black.opacity(0.24))
    }

    // MARK: - Right Side: Draggable & Trimmable AE Layer Duration Bar & Per-Property Keyframe Track

    private func aeLayerTrackBar(layer: LayerInfo, rowIndex: Int, duration: Double, width: CGFloat) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        let startX = CGFloat(max(0, layer.inPoint)) * pixelsPerSecond
        let endX = CGFloat(min(duration, max(layer.inPoint + 0.05, layer.outPoint))) * pixelsPerSecond
        let barW = max(24, endX - startX)
        let handleW: CGFloat = isSelected ? min(13, barW * 0.28) : 0

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(isSelected ? AETheme.selection.opacity(0.32) : (rowIndex.isMultiple(of: 2) ? AETheme.panelDark : Color(red: 0.12, green: 0.12, blue: 0.13)))

            // Main Layer Bar with Direct Slide + Left/Right Trim Handles
            HStack(spacing: 0) {
                // LEFT TRIM HANDLE (Drag to trim In Point!)
                if isSelected {
                    ZStack {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.92))
                        Rectangle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 1.5, height: 10)
                    }
                    .frame(width: handleW, height: 20)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                if dragBaseIn == nil { dragBaseIn = layer.inPoint }
                                let base = dragBaseIn ?? layer.inPoint
                                let deltaSec = Double(value.translation.width / pixelsPerSecond)
                                let newIn = max(0, min(layer.outPoint - 0.05, base + deltaSec))
                                Task {
                                    await engine.setLayerTimingRange(
                                        layerId: layer.id,
                                        inPoint: newIn,
                                        mergeKey: "ios-trim-in-\(layer.id)"
                                    )
                                }
                            }
                            .onEnded { _ in
                                dragBaseIn = nil
                            }
                    )
                }

                // CLIP BODY (Tap to select, Drag to slide layer timing!)
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(layer.accentColor.opacity(layer.switches.video ? 0.62 : 0.20))

                    Text(layer.name)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: 20)
                .contentShape(Rectangle())
                .onTapGesture {
                    Task { await engine.selectLayer(id: layer.id) }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            let totalDelta = Double(value.translation.width / pixelsPerSecond)
                            let stepDelta = totalDelta - lastSlideDelta
                            if abs(stepDelta) >= 0.02 {
                                lastSlideDelta = totalDelta
                                Task {
                                    await engine.setLayerTimingRange(
                                        layerId: layer.id,
                                        delta: stepDelta,
                                        mergeKey: "ios-slide-\(layer.id)"
                                    )
                                }
                            }
                        }
                        .onEnded { _ in
                            lastSlideDelta = 0
                        }
                )

                // RIGHT TRIM HANDLE (Drag to trim Out Point!)
                if isSelected {
                    ZStack {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.92))
                        Rectangle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 1.5, height: 10)
                    }
                    .frame(width: handleW, height: 20)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                if dragBaseOut == nil { dragBaseOut = layer.outPoint }
                                let base = dragBaseOut ?? layer.outPoint
                                let deltaSec = Double(value.translation.width / pixelsPerSecond)
                                let newOut = max(layer.inPoint + 0.05, min(duration, base + deltaSec))
                                Task {
                                    await engine.setLayerTimingRange(
                                        layerId: layer.id,
                                        outPoint: newOut,
                                        mergeKey: "ios-trim-out-\(layer.id)"
                                    )
                                }
                            }
                            .onEnded { _ in
                                dragBaseOut = nil
                            }
                    )
                }
            }
            .frame(width: barW, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(isSelected ? Color.white.opacity(0.92) : Color.black.opacity(0.5), lineWidth: isSelected ? 1.2 : 0.8)
            )
            .offset(x: startX)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await engine.selectLayer(id: layer.id) }
        }
    }

    private func aePropKeyframeTrack(layer: LayerInfo, prop: PropNode, duration: Double, width: CGFloat) -> some View {
        let keys = prop.keys ?? []
        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.black.opacity(0.20))

            ForEach(keys) { key in
                let compTime = layer.start + key.time * (layer.stretch / 100.0)
                let kx = CGFloat(min(max(0, compTime), duration)) * pixelsPerSecond
                let isEased = key.inInterp.lowercased().contains("bezier") || key.outInterp.lowercased().contains("bezier")
                Button {
                    Task { await engine.seek(to: compTime) }
                } label: {
                    Rectangle()
                        .fill(isEased ? AETheme.blue : AETheme.keyYellow)
                        .frame(width: 8, height: 8)
                        .rotationEffect(.degrees(45))
                        .overlay(
                            Rectangle()
                                .stroke(Color.black.opacity(0.8), lineWidth: 0.8)
                                .rotationEffect(.degrees(45))
                        )
                        .frame(width: 18, height: 22)
                }
                .offset(x: kx - 9)
            }
        }
    }

    // MARK: - Build Flattened Timeline Rows (Layers + Twirled Properties)

    private enum TimelineRow: Identifiable {
        case layer(LayerInfo, Int)
        case property(LayerInfo, PropNode, String)

        var id: String {
            switch self {
            case .layer(let l, _): return "L-\(l.id)"
            case .property(let l, let p, _): return "P-\(l.id)-\(p.uid)"
            }
        }

        var isLayer: Bool {
            if case .layer = self { return true }
            return false
        }
    }

    private func buildTimelineRows(layers: [LayerInfo]) -> [TimelineRow] {
        var result: [TimelineRow] = []
        let selectedTree = engine.snapshot?.selectedLayerTree

        for (idx, layer) in layers.enumerated() {
            result.append(.layer(layer, idx))

            if expandedLayerIds.contains(layer.id),
               let tree = selectedTree,
               tree.id == layer.id
            {
                // Time Remap row if enabled!
                if let remapNode = tree.properties.find(path: "timeRemap") {
                    result.append(.property(layer, remapNode, "السرعة (Time Remap)"))
                }

                let transformSpecs: [([String], String)] = [
                    (["transform/position"], "الموقع (Position)"),
                    (["transform/scale"], "الحجم (Scale)"),
                    (["transform/rotation"], "الدوران (Rotation)"),
                    (["transform/opacity"], "الشفافية (Opacity)"),
                    (["transform/anchor", "transform/anchorPoint"], "الارتكاز (Anchor)"),
                ]
                for (paths, label) in transformSpecs {
                    if let node = paths.compactMap({ tree.properties.find(path: $0) }).first {
                        result.append(.property(layer, node, label))
                    }
                }

                // Also show applied effects' numeric parameters directly in Timeline!
                if let fxGroup = tree.properties.findGroup(named: "effects") {
                    for fx in fxGroup.children ?? [] {
                        for param in fx.children ?? [] {
                            if param.value?.doubleValue != nil || (param.value?.doubleArray?.count ?? 0) == 2 {
                                result.append(.property(layer, param, "\(fx.name) · \(param.name)"))
                            }
                        }
                    }
                }
            }
        }
        return result
    }

    // MARK: - Ruler & Helpers

    private func aeTimeRuler(duration: Double, width: CGFloat) -> some View {
        Canvas { ctx, size in
            let totalSecs = Int(ceil(duration))
            for sec in 0...totalSecs {
                let x = CGFloat(sec) * pixelsPerSecond
                var major = Path()
                major.move(to: CGPoint(x: x, y: size.height - 8))
                major.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(major, with: .color(.white.opacity(0.42)), lineWidth: 1)

                let text = Text(String(format: "%02d:%02ds", sec / 60, sec % 60))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(AETheme.textSecondary)
                ctx.draw(text, at: CGPoint(x: x + 17, y: 6))

                for sub in 1...3 {
                    let sx = x + pixelsPerSecond * CGFloat(sub) * 0.25
                    if sx < size.width {
                        var minor = Path()
                        minor.move(to: CGPoint(x: sx, y: size.height - 4))
                        minor.addLine(to: CGPoint(x: sx, y: size.height))
                        ctx.stroke(minor, with: .color(.white.opacity(0.18)), lineWidth: 0.7)
                    }
                }
            }
        }
    }

    private func scrubGesture(duration: Double, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let t = Double(max(0, min(value.location.x, width)) / pixelsPerSecond)
                Task { await engine.seek(to: t) }
            }
    }

    private var formattedTimecode: String {
        let fps = max(engine.activeComp?.frameRate ?? 30.0, 1.0)
        let total = max(0.0, engine.currentTime)
        let mins = Int(total) / 60
        let secs = Int(total) % 60
        let frames = Int((total - floor(total)) * fps)
        return String(format: "%02d:%02d:%02d", mins, secs, frames)
    }

    private var emptyLayersPrompt: some View {
        VStack(spacing: 8) {
            Text("لا توجد طبقات بعد")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AETheme.textSecondary)
            Button {
                onOpenAddLayer()
            } label: {
                Label("إضافة طبقة أو فيديو أو نول", systemImage: "plus")
                    .font(.caption2.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyNoCompView: some View {
        ContentUnavailableView(
            "لا يوجد مشهد نشط",
            systemImage: "film.stack",
            description: Text("افتح قائمة «ملف» لإنشاء مشروع جديد.")
        )
    }
}

private struct AEPlayheadHandle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.height * 0.55))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.height * 0.55))
        p.closeSubpath()
        return p
    }
}
