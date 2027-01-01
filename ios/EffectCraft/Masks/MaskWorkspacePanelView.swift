import SwiftUI

/// Professional After Effects–inspired Masking & Rotoscoping workspace panel.
/// Integrates directly with `MaskEditorState`, `MaskCanvasOverlayView`,
/// `EffectCraftEngine` (Rust + Metal), and the existing Keyframe Timeline & Bezier Graph Editor.
struct MaskWorkspacePanelView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var maskState: MaskEditorState
    @ObservedObject var autoTracker: VisionAutoRotoTracker
    var onOpenInKeyframeEditor: ((EffectParameterTrack?) -> Void)?

    private enum SubMode: String, CaseIterable, Identifiable {
        case masks = "الماسك (Masks)"
        case roto = "روتو تلقائي (Auto Roto)"
        var id: String { rawValue }
    }

    @State private var subMode: SubMode = .masks
    @State private var linkFeatherXY: Bool = true
    @State private var showEdgeRefinement: Bool = true
    @State private var renameTargetMask: LayerMaskState?
    @State private var renameDraft: String = ""

    private let maskTools: [MaskToolMode] = [
        .select, .pen, .addVertex, .deleteVertex,
        .convertVertex, .rectangle, .ellipse, .freehand,
    ]

    var body: some View {
        if let layer = engine.selectedLayer {
            let masks = MaskEditorState.extractMasks(from: engine.snapshot)
            let selectedMask = resolvedSelectedMask(in: masks)

            VStack(spacing: 0) {
                topHeader(layer: layer, maskCount: masks.count)
                Divider().overlay(AETheme.border)
                subModePicker
                Divider().overlay(AETheme.hairline)

                ScrollView {
                    VStack(spacing: 8) {
                        if subMode == .masks {
                            maskToolbarSection(layer: layer)
                            maskHierarchySection(layer: layer, masks: masks, selectedUid: selectedMask?.uid)
                            if let selectedMask {
                                maskPropertiesSection(layer: layer, mask: selectedMask)
                            }
                        } else {
                            rotoBrushSection(layer: layer)
                        }
                    }
                    .padding(7)
                }
            }
            .background(AETheme.panel)
            .alert("إعادة تسمية الماسك", isPresented: Binding(
                get: { renameTargetMask != nil },
                set: { if !$0 { renameTargetMask = nil } }
            )) {
                TextField("اسم الماسك", text: $renameDraft)
                Button("إلغاء", role: .cancel) { renameTargetMask = nil }
                Button("حفظ") {
                    if let target = renameTargetMask {
                        let draft = renameDraft
                        Task { await engine.renameMask(layerId: layer.id, maskUid: target.uid, name: draft) }
                    }
                    renameTargetMask = nil
                }
            }
            .onChange(of: engine.snapshot?.rotoStatus) { _, _ in
                maskState.syncRotoStatus(from: engine.snapshot)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "theatermask.and.paintbrush")
                    .font(.title3)
                    .foregroundStyle(AETheme.textSecondary)
                Text("استوديو الماسك والروتو")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(AETheme.textPrimary)
                Text("اختر طبقة من التايملاين لإنشاء ماسكات Bezier أو استخدام فرشاة الروتو (Roto Brush).")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AETheme.panel)
        }
    }

    private func resolvedSelectedMask(in masks: [LayerMaskState]) -> LayerMaskState? {
        if let uid = maskState.selectedMaskUid, let found = masks.first(where: { $0.uid == uid }) {
            return found
        }
        return masks.first
    }

    // MARK: - Top Header & Mode Switcher

    private func topHeader(layer: LayerInfo, maskCount: Int) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: layer.systemIcon)
                    .font(.system(size: 9.5))
                    .foregroundStyle(layer.accentColor)
                Text(layer.name)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("(\(maskCount))")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(AETheme.keyYellow)
                Spacer()

                // Undo / Redo inside Mask Workspace
                Button { Task { await engine.undo() } } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle((engine.snapshot?.canUndo ?? false) ? .white : AETheme.textSecondary.opacity(0.4))
                        .frame(width: 22, height: 20)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                }
                Button { Task { await engine.redo() } } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle((engine.snapshot?.canRedo ?? false) ? .white : AETheme.textSecondary.opacity(0.4))
                        .frame(width: 22, height: 20)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            // On-canvas edit mode toggle
            Button {
                maskState.isMaskEditMode.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: maskState.isMaskEditMode ? "checkmark.circle.fill" : "pencil.and.outline")
                        .font(.system(size: 10, weight: .bold))
                    Text(maskState.isMaskEditMode ? "التحرير على الشاشة: مفعل" : "تفعيل التحرير على الشاشة")
                        .font(.system(size: 10, weight: .bold))
                    Spacer()
                    Text(maskState.activeTool.arabicName)
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(0.85)
                }
                .foregroundStyle(maskState.isMaskEditMode ? .black : .white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    maskState.isMaskEditMode ? AETheme.keyYellow : Color.white.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 5)
                )
            }
        }
        .padding(6)
        .background(AETheme.panelDark)
    }

    private var subModePicker: some View {
        HStack(spacing: 3) {
            ForEach(SubMode.allCases) { mode in
                let active = subMode == mode
                Button {
                    subMode = mode
                    maskState.isMaskEditMode = true
                    if mode == .roto && !maskState.activeTool.isRotoTool {
                        maskState.activeTool = .rotoForeground
                    } else if mode == .masks && maskState.activeTool.isRotoTool {
                        maskState.activeTool = .pen
                    }
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 10, weight: active ? .bold : .medium))
                        .foregroundStyle(active ? .white : AETheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(active ? AETheme.blue.opacity(0.45) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(4)
        .background(AETheme.header)
    }

    // MARK: - Mask Creation & Editing Toolbar

    private func maskToolbarSection(layer: LayerInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("أدوات الرسم والتعديل")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(AETheme.textSecondary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(maskTools) { tool in
                    let active = maskState.isMaskEditMode && maskState.activeTool == tool
                    Button {
                        maskState.activeTool = tool
                        maskState.isMaskEditMode = true
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tool.systemIcon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tool.arabicName)
                                .font(.system(size: 8.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(active ? .black : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(active ? AETheme.keyYellow : AETheme.panelDark, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(active ? AETheme.keyYellow : AETheme.hairline, lineWidth: 0.8)
                        )
                    }
                }
            }

            // Quick fit-to-layer shape creation
            HStack(spacing: 5) {
                Button {
                    Task {
                        await engine.addShapeMask(shape: "rect", rect: nil, mode: "Add", label: "ماسك مستطيل")
                        maskState.isMaskEditMode = true
                        maskState.activeTool = .select
                        if let last = MaskEditorState.extractMasks(from: engine.snapshot).last {
                            maskState.selectedMaskUid = last.uid
                        }
                    }
                } label: {
                    Label("+ مستطيل كامل", systemImage: "rectangle.dashed")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(AETheme.blue.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
                }

                Button {
                    Task {
                        await engine.addShapeMask(shape: "ellipse", rect: nil, mode: "Add", label: "ماسك دائري")
                        maskState.isMaskEditMode = true
                        maskState.activeTool = .select
                        if let last = MaskEditorState.extractMasks(from: engine.snapshot).last {
                            maskState.selectedMaskUid = last.uid
                        }
                    }
                } label: {
                    Label("+ دائرة كاملة", systemImage: "circle.dashed")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(AETheme.blue.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(7)
        .background(AETheme.panelDark.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.hairline, lineWidth: 0.8))
    }

    // MARK: - Mask Hierarchy List

    private func maskHierarchySection(layer: LayerInfo, masks: [LayerMaskState], selectedUid: UInt64?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("قائمة الماسكات (\(masks.count))")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(AETheme.textSecondary)
                Spacer()
                if !masks.isEmpty {
                    Button(role: .destructive) {
                        Task {
                            await engine.removeAllMasks()
                            maskState.selectedMaskUid = nil
                            maskState.selectedVertexIndex = nil
                        }
                    } label: {
                        Text("حذف الكل")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.red.opacity(0.9))
                    }
                }
            }

            if masks.isEmpty {
                Text("لا توجد ماسكات على هذه الطبقة بعد. اختر أداة القلم أو المستطيل أو الدائرة أو الرسم الحر وارسم مباشرة على الشاشة.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AETheme.textSecondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(masks) { mask in
                    let isSelected = (mask.uid == selectedUid)
                    HStack(spacing: 5) {
                        // Color indicator
                        RoundedRectangle(cornerRadius: 2)
                            .fill(mask.swiftUIColor)
                            .frame(width: 4, height: 22)

                        // Visibility toggle
                        Button {
                            Task { await engine.toggleMaskEnabled(layerId: layer.id, maskUid: mask.uid, enabled: !mask.enabled) }
                        } label: {
                            Image(systemName: mask.enabled ? "eye.fill" : "eye.slash")
                                .font(.system(size: 10))
                                .foregroundStyle(mask.enabled ? .white : AETheme.textSecondary.opacity(0.5))
                        }

                        // Lock toggle
                        Button {
                            Task { await engine.toggleMaskLock(layerId: layer.id, maskUid: mask.uid, value: !mask.locked) }
                        } label: {
                            Image(systemName: mask.locked ? "lock.fill" : "lock.open")
                                .font(.system(size: 9.5))
                                .foregroundStyle(mask.locked ? AETheme.keyYellow : AETheme.textSecondary.opacity(0.6))
                        }

                        // Select mask
                        Button {
                            maskState.selectedMaskUid = mask.uid
                            maskState.selectedVertexIndex = nil
                            maskState.isMaskEditMode = true
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(mask.name)
                                        .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                        .foregroundStyle(mask.enabled ? .white : AETheme.textSecondary)
                                        .lineLimit(1)
                                    if mask.inverted {
                                        Text("معكوس")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 3)
                                            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                                    }
                                }
                                Text("\(mask.mode.rawValue) • \(mask.pathData.vertices.count) نقطة • \(mask.pathData.closed ? "مغلق" : "مفتوح")")
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(AETheme.textSecondary)
                            }
                            Spacer()
                        }

                        // Actions menu
                        Menu {
                            Button {
                                renameDraft = mask.name
                                renameTargetMask = mask
                            } label: { Label("إعادة تسمية", systemImage: "pencil") }
                            Button {
                                Task { await engine.duplicateMask(layerId: layer.id, maskUid: mask.uid) }
                            } label: { Label("تكرار الماسك", systemImage: "plus.square.on.square") }
                            Button {
                                Task { await engine.resetMask(layerId: layer.id, maskUid: mask.uid) }
                            } label: { Label("إعادة ضبط", systemImage: "arrow.counterclockwise") }
                            Divider()
                            Button(role: .destructive) {
                                Task {
                                    await engine.removeMask(layerId: layer.id, maskUid: mask.uid)
                                    if maskState.selectedMaskUid == mask.uid {
                                        maskState.selectedMaskUid = nil
                                        maskState.selectedVertexIndex = nil
                                    }
                                }
                            } label: { Label("حذف الماسك", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(AETheme.textSecondary)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(isSelected ? mask.swiftUIColor.opacity(0.14) : AETheme.panel, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(isSelected ? mask.swiftUIColor : AETheme.hairline, lineWidth: isSelected ? 1.2 : 0.6)
                    )
                }
            }
        }
        .padding(7)
        .background(AETheme.panelDark.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.hairline, lineWidth: 0.8))
    }

    // MARK: - Selected Mask Properties & Keyframes

    private func maskPropertiesSection(layer: LayerInfo, mask: LayerMaskState) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            // Header + Mode dropdown
            HStack {
                Circle().fill(mask.swiftUIColor).frame(width: 7, height: 7)
                Text("خصائص: \(mask.name)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Menu {
                    ForEach(MaskBlendMode.allCases) { m in
                        Button {
                            Task { await engine.setMaskMode(layerId: layer.id, maskUid: mask.uid, mode: m.rawValue) }
                        } label: {
                            if mask.mode == m {
                                Label(m.arabicLabel, systemImage: "checkmark")
                            } else {
                                Text(m.arabicLabel)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(mask.mode.arabicLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(AETheme.blue.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
                }
            }

            // Quick toggles: Invert, Close/Open, RotoBezier
            HStack(spacing: 4) {
                toggleChip("عكس (Invert)", active: mask.inverted, activeColor: .orange) {
                    Task { await engine.toggleMaskInvert(layerId: layer.id, maskUid: mask.uid, value: !mask.inverted) }
                }
                toggleChip(mask.pathData.closed ? "مغلق" : "مفتوح", active: mask.pathData.closed, activeColor: .green) {
                    Task { await engine.setMaskClosed(layerId: layer.id, maskUid: mask.uid, closed: !mask.pathData.closed) }
                }
                toggleChip("RotoBezier", active: mask.rotoBezier, activeColor: .purple) {
                    Task { await engine.toggleMaskRotoBezier(layerId: layer.id, maskUid: mask.uid, value: !mask.rotoBezier) }
                }
            }

            // Bezier Handle Mode (Corner / Smooth / Symmetric)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("مقابض Bezier")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AETheme.textSecondary)
                    Spacer()
                    if let vIdx = maskState.selectedVertexIndex, vIdx < mask.pathData.vertices.count {
                        Text("نقطة #\(vIdx + 1)")
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(AETheme.keyYellow)
                    }
                }
                HStack(spacing: 3) {
                    ForEach(MaskVertexKind.allCases) { kind in
                        let active = maskState.tangentEditMode == kind
                        Button {
                            maskState.tangentEditMode = kind
                            if let vIdx = maskState.selectedVertexIndex, !mask.locked, vIdx < mask.pathData.vertices.count {
                                let (inT, outT) = mask.pathData.convertedTangents(at: vIdx, to: kind)
                                Task {
                                    await engine.setMaskVertex(
                                        layerId: layer.id,
                                        maskUid: mask.uid,
                                        index: vIdx,
                                        inTangent: inT.array,
                                        outTangent: outT.array
                                    )
                                }
                            }
                        } label: {
                            Text(kind.arabicLabel)
                                .font(.system(size: 8.5, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                                .background(active ? AETheme.keyYellow : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }

            Divider().overlay(AETheme.hairline)

            // 1. Mask Path Keyframes
            HStack(spacing: 5) {
                keyframeStopwatch(
                    isAnimated: mask.isPathAnimated,
                    keyCount: mask.pathKeyCount,
                    onStopwatch: {
                        Task { await engine.togglePropertyAnimation(layerId: layer.id, path: mask.pathPropPath) }
                    },
                    onToggleKey: {
                        Task { await engine.toggleKeyframe(layerId: layer.id, path: mask.pathPropPath) }
                    }
                )
                Text("مسار الماسك (Path)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if mask.isPathAnimated {
                    Menu {
                        Button("Easy Ease (F9)") {
                            Task { await engine.applyInterpolation(layerId: layer.id, path: mask.pathPropPath, mode: "both") }
                        }
                        Button("خطي (Linear)") {
                            Task { await engine.applyInterpolation(layerId: layer.id, path: mask.pathPropPath, mode: "linear") }
                        }
                        Button("تثبيت (Hold)") {
                            Task { await engine.applyInterpolation(layerId: layer.id, path: mask.pathPropPath, mode: "hold") }
                        }
                    } label: {
                        Text("F9 ▾")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(AETheme.keyYellow)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(AETheme.keyYellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
            }

            // 2. Mask Feather (X / Y)
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    keyframeStopwatch(
                        isAnimated: mask.isFeatherAnimated,
                        keyCount: mask.featherKeyCount,
                        onStopwatch: {
                            Task { await engine.togglePropertyAnimation(layerId: layer.id, path: mask.featherPropPath) }
                        },
                        onToggleKey: {
                            Task { await engine.toggleKeyframe(layerId: layer.id, path: mask.featherPropPath) }
                        }
                    )
                    Text("تنعيم الحواف (Feather)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        linkFeatherXY.toggle()
                    } label: {
                        Image(systemName: linkFeatherXY ? "link" : "link.badge.plus")
                            .font(.system(size: 9))
                            .foregroundStyle(linkFeatherXY ? AETheme.blue : AETheme.textSecondary)
                    }
                    graphShortcutButton {
                        openMaskTrackInKeyframeEditor(
                            mask: mask,
                            paramName: "Feather",
                            paramPath: mask.featherPropPath,
                            minVal: 0,
                            maxVal: 250,
                            unit: "px",
                            currentVal: mask.featherX
                        )
                    }
                }
                HStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { min(250, max(0, mask.featherX)) },
                            set: { val in
                                let fy = linkFeatherXY ? val : mask.featherY
                                Task { await engine.setProperty(layerId: layer.id, path: mask.featherPropPath, value: [val, fy], merge: true) }
                            }
                        ),
                        in: 0...250
                    )
                    .tint(AETheme.blue)

                    AEDragNumber(value: mask.featherX, range: 0...500, step: 0.5, suffix: "px", decimals: 1) { val in
                        let fy = linkFeatherXY ? val : mask.featherY
                        Task { await engine.setProperty(layerId: layer.id, path: mask.featherPropPath, value: [val, fy], merge: true) }
                    }
                    if !linkFeatherXY {
                        AEDragNumber(value: mask.featherY, range: 0...500, step: 0.5, suffix: "Y", decimals: 1) { val in
                            Task { await engine.setProperty(layerId: layer.id, path: mask.featherPropPath, value: [mask.featherX, val], merge: true) }
                        }
                    }
                }
            }

            // 3. Mask Opacity
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    keyframeStopwatch(
                        isAnimated: mask.isOpacityAnimated,
                        keyCount: mask.opacityKeyCount,
                        onStopwatch: {
                            Task { await engine.togglePropertyAnimation(layerId: layer.id, path: mask.opacityPropPath) }
                        },
                        onToggleKey: {
                            Task { await engine.toggleKeyframe(layerId: layer.id, path: mask.opacityPropPath) }
                        }
                    )
                    Text("الشفافية (Opacity)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    graphShortcutButton {
                        openMaskTrackInKeyframeEditor(
                            mask: mask,
                            paramName: "Opacity",
                            paramPath: mask.opacityPropPath,
                            minVal: 0,
                            maxVal: 100,
                            unit: "%",
                            currentVal: mask.opacity
                        )
                    }
                }
                HStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { min(100, max(0, mask.opacity)) },
                            set: { val in
                                Task { await engine.setProperty(layerId: layer.id, path: mask.opacityPropPath, value: val, merge: true) }
                            }
                        ),
                        in: 0...100
                    )
                    .tint(AETheme.blue)

                    AEDragNumber(value: mask.opacity, range: 0...100, step: 1.0, suffix: "%", decimals: 0) { val in
                        Task { await engine.setProperty(layerId: layer.id, path: mask.opacityPropPath, value: val, merge: true) }
                    }
                }
            }

            // 4. Mask Expansion
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    keyframeStopwatch(
                        isAnimated: mask.isExpansionAnimated,
                        keyCount: mask.expansionKeyCount,
                        onStopwatch: {
                            Task { await engine.togglePropertyAnimation(layerId: layer.id, path: mask.expansionPropPath) }
                        },
                        onToggleKey: {
                            Task { await engine.toggleKeyframe(layerId: layer.id, path: mask.expansionPropPath) }
                        }
                    )
                    Text("التوسيع (Expansion)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    graphShortcutButton {
                        openMaskTrackInKeyframeEditor(
                            mask: mask,
                            paramName: "Expansion",
                            paramPath: mask.expansionPropPath,
                            minVal: -200,
                            maxVal: 200,
                            unit: "px",
                            currentVal: mask.expansion
                        )
                    }
                }
                HStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { min(200, max(-200, mask.expansion)) },
                            set: { val in
                                Task { await engine.setProperty(layerId: layer.id, path: mask.expansionPropPath, value: val, merge: true) }
                            }
                        ),
                        in: -200...200
                    )
                    .tint(AETheme.blue)

                    AEDragNumber(value: mask.expansion, range: -500...500, step: 0.5, suffix: "px", decimals: 1) { val in
                        Task { await engine.setProperty(layerId: layer.id, path: mask.expansionPropPath, value: val, merge: true) }
                    }
                }
            }
        }
        .padding(7)
        .background(AETheme.panelDark.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.hairline, lineWidth: 0.8))
    }

    // MARK: - Phase A: Auto Roto Tracking & Advanced Edge Refinement Section

    private func rotoBrushSection(layer: LayerInfo) -> some View {
        let layerType = layer.type.lowercased()
        let isSupportedLayer = (layerType == "footage" || layerType == "solid" || layerType == "precomp" || layerType == "composition" || layerType == "av" || layerType == "video" || layerType == "image")
        let summary = autoTracker.confidenceSummary
        let fps = max(1.0, engine.activeComp?.frameRate ?? 30.0)
        let curFrame = Int(floor((engine.currentTime - layer.start) * fps + 1e-4))
        let curMetrics = autoTracker.metrics(for: curFrame)

        return VStack(alignment: .leading, spacing: 8) {
            // Engine status & Apple Vision Neural Engine banner
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text("التتبع التلقائي عبر Apple Vision (\(autoTracker.lastEngineBackend))")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                    Text("اضغط على العنصر في المعاينة لعزله تلقائياً، ثم تتبّعه للأمام أو الخلف مع تصحيح يدوي بأي فريم.")
                        .font(.system(size: 8.5))
                        .foregroundStyle(AETheme.textSecondary)
                }
            }
            .padding(6)
            .background(Color.cyan.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))

            if !isSupportedLayer {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("التتبع التلقائي والروتو يعمل على طبقات الفيديو والصور والألوان والمشاهد فقط.")
                        .font(.system(size: 8.8))
                        .foregroundStyle(.orange)
                }
                .padding(6)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            }

            // Primary Tools: Vision Auto Select + FG + BG + Refine Edge
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 2), spacing: 4) {
                rotoBrushButton(.autoRotoSelect, title: "تحديد تلقائي (Vision)", tint: .purple)
                rotoBrushButton(.rotoRefineEdge, title: "تنعيم الحواف/الشعر", tint: .cyan)
                rotoBrushButton(.rotoForeground, title: "فرشاة المقدمة (+)", tint: .green)
                rotoBrushButton(.rotoBackground, title: "فرشاة الخلفية (-)", tint: .red)
            }

            // Tracking Accuracy / Quality + Frame Span
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("دقة التتبع وجودة المعالجة")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AETheme.textSecondary)
                    Spacer()
                    Text("المدى: ±\(autoTracker.frameSpanRadius) فريم")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(AETheme.blue)
                }
                HStack(spacing: 3) {
                    ForEach(AutoRotoQuality.allCases) { q in
                        let active = autoTracker.quality == q
                        Button {
                            autoTracker.quality = q
                            Task { await autoTracker.applyEdgeRefinementToEngine(engine: engine, layerId: layer.id) }
                        } label: {
                            Text(q.arabicLabel)
                                .font(.system(size: 8.8, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(active ? Color.cyan : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                HStack(spacing: 4) {
                    ForEach([15, 30, 60], id: \.self) { radius in
                        let active = autoTracker.frameSpanRadius == radius
                        Button {
                            autoTracker.frameSpanRadius = radius
                        } label: {
                            Text("±\(radius)f")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(active ? .black : AETheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                                .background(active ? AETheme.keyYellow : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }

            // Progress Bar or Temporal Tracking Actions (Forward / Both / Backward / Full Layer)
            if autoTracker.isTracking {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(autoTracker.progressLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .lineLimit(1)
                        Spacer()
                        Button("إيقاف") {
                            autoTracker.cancelTracking()
                        }
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.red)
                    }
                    ProgressView(value: autoTracker.progress)
                        .tint(.cyan)
                }
                .padding(6)
                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 5))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("التتبع عبر الفريمات (Temporal Tracking)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(AETheme.textSecondary)

                    HStack(spacing: 4) {
                        Button {
                            autoTracker.trackAcrossFrames(engine: engine, layerId: layer.id, direction: .backward)
                        } label: {
                            Label("للخلف", systemImage: "backward.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(AETheme.blue.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
                        }

                        Button {
                            autoTracker.trackAcrossFrames(engine: engine, layerId: layer.id, direction: .bidirectional)
                        } label: {
                            Label("تتبع تلقائي", systemImage: "arrow.left.and.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(AETheme.blue, in: RoundedRectangle(cornerRadius: 5))
                        }

                        Button {
                            autoTracker.trackAcrossFrames(engine: engine, layerId: layer.id, direction: .forward)
                        } label: {
                            Label("للأمام", systemImage: "forward.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(AETheme.blue.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }

                    Button {
                        autoTracker.trackAcrossFrames(engine: engine, layerId: layer.id, direction: .bidirectional, fullLayer: true)
                    } label: {
                        Label("تتبع كامل مدة الطبقة مع حفظ التصحيحات", systemImage: "film.stack")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(Color.purple.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }

            // Tracking Confidence Telemetry & Lost-Tracking Warnings
            if summary.totalFrames > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("دقة التتبع (Confidence)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(AETheme.textSecondary)
                        Spacer()
                        let avgPct = Int((summary.averageConfidence * 100).rounded())
                        Text("المتوسط \(avgPct)% • \(summary.totalFrames) فريم")
                            .font(.system(size: 8.8, weight: .bold, design: .monospaced))
                            .foregroundStyle(avgPct >= 70 ? .green : (avgPct >= 45 ? .orange : .red))
                    }

                    if let cm = curMetrics {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(cm.isOccluded ? Color.red : (cm.confidence < 0.45 ? Color.orange : Color.green))
                                .frame(width: 6, height: 6)
                            Text("فريم \(curFrame): \(cm.isOccluded ? "مخفي/مفقود" : "\(Int(cm.confidence * 100))%")")
                                .font(.system(size: 8.8, design: .monospaced))
                                .foregroundStyle(.white)
                            if cm.isUserCorrected {
                                Text("مصحّح يدوياً ✓")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.cyan)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.cyan.opacity(0.18), in: Capsule())
                            }
                            Spacer()
                        }
                    }

                    if summary.hasLostTrackingWarning {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.orange)
                                Text("تحذير فقدان/ضعف التتبع في \(summary.warningFrames.count) فريم — اضغط للقفز والتصحيح:")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 4) {
                                    ForEach(summary.warningFrames.prefix(12), id: \.self) { wf in
                                        Button {
                                            let targetTime = layer.start + Double(wf) / fps
                                            Task { await engine.seek(to: targetTime) }
                                        } label: {
                                            Text("F\(wf)")
                                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                                .foregroundStyle(.black)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.orange, in: RoundedRectangle(cornerRadius: 3))
                                        }
                                    }
                                }
                            }
                        }
                        .padding(5)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(6)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 5))
            }

            Divider().overlay(AETheme.hairline)

            // Advanced Edge Refinement (Hair / Feather / Reduce Chatter / Color Decontamination)
            DisclosureGroup(isExpanded: $showEdgeRefinement) {
                VStack(alignment: .leading, spacing: 5) {
                    edgeSliderRow(
                        title: "تنعيم الحواف (Feather)",
                        value: $autoTracker.edgeSettings.feather,
                        range: 0...40,
                        suffix: "px",
                        layerId: layer.id
                    )
                    edgeSliderRow(
                        title: "إزاحة الحافة (Shift Edge)",
                        value: $autoTracker.edgeSettings.shiftEdge,
                        range: -50...50,
                        suffix: "%",
                        layerId: layer.id
                    )
                    edgeSliderRow(
                        title: "تثبيت الحواف (Reduce Chatter)",
                        value: $autoTracker.edgeSettings.reduceChatter,
                        range: 0...100,
                        suffix: "%",
                        layerId: layer.id
                    )
                    edgeSliderRow(
                        title: "تفاصيل الشعر (Refine Smooth)",
                        value: $autoTracker.edgeSettings.refineSmooth,
                        range: 0...10,
                        suffix: "px",
                        layerId: layer.id
                    )
                    Toggle(isOn: Binding(
                        get: { autoTracker.edgeSettings.decontaminateColors },
                        set: { v in
                            autoTracker.edgeSettings.decontaminateColors = v
                            Task { await autoTracker.applyEdgeRefinementToEngine(engine: engine, layerId: layer.id) }
                        }
                    )) {
                        Text("إزالة هالات الخلفية (Decontaminate)")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .tint(.cyan)

                    if autoTracker.edgeSettings.decontaminateColors {
                        edgeSliderRow(
                            title: "قوة إزالة الهالة",
                            value: $autoTracker.edgeSettings.decontaminationAmount,
                            range: 0...100,
                            suffix: "%",
                            layerId: layer.id
                        )
                        edgeSliderRow(
                            title: "نطاق إزالة الهالة",
                            value: $autoTracker.edgeSettings.decontaminationRadius,
                            range: 0...20,
                            suffix: "px",
                            layerId: layer.id
                        )
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("تحسين الحواف والشعر وإزالة الهالات")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
            }

            Divider().overlay(AETheme.hairline)

            // Brush Sizes & View Mode
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("حجم فرشاة التصحيح")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(maskState.roto.brushDiameter)) px")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(AETheme.blue)
                }
                Slider(
                    value: Binding(
                        get: { maskState.roto.brushDiameter },
                        set: { val in
                            maskState.roto.brushDiameter = val
                            Task { await engine.setRotoOptions(diameter: val) }
                        }
                    ),
                    in: 4...150
                )
                .tint(.green)

                HStack {
                    Text("عرض المعاينة")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Menu {
                        ForEach(RotoViewMode.allCases) { vm in
                            Button {
                                maskState.roto.viewMode = vm
                                Task { await engine.setRotoOptions(view: vm.rawValue) }
                            } label: {
                                if maskState.roto.viewMode == vm {
                                    Label(vm.arabicLabel, systemImage: "checkmark")
                                } else {
                                    Text(vm.arabicLabel)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(maskState.roto.viewMode.arabicLabel)
                                .font(.system(size: 9, weight: .semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 7.5))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }

            // Freeze / Clear Frame / Reset All
            HStack(spacing: 5) {
                Button {
                    let targetFreeze = !maskState.roto.isFrozen
                    Task {
                        await engine.setRotoFrozen(layerId: layer.id, frozen: targetFreeze)
                        maskState.syncRotoStatus(from: engine.snapshot)
                    }
                } label: {
                    Label(maskState.roto.isFrozen ? "فك التجميد" : "تجميد (Freeze)", systemImage: "snowflake")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(maskState.roto.isFrozen ? .black : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(maskState.roto.isFrozen ? Color.cyan : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                }

                Button {
                    Task {
                        await engine.clearRotoStrokes(layerId: layer.id, frame: max(0, curFrame))
                        autoTracker.userCorrections.removeValue(forKey: curFrame)
                        maskState.syncRotoStatus(from: engine.snapshot)
                    }
                } label: {
                    Text("مسح الفريم")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                }

                Button(role: .destructive) {
                    Task {
                        await engine.clearRotoStrokes(layerId: layer.id, frame: nil)
                        autoTracker.resetTrackingState(for: layer.id)
                        maskState.syncRotoStatus(from: engine.snapshot)
                    }
                } label: {
                    Text("إعادة ضبط")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                }
            }
        }
        .padding(7)
        .background(AETheme.panelDark.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.hairline, lineWidth: 0.8))
        .task(id: layer.id) {
            await autoTracker.syncFromEngine(engine: engine, layerId: layer.id)
        }
    }

    private func edgeSliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        suffix: String,
        layerId: UInt64
    ) -> some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                    .font(.system(size: 8.8, weight: .medium))
                    .foregroundStyle(AETheme.textPrimary)
                Spacer()
                Text(String(format: "%.1f%@", value.wrappedValue, suffix))
                    .font(.system(size: 8.8, design: .monospaced))
                    .foregroundStyle(AETheme.blue)
            }
            Slider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { v in
                        value.wrappedValue = v
                        Task { await autoTracker.applyEdgeRefinementToEngine(engine: engine, layerId: layerId) }
                    }
                ),
                in: range
            )
            .tint(AETheme.blue)
        }
    }

    // MARK: - Reusable Sub-Controls

    private func rotoBrushButton(_ tool: MaskToolMode, title: String, tint: Color) -> some View {
        let active = maskState.isMaskEditMode && maskState.activeTool == tool
        return Button {
            maskState.activeTool = tool
            maskState.isMaskEditMode = true
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tool.systemIcon)
                    .font(.system(size: 12, weight: .bold))
                Text(title)
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? .black : tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? tint : tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(tint.opacity(0.65), lineWidth: 0.9))
        }
    }

    private func toggleChip(_ title: String, active: Bool, activeColor: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(active ? .black : .white.opacity(0.82))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(active ? activeColor : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private func keyframeStopwatch(
        isAnimated: Bool,
        keyCount: Int,
        onStopwatch: @escaping () -> Void,
        onToggleKey: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 3) {
            Button(action: onStopwatch) {
                Image(systemName: isAnimated ? "stopwatch.fill" : "stopwatch")
                    .font(.system(size: 10.5))
                    .foregroundStyle(isAnimated ? AETheme.blue : AETheme.textSecondary)
            }
            Button(action: onToggleKey) {
                Image(systemName: isAnimated ? "diamond.fill" : "diamond")
                    .font(.system(size: 9.5))
                    .foregroundStyle(keyCount > 0 ? AETheme.keyYellow : AETheme.textSecondary)
            }
            if keyCount > 0 {
                Text("\(keyCount)")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(AETheme.keyYellow)
            }
        }
    }

    private func graphShortcutButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(AETheme.keyYellow)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(AETheme.keyYellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
        }
    }

    private func openMaskTrackInKeyframeEditor(
        mask: LayerMaskState,
        paramName: String,
        paramPath: String,
        minVal: Double,
        maxVal: Double,
        unit: String,
        currentVal: Double
    ) {
        let track = EffectParameterTrack(
            effectUid: mask.uid,
            effectName: mask.name,
            paramName: paramName,
            paramPath: paramPath,
            minValue: minVal,
            maxValue: maxVal,
            dragStep: max(0.5, (maxVal - minVal) / 200.0),
            unitSuffix: unit,
            baseValue: currentVal,
            keyframes: [],
            isVisibleInGraph: true,
            isMuted: false,
            colorIndex: 4
        )
        onOpenInKeyframeEditor?(track)
    }
}
