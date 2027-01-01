import SwiftUI

/// Professional interactive Bezier Graph Editor inspired by After Effects & DaVinci Resolve.
/// Renders BOTH Transform curves AND Applied Effect Parameter curves simultaneously with
/// 2D draggable keyframe nodes, editable incoming/outgoing Bezier tangent handles, and presets.
struct KeyframeGraphEditorView: View {
    @ObservedObject var controller: KeyframeTimelineController

    @State private var yZoomScale: Double = 1.0
    @State private var draggingNodeId: UUID?
    @State private var draggingHandleKey: String?

    private let leftAxisWidth: CGFloat = 42
    private let topPad: CGFloat = 14
    private let bottomPad: CGFloat = 18
    private let rightPad: CGFloat = 16

    private struct GraphSeries: Identifiable {
        let id: String
        let label: String
        let color: Color
        let keyframes: [TimelineKeyframe]
        let samples: [(time: Double, value: Double)]
        let onMoveNode: (UUID, Double, Double) -> Void
        let onUpdateHandles: (UUID, BezierTangent?, BezierTangent?) -> Void
    }

    var body: some View {
        VStack(spacing: 0) {
            graphToolbar
            Divider().overlay(Color.black.opacity(0.75))

            let series = buildVisibleSeries()
            if series.isEmpty {
                emptyGraphPrompt
            } else {
                interactiveGraphCanvas(series: series)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .background(Color(red: 0.065, green: 0.072, blue: 0.088))
    }

    private func buildVisibleSeries() -> [GraphSeries] {
        guard let doc = controller.activeDocument else { return [] }
        var list: [GraphSeries] = []

        for track in doc.orderedTracks where track.isVisibleInGraph && !track.isMuted && !track.keyframes.isEmpty {
            let prop = track.property
            let c = prop.rgbColor
            list.append(GraphSeries(
                id: "T-\(prop.rawValue)",
                label: prop.displayName,
                color: Color(red: c.0, green: c.1, blue: c.2),
                keyframes: track.keyframes,
                samples: KeyframeCurveEvaluator.sampleTrack(track, samplesPerSegment: 28),
                onMoveNode: { id, newT, newV in
                    controller.setKeyframePosition(id: id, property: prop, time: newT, value: newV)
                },
                onUpdateHandles: { id, inT, outT in
                    controller.updateBezierHandles(keyframeId: id, property: prop, inTangent: inT, outTangent: outT)
                }
            ))
        }

        for fxTrack in doc.effectTracks where fxTrack.isVisibleInGraph && !fxTrack.isMuted && !fxTrack.keyframes.isEmpty {
            let path = fxTrack.paramPath
            let c = fxTrack.rgbColor
            list.append(GraphSeries(
                id: "FX-\(path)",
                label: fxTrack.displayName,
                color: Color(red: c.0, green: c.1, blue: c.2),
                keyframes: fxTrack.keyframes,
                samples: KeyframeCurveEvaluator.sampleEffectTrack(fxTrack, samplesPerSegment: 28),
                onMoveNode: { id, newT, newV in
                    controller.setEffectKeyframePosition(id: id, paramPath: path, time: newT, value: newV)
                },
                onUpdateHandles: { id, inT, outT in
                    controller.updateEffectBezierHandles(keyframeId: id, paramPath: path, inTangent: inT, outTangent: outT)
                }
            ))
        }

        return list
    }

    // MARK: - Graph Toolbar (Interpolation Presets + Tangent Link)

    private var graphToolbar: some View {
        let hasSel = !controller.selectedKeyframeIds.isEmpty
        let firstSelected = controller.selectedKeyframes.first?.keyframe
            ?? controller.selectedEffectKeyframes.first?.keyframe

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

    private func interactiveGraphCanvas(series: [GraphSeries]) -> some View {
        let bounds = computeValueBounds(for: series)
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
                Canvas { ctx, _ in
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

                    ctx.stroke(Path(plotRect), with: .color(.white.opacity(0.14)), lineWidth: 1)

                    for s in series {
                        let samples = s.samples
                        guard !samples.isEmpty else { continue }

                        var curvePath = Path()
                        let firstPt = CGPoint(x: xForTime(samples[0].time), y: yForValue(samples[0].value))

                        if samples[0].time > minTime {
                            curvePath.move(to: CGPoint(x: plotRect.minX, y: firstPt.y))
                            curvePath.addLine(to: firstPt)
                        } else {
                            curvePath.move(to: firstPt)
                        }

                        for pt in samples.dropFirst() {
                            curvePath.addLine(to: CGPoint(x: xForTime(pt.time), y: yForValue(pt.value)))
                        }

                        if let last = samples.last, last.time < maxTime {
                            curvePath.addLine(to: CGPoint(x: plotRect.maxX, y: yForValue(last.value)))
                        }

                        ctx.stroke(curvePath, with: .color(s.color), lineWidth: 2.2)

                        let keys = s.keyframes
                        for idx in keys.indices {
                            let kf = keys[idx]
                            let prevSelected = idx > 0 && controller.selectedKeyframeIds.contains(keys[idx - 1].id)
                            let nextSelected = idx + 1 < keys.count && controller.selectedKeyframeIds.contains(keys[idx + 1].id)
                            let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                            guard isSelected || prevSelected || nextSelected else { continue }

                            let anchorPt = CGPoint(x: xForTime(kf.time), y: yForValue(kf.value))

                            if idx + 1 < keys.count && (isSelected || nextSelected) && kf.interpolation != .hold {
                                let (_, p1, _, _) = KeyframeCurveEvaluator.segmentControlPoints(from: kf, to: keys[idx + 1])
                                let handlePt = CGPoint(x: xForTime(p1.0), y: yForValue(p1.1))
                                var arm = Path()
                                arm.move(to: anchorPt)
                                arm.addLine(to: handlePt)
                                ctx.stroke(arm, with: .color(AETheme.keyYellow.opacity(0.85)), lineWidth: 1.3)
                            }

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

                // Interactive Editable Bezier Handle Knobs (Transform + Effects)
                ForEach(series) { s in
                    let keys = s.keyframes
                    ForEach(Array(keys.enumerated()), id: \.element.id) { idx, kf in
                        let isSelected = controller.selectedKeyframeIds.contains(kf.id)
                        if isSelected {
                            if idx + 1 < keys.count && kf.interpolation != .hold {
                                let nextKey = keys[idx + 1]
                                let (_, p1, _, _) = KeyframeCurveEvaluator.segmentControlPoints(from: kf, to: nextKey)
                                bezierHandleKnob(
                                    color: AETheme.keyYellow,
                                    position: CGPoint(x: xForTime(p1.0), y: yForValue(p1.1)),
                                    handleTag: "out-\(kf.id.uuidString)"
                                ) { loc in
                                    let targetT = timeForX(loc.x)
                                    let targetV = valueForY(loc.y)
                                    let dt = max(1e-5, nextKey.time - kf.time)
                                    let dv = nextKey.value - kf.value
                                    let dx = min(max((targetT - kf.time) / dt, 0.02), 0.98)
                                    let dy = abs(dv) > 1e-4 ? (targetV - kf.value) / dv : 0.0
                                    s.onUpdateHandles(kf.id, nil, BezierTangent(dx: dx, dy: min(max(dy, -2.5), 3.5)))
                                }
                            }

                            if idx > 0 && keys[idx - 1].interpolation != .hold {
                                let prevKey = keys[idx - 1]
                                let (_, _, p2, _) = KeyframeCurveEvaluator.segmentControlPoints(from: prevKey, to: kf)
                                bezierHandleKnob(
                                    color: Color(red: 0.18, green: 0.92, blue: 0.78),
                                    position: CGPoint(x: xForTime(p2.0), y: yForValue(p2.1)),
                                    handleTag: "in-\(kf.id.uuidString)"
                                ) { loc in
                                    let targetT = timeForX(loc.x)
                                    let targetV = valueForY(loc.y)
                                    let dt = max(1e-5, kf.time - prevKey.time)
                                    let dv = kf.value - prevKey.value
                                    let dx = min(max((kf.time - targetT) / dt, 0.02), 0.98)
                                    let dy = abs(dv) > 1e-4 ? (kf.value - targetV) / dv : 0.0
                                    s.onUpdateHandles(kf.id, BezierTangent(dx: dx, dy: min(max(dy, -2.5), 3.5)), nil)
                                }
                            }
                        }
                    }
                }

                // Interactive 2D Draggable Keyframe Nodes (Transform + Effects)
                ForEach(series) { s in
                    ForEach(s.keyframes) { kf in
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
                                .fill(isSelected ? AETheme.keyYellow : s.color)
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
                                        controller.beginInteractiveEdit(label: "تعديل نقطة الجراف")
                                    }
                                    s.onMoveNode(kf.id, timeForX(gesture.location.x), valueForY(gesture.location.y))
                                }
                                .onEnded { _ in
                                    if draggingNodeId == kf.id {
                                        draggingNodeId = nil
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

    private func computeValueBounds(for series: [GraphSeries]) -> (minVal: Double, maxVal: Double) {
        var lo = Double.greatestFiniteMagnitude
        var hi = -Double.greatestFiniteMagnitude
        for s in series {
            for pt in s.samples {
                lo = min(lo, pt.value)
                hi = max(hi, pt.value)
            }
        }
        if !lo.isFinite || !hi.isFinite { return (0, 100) }
        let span = max(10.0, hi - lo)
        let pad = span * 0.22 / max(0.3, yZoomScale)
        return (lo - pad, hi + pad)
    }

    private var emptyGraphPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.title3)
                .foregroundStyle(Color(red: 0.18, green: 0.92, blue: 0.78).opacity(0.8))
            Text("محرر المنحنيات (Bezier Graph Editor)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
            Text("أضف نقطتي كي فريم على أي خاصية حركة أو أي معامل تأثير (Glow, Blur, Exposure, Wave Warp...) لتظهر المنحنيات ومقابض الـ Bezier التفاعلية هنا.")
                .font(.system(size: 9.5))
                .foregroundStyle(AETheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
