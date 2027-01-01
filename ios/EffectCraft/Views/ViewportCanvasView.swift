import SwiftUI

struct ViewportCanvasView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    var maskState: MaskEditorState? = nil
    var autoTracker: VisionAutoRotoTracker? = nil

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var lastDragLocation: CGPoint?
    @State private var showSafeGuides: Bool = false
    @State private var isPanViewportMode: Bool = false

    private var isMaskEditingActive: Bool {
        (maskState?.isMaskEditMode ?? false) && !isPanViewportMode
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AETheme.panelDark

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
                                if let maskState, maskState.isMaskEditMode {
                                    MaskCanvasOverlayView(
                                        maskState: maskState,
                                        autoTracker: autoTracker,
                                        compWidth: engine.activeComp.map { Double($0.width) } ?? Double(cgImage.width),
                                        compHeight: engine.activeComp.map { Double($0.height) } ?? Double(cgImage.height),
                                        zoomScale: zoomScale
                                    )
                                    .allowsHitTesting(!isPanViewportMode)
                                }
                            }
                    }
                    .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .gesture(
                        isPanViewportMode
                            ? panViewportGesture()
                            : layerMoveGesture(in: geo.size, frameWidth: CGFloat(cgImage.width), frameHeight: CGFloat(cgImage.height)),
                        including: isMaskEditingActive ? .subviews : .all
                    )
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
                        guard !isMaskEditingActive else { return }
                        resetZoomAndPan()
                    }
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(AETheme.blue)
                        Text("جاري الرندر بمحرك EffectCraft...")
                            .font(.caption2)
                            .foregroundStyle(AETheme.textSecondary)
                    }
                }

                // Overlay HUD: Active Mask/Roto indicator + Zoom precision controls + Safe Guides
                VStack {
                    HStack(spacing: 5) {
                        if let maskState, maskState.isMaskEditMode {
                            maskViewportHud(maskState: maskState)
                        } else if zoomScale != 1.0 {
                            Text("\(Int(zoomScale * 100))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                        }

                        Spacer()

                        Button {
                            showSafeGuides.toggle()
                        } label: {
                            Image(systemName: showSafeGuides ? "viewfinder.circle.fill" : "viewfinder.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(showSafeGuides ? AETheme.blue : .white.opacity(0.55))
                                .padding(4)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                    }
                    Spacer()
                }
                .padding(6)
            }
            .environment(\.layoutDirection, .leftToRight)
            .clipped()
        }
    }

    @ViewBuilder
    private func maskViewportHud(maskState: MaskEditorState) -> some View {
        HStack(spacing: 4) {
            // Active tool pill
            HStack(spacing: 4) {
                Image(systemName: isPanViewportMode ? "hand.raised.fill" : maskState.activeTool.systemIcon)
                    .font(.system(size: 9.5, weight: .bold))
                Text(isPanViewportMode ? "تحريك الشاشة" : maskState.activeTool.arabicName)
                    .font(.system(size: 9.5, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                (isPanViewportMode ? Color.purple : (maskState.activeTool.isRotoTool ? Color.green : AETheme.keyYellow))
                    .opacity(0.82),
                in: Capsule()
            )

            // Precision zoom controls for mask vertices
            HStack(spacing: 2) {
                Button {
                    zoomScale = max(0.5, zoomScale - 0.5)
                    lastZoomScale = zoomScale
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                }
                Button {
                    resetZoomAndPan()
                } label: {
                    Text("\(Int(zoomScale * 100))%")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                }
                Button {
                    zoomScale = min(6.0, zoomScale + 0.5)
                    lastZoomScale = zoomScale
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                }
                Button {
                    isPanViewportMode.toggle()
                } label: {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isPanViewportMode ? AETheme.keyYellow : .white.opacity(0.75))
                        .frame(width: 22, height: 20)
                }
            }
            .background(Color.black.opacity(0.65), in: Capsule())

            Button {
                isPanViewportMode = false
                maskState.isMaskEditMode = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.red.opacity(0.75), in: Circle())
            }
        }
    }

    private func resetZoomAndPan() {
        withAnimation(.spring(duration: 0.25)) {
            zoomScale = 1.0
            lastZoomScale = 1.0
            panOffset = .zero
            lastPanOffset = .zero
        }
    }

    private func panViewportGesture() -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    panOffset = CGSize(
                        width: lastPanOffset.width + value.translation.width,
                        height: lastPanOffset.height + value.translation.height
                    )
                }
                .onEnded { _ in
                    lastPanOffset = panOffset
                }
        )
    }

    private func layerMoveGesture(in viewport: CGSize, frameWidth: CGFloat, frameHeight: CGFloat) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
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
        )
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
