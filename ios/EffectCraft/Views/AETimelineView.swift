import SwiftUI

struct AETimelineView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenAddLayer: () -> Void
    var onOpenGraphEditor: () -> Void
    var onOpenEffectControls: () -> Void

    @State private var pixelsPerSecond: CGFloat = 58
    @State private var expandedLayerIds: Set<UInt64> = []
    @State private var layerSearch: String = ""

    private let layerRowHeight: CGFloat = 28
    private let propRowHeight: CGFloat = 25

    var body: some View {
        GeometryReader { geo in
            let leftTableWidth = max(290, min(geo.size.width * 0.50, 440))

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
        let headerHeight: CGFloat = 28
        let ctiX = CGFloat(min(max(0, engine.currentTime), duration)) * pixelsPerSecond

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

                // RIGHT SIDE: Horizontally Scrollable Ruler + Green Bar + Layer Bars + Keyframe Diamonds + CTI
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
                                            .frame(width: trackWidth, height: 24)
                                            .background(AETheme.header)
                                        Rectangle()
                                            .fill(AETheme.greenBar)
                                            .frame(width: trackWidth, height: 4)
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

    // MARK: - Top Timeline Bar (After Effects Style)

    private var timelineTopBar: some View {
        HStack(spacing: 8) {
            // Comp tab badge
            HStack(spacing: 4) {
                Image(systemName: "film.stack")
                    .font(.system(size: 10))
                    .foregroundStyle(AETheme.blue)
                Text(engine.activeComp?.name ?? "المشهد")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AETheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AETheme.panel, in: RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .top) {
                Rectangle().fill(AETheme.blue).frame(height: 2)
            }

            // AE Blue Timecode + FPS
            HStack(spacing: 4) {
                Text(formattedTimecode)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(AETheme.blue)
                if let fps = engine.activeComp?.frameRate {
                    Text(String(format: "(%.0f fps)", fps))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))

            // Quick AE Timeline action buttons
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    aeMiniButton("المنحنيات", icon: "chart.xyaxis.line", tint: AETheme.keyYellow) {
                        onOpenGraphEditor()
                    }
                    aeMiniButton("+ نول Null", icon: "viewfinder", tint: .purple) {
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

                    if let selId = engine.selectedLayerId {
                        Button {
                            Task { await engine.moveLayerOrder(layerId: selId, up: true) }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AETheme.textPrimary)
                                .frame(width: 22, height: 22)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }

                        Button {
                            Task { await engine.moveLayerOrder(layerId: selId, up: false) }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AETheme.textPrimary)
                                .frame(width: 22, height: 22)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }

                        Button {
                            Task { await engine.duplicateSelectedLayers() }
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .font(.system(size: 10))
                                .foregroundStyle(AETheme.textPrimary)
                                .frame(width: 22, height: 22)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }

                        Button(role: .destructive) {
                            Task { await engine.deleteSelectedLayers() }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundStyle(.red.opacity(0.95))
                                .frame(width: 22, height: 22)
                                .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            // Timeline zoom slider
            HStack(spacing: 3) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 9))
                    .foregroundStyle(AETheme.textSecondary)
                Slider(value: $pixelsPerSecond, in: 22...160)
                    .frame(width: 64)
                    .tint(AETheme.blue)
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 9))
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
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .bold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(tint.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint.opacity(0.55), lineWidth: 0.7))
        }
    }

    // MARK: - Left Table Column Header (Matches AE CC Columns!)

    private var leftColumnHeader: some View {
        HStack(spacing: 4) {
            Image(systemName: "eye")
                .font(.system(size: 9))
                .frame(width: 18)
            Image(systemName: "smallcircle.filled.circle")
                .font(.system(size: 9))
                .frame(width: 16)
            Image(systemName: "lock")
                .font(.system(size: 9))
                .frame(width: 16)
            Spacer().frame(width: 25)
            Text("#")
                .frame(width: 14)
            Text("اسم الطبقة")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("الدمج")
                .frame(width: 62, alignment: .leading)
            Text("الربط")
                .frame(width: 74, alignment: .leading)
        }
        .font(.system(size: 9.5, weight: .bold))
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

        return HStack(spacing: 4) {
            // Eye (Video)
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "video") }
            } label: {
                Image(systemName: layer.switches.video ? "eye.fill" : "eye.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(layer.switches.video ? AETheme.textPrimary : .white.opacity(0.22))
                    .frame(width: 18, height: 22)
            }

            // Solo
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "solo") }
            } label: {
                Circle()
                    .fill(layer.switches.solo ? AETheme.blue : Color.white.opacity(0.15))
                    .frame(width: 7, height: 7)
                    .frame(width: 16, height: 22)
            }

            // Lock
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "lock") }
            } label: {
                Image(systemName: layer.switches.lock ? "lock.fill" : "lock.open")
                    .font(.system(size: 9))
                    .foregroundStyle(layer.switches.lock ? .orange : .white.opacity(0.22))
                    .frame(width: 16, height: 22)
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
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isExpanded ? AETheme.blue : AETheme.textSecondary)
                    .frame(width: 14, height: 22)
            }

            // Color label + index + icon + name
            RoundedRectangle(cornerRadius: 2)
                .fill(layer.accentColor)
                .frame(width: 7, height: 14)

            Text("\(layer.index)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(AETheme.textSecondary)
                .frame(width: 14)

            HStack(spacing: 4) {
                Image(systemName: layer.systemIcon)
                    .font(.system(size: 9.5))
                    .foregroundStyle(layer.accentColor)
                Text(layer.name)
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(AETheme.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                Task { await engine.selectLayer(id: layer.id) }
            }

            // Mode column (Normal ▾)
            Menu {
                ForEach(StudioBlendMode.allCases) { mode in
                    Button(mode.arabicName) {
                        Task { await engine.setBlendMode(layerId: layer.id, mode: mode.rawValue) }
                    }
                }
            } label: {
                HStack(spacing: 2) {
                    Text(layer.blendMode)
                        .font(.system(size: 9.5))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7))
                }
                .foregroundStyle(AETheme.textPrimary.opacity(0.85))
                .frame(width: 62, alignment: .leading)
            }

            // Parent / Null column (None ▾ / 🔗 Null 1)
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
                HStack(spacing: 3) {
                    Image(systemName: "link")
                        .font(.system(size: 8.5))
                        .foregroundStyle(parentName != nil ? .purple : AETheme.textSecondary)
                    Text(parentName ?? "بدون")
                        .font(.system(size: 9.5, weight: parentName != nil ? .bold : .regular))
                        .foregroundStyle(parentName != nil ? .purple : AETheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: 74, alignment: .leading)
            }
        }
        .padding(.horizontal, 6)
        .background(isSelected ? AETheme.selection : (rowIndex.isMultiple(of: 2) ? AETheme.panel : AETheme.rowAlt))
    }

    // MARK: - Twirled-Open AE Property Row (Left Table: Stopwatch + Keyframe + Blue Scrubbable Values!)

    private func aePropLeftRow(layer: LayerInfo, prop: PropNode, label: String) -> some View {
        let compW = Double(engine.activeComp?.width ?? 1080)
        let compH = Double(engine.activeComp?.height ?? 1920)

        return HStack(spacing: 5) {
            Spacer().frame(width: 24)

            // Stopwatch / Keyframe diamond toggle (exact AE workflow!)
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

            // Easy Ease quick button when animated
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

    // MARK: - Right Side: AE Layer Duration Bar & Per-Property Keyframe Track

    private func aeLayerTrackBar(layer: LayerInfo, rowIndex: Int, duration: Double, width: CGFloat) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        let startX = CGFloat(max(0, layer.inPoint)) * pixelsPerSecond
        let endX = CGFloat(min(duration, max(layer.inPoint + 0.05, layer.outPoint))) * pixelsPerSecond
        let barW = max(12, endX - startX)

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(isSelected ? AETheme.selection.opacity(0.35) : (rowIndex.isMultiple(of: 2) ? AETheme.panelDark : Color(red: 0.12, green: 0.12, blue: 0.13)))

            RoundedRectangle(cornerRadius: 2)
                .fill(layer.accentColor.opacity(layer.switches.video ? 0.58 : 0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(isSelected ? Color.white.opacity(0.8) : Color.black.opacity(0.5), lineWidth: 1)
                )
                .frame(width: barW, height: 18)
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
                let compTime = layer.start + key.time * layer.stretch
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
                major.move(to: CGPoint(x: x, y: size.height - 9))
                major.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(major, with: .color(.white.opacity(0.42)), lineWidth: 1)

                let text = Text(String(format: "%02d:%02ds", sec / 60, sec % 60))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(AETheme.textSecondary)
                ctx.draw(text, at: CGPoint(x: x + 17, y: 7))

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
                Label("إضافة طبقة أو نول", systemImage: "plus")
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
