import SwiftUI

struct ViewportCanvasView: View {
    @EnvironmentObject private var engine: EffectCraftEngine

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastDragLocation: CGPoint?
    @State private var showSafeGuides: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.04, green: 0.045, blue: 0.06)

                if let cgImage = engine.currentFrame {
                    ZStack {
                        if engine.showTransparencyGrid {
                            CheckerboardBackground()
                                .aspectRatio(CGFloat(cgImage.width) / max(1, CGFloat(cgImage.height)), contentMode: .fit)
                        }

                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .overlay {
                                if showSafeGuides {
                                    SafeGuidesOverlay()
                                }
                            }
                    }
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .gesture(layerMoveGesture(in: geo.size, frameWidth: CGFloat(cgImage.width), frameHeight: CGFloat(cgImage.height)))
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                zoomScale = max(0.5, min(6.0, lastZoomScale * value))
                            }
                            .onEnded { _ in
                                lastZoomScale = zoomScale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(duration: 0.25)) {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                            panOffset = .zero
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(Color.accentColor)
                        Text("Rendering with EffectCraft...")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }

                // Bottom-left Engine / Metal Telemetry HUD
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            showSafeGuides.toggle()
                        } label: {
                            Image(systemName: showSafeGuides ? "viewfinder.circle.fill" : "viewfinder.circle")
                                .font(.system(size: 16))
                                .foregroundStyle(showSafeGuides ? Color.accentColor : .white.opacity(0.55))
                                .padding(6)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(engine.usedGpu ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(engine.usedGpu ? "Metal GPU" : "CPU")
                                .font(.caption2.weight(.semibold))
                            Text(String(format: "· %.1f ms", engine.renderMs))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.55), in: Capsule())

                        if let comp = engine.activeComp {
                            Text("\(comp.width)×\(comp.height) · \(Int(comp.frameRate.rounded()))fps")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55), in: Capsule())
                        }

                        Spacer()

                        if zoomScale != 1.0 {
                            Text("\(Int(zoomScale * 100))%")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55), in: Capsule())
                        }
                    }
                }
                .padding(8)
            }
            .clipped()
        }
    }

    private func layerMoveGesture(in viewport: CGSize, frameWidth: CGFloat, frameHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard let comp = engine.activeComp, engine.selectedLayerId != nil else {
                    panOffset = value.translation
                    return
                }
                let prev = lastDragLocation ?? value.startLocation
                let dxScreen = value.location.x - prev.x
                let dyScreen = value.location.y - prev.y
                lastDragLocation = value.location

                // Map screen pixels to composition pixels
                let fitScale = min(viewport.width / max(1, frameWidth), viewport.height / max(1, frameHeight)) * zoomScale
                let compPerScreenX = (CGFloat(comp.width) / max(1, frameWidth)) / max(0.01, fitScale)
                let compPerScreenY = (CGFloat(comp.height) / max(1, frameHeight)) / max(0.01, fitScale)

                let dxComp = Double(dxScreen * compPerScreenX)
                let dyComp = Double(dyScreen * compPerScreenY)

                Task {
                    await engine.moveLayerPosition(deltaX: dxComp, deltaY: dyComp, merge: true)
                }
            }
            .onEnded { _ in
                lastDragLocation = nil
                Task { await engine.refreshSnapshot() }
            }
    }
}

private struct SafeGuidesOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Rectangle()
                    .stroke(Color.cyan.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(width: w * 0.9, height: h * 0.9)
                Rectangle()
                    .stroke(Color.yellow.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(width: w * 0.8, height: h * 0.8)
                Path { p in
                    p.move(to: CGPoint(x: w / 2, y: 0))
                    p.addLine(to: CGPoint(x: w / 2, y: h))
                    p.move(to: CGPoint(x: 0, y: h / 2))
                    p.addLine(to: CGPoint(x: w, y: h / 2))
                }
                .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }
}

private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { ctx, size in
            let cell: CGFloat = 10
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for r in 0..<rows {
                for c in 0..<cols {
                    let isLight = (r + c).isMultiple(of: 2)
                    let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                    ctx.fill(Path(rect), with: .color(isLight ? Color.white.opacity(0.16) : Color.white.opacity(0.06)))
                }
            }
        }
    }
}
