import SwiftUI

/// Dedicated, completely isolated Animation / Keyframes Workspace inspired by
/// Adobe After Effects and DaVinci Resolve.
///
/// Coexists safely alongside the existing Frame Timeline (`AETimelineView`) via
/// the non-breaking `EffectCraftKeyframeAdapter` without modifying or overwriting
/// frame timeline state or `.ecproj` project files.
struct KeyframeWorkspaceView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var controller: KeyframeTimelineController
    @Environment(\.dismiss) private var dismiss

    @State private var adapter: EffectCraftKeyframeAdapter?

    var body: some View {
        GeometryReader { geo in
            let topBarHeight: CGFloat = 36
            let bodyHeight = max(220, geo.size.height - topBarHeight)
            let upperRatio: CGFloat = controller.workspaceMode == .graphOnly ? 0.34 : 0.44
            let upperHeight = bodyHeight * upperRatio
            let lowerHeight = bodyHeight - upperHeight - 2

            ZStack(alignment: .top) {
                Color(red: 0.055, green: 0.06, blue: 0.072).ignoresSafeArea()

                VStack(spacing: 0) {
                    workspaceTopBar
                        .frame(height: topBarHeight)

                    Rectangle().fill(Color.black.opacity(0.85)).frame(height: 1)

                    // UPPER ROW: Live Metal Preview + Frame-Accurate Transport | Active Keyframe & Multi-Property Inspector
                    HStack(spacing: 2) {
                        previewAndTransportPanel
                            .frame(maxWidth: .infinity)

                        keyframeInspectorPanel
                            .frame(width: max(220, min(geo.size.width * 0.32, 300)))
                    }
                    .frame(height: upperHeight)

                    Rectangle().fill(Color.black.opacity(0.85)).frame(height: 2)

                    // LOWER ROW: Dope Sheet Timeline / Bezier Graph Editor / Split View
                    lowerEditorArea(totalWidth: geo.size.width)
                        .frame(height: lowerHeight)
                }

                // Floating Status Toast
                if let banner = controller.statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "diamond.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(AETheme.keyYellow)
                        Text(banner)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                        Button {
                            controller.statusBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.85), in: Capsule())
                    .overlay(Capsule().stroke(AETheme.keyYellow.opacity(0.5), lineWidth: 1))
                    .padding(.top, 40)
                }
            }
        }
        .onAppear {
            let bridge = EffectCraftKeyframeAdapter(engine: engine)
            self.adapter = bridge
            controller.attach(bridge: bridge)
        }
        .onDisappear {
            controller.stopPlayback()
            controller.persistSidecar()
        }
    }

    // MARK: - Top Studio Header Bar (Resolve / After Effects Style)

    private var workspaceTopBar: some View {
        let hasSel = !controller.selectedKeyframeIds.isEmpty

        return HStack(spacing: 6) {
            // Exit back to Frame Studio without touching Frame Timeline state
            Button {
                controller.stopPlayback()
                controller.persistSidecar()
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                    Text("العودة للمونتاج")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
            }

            // Layer Switcher Pill
            Menu {
                ForEach(controller.layers) { layer in
                    Button {
                        controller.selectLayer(layer.id)
                    } label: {
                        if controller.selectedLayerId == layer.id {
                            Label("#\(layer.index) \(layer.name)", systemImage: "checkmark")
                        } else {
                            Text("#\(layer.index) \(layer.name)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.keyYellow)
                    Text(controller.activeDocument?.layerName ?? "اختر طبقة")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5))
                        .foregroundStyle(AETheme.textSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(AETheme.keyYellow.opacity(0.4), lineWidth: 0.7))
            }

            // Scrollable Keyframe Editing Actions + Independent Undo/Redo
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    // Independent Undo / Redo
                    studioIconButton(
                        "arrow.uturn.backward",
                        tint: controller.canUndo ? .white : .white.opacity(0.25),
                        disabled: !controller.canUndo
                    ) {
                        controller.undo()
                    }
                    studioIconButton(
                        "arrow.uturn.forward",
                        tint: controller.canRedo ? .white : .white.opacity(0.25),
                        disabled: !controller.canRedo
                    ) {
                        controller.redo()
                    }

                    Divider().frame(height: 16).overlay(Color.white.opacity(0.12))

                    // Add Keyframes for all visible channels
                    studioActionButton("+ كي فريم الكل", icon: "diamond.fill", tint: AETheme.keyYellow) {
                        controller.addKeyframesForAllVisibleTracks()
                    }

                    // Copy / Paste / Duplicate / Select All / Delete
                    studioActionButton("نسخ", icon: "doc.on.doc", tint: hasSel ? AETheme.blue : .gray, disabled: !hasSel) {
                        controller.copySelectedKeyframes()
                    }
                    studioActionButton("لصق", icon: "doc.on.clipboard", tint: controller.hasClipboard ? .cyan : .gray, disabled: !controller.hasClipboard) {
                        _ = controller.pasteKeyframesAtPlayhead()
                    }
                    studioActionButton("تكرار", icon: "plus.square.on.square", tint: hasSel ? .mint : .gray, disabled: !hasSel) {
                        _ = controller.duplicateSelectedKeyframes(offsetFrames: 6)
                    }
                    studioActionButton("الكل", icon: "checklist", tint: .white) {
                        controller.selectAllKeyframes()
                    }
                    studioActionButton("حذف", icon: "trash", tint: hasSel ? .red : .gray, disabled: !hasSel) {
                        controller.deleteSelectedKeyframes()
                    }
                }
            }

            // View Mode Switcher (Split / Timeline / Graph)
            HStack(spacing: 2) {
                ForEach(KeyframeWorkspaceMode.allCases) { mode in
                    let active = controller.workspaceMode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            controller.workspaceMode = mode
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .black : AETheme.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(active ? Color(red: 0.18, green: 0.92, blue: 0.78) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            .padding(2)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))

            // Explicit Bake to Engine button (for final Render Queue video export)
            Button {
                Task { await controller.bakeActiveLayerToEngine() }
            } label: {
                HStack(spacing: 3) {
                    if controller.isBaking {
                        ProgressView()
                            .scaleEffect(0.6)
                            .tint(.white)
                    } else {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 10))
                    }
                    Text("مزامنة للتصدير")
                        .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(AETheme.blue, in: RoundedRectangle(cornerRadius: 4))
            }
            .disabled(controller.isBaking)
        }
        .padding(.horizontal, 8)
        .background(Color(red: 0.11, green: 0.12, blue: 0.145))
    }

    // MARK: - Upper Left: Real-Time Metal Preview + Frame-Accurate Transport

    private var previewAndTransportPanel: some View {
        VStack(spacing: 0) {
            ViewportCanvasView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Color.black.opacity(0.8))

            // Frame-Accurate Transport Strip (Resolve / AE Style)
            HStack(spacing: 8) {
                // Timecode + Exact Frame Index HUD
                HStack(spacing: 5) {
                    Text(controller.formattedTimecode)
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.18, green: 0.78, blue: 0.98))
                    Text("F\(controller.currentFrame)/\(controller.totalFrames)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AETheme.keyYellow)
                    Text(String(format: "%.0ffps", controller.fps))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(AETheme.textSecondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))

                Spacer()

                // Frame-Accurate Playback Controls (LTR order)
                HStack(spacing: 10) {
                    transportButton("backward.end.fill") { controller.jumpToStart() }
                    transportButton("chevron.left.to.line", tint: AETheme.keyYellow) { controller.jumpToPreviousKeyframe() }
                    transportButton("backward.frame.fill") { controller.stepFrames(-1) }

                    Button {
                        controller.togglePlayback()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(controller.isPlaying ? .black : .white)
                            .frame(width: 28, height: 22)
                            .background(controller.isPlaying ? Color(red: 0.18, green: 0.92, blue: 0.78) : AETheme.blue, in: RoundedRectangle(cornerRadius: 4))
                    }

                    transportButton("forward.frame.fill") { controller.stepFrames(1) }
                    transportButton("chevron.right.to.line", tint: AETheme.keyYellow) { controller.jumpToNextKeyframe() }
                    transportButton("forward.end.fill") { controller.jumpToEnd() }
                }
                .environment(\.layoutDirection, .leftToRight)

                Spacer()

                // Snap-to-Frame & Loop Toggles
                HStack(spacing: 5) {
                    Button {
                        controller.snapToFrame.toggle()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "dot.scope")
                                .font(.system(size: 9))
                            Text("Snap")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(controller.snapToFrame ? .black : AETheme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(controller.snapToFrame ? Color(red: 0.18, green: 0.78, blue: 0.98) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }

                    Button {
                        controller.loopPlayback.toggle()
                    } label: {
                        Image(systemName: "repeat")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(controller.loopPlayback ? Color(red: 0.18, green: 0.92, blue: 0.78) : AETheme.textSecondary)
                            .frame(width: 24, height: 20)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(red: 0.11, green: 0.12, blue: 0.145))
        }
        .background(Color(red: 0.06, green: 0.065, blue: 0.08))
        .overlay(Rectangle().stroke(Color.black.opacity(0.75), lineWidth: 1))
    }

    // MARK: - Upper Right: Active Keyframe & Multi-Property Inspector

    private var keyframeInspectorPanel: some View {
        let selectedPairs = controller.selectedKeyframes
        let selectedFxPairs = controller.selectedEffectKeyframes
        let totalSelected = selectedPairs.count + selectedFxPairs.count
        let evaluated = controller.activeEvaluatedTransform

        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10))
                    .foregroundStyle(AETheme.keyYellow)
                Text(totalSelected == 0 ? "خصائص الحركة والتأثيرات" : "تفاصيل الكي فريم (\(totalSelected))")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(red: 0.12, green: 0.13, blue: 0.155))

            Divider().overlay(Color.black.opacity(0.75))

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // Selected Keyframe Detail Editor (Transform or Effect Parameter)
                    if let first = selectedPairs.first {
                        selectedKeyframeCard(property: first.property, keyframe: first.keyframe, totalSelected: totalSelected)
                    } else if let firstFx = selectedFxPairs.first {
                        selectedEffectKeyframeCard(track: firstFx.track, keyframe: firstFx.keyframe, totalSelected: totalSelected)
                    }

                    // Live Multi-Property Quick Controls (all 6 independent channels)
                    if let evaluated {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("القيم الحية عند الفريم \(controller.currentFrame)")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(AETheme.textSecondary)

                            ForEach(AnimatableProperty.allCases) { prop in
                                let c = prop.rgbColor
                                let tint = Color(red: c.0, green: c.1, blue: c.2)
                                let val = evaluated.value(for: prop)
                                let hasKey = controller.keyframeAtPlayhead(for: prop) != nil

                                HStack(spacing: 6) {
                                    Circle().fill(tint).frame(width: 6, height: 6)
                                    Text(prop.displayName)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                    Spacer()
                                    AEDragNumber(
                                        value: val,
                                        range: prop.valueRange,
                                        step: prop.dragStep,
                                        suffix: prop.unitSuffix,
                                        decimals: 1
                                    ) { newV in
                                        controller.setLiveValue(for: prop, value: newV)
                                    }
                                    .environment(\.layoutDirection, .leftToRight)

                                    Button {
                                        controller.toggleKeyframeAtPlayhead(for: prop)
                                    } label: {
                                        Image(systemName: hasKey ? "diamond.fill" : "diamond")
                                            .font(.system(size: 10))
                                            .foregroundStyle(hasKey ? AETheme.keyYellow : AETheme.textSecondary)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                            }
                        }
                    }
                }
                .padding(7)
            }
        }
        .background(Color(red: 0.085, green: 0.092, blue: 0.11))
        .overlay(Rectangle().stroke(Color.black.opacity(0.75), lineWidth: 1))
    }

    private func selectedKeyframeCard(property: AnimatableProperty, keyframe: TimelineKeyframe, totalSelected: Int) -> some View {
        let frameNum = KeyframeCurveEvaluator.frameIndex(for: keyframe.time, fps: controller.fps)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(totalSelected > 1 ? "محدد: \(totalSelected) كي فريم" : "\(property.displayName) · F\(frameNum)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AETheme.keyYellow)
                Spacer()
                Text(keyframe.interpolation.shortEnglishLabel)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
            }

            if totalSelected == 1 {
                HStack(spacing: 8) {
                    Text("الزمن:")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(
                        value: keyframe.time,
                        range: 0...controller.duration,
                        step: 1.0 / max(1.0, controller.fps),
                        suffix: "s",
                        decimals: 2
                    ) { newT in
                        controller.setKeyframePosition(id: keyframe.id, property: property, time: newT)
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Spacer()

                    Text("القيمة:")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(
                        value: keyframe.value,
                        range: property.valueRange,
                        step: property.dragStep,
                        suffix: property.unitSuffix,
                        decimals: 1
                    ) { newV in
                        controller.setKeyframePosition(id: keyframe.id, property: property, time: keyframe.time, value: newV)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }

                // Editable Numeric Bezier Influence Controls (Out & In)
                HStack(spacing: 6) {
                    Text("Out X:")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(AETheme.keyYellow)
                    AEDragNumber(value: keyframe.outTangent.dx * 100, range: 2...98, step: 1, suffix: "%", decimals: 0) { pct in
                        controller.updateBezierHandles(
                            keyframeId: keyframe.id,
                            property: property,
                            outTangent: BezierTangent(dx: pct / 100.0, dy: keyframe.outTangent.dy)
                        )
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Spacer()

                    Text("In X:")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                    AEDragNumber(value: keyframe.inTangent.dx * 100, range: 2...98, step: 1, suffix: "%", decimals: 0) { pct in
                        controller.updateBezierHandles(
                            keyframeId: keyframe.id,
                            property: property,
                            inTangent: BezierTangent(dx: pct / 100.0, dy: keyframe.inTangent.dy)
                        )
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AETheme.keyYellow.opacity(0.35), lineWidth: 0.8))
    }

    private func selectedEffectKeyframeCard(track: EffectParameterTrack, keyframe: TimelineKeyframe, totalSelected: Int) -> some View {
        let frameNum = KeyframeCurveEvaluator.frameIndex(for: keyframe.time, fps: controller.fps)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(totalSelected > 1 ? "محدد: \(totalSelected) كي فريم" : "\(track.displayName) · F\(frameNum)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.99, green: 0.56, blue: 0.24))
                    .lineLimit(1)
                Spacer()
                Text(keyframe.interpolation.shortEnglishLabel)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
            }

            if totalSelected == 1 {
                HStack(spacing: 8) {
                    Text("الزمن:")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(
                        value: keyframe.time,
                        range: 0...controller.duration,
                        step: 1.0 / max(1.0, controller.fps),
                        suffix: "s",
                        decimals: 2
                    ) { newT in
                        controller.setEffectKeyframePosition(id: keyframe.id, paramPath: track.paramPath, time: newT)
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Spacer()

                    Text("القيمة:")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                    AEDragNumber(
                        value: keyframe.value,
                        range: track.valueRange,
                        step: track.dragStep,
                        suffix: track.unitSuffix,
                        decimals: 1
                    ) { newV in
                        controller.setEffectKeyframePosition(id: keyframe.id, paramPath: track.paramPath, time: keyframe.time, value: newV)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }

                HStack(spacing: 6) {
                    Text("Out X:")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(AETheme.keyYellow)
                    AEDragNumber(value: keyframe.outTangent.dx * 100, range: 2...98, step: 1, suffix: "%", decimals: 0) { pct in
                        controller.updateEffectBezierHandles(
                            keyframeId: keyframe.id,
                            paramPath: track.paramPath,
                            outTangent: BezierTangent(dx: pct / 100.0, dy: keyframe.outTangent.dy)
                        )
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Spacer()

                    Text("In X:")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                    AEDragNumber(value: keyframe.inTangent.dx * 100, range: 2...98, step: 1, suffix: "%", decimals: 0) { pct in
                        controller.updateEffectBezierHandles(
                            keyframeId: keyframe.id,
                            paramPath: track.paramPath,
                            inTangent: BezierTangent(dx: pct / 100.0, dy: keyframe.inTangent.dy)
                        )
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.orange.opacity(0.45), lineWidth: 0.8))
    }

    // MARK: - Lower Area (Split Dope Sheet + Bezier Graph Editor)

    @ViewBuilder
    private func lowerEditorArea(totalWidth: CGFloat) -> some View {
        switch controller.workspaceMode {
        case .split:
            HStack(spacing: 2) {
                KeyframeDopeSheetView(controller: controller)
                    .frame(width: totalWidth * 0.54)
                KeyframeGraphEditorView(controller: controller)
                    .frame(maxWidth: .infinity)
            }
        case .timelineOnly:
            KeyframeDopeSheetView(controller: controller)
        case .graphOnly:
            KeyframeGraphEditorView(controller: controller)
        }
    }

    // MARK: - Reusable Studio Buttons

    private func transportButton(_ icon: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
        }
    }

    private func studioIconButton(_ icon: String, tint: Color, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 22)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
        }
        .disabled(disabled)
    }

    private func studioActionButton(
        _ title: String,
        icon: String,
        tint: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(disabled ? .white.opacity(0.35) : .white)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(tint.opacity(disabled ? 0.08 : 0.25), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(tint.opacity(disabled ? 0.15 : 0.5), lineWidth: 0.7))
        }
        .disabled(disabled)
    }
}
