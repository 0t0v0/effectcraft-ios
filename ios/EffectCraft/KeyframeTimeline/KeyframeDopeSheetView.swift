import SwiftUI

/// Dedicated horizontal Dope Sheet timeline for the Advanced Keyframe Editor.
/// Features frame-accurate scrubbing, draggable playhead, independent channels for
/// Position X/Y, Scale X/Y, Rotation, and Opacity, diamond keyframe markers, direct
/// drag-to-move keyframes, and zoomable/scrollable tracks.
struct KeyframeDopeSheetView: View {
    @ObservedObject var controller: KeyframeTimelineController

    @State private var draggingKeyframeId: UUID?
    @State private var dragStartTime: Double = 0
    @State private var dragStartSelectedTimes: [UUID: (AnimatableProperty, Double)] = [:]
    @State private var pinchBaseZoom: Double?

    private let trackHeight: CGFloat = 30
    private let headerHeight: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let leftColumnWidth = max(175, min(geo.size.width * 0.34, 235))
            let rightViewportWidth = max(140, geo.size.width - leftColumnWidth - 2)
            let pps = CGFloat(controller.pixelsPerSecond)
            let trackWidth = max(rightViewportWidth, CGFloat(controller.duration) * pps + 48)
            let ctiX = CGFloat(min(max(0, controller.currentTime), controller.duration)) * pps
            let fxCount = controller.activeDocument?.effectTracks.count ?? 0
            let totalTracksHeight = CGFloat(AnimatableProperty.allCases.count + fxCount) * (trackHeight + 1)

            VStack(spacing: 0) {
                dopeSheetToolbar(viewportWidth: Double(rightViewportWidth))
                Divider().overlay(Color.black.opacity(0.7))

                if let doc = controller.activeDocument {
                    ScrollView(.vertical, showsIndicators: true) {
                        HStack(alignment: .top, spacing: 0) {
                            // LEFT STICKY TRACK HEADERS (Transform + Applied Effect Parameters)
                            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Section {
                                    ForEach(doc.orderedTracks) { track in
                                        trackHeaderRow(track: track)
                                            .frame(height: trackHeight)
                                        Divider().overlay(Color.white.opacity(0.07))
                                    }
                                    ForEach(doc.effectTracks) { fxTrack in
                                        effectTrackHeaderRow(track: fxTrack)
                                            .frame(height: trackHeight)
                                        Divider().overlay(Color.white.opacity(0.07))
                                    }
                                } header: {
                                    VStack(spacing: 0) {
                                        HStack(spacing: 6) {
                                            Text("المسار / الخاصية")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(AETheme.textSecondary)
                                            Spacer()
                                            Text("القيمة")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(AETheme.textSecondary)
                                        }
                                        .padding(.horizontal, 8)
                                        .frame(height: headerHeight)
                                        .background(Color(red: 0.12, green: 0.13, blue: 0.15))
                                        Divider().overlay(Color.black.opacity(0.75))
                                    }
                                }
                            }
                            .frame(width: leftColumnWidth)
                            .background(Color(red: 0.095, green: 0.10, blue: 0.12))

                            Rectangle()
                                .fill(Color.black.opacity(0.8))
                                .frame(width: 2)

                            // RIGHT HORIZONTALLY SCROLLABLE & ZOOMABLE KEYFRAME LANES
                            ScrollView(.horizontal, showsIndicators: true) {
                                ZStack(alignment: .topLeading) {
                                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                                        Section {
                                            ForEach(doc.orderedTracks) { track in
                                                keyframeTrackLane(track: track, width: trackWidth, pps: pps)
                                                    .frame(width: trackWidth, height: trackHeight)
                                                Divider().overlay(Color.white.opacity(0.06))
                                            }
                                            ForEach(doc.effectTracks) { fxTrack in
                                                effectKeyframeTrackLane(track: fxTrack, width: trackWidth, pps: pps)
                                                    .frame(width: trackWidth, height: trackHeight)
                                                Divider().overlay(Color.white.opacity(0.06))
                                            }
                                        } header: {
                                            ZStack(alignment: .topLeading) {
                                                VStack(spacing: 0) {
                                                    frameTimeRuler(width: trackWidth, pps: pps)
                                                        .frame(width: trackWidth, height: headerHeight - 1)
                                                        .background(Color(red: 0.12, green: 0.13, blue: 0.15))
                                                    Divider().overlay(Color.black.opacity(0.75))
                                                }
                                                .contentShape(Rectangle())
                                                .highPriorityGesture(
                                                    DragGesture(minimumDistance: 0)
                                                        .onChanged { val in
                                                            controller.stopPlayback()
                                                            let t = Double(max(0, min(val.location.x, trackWidth)) / pps)
                                                            controller.scrub(toTime: t)
                                                        }
                                                )

                                                // Draggable Playhead Cap on Ruler
                                                KeyframePlayheadCap()
                                                    .fill(Color(red: 0.18, green: 0.78, blue: 0.98))
                                                    .frame(width: 12, height: 14)
                                                    .offset(x: ctiX - 6, y: 12)
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                    }

                                    // Playhead Vertical Needle across all tracks
                                    Rectangle()
                                        .fill(Color(red: 0.18, green: 0.78, blue: 0.98))
                                        .frame(width: 1.5, height: max(120, totalTracksHeight))
                                        .offset(x: ctiX, y: headerHeight)
                                        .allowsHitTesting(false)
                                }
                                .frame(width: trackWidth, alignment: .topLeading)
                            }
                            .simultaneousGesture(
                                MagnificationGesture()
                                    .onChanged { scale in
                                        if pinchBaseZoom == nil {
                                            pinchBaseZoom = controller.pixelsPerSecond
                                        }
                                        let base = pinchBaseZoom ?? controller.pixelsPerSecond
                                        controller.pixelsPerSecond = min(320, max(24, base * Double(scale)))
                                    }
                                    .onEnded { _ in
                                        pinchBaseZoom = nil
                                    }
                            )
                            .environment(\.layoutDirection, .leftToRight)
                            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "diamond.fill")
                            .foregroundStyle(AETheme.keyYellow)
                        Text("اختر طبقة لبدء تحريك الكي فريم")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AETheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.08, green: 0.085, blue: 0.10))
                }
            }
        }
    }

    // MARK: - Dope Sheet Mini Toolbar

    private func dopeSheetToolbar(viewportWidth: Double) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(AETheme.keyYellow)
                Text("مسارات الكي فريم (Dope Sheet)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }

            Spacer()

            // Multi-select toggle
            Button {
                controller.multiSelectMode.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: controller.multiSelectMode ? "checkmark.square.fill" : "square.dashed")
                        .font(.system(size: 9.5))
                    Text("متعدد")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(controller.multiSelectMode ? .black : AETheme.textPrimary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(controller.multiSelectMode ? AETheme.keyYellow : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }

            // Zoom Controls
            HStack(spacing: 3) {
                Button { controller.zoomOut() } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                }
                Slider(value: $controller.pixelsPerSecond, in: 24...320)
                    .frame(width: 68)
                    .tint(Color(red: 0.18, green: 0.78, blue: 0.98))
                Button { controller.zoomIn() } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AETheme.textSecondary)
                }
                Button {
                    controller.fitTimeline(viewportWidth: viewportWidth)
                } label: {
                    Text("Fit")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(AETheme.textPrimary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 3))
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(red: 0.11, green: 0.12, blue: 0.14))
    }

    // MARK: - Left Track Header Row

    private func trackHeaderRow(track: PropertyKeyframeTrack) -> some View {
        let prop = track.property
        let tint = propertyColor(prop)
        let currentVal = KeyframeCurveEvaluator.evaluate(track: track, at: controller.currentTime)
        let hasKeyNow = controller.keyframeAtPlayhead(for: prop) != nil

        return HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(tint.opacity(track.isMuted ? 0.25 : 1.0))
                .frame(width: 3.5, height: 18)

            // Graph curve visibility toggle
            Button {
                controller.toggleTrackVisibilityInGraph(prop)
            } label: {
                Image(systemName: track.isVisibleInGraph ? "eye.fill" : "eye.slash")
                    .font(.system(size: 9))
                    .foregroundStyle(track.isVisibleInGraph ? tint : Color.white.opacity(0.22))
                    .frame(width: 16, height: 22)
            }

            // Keyframe Diamond Toggle at Playhead
            Button {
                controller.toggleKeyframeAtPlayhead(for: prop)
            } label: {
                Image(systemName: hasKeyNow ? "diamond.fill" : "diamond")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(hasKeyNow ? AETheme.keyYellow : (track.isAnimated ? tint : Color.white.opacity(0.45)))
                    .frame(width: 18, height: 22)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(prop.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(track.isMuted ? AETheme.textSecondary : .white)
                    .lineLimit(1)
                if !track.keyframes.isEmpty {
                    Text("\(track.keyframes.count) كي فريم")
                        .font(.system(size: 8))
                        .foregroundStyle(tint.opacity(0.85))
                }
            }

            Spacer(minLength: 2)

            // Scrubbable Live Value (auto-keys if animated)
            AEDragNumber(
                value: currentVal,
                range: prop.valueRange,
                step: prop.dragStep,
                suffix: prop.unitSuffix,
                decimals: 1
            ) { newVal in
                controller.setLiveValue(for: prop, value: newVal)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 6)
        .background(Color(red: 0.095, green: 0.10, blue: 0.12))
    }

    // MARK: - Right Keyframe Track Lane (Draggable Diamond Markers)

    private func keyframeTrackLane(track: PropertyKeyframeTrack, width: CGFloat, pps: CGFloat) -> some View {
        let prop = track.property
        let tint = propertyColor(prop)
        let keys = track.keyframes

        return ZStack(alignment: .leading) {
            // Subtle background + vertical grid ticks
            Canvas { ctx, size in
                let totalSecs = Int(ceil(controller.duration))
                for sec in 0...totalSecs {
                    let x = CGFloat(sec) * pps
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(line, with: .color(.white.opacity(0.06)), lineWidth: 0.8)
                }
            }
            .allowsHitTesting(false)

            // Active animation span highlight bar between first and last keyframe
            if let first = keys.first, let last = keys.last, keys.count >= 2 {
                let x0 = CGFloat(first.time) * pps
                let x1 = CGFloat(last.time) * pps
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint.opacity(track.isMuted ? 0.07 : 0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(tint.opacity(0.32), lineWidth: 0.7)
                    )
                    .frame(width: max(6, x1 - x0), height: 10)
                    .offset(x: x0)
                    .allowsHitTesting(false)
            }

            // Double-tap anywhere in the lane to insert a keyframe at that time!
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { location in
                    let t = Double(max(0, min(location.x, width)) / pps)
                    controller.scrub(toTime: t)
                    _ = controller.addKeyframe(property: prop, atTime: t)
                }

            // Diamond-Shaped Keyframe Markers (Tap to select, Drag horizontally to move!)
            ForEach(keys) { kf in
                let kx = CGFloat(min(max(0, kf.time), controller.duration)) * pps
                let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                let markerColor = diamondColor(for: kf.interpolation, trackTint: tint)

                ZStack {
                    if isSelected {
                        Rectangle()
                            .fill(Color.white.opacity(0.26))
                            .frame(width: 15, height: 15)
                            .rotationEffect(.degrees(45))
                    }
                    Rectangle()
                        .fill(markerColor)
                        .frame(width: isSelected ? 10.5 : 9, height: isSelected ? 10.5 : 9)
                        .rotationEffect(.degrees(45))
                        .overlay(
                            Rectangle()
                                .stroke(isSelected ? Color.white : Color.black.opacity(0.85), lineWidth: isSelected ? 1.5 : 0.9)
                                .rotationEffect(.degrees(45))
                        )
                }
                .frame(width: 24, height: trackHeight)
                .contentShape(Rectangle())
                .offset(x: kx - 12)
                .onTapGesture {
                    controller.selectKeyframe(kf.id)
                    controller.scrub(toTime: kf.time, snap: false)
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { gesture in
                            if draggingKeyframeId != kf.id {
                                draggingKeyframeId = kf.id
                                if !controller.selectedKeyframeIds.contains(kf.id) {
                                    controller.selectKeyframe(kf.id, additive: false)
                                }
                                dragStartTime = kf.time
                                dragStartSelectedTimes = snapshotSelectedKeyframeTimes()
                                controller.beginInteractiveEdit(label: "تحريك الكي فريم")
                            }
                            let deltaSec = Double(gesture.translation.width / pps)
                            if dragStartSelectedTimes.count > 1 {
                                for (id, entry) in dragStartSelectedTimes {
                                    controller.setKeyframePosition(
                                        id: id,
                                        property: entry.0,
                                        time: entry.1 + deltaSec
                                    )
                                }
                            } else {
                                controller.setKeyframePosition(
                                    id: kf.id,
                                    property: prop,
                                    time: dragStartTime + deltaSec
                                )
                            }
                        }
                        .onEnded { _ in
                            if draggingKeyframeId == kf.id {
                                draggingKeyframeId = nil
                                dragStartSelectedTimes = [:]
                                controller.endInteractiveEdit()
                            }
                        }
                )
            }
        }
    }

    // MARK: - Frame-Accurate Time Ruler

    private func frameTimeRuler(width: CGFloat, pps: CGFloat) -> some View {
        let fps = max(1.0, controller.fps)
        let duration = controller.duration

        return Canvas { ctx, size in
            let totalSecs = Int(ceil(duration))
            let showFrameTicks = pps >= 70
            let subDivs = showFrameTicks ? max(2, min(Int(fps.rounded()), 15)) : 4

            for sec in 0...totalSecs {
                let x = CGFloat(sec) * pps
                var major = Path()
                major.move(to: CGPoint(x: x, y: size.height - 10))
                major.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(major, with: .color(.white.opacity(0.5)), lineWidth: 1)

                let frameNum = Int((Double(sec) * fps).rounded())
                let labelStr = pps >= 120
                    ? String(format: "%02d:%02d (F%d)", sec / 60, sec % 60, frameNum)
                    : String(format: "%02d:%02ds", sec / 60, sec % 60)
                let text = Text(labelStr)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AETheme.textSecondary)
                ctx.draw(text, at: CGPoint(x: x + (pps >= 120 ? 30 : 18), y: 7))

                for sub in 1..<subDivs {
                    let sx = x + pps * CGFloat(sub) / CGFloat(subDivs)
                    if sx < size.width {
                        var minor = Path()
                        minor.move(to: CGPoint(x: sx, y: size.height - 4.5))
                        minor.addLine(to: CGPoint(x: sx, y: size.height))
                        ctx.stroke(minor, with: .color(.white.opacity(0.20)), lineWidth: 0.7)
                    }
                }
            }
        }
    }

    // MARK: - Applied Effect Parameter Tracks (Dope Sheet Rows & Draggable Diamonds)

    private func effectTrackHeaderRow(track: EffectParameterTrack) -> some View {
        let c = track.rgbColor
        let tint = Color(red: c.0, green: c.1, blue: c.2)
        let currentVal = KeyframeCurveEvaluator.evaluate(effectTrack: track, at: controller.currentTime)
        let hasKeyNow = controller.effectKeyframeAtPlayhead(for: track.paramPath) != nil

        return HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(tint.opacity(track.isMuted ? 0.25 : 1.0))
                .frame(width: 3.5, height: 18)

            Button {
                controller.toggleEffectTrackVisibility(track.paramPath)
            } label: {
                Image(systemName: track.isVisibleInGraph ? "eye.fill" : "eye.slash")
                    .font(.system(size: 9))
                    .foregroundStyle(track.isVisibleInGraph ? tint : Color.white.opacity(0.22))
                    .frame(width: 16, height: 22)
            }

            Button {
                controller.toggleEffectKeyframeAtPlayhead(paramPath: track.paramPath)
            } label: {
                Image(systemName: hasKeyNow ? "diamond.fill" : "diamond")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(hasKeyNow ? AETheme.keyYellow : (track.isAnimated ? tint : Color.white.opacity(0.45)))
                    .frame(width: 18, height: 22)
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(track.paramName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(track.isMuted ? AETheme.textSecondary : .white)
                    .lineLimit(1)
                Text(track.effectName)
                    .font(.system(size: 7.5))
                    .foregroundStyle(tint.opacity(0.85))
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            AEDragNumber(
                value: currentVal,
                range: track.valueRange,
                step: track.dragStep,
                suffix: track.unitSuffix,
                decimals: 1
            ) { newVal in
                controller.setLiveEffectValue(paramPath: track.paramPath, value: newVal)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.horizontal, 6)
        .background(Color(red: 0.11, green: 0.105, blue: 0.135))
    }

    private func effectKeyframeTrackLane(track: EffectParameterTrack, width: CGFloat, pps: CGFloat) -> some View {
        let c = track.rgbColor
        let tint = Color(red: c.0, green: c.1, blue: c.2)
        let keys = track.keyframes

        return ZStack(alignment: .leading) {
            Canvas { ctx, size in
                let totalSecs = Int(ceil(controller.duration))
                for sec in 0...totalSecs {
                    let x = CGFloat(sec) * pps
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(line, with: .color(.white.opacity(0.06)), lineWidth: 0.8)
                }
            }
            .allowsHitTesting(false)

            if let first = keys.first, let last = keys.last, keys.count >= 2 {
                let x0 = CGFloat(first.time) * pps
                let x1 = CGFloat(last.time) * pps
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint.opacity(track.isMuted ? 0.07 : 0.18))
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(tint.opacity(0.35), lineWidth: 0.7))
                    .frame(width: max(6, x1 - x0), height: 10)
                    .offset(x: x0)
                    .allowsHitTesting(false)
            }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { location in
                    let t = Double(max(0, min(location.x, width)) / pps)
                    controller.scrub(toTime: t)
                    _ = controller.addEffectKeyframe(paramPath: track.paramPath, atTime: t)
                }

            ForEach(keys) { kf in
                let kx = CGFloat(min(max(0, kf.time), controller.duration)) * pps
                let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                let markerColor = diamondColor(for: kf.interpolation, trackTint: tint)

                ZStack {
                    if isSelected {
                        Rectangle()
                            .fill(Color.white.opacity(0.26))
                            .frame(width: 15, height: 15)
                            .rotationEffect(.degrees(45))
                    }
                    Rectangle()
                        .fill(markerColor)
                        .frame(width: isSelected ? 10.5 : 9, height: isSelected ? 10.5 : 9)
                        .rotationEffect(.degrees(45))
                        .overlay(
                            Rectangle()
                                .stroke(isSelected ? Color.white : Color.black.opacity(0.85), lineWidth: isSelected ? 1.5 : 0.9)
                                .rotationEffect(.degrees(45))
                        )
                }
                .frame(width: 24, height: trackHeight)
                .contentShape(Rectangle())
                .offset(x: kx - 12)
                .onTapGesture {
                    controller.selectKeyframe(kf.id)
                    controller.scrub(toTime: kf.time, snap: false)
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { gesture in
                            if draggingKeyframeId != kf.id {
                                draggingKeyframeId = kf.id
                                if !controller.selectedKeyframeIds.contains(kf.id) {
                                    controller.selectKeyframe(kf.id, additive: false)
                                }
                                dragStartTime = kf.time
                                controller.beginInteractiveEdit(label: "تحريك كي فريم التأثير")
                            }
                            let deltaSec = Double(gesture.translation.width / pps)
                            controller.setEffectKeyframePosition(
                                id: kf.id,
                                paramPath: track.paramPath,
                                time: dragStartTime + deltaSec
                            )
                        }
                        .onEnded { _ in
                            if draggingKeyframeId == kf.id {
                                draggingKeyframeId = nil
                                controller.endInteractiveEdit()
                            }
                        }
                )
            }
        }
    }

    // MARK: - Helpers

    private func snapshotSelectedKeyframeTimes() -> [UUID: (AnimatableProperty, Double)] {
        var map: [UUID: (AnimatableProperty, Double)] = [:]
        for (prop, kf) in controller.selectedKeyframes {
            map[kf.id] = (prop, kf.time)
        }
        return map
    }

    private func propertyColor(_ prop: AnimatableProperty) -> Color {
        let c = prop.rgbColor
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    private func diamondColor(for interpolation: KeyframeInterpolation, trackTint: Color) -> Color {
        switch interpolation {
        case .linear: return Color.white.opacity(0.92)
        case .easeIn, .easeOut: return Color(red: 0.35, green: 0.88, blue: 0.96)
        case .easeInOut: return AETheme.keyYellow
        case .customBezier: return Color(red: 0.18, green: 0.92, blue: 0.78)
        case .hold: return Color.orange
        }
    }
}

private struct KeyframePlayheadCap: Shape {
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
