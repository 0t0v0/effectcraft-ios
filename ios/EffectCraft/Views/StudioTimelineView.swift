import SwiftUI

struct StudioTimelineView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var onOpenInspector: () -> Void
    var onOpenAddLayer: () -> Void

    @State private var pixelsPerSecond: CGFloat = 56
    private let labelColumnWidth: CGFloat = 160
    private let rowHeight: CGFloat = 48

    var body: some View {
        if let comp = engine.activeComp {
            let duration = max(comp.duration, 1.0)
            let timelineWidth = max(240, CGFloat(duration) * pixelsPerSecond)
            let layersById = Dictionary(uniqueKeysWithValues: comp.layers.map { ($0.id, $0) })

            VStack(spacing: 0) {
                // شريط أدوات سريع مثل After Effects: إضافة نول + طبقة تعديل + ترتيب + حذف + زوم
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            Task {
                                await engine.addNullLayer()
                                onOpenInspector()
                            }
                        } label: {
                            Label("+ نول (Null)", systemImage: "viewfinder")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.purple.opacity(0.55), in: Capsule())
                        }

                        Button {
                            Task {
                                await engine.addAdjustmentLayer()
                                onOpenInspector()
                            }
                        } label: {
                            Label("+ طبقة تعديل (FX)", systemImage: "circle.lefthalf.filled")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.orange.opacity(0.55), in: Capsule())
                        }

                        Button {
                            onOpenAddLayer()
                        } label: {
                            Label("+ طبقة/ميديا", systemImage: "plus")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }

                        if let selId = engine.selectedLayerId {
                            Divider().frame(height: 16).overlay(Color.white.opacity(0.15))

                            Button {
                                Task { await engine.moveLayerOrder(layerId: selId, up: true) }
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }

                            Button {
                                Task { await engine.moveLayerOrder(layerId: selId, up: false) }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }

                            Button {
                                Task { await engine.duplicateSelectedLayers() }
                            } label: {
                                Image(systemName: "plus.square.on.square")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }

                            Button(role: .destructive) {
                                Task { await engine.deleteSelectedLayers() }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.red.opacity(0.95))
                                    .frame(width: 26, height: 26)
                                    .background(Color.red.opacity(0.15), in: Circle())
                            }
                        }

                        HStack(spacing: 4) {
                            Image(systemName: "minus.magnifyingglass")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                            Slider(value: $pixelsPerSecond, in: 24...180)
                                .frame(width: 72)
                                .tint(Color.accentColor)
                            Image(systemName: "plus.magnifyingglass")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .environment(\.layoutDirection, .leftToRight)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .background(Color.black.opacity(0.25))

                if comp.layers.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 32))
                            .foregroundStyle(.white.opacity(0.35))
                        Text("لا توجد طبقات في المشهد بعد")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                        Text("أضف فيديو أو صورة أو نص، ثم أضف نول (Null) أو طبقة تعديل (FX) لتطبيق التأثيرات والكي فريم.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button {
                            onOpenAddLayer()
                        } label: {
                            Label("إضافة أول طبقة", systemImage: "plus")
                                .font(.caption.weight(.bold))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        HStack(alignment: .top, spacing: 0) {
                            // عمود أسماء الطبقات
                            VStack(spacing: 0) {
                                HStack {
                                    Text("الطبقات (\(comp.layers.count))")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.55))
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Color.black.opacity(0.28))

                                ForEach(comp.layers) { layer in
                                    let parentName = layer.parent.flatMap { layersById[$0]?.name }
                                    layerHeaderRow(layer, parentName: parentName)
                                    Divider().overlay(Color.white.opacity(0.06))
                                }
                            }
                            .frame(width: labelColumnWidth)
                            .background(Color(red: 0.09, green: 0.095, blue: 0.125))

                            Divider().overlay(Color.white.opacity(0.1))

                            // المسطرة الزمنية وشرائط الطبقات (تتدفق من اليسار لليمين 0s -> نهاية الفيديو)
                            ScrollView(.horizontal, showsIndicators: true) {
                                ZStack(alignment: .topLeading) {
                                    VStack(spacing: 0) {
                                        timeRuler(duration: duration, width: timelineWidth)
                                            .frame(width: timelineWidth, height: 28)
                                            .background(Color.black.opacity(0.28))
                                            .highPriorityGesture(scrubGesture(duration: duration, width: timelineWidth))

                                        ForEach(comp.layers) { layer in
                                            layerTrackBar(layer: layer, duration: duration, width: timelineWidth)
                                                .frame(width: timelineWidth, height: rowHeight)
                                            Divider().overlay(Color.white.opacity(0.06))
                                        }
                                    }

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
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "لا يوجد مشهد نشط",
                systemImage: "film.stack",
                description: Text("ارجع إلى مشاريعي لإنشاء مشروع جديد.")
            )
        }
    }

    private func layerHeaderRow(_ layer: LayerInfo, parentName: String?) -> some View {
        let isSelected = engine.selectedLayerId == layer.id
        return HStack(spacing: 6) {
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

            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name)
                    .font(.caption.weight(isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.88))
                    .lineLimit(1)

                if let parentName {
                    HStack(spacing: 2) {
                        Image(systemName: "link")
                            .font(.system(size: 8))
                        Text(parentName)
                            .font(.system(size: 9))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.purple.opacity(0.95))
                }
            }

            Spacer(minLength: 2)

            if isSelected {
                Button {
                    onOpenInspector()
                } label: {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.yellow)
                        .frame(width: 24, height: 24)
                        .background(Color.yellow.opacity(0.16), in: Circle())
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

            ForEach(keyTimes, id: \.self) { t in
                let kx = CGFloat(max(0, layer.start + t)) * pixelsPerSecond
                Rectangle()
                    .fill(Color.yellow)
                    .frame(width: 8, height: 8)
                    .rotationEffect(.degrees(45))
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .offset(x: kx - 4)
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
