import SwiftUI

struct StudioTimelineView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenInspector: () -> Void

    @State private var pixelsPerSecond: CGFloat = 56
    private let labelColumnWidth: CGFloat = 148
    private let rowHeight: CGFloat = 46

    var body: some View {
        if let comp = engine.activeComp {
            let duration = max(comp.duration, 1.0)
            let timelineWidth = max(240, CGFloat(duration) * pixelsPerSecond)

            VStack(spacing: 0) {
                // Header row: Layer actions + Zoom slider
                HStack(spacing: 8) {
                    Text("\(comp.layers.count) Layers")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))

                    if engine.selectedLayerId != nil {
                        Button {
                            Task { await engine.duplicateSelectedLayers() }
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                        }

                        Button(role: .destructive) {
                            Task { await engine.deleteSelectedLayers() }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.red.opacity(0.9))
                        }
                    }

                    Spacer()

                    Image(systemName: "minus.magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Slider(value: $pixelsPerSecond, in: 24...180)
                        .frame(width: 90)
                        .tint(Color.accentColor)
                    Image(systemName: "plus.magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.22))

                // Main Split Timeline: Fixed Layer Headers + Scrollable Track Area
                ScrollView(.vertical, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 0) {
                        // Left column: Layer headers
                        VStack(spacing: 0) {
                            // Ruler spacer
                            HStack {
                                Text("LAYERS")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.45))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Color.black.opacity(0.28))

                            ForEach(comp.layers) { layer in
                                layerHeaderRow(layer)
                                Divider().overlay(Color.white.opacity(0.06))
                            }
                        }
                        .frame(width: labelColumnWidth)
                        .background(Color(red: 0.09, green: 0.095, blue: 0.125))

                        Divider().overlay(Color.white.opacity(0.1))

                        // Right column: Scrubbable ruler + layer bars + playhead
                        ScrollView(.horizontal, showsIndicators: true) {
                            ZStack(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    // Time ruler
                                    timeRuler(duration: duration, width: timelineWidth)
                                        .frame(width: timelineWidth, height: 28)
                                        .background(Color.black.opacity(0.28))
                                        .highPriorityGesture(scrubGesture(duration: duration, width: timelineWidth))

                                    // Layer track bars
                                    ForEach(comp.layers) { layer in
                                        layerTrackBar(layer: layer, duration: duration, width: timelineWidth)
                                            .frame(width: timelineWidth, height: rowHeight)
                                        Divider().overlay(Color.white.opacity(0.06))
                                    }
                                }

                                // Playhead vertical line
                                let playheadX = CGFloat(min(max(0, engine.currentTime), duration)) * pixelsPerSecond
                                VStack(spacing: 0) {
                                    TriangleDown()
                                        .fill(Color.accentColor)
                                        .frame(width: 12, height: 8)
                                    Rectangle()
                                        .fill(Color.accentColor)
                                        .frame(width: 2)
                                        .frame(maxHeight: .infinity)
                                }
                                .frame(height: 28 + CGFloat(comp.layers.count) * (rowHeight + 1))
                                .offset(x: playheadX - 6)
                                .allowsHitTesting(false)
                            }
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No Active Composition",
                systemImage: "film.stack",
                description: Text("Tap the folder button above to create a composition or open the demo project.")
            )
        }
    }

    private func layerHeaderRow(_ layer: LayerInfo) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        return HStack(spacing: 6) {
            // Eye visibility toggle
            Button {
                Task { await engine.toggleLayerSwitch(layerId: layer.id, switchName: "video") }
            } label: {
                Image(systemName: layer.switches.video ? "eye.fill" : "eye.slash")
                    .font(.system(size: 11))
                    .foregroundStyle(layer.switches.video ? .white.opacity(0.85) : .white.opacity(0.28))
                    .frame(width: 22, height: 22)
            }

            Image(systemName: layer.systemIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(layer.accentColor)

            Text(layer.name)
                .font(.caption.weight(isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? .white : .white.opacity(0.85))
                .lineLimit(1)

            Spacer(minLength: 2)

            if isSelected {
                Button {
                    onOpenInspector()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22, height: 22)
                }
            } else if layer.switches.threeD {
                Text("3D")
                    .font(.system(size: 8, weight: .black))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.cyan.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .background(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await engine.selectLayer(id: layer.id) }
        }
        .onTapGesture(count: 2) {
            Task {
                await engine.selectLayer(id: layer.id)
                onOpenInspector()
            }
        }
    }

    private func layerTrackBar(layer: LayerInfo, duration: Double, width: CGFloat) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        let startX = CGFloat(max(0, layer.inPoint)) * pixelsPerSecond
        let endX = CGFloat(min(duration, max(layer.inPoint + 0.05, layer.outPoint))) * pixelsPerSecond
        let barW = max(14, endX - startX)

        // Gather keyframe timestamps if this is the selected layer
        let keyTimes: [Double] = {
            guard isSelected, let tree = engine.snapshot?.selectedLayerTree, tree.id == layer.id else {
                return []
            }
            let all = tree.properties.flattenedLeaves().flatMap { $0.keys ?? [] }.map(\.time)
            return Array(Set(all.map { ($0 * 100).rounded() / 100 })).sorted()
        }()

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(isSelected ? Color.white.opacity(0.04) : Color.clear)

            // Colored duration bar
            RoundedRectangle(cornerRadius: 6)
                .fill(layer.accentColor.opacity(layer.switches.video ? 0.42 : 0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? Color.white : layer.accentColor.opacity(0.75), lineWidth: isSelected ? 1.5 : 1)
                )
                .frame(width: barW, height: 28)
                .overlay(alignment: .leading) {
                    Text(layer.name)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                }
                .offset(x: startX)

            // Golden keyframe diamonds
            ForEach(keyTimes, id: \.self) { t in
                let kx = CGFloat(max(0, layer.start + t)) * pixelsPerSecond
                Rectangle()
                    .fill(Color.yellow)
                    .frame(width: 7, height: 7)
                    .rotationEffect(.degrees(45))
                    .shadow(color: .black.opacity(0.7), radius: 2)
                    .offset(x: kx - 3.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await engine.selectLayer(id: layer.id) }
        }
    }

    private func timeRuler(duration: Double, width: CGFloat) -> some View {
        Canvas { ctx, size in
            let totalSecs = Int(ceil(duration))
            for sec in 0...totalSecs {
                let x = CGFloat(sec) * pixelsPerSecond
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height - 10))
                path.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 1)

                let label = Text("\(sec)s").font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
                ctx.draw(label, at: CGPoint(x: x + 12, y: 8))

                // Half-second minor tick
                let halfX = x + pixelsPerSecond * 0.5
                if halfX < size.width {
                    var minor = Path()
                    minor.move(to: CGPoint(x: halfX, y: size.height - 5))
                    minor.addLine(to: CGPoint(x: halfX, y: size.height))
                    ctx.stroke(minor, with: .color(.white.opacity(0.18)), lineWidth: 1)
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
}

private struct TriangleDown: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
