import SwiftUI

struct GraphEditorSheet: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @Environment(\.dismiss) private var dismiss

    private var animatedProperties: [PropNode] {
        guard let tree = engine.snapshot?.selectedLayerTree else { return [] }
        return tree.properties.flattenedLeaves().filter(\.isAnimated)
    }

    @State private var selectedPropPath: String?

    private var activeProperty: PropNode? {
        if let path = selectedPropPath {
            return animatedProperties.first(where: { $0.path == path }) ?? animatedProperties.first
        }
        return animatedProperties.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if animatedProperties.isEmpty {
                    ContentUnavailableView(
                        "No Animated Properties",
                        systemImage: "chart.xyaxis.line",
                        description: Text("Enable the stopwatch icon on any Transform or Effect property in the Inspector to animate it with keyframes.")
                    )
                } else {
                    // Animated property selector
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(animatedProperties) { prop in
                                let isSelected = activeProperty?.path == prop.path
                                Button {
                                    selectedPropPath = prop.path
                                } label: {
                                    Text(prop.name)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }

                    // Value Graph Canvas
                    if let prop = activeProperty, let keys = prop.keys {
                        graphCanvas(keys: keys)
                            .frame(height: 220)
                            .padding(.horizontal)

                        // Keyframe list
                        List(keys) { key in
                            HStack {
                                Image(systemName: "diamond.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                                Text(String(format: "%.2fs", key.time))
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                Spacer()
                                Text("\(key.inInterp) / \(key.outInterp)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .listStyle(.insetGrouped)

                        // Easing toolbar
                        HStack(spacing: 10) {
                            easeButton("Easy Ease", which: "both")
                            easeButton("Ease In", which: "in")
                            easeButton("Ease Out", which: "out")
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    }
                }
            }
            .navigationTitle("Graph Editor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func easeButton(_ label: String, which: String) -> some View {
        Button {
            Task { await engine.applyEasyEase(which: which) }
        } label: {
            Text(label)
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
        }
    }

    private func graphCanvas(keys: [KeyframeInfo]) -> some View {
        let points: [(Double, Double)] = keys.map { k in
            let y: Double
            if let v = k.value.doubleValue {
                y = v
            } else if let arr = k.value.doubleArray, let first = arr.first {
                y = first
            } else {
                y = 0
            }
            return (k.time, y)
        }

        let minT = points.map(\.0).min() ?? 0
        let maxT = max(minT + 0.1, points.map(\.0).max() ?? 1)
        let minV = points.map(\.1).min() ?? 0
        let maxV = max(minV + 1.0, points.map(\.1).max() ?? 100)

        return Canvas { ctx, size in
            let pad: CGFloat = 18
            let w = size.width - pad * 2
            let h = size.height - pad * 2

            // Grid lines
            for i in 0...4 {
                let y = pad + h * CGFloat(i) / 4
                var line = Path()
                line.move(to: CGPoint(x: pad, y: y))
                line.addLine(to: CGPoint(x: size.width - pad, y: y))
                ctx.stroke(line, with: .color(.white.opacity(0.1)), lineWidth: 1)
            }

            guard !points.isEmpty else { return }

            let mapped: [CGPoint] = points.map { t, v in
                let nx = CGFloat((t - minT) / (maxT - minT))
                let ny = 1.0 - CGFloat((v - minV) / (maxV - minV))
                return CGPoint(x: pad + nx * w, y: pad + ny * h)
            }

            var curve = Path()
            curve.move(to: mapped[0])
            for i in 1..<mapped.count {
                let prev = mapped[i - 1]
                let curr = mapped[i]
                let midX = (prev.x + curr.x) / 2
                curve.addCurve(to: curr, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: curr.y))
            }
            ctx.stroke(curve, with: .color(Color.accentColor), lineWidth: 2.5)

            for pt in mapped {
                let diamond = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                ctx.fill(Path(ellipseIn: diamond), with: .color(.yellow))
            }
        }
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}
