import SwiftUI

/// Professional interactive Bezier Graph Editor inspired by After Effects & DaVinci Resolve.
/// Renders multi-property value-vs-time cubic Bezier curves, draggable keyframe nodes (time + value),
/// editable incoming/outgoing Bezier tangent handles, and instant interpolation presets.
struct KeyframeGraphEditorView: View {
    @ObservedObject var controller: KeyframeTimelineController

    @State private var yZoomScale: Double = 1.0
    @State private var draggingNodeId: UUID?
    @State private var nodeDragOrigin: (time: Double, value: Double)?
    @State private var draggingHandleKey: String?

    private let leftAxisWidth: CGFloat = 42
    private let topPad: CGFloat = 14
    private let bottomPad: CGFloat = 18
    private let rightPad: CGFloat = 16

    var body: some View {
        VStack(spacing: 0) {
            graphToolbar
            Divider().overlay(Color.black.opacity(0.75))

            if let doc = controller.activeDocument {
                let visibleTracks = doc.orderedTracks.filter { $0.isVisibleInGraph && !$0.isMuted && !$0.keyframes.isEmpty }
                if visibleTracks.isEmpty {
                    emptyGraphPrompt
                } else {
                    interactiveGraphCanvas(visibleTracks: visibleTracks)
                        .environment(\.layoutDirection, .leftToRight)
                }
            } else {
                emptyGraphPrompt
            }
        }
        .background(Color(red: 0.065, green: 0.072, blue: 0.088))
    }

    // MARK: - Graph Toolbar (Interpolation Presets + Channel Chips + Tangent Link)

    private var graphToolbar: some View {
        let hasSel = !controller.selectedKeyframeIds.isEmpty
        let firstSelected = controller.selectedKeyframes.first?.keyframe

        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78))
                Text("جراف إيديتور (Bezier)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(KeyframeInterpolation.allCases) { preset in
                        let isActive = firstSelected?.interpolation == preset
                        Button {
                            controller.setInterpolationForSelected(preset)
                        } label: {
                            Text(preset.arabicLabel)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(isActive ? .black : (hasSel ? .white : AETheme.textSecondary))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    isActive ? AETheme.keyYellow : Color.white.opacity(hasSel ? 0.10 : 0.04),
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                        }
                        .disabled(!hasSel)
                    }

                    if let sel = firstSelected {
                        Divider().frame(height: 14).overlay(Color.white.opacity(0.12))
                        Button {
                            controller.toggleTangentsLinkedForSelected()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: sel.tangentsLinked ? "link" : "scissors")
                                    .font(.system(size: 8.5))
                                Text(sel.tangentsLinked ? "مقابض متصلة" : "مقابض منفصلة")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(sel.tangentsLinked ? Color(red: 0.18, green: 0.92, blue: 0.78) : .orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.15)) { yZoomScale = 1.0 }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(AETheme.textPrimary)
                    .frame(width: 22, height: 20)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(red: 0.11, green: 0.12, blue: 0.14))
    }

    // MARK: - Interactive Graph Canvas with Curves, Nodes & Editable Bezier Handles

    private func interactiveGraphCanvas(visibleTracks: [PropertyKeyframeTrack]) -> some View {
        let bounds = computeValueBounds(for: visibleTracks)
        let minTime = 0.0
        let maxTime = max(0.5, controller.duration)

        return GeometryReader { geo in
            let plotRect = CGRect(
                x: leftAxisWidth,
                y: topPad,
                width: max(80, geo.size.width - leftAxisWidth - rightPad),
                height: max(60, geo.size.height - topPad - bottomPad)
            )

            let xForTime: (Double) -> CGFloat = { t in
                let frac = (t - minTime) / max(1e-6, maxTime - minTime)
                return plotRect.minX + CGFloat(frac) * plotRect.width
            }
            let timeForX: (CGFloat) -> Double = { x in
                let frac = Double((x - plotRect.minX) / max(1, plotRect.width))
                return min(max(minTime, minTime + frac * (maxTime - minTime)), maxTime)
            }
            let yForValue: (Double) -> CGFloat = { v in
                let frac = (v - bounds.minVal) / max(1e-6, bounds.maxVal - bounds.minVal)
                return plotRect.maxY - CGFloat(frac) * plotRect.height
            }
            let valueForY: (CGFloat) -> Double = { y in
                let frac = Double((plotRect.maxY - y) / max(1, plotRect.height))
                return bounds.minVal + frac * (bounds.maxVal - bounds.minVal)
            }

            let ctiX = xForTime(controller.currentTime)

            ZStack(alignment: .topLeading) {
                // 1) Grid, Y-axis labels, Time axis labels, and Multi-Property Bezier Curves
                Canvas { ctx, size in
                    // Horizontal value grid + numeric Y-axis labels
                    let hLines = 5
                    for i in 0...hLines {
                        let frac = CGFloat(i) / CGFloat(hLines)
                        let y = plotRect.minY + frac * plotRect.height
                        var hPath = Path()
                        hPath.move(to: CGPoint(x: plotRect.minX, y: y))
                        hPath.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                        ctx.stroke(hPath, with: .color(.white.opacity(i == 0 || i == hLines ? 0.14 : 0.07)), lineWidth: 0.8)

                        let val = bounds.maxVal - Double(frac) * (bounds.maxVal - bounds.minVal)
                        let label = Text(String(format: "%.0f", val))
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(AETheme.textSecondary)
                        ctx.draw(label, at: CGPoint(x: leftAxisWidth * 0.48, y: y))
                    }

                    // Vertical time grid + seconds labels
                    let totalSecs = max(1, Int(ceil(maxTime)))
                    let stepSec = max(1, totalSecs / 8)
                    for sec in stride(from: 0, through: totalSecs, by: stepSec) {
                        let t = min(Double(sec), maxTime)
                        let x = xForTime(t)
                        var vPath = Path()
                        vPath.move(to: CGPoint(x: x, y: plotRect.minY))
                        vPath.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                        ctx.stroke(vPath, with: .color(.white.opacity(0.06)), lineWidth: 0.8)

                        let tLabel = Text(String(format: "%ds", sec))
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(AETheme.textSecondary)
                        ctx.draw(tLabel, at: CGPoint(x: x, y: plotRect.maxY + 9))
                    }

                    // Plot Border
                    ctx.stroke(Path(plotRect), with: .color(.white.opacity(0.14)), lineWidth: 1)

                    // Draw each visible property's evaluated cubic Bezier curve
                    for track in visibleTracks {
                        let color = propertyColor(track.property)
                        let samples = KeyframeCurveEvaluator.sampleTrack(track, samplesPerSegment: 28)
                        guard !samples.isEmpty else { continue }

                        var curvePath = Path()
                        let firstPt = CGPoint(x: xForTime(samples[0].time), y: yForValue(samples[0].value))

                        // Lead-in horizontal extension before first keyframe
                        if samples[0].time > minTime {
                            curvePath.move(to: CGPoint(x: plotRect.minX, y: firstPt.y))
                            curvePath.addLine(to: firstPt)
                        } else {
                            curvePath.move(to: firstPt)
                        }

                        for pt in samples.dropFirst() {
                            curvePath.addLine(to: CGPoint(x: xForTime(pt.time), y: yForValue(pt.value)))
                        }

                        // Lead-out horizontal extension after last keyframe
                        if let last = samples.last, last.time < maxTime {
                            let lastY = yForValue(last.value)
                            curvePath.addLine(to: CGPoint(x: plotRect.maxX, y: lastY))
                        }

                        ctx.stroke(curvePath, with: .color(color), lineWidth: 2.2)

                        // Draw Bezier tangent arms for selected keyframes in this track
                        let keys = track.keyframes
                        for idx in keys.indices {
                            let kf = keys[idx]
                            let prevSelected = idx > 0 && controller.selectedKeyframeIds.contains(keys[idx - 1].id)
                            let nextSelected = idx + 1 < keys.count && controller.selectedKeyframeIds.contains(keys[idx + 1].id)
                            let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                            guard isSelected || prevSelected || nextSelected else { continue }

                            let anchorPt = CGPoint(x: xForTime(kf.time), y: yForValue(kf.value))

                            // Outgoing arm to next keyframe
                            if idx + 1 < keys.count && (isSelected || nextSelected) && kf.interpolation != .hold {
                                let (_, p1, _, _) = KeyframeCurveEvaluator.segmentControlPoints(from: kf, to: keys[idx + 1])
                                let handlePt = CGPoint(x: xForTime(p1.0), y: yForValue(p1.1))
                                var arm = Path()
                                arm.move(to: anchorPt)
                                arm.addLine(to: handlePt)
                                ctx.stroke(arm, with: .color(AETheme.keyYellow.opacity(0.85)), lineWidth: 1.3)
                            }

                            // Incoming arm from previous keyframe
                            if idx > 0 && (isSelected || prevSelected) && keys[idx - 1].interpolation != .hold {
                                let (_, _, p2, _) = KeyframeCurveEvaluator.segmentControlPoints(from: keys[idx - 1], to: kf)
                                let handlePt = CGPoint(x: xForTime(p2.0), y: yForValue(p2.1))
                                var arm = Path()
                                arm.move(to: anchorPt)
                                arm.addLine(to: handlePt)
                                ctx.stroke(arm, with: .color(Color(red: 0.18, green: 0.92, blue: 0.78).opacity(0.85)), lineWidth: 1.3)
                            }
                        }
                    }

                    // Live Vertical Playhead Line
                    var playhead = Path()
                    playhead.move(to: CGPoint(x: ctiX, y: plotRect.minY))
                    playhead.addLine(to: CGPoint(x: ctiX, y: plotRect.maxY))
                    ctx.stroke(playhead, with: .color(Color(red: 0.18, green: 0.78, blue: 0.98)), lineWidth: 1.5)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            controller.stopPlayback()
                            controller.scrub(toTime: timeForX(gesture.location.x))
                        }
                )

                // 2) Interactive Editable Bezier Handle Knobs (Incoming & Outgoing)
                ForEach(visibleTracks) { track in
                    let keys = track.keyframes
                    ForEach(Array(keys.enumerated()), id: \.element.id) { idx, kf in
                        let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                        if isSelected {
                            // Outgoing Bezier Handle Knob (controls curve leaving this keyframe)
                            if idx + 1 < keys.count && kf.interpolation != .hold {
                                let nextKey = keys[idx + 1]
                                let (_, p1, _, _) = KeyframeCurveEvaluator.segmentControlPoints(from: kf, to: nextKey)
                                let hx = xForTime(p1.0)
                                let hy = yForValue(p1.1)
                                bezierHandleKnob(
                                    color: AETheme.keyYellow,
                                    position: CGPoint(x: hx, y: hy),
                                    handleTag: "out-\(kf.id.uuidString)"
                                ) { loc in
                                    let targetT = timeForX(loc.x)
                                    let targetV = valueForY(loc.y)
                                    let dt = max(1e-5, nextKey.time - kf.time)
                                    let dv = nextKey.value - kf.value
                                    let dx = min(max((targetT - kf.time) / dt, 0.02), 0.98)
                                    let dy = abs(dv) > 1e-4 ? (targetV - kf.value) / dv : 0.0
                                    controller.updateBezierHandles(
                                        keyframeId: kf.id,
                                        property: track.property,
                                        outTangent: BezierTangent(dx: dx, dy: min(max(dy, -2.5), 3.5))
                                    )
                                }
                            }

                            // Incoming Bezier Handle Knob (controls curve entering this keyframe)
                            if idx > 0 && keys[idx - 1].interpolation != .hold {
                                let prevKey = keys[idx - 1]
                                let (_, _, p2, _) = KeyframeCurveEvaluator.segmentControlPoints(from: prevKey, to: kf)
                                let hx = xForTime(p2.0)
                                let hy = yForValue(p2.1)
                                bezierHandleKnob(
                                    color: Color(red: 0.18, green: 0.92, blue: 0.78),
                                    position: CGPoint(x: hx, y: hy),
                                    handleTag: "in-\(kf.id.uuidString)"
                                ) { loc in
                                    let targetT = timeForX(loc.x)
                                    let targetV = valueForY(loc.y)
                                    let dt = max(1e-5, kf.time - prevKey.time)
                                    let dv = kf.value - prevKey.value
                                    let dx = min(max((kf.time - targetT) / dt, 0.02), 0.98)
                                    let dy = abs(dv) > 1e-4 ? (kf.value - targetV) / dv : 0.0
                                    controller.updateBezierHandles(
                                        keyframeId: kf.id,
                                        property: track.property,
                                        inTangent: BezierTangent(dx: dx, dy: min(max(dy, -2.5), 3.5))
                                    )
                                }
                            }
                        }
                    }
                }

                // 3) Interactive Draggable Keyframe Nodes (2D: Time + Value)
                ForEach(visibleTracks) { track in
                    let color = propertyColor(track.property)
                    ForEach(track.keyframes) { kf in
                        let nx = xForTime(kf.time)
                        let ny = yForValue(kf.value)
                        let isSelected = controller.selectedKeyframeIds.contains(kf.id)

                        ZStack {
                            if isSelected {
                                Circle()
                                    .fill(Color.white.opacity(0.24))
                                    .frame(width: 20, height: 20)
                            }
                            Rectangle()
                                .fill(isSelected ? AETheme.keyYellow : color)
                                .frame(width: isSelected ? 10 : 8.5, height: isSelected ? 10 : 8.5)
                                .rotationEffect(.degrees(45))
                                .overlay(
                                    Rectangle()
                                        .stroke(isSelected ? Color.white : Color.black, lineWidth: isSelected ? 1.5 : 1)
                                        .rotationEffect(.degrees(45))
                                )
                        }
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                        .position(x: nx, y: ny)
                        .onTapGesture {
                            controller.selectKeyframe(kf.id)
                            controller.scrub(toTime: kf.time, snap: false)
                        }
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { gesture in
                                    if draggingNodeId != kf.id {
                                        draggingNodeId = kf.id
                                        if !controller.selectedKeyframeIds.contains(kf.id) {
                                            controller.selectKeyframe(kf.id, additive: false)
                                        }
                                        nodeDragOrigin = (kf.time, kf.value)
                                        controller.beginInteractiveEdit(label: "تعديل نقطة الجراف")
                                    }
                                    let newT = timeForX(gesture.location.x)
                                    let newV = valueForY(gesture.location.y)
                                    controller.setKeyframePosition(
                                        id: kf.id,
                                        property: track.property,
                                        time: newT,
                                        value: newV
                                    )
                                }
                                .onEnded { _ in
                                    if draggingNodeId == kf.id {
                                        draggingNodeId = nil
                                        nodeDragOrigin = nil
                                        controller.endInteractiveEdit()
                                    }
                                }
                        )
                    }
                }
            }
            .clipped()
        }
    }

    private func bezierHandleKnob(
        color: Color,
        position: CGPoint,
        handleTag: String,
        onDrag: @escaping (CGPoint) -> Void
    ) -> some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
                .overlay(Circle().stroke(Color.black, lineWidth: 1.2))
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .position(position)
        .highPriorityGesture(
            DragGesture(minimumDistance: 1)
                .onChanged { gesture in
                    if draggingHandleKey != handleTag {
                        draggingHandleKey = handleTag
                        controller.beginInteractiveEdit(label: "سحب مقبض Bezier")
                    }
                    onDrag(gesture.location)
                }
                .onEnded { _ in
                    if draggingHandleKey == handleTag {
                        draggingHandleKey = nil
                        controller.endInteractiveEdit()
                    }
                }
        )
    }

    // MARK: - Helpers

    private func computeValueBounds(for tracks: [PropertyKeyframeTrack]) -> (minVal: Double, maxVal: Double) {
        var lo = Double.greatestFiniteMagnitude
        var hi = -Double.greatestFiniteMagnitude
        for track in tracks {
            for pt in KeyframeCurveEvaluator.sampleTrack(track, samplesPerSegment: 12) {
                lo = min(lo, pt.value)
                hi = max(hi, pt.value)
            }
        }
        if !lo.isFinite || !hi.isFinite {
            return (0, 100)
        }
        let span = max(10.0, hi - lo)
        let pad = span * 0.22 / max(0.3, yZoomScale)
        return (lo - pad, hi + pad)
    }

    private func propertyColor(_ prop: AnimatableProperty) -> Color {
        let c = prop.rgbColor
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    private var emptyGraphPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.title3)
                .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78).opacity(0.8))
            Text("محرر المنحنيات (Bezier Graph Editor)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
            Text("أضف نقطتي كي فريم أو أكثر على أي مسار (Position X/Y, Scale X/Y, Rotation, Opacity) لتظهر المنحنيات ومقابض الـ Bezier التفاعلية هنا.")
                .font(.system(size: 9.5))
                .foregroundStyle(AETheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
