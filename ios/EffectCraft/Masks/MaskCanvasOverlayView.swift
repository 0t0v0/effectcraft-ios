import SwiftUI

/// Interactive zoom-aware on-canvas Mask & Roto Brush overlay rendered directly
/// aligned to the composition viewport frame.
///
/// Supports:
/// - Pen tool (tap for corner vertices, drag for smooth Bezier handles, tap first vertex to close)
/// - Select/Edit tool (move vertices, drag independent/smooth/symmetric incoming & outgoing Bezier handles, pick masks)
/// - Add Vertex (click curve segment), Delete Vertex, Convert Vertex (Corner / Smooth / Symmetric)
/// - Interactive Rectangle & Ellipse mask drag creation
/// - Freehand mask drawing with RDP simplification + Catmull-Rom Bezier fitting
/// - Roto Brush Foreground (+), Background (-), and Refine Edge stroke painting
struct MaskCanvasOverlayView: View {
    @EnvironmentObject private var engine: EffectCraftEngine
    @ObservedObject var maskState: MaskEditorState
    var autoTracker: VisionAutoRotoTracker? = nil

    let compWidth: Double
    let compHeight: Double
    let zoomScale: CGFloat

    private enum DragTarget: Equatable {
        case vertex(maskUid: UInt64, index: Int)
        case inHandle(maskUid: UInt64, index: Int)
        case outHandle(maskUid: UInt64, index: Int)
    }

    @State private var dragTarget: DragTarget?
    @State private var liveEditMaskUid: UInt64?
    @State private var liveEditPath: MaskPathData?
    @State private var penStartLayer: Vec2D?
    @State private var penOutTangentLayer: Vec2D = Vec2D(0, 0)
    @State private var penClosingHover: Bool = false
    @State private var lastSyncTime: CFAbsoluteTime = 0

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let masks = MaskEditorState.extractMasks(from: engine.snapshot)
            let layerTransform = MaskEditorState.extractLayerTransform(from: engine.snapshot)
            let invZoom = 1.0 / max(0.5, zoomScale)

            ZStack {
                Canvas { ctx, canvasSize in
                    drawAllMasks(
                        ctx: &ctx,
                        canvasSize: canvasSize,
                        masks: masks,
                        transform: layerTransform,
                        invZoom: invZoom
                    )
                    drawTrackedObjectOverlay(
                        ctx: &ctx,
                        canvasSize: canvasSize,
                        transform: layerTransform,
                        invZoom: invZoom
                    )
                    drawLiveDraftOverlays(
                        ctx: &ctx,
                        canvasSize: canvasSize,
                        transform: layerTransform,
                        invZoom: invZoom
                    )
                }
                .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        handleDragChanged(
                            value: value,
                            canvasSize: size,
                            masks: masks,
                            transform: layerTransform,
                            invZoom: invZoom
                        )
                    }
                    .onEnded { value in
                        handleDragEnded(
                            value: value,
                            canvasSize: size,
                            masks: masks,
                            transform: layerTransform,
                            invZoom: invZoom
                        )
                    }
            )
            .onChange(of: engine.selectedLayerId) { _, _ in
                resetTransientEditState()
                maskState.selectedMaskUid = nil
                maskState.selectedVertexIndex = nil
            }
        }
    }

    // MARK: - Coordinate Conversion (Overlay <-> Comp <-> Layer)

    private func overlayToLayer(_ pt: CGPoint, canvasSize: CGSize, transform: LayerTransform2D) -> Vec2D {
        let compX = Double(pt.x / max(1, canvasSize.width)) * compWidth
        let compY = Double(pt.y / max(1, canvasSize.height)) * compHeight
        return transform.compToLayer(Vec2D(compX, compY))
    }

    private func layerToOverlay(_ pt: Vec2D, canvasSize: CGSize, transform: LayerTransform2D) -> CGPoint {
        let comp = transform.layerToComp(pt)
        let ox = CGFloat(comp.x / max(1, compWidth)) * canvasSize.width
        let oy = CGFloat(comp.y / max(1, compHeight)) * canvasSize.height
        return CGPoint(x: ox, y: oy)
    }

    private func overlayScalePerLayerPixel(canvasSize: CGSize, transform: LayerTransform2D) -> CGFloat {
        let sx = abs(transform.scalePercent.x) / 100.0
        let sy = abs(transform.scalePercent.y) / 100.0
        let avgLayerScale = max(0.05, (sx + sy) * 0.5)
        let compToOverlay = min(canvasSize.width / max(1, CGFloat(compWidth)), canvasSize.height / max(1, CGFloat(compHeight)))
        return compToOverlay * CGFloat(avgLayerScale)
    }

    private func effectivePath(for mask: LayerMaskState) -> MaskPathData {
        if liveEditMaskUid == mask.uid, let liveEditPath {
            return liveEditPath
        }
        return mask.pathData
    }

    private func resolvedSelectedMask(in masks: [LayerMaskState]) -> LayerMaskState? {
        if let uid = maskState.selectedMaskUid, let found = masks.first(where: { $0.uid == uid }) {
            return found
        }
        return masks.first
    }

    private func resetTransientEditState() {
        dragTarget = nil
        liveEditMaskUid = nil
        liveEditPath = nil
        penStartLayer = nil
        penOutTangentLayer = Vec2D(0, 0)
        penClosingHover = false
        maskState.activeStrokePointsLayer = []
        maskState.activeDragRectLayer = nil
    }

    // MARK: - Canvas Rendering

    private func drawAllMasks(
        ctx: inout GraphicsContext,
        canvasSize: CGSize,
        masks: [LayerMaskState],
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        let selectedUid = resolvedSelectedMask(in: masks)?.uid

        for mask in masks {
            guard mask.enabled else { continue }
            let pathData = effectivePath(for: mask)
            guard !pathData.vertices.isEmpty else { continue }

            let isSelected = (mask.uid == selectedUid)
            let baseColor = mask.swiftUIColor
            let strokeWidth: CGFloat = (isSelected ? 2.2 : 1.3) * invZoom

            var cgPath = Path()
            if pathData.vertices.count == 1 {
                let p0 = layerToOverlay(pathData.vertices[0], canvasSize: canvasSize, transform: transform)
                cgPath.move(to: p0)
            } else {
                for seg in 0..<pathData.segmentCount {
                    guard let (p0, p1, p2, p3) = pathData.segmentControlPoints(segment: seg) else { continue }
                    let s0 = layerToOverlay(p0, canvasSize: canvasSize, transform: transform)
                    let s1 = layerToOverlay(p1, canvasSize: canvasSize, transform: transform)
                    let s2 = layerToOverlay(p2, canvasSize: canvasSize, transform: transform)
                    let s3 = layerToOverlay(p3, canvasSize: canvasSize, transform: transform)
                    if seg == 0 { cgPath.move(to: s0) }
                    cgPath.addCurve(to: s3, control1: s1, control2: s2)
                }
                if pathData.closed {
                    cgPath.closeSubpath()
                }
            }

            // Dark halo underneath for contrast over bright footage
            ctx.stroke(
                cgPath,
                with: .color(.black.opacity(isSelected ? 0.65 : 0.35)),
                style: StrokeStyle(lineWidth: strokeWidth + 1.8 * invZoom, lineCap: .round, lineJoin: .round)
            )

            // Main mask path stroke (dashed when unselected or mode == None)
            let dash: [CGFloat] = (!isSelected || mask.mode == .none) ? [6 * invZoom, 4 * invZoom] : []
            ctx.stroke(
                cgPath,
                with: .color(isSelected ? baseColor : baseColor.opacity(0.60)),
                style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round, dash: dash)
            )

            // Draw vertices and Bezier tangent handles for the selected mask
            if isSelected {
                drawMaskHandles(
                    ctx: &ctx,
                    canvasSize: canvasSize,
                    mask: mask,
                    pathData: pathData,
                    transform: transform,
                    invZoom: invZoom
                )
            }
        }
    }

    private func drawMaskHandles(
        ctx: inout GraphicsContext,
        canvasSize: CGSize,
        mask: LayerMaskState,
        pathData: MaskPathData,
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        let baseColor = mask.swiftUIColor
        let vSize: CGFloat = 7.5 * invZoom
        let handleRadius: CGFloat = 3.8 * invZoom
        let armWidth: CGFloat = 1.15 * invZoom

        for i in 0..<pathData.vertices.count {
            let vLayer = pathData.vertices[i]
            let vScreen = layerToOverlay(vLayer, canvasSize: canvasSize, transform: transform)
            let isSelectedVertex = (maskState.selectedVertexIndex == i)

            // Draw incoming & outgoing Bezier tangent handles when non-zero (and mask unlocked)
            if !mask.locked {
                let inT = pathData.inTangents[i]
                let outT = pathData.outTangents[i]
                let inMag = hypot(inT.x, inT.y)
                let outMag = hypot(outT.x, outT.y)

                if inMag > 0.5 {
                    let hScreen = layerToOverlay(vLayer + inT, canvasSize: canvasSize, transform: transform)
                    var arm = Path()
                    arm.move(to: vScreen)
                    arm.addLine(to: hScreen)
                    ctx.stroke(arm, with: .color(.white.opacity(0.85)), lineWidth: armWidth)
                    let knobRect = CGRect(
                        x: hScreen.x - handleRadius,
                        y: hScreen.y - handleRadius,
                        width: handleRadius * 2,
                        height: handleRadius * 2
                    )
                    ctx.fill(Path(ellipseIn: knobRect), with: .color(isSelectedVertex ? Color.cyan : .white))
                    ctx.stroke(Path(ellipseIn: knobRect), with: .color(.black.opacity(0.75)), lineWidth: 1.0 * invZoom)
                }

                if outMag > 0.5 {
                    let hScreen = layerToOverlay(vLayer + outT, canvasSize: canvasSize, transform: transform)
                    var arm = Path()
                    arm.move(to: vScreen)
                    arm.addLine(to: hScreen)
                    ctx.stroke(arm, with: .color(.white.opacity(0.85)), lineWidth: armWidth)
                    let knobRect = CGRect(
                        x: hScreen.x - handleRadius,
                        y: hScreen.y - handleRadius,
                        width: handleRadius * 2,
                        height: handleRadius * 2
                    )
                    ctx.fill(Path(ellipseIn: knobRect), with: .color(isSelectedVertex ? Color.yellow : baseColor))
                    ctx.stroke(Path(ellipseIn: knobRect), with: .color(.black.opacity(0.75)), lineWidth: 1.0 * invZoom)
                }
            }

            // Vertex marker: double-ring on vertex 0 (first vertex / close target), square for normal vertices
            let rect = CGRect(x: vScreen.x - vSize / 2, y: vScreen.y - vSize / 2, width: vSize, height: vSize)
            if i == 0 {
                let outer = rect.insetBy(dx: -2.2 * invZoom, dy: -2.2 * invZoom)
                let ringColor: Color = penClosingHover ? .green : baseColor
                ctx.stroke(Path(ellipseIn: outer), with: .color(ringColor), lineWidth: 1.6 * invZoom)
            }

            let fillColor: Color = mask.locked ? .gray : (isSelectedVertex ? .white : baseColor)
            ctx.fill(Path(rect), with: .color(fillColor))
            ctx.stroke(Path(rect), with: .color(.black.opacity(0.85)), lineWidth: 1.2 * invZoom)
        }
    }

    private func drawTrackedObjectOverlay(
        ctx: inout GraphicsContext,
        canvasSize: CGSize,
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        guard let tracker = autoTracker,
              let lid = engine.selectedLayerId,
              tracker.activeLayerId == lid,
              let layer = engine.selectedLayer
        else { return }

        let fps = max(1.0, engine.activeComp?.frameRate ?? 30.0)
        let curFrame = Int(floor((engine.currentTime - layer.start) * fps + 1e-4))
        guard let metrics = tracker.metrics(for: curFrame), let box = metrics.boundingBox else { return }

        let lw = engine.snapshot?.selectedLayerSize?.first ?? compWidth
        let lh = (engine.snapshot?.selectedLayerSize?.count ?? 0) > 1 ? (engine.snapshot?.selectedLayerSize?[1] ?? compHeight) : compHeight
        let tl = layerToOverlay(Vec2D(box.minX * lw, box.minY * lh), canvasSize: canvasSize, transform: transform)
        let tr = layerToOverlay(Vec2D(box.maxX * lw, box.minY * lh), canvasSize: canvasSize, transform: transform)
        let br = layerToOverlay(Vec2D(box.maxX * lw, box.maxY * lh), canvasSize: canvasSize, transform: transform)
        let bl = layerToOverlay(Vec2D(box.minX * lw, box.maxY * lh), canvasSize: canvasSize, transform: transform)

        var boxPath = Path()
        boxPath.move(to: tl)
        boxPath.addLine(to: tr)
        boxPath.addLine(to: br)
        boxPath.addLine(to: bl)
        boxPath.closeSubpath()

        let boxColor: Color = metrics.isOccluded
            ? .red
            : (metrics.confidence < 0.45 ? .orange : (metrics.isUserCorrected ? .cyan : .green))
        ctx.stroke(
            boxPath,
            with: .color(boxColor.opacity(0.92)),
            style: StrokeStyle(lineWidth: 1.8 * invZoom, dash: metrics.isOccluded ? [5 * invZoom, 4 * invZoom] : [8 * invZoom, 3 * invZoom])
        )

        if let c = metrics.centroid {
            let cs = layerToOverlay(Vec2D(c.x * lw, c.y * lh), canvasSize: canvasSize, transform: transform)
            let r = 4.5 * invZoom
            ctx.fill(Path(ellipseIn: CGRect(x: cs.x - r, y: cs.y - r, width: r * 2, height: r * 2)), with: .color(boxColor))
        }
    }

    private func drawLiveDraftOverlays(
        ctx: inout GraphicsContext,
        canvasSize: CGSize,
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        // 1. Live Pen handle pull preview
        if let start = penStartLayer {
            let vScreen = layerToOverlay(start, canvasSize: canvasSize, transform: transform)
            let outLen = hypot(penOutTangentLayer.x, penOutTangentLayer.y)
            if outLen > 1.0 {
                let hOut = layerToOverlay(start + penOutTangentLayer, canvasSize: canvasSize, transform: transform)
                let hIn = layerToOverlay(start - penOutTangentLayer, canvasSize: canvasSize, transform: transform)
                var arm = Path()
                arm.move(to: hIn)
                arm.addLine(to: hOut)
                ctx.stroke(arm, with: .color(.yellow), lineWidth: 1.4 * invZoom)

                let r = 4.0 * invZoom
                ctx.fill(Path(ellipseIn: CGRect(x: hOut.x - r, y: hOut.y - r, width: r * 2, height: r * 2)), with: .color(.yellow))
                ctx.fill(Path(ellipseIn: CGRect(x: hIn.x - r, y: hIn.y - r, width: r * 2, height: r * 2)), with: .color(.cyan))
            }
            let r = 4.5 * invZoom
            ctx.fill(Path(ellipseIn: CGRect(x: vScreen.x - r, y: vScreen.y - r, width: r * 2, height: r * 2)), with: .color(.white))
        }

        // 2. Live Rectangle / Ellipse shape drag preview
        if let dragRect = maskState.activeDragRectLayer {
            let p1 = layerToOverlay(dragRect.start, canvasSize: canvasSize, transform: transform)
            let p2 = layerToOverlay(dragRect.end, canvasSize: canvasSize, transform: transform)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            let shapePath = (maskState.activeTool == .ellipse) ? Path(ellipseIn: rect) : Path(rect)
            ctx.fill(shapePath, with: .color(AETheme.blue.opacity(0.14)))
            ctx.stroke(
                shapePath,
                with: .color(AETheme.keyYellow),
                style: StrokeStyle(lineWidth: 2.0 * invZoom, dash: [5 * invZoom, 3 * invZoom])
            )
        }

        // 3. Live Freehand or Roto Brush stroke trail
        let pts = maskState.activeStrokePointsLayer
        if !pts.isEmpty {
            var strokePath = Path()
            let screenPts = pts.map { layerToOverlay($0, canvasSize: canvasSize, transform: transform) }
            if let first = screenPts.first {
                strokePath.move(to: first)
                for p in screenPts.dropFirst() {
                    strokePath.addLine(to: p)
                }
            }

            if maskState.activeTool.isRotoTool {
                let color: Color = {
                    switch maskState.activeTool {
                    case .rotoForeground: return Color.green.opacity(0.75)
                    case .rotoBackground: return Color.red.opacity(0.75)
                    case .rotoRefineEdge: return Color.cyan.opacity(0.75)
                    default: return Color.green.opacity(0.75)
                    }
                }()
                let diaLayer = (maskState.activeTool == .rotoRefineEdge)
                    ? maskState.roto.refineDiameter
                    : maskState.roto.brushDiameter
                let brushDiaOverlay = max(3.0 * invZoom, CGFloat(diaLayer) * overlayScalePerLayerPixel(canvasSize: canvasSize, transform: transform))
                ctx.stroke(
                    strokePath,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: brushDiaOverlay, lineCap: .round, lineJoin: .round)
                )
                if let tip = screenPts.last {
                    let r = brushDiaOverlay / 2.0
                    let tipRect = CGRect(x: tip.x - r, y: tip.y - r, width: brushDiaOverlay, height: brushDiaOverlay)
                    ctx.stroke(Path(ellipseIn: tipRect), with: .color(.white), lineWidth: 1.3 * invZoom)
                }
            } else {
                // Freehand mask trail
                ctx.stroke(
                    strokePath,
                    with: .color(AETheme.keyYellow),
                    style: StrokeStyle(lineWidth: 2.0 * invZoom, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleDragChanged(
        value: DragGesture.Value,
        canvasSize: CGSize,
        masks: [LayerMaskState],
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        guard let lid = engine.selectedLayerId else { return }
        let hitRadius: CGFloat = 20.0 * invZoom
        let currentLayer = overlayToLayer(value.location, canvasSize: canvasSize, transform: transform)
        let startLayer = overlayToLayer(value.startLocation, canvasSize: canvasSize, transform: transform)

        switch maskState.activeTool {
        case .pen:
            if penStartLayer == nil {
                penStartLayer = startLayer
                if let sel = resolvedSelectedMask(in: masks),
                   !sel.locked,
                   !sel.pathData.closed,
                   sel.pathData.vertices.count >= 3
                {
                    let v0Screen = layerToOverlay(sel.pathData.vertices[0], canvasSize: canvasSize, transform: transform)
                    let dist = hypot(value.startLocation.x - v0Screen.x, value.startLocation.y - v0Screen.y)
                    penClosingHover = dist <= hitRadius
                } else {
                    penClosingHover = false
                }
            }
            if !penClosingHover, let start = penStartLayer {
                let dragPx = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                if dragPx > 6.0 * invZoom {
                    penOutTangentLayer = currentLayer - start
                } else {
                    penOutTangentLayer = Vec2D(0, 0)
                }
            }

        case .select:
            if dragTarget == nil {
                if let sel = resolvedSelectedMask(in: masks), !sel.locked {
                    if let target = hitTestHandlesAndVertices(
                        at: value.startLocation,
                        mask: sel,
                        canvasSize: canvasSize,
                        transform: transform,
                        hitRadius: hitRadius
                    ) {
                        dragTarget = target
                        liveEditMaskUid = sel.uid
                        liveEditPath = sel.pathData
                        switch target {
                        case .vertex(_, let idx), .inHandle(_, let idx), .outHandle(_, let idx):
                            maskState.selectedMaskUid = sel.uid
                            maskState.selectedVertexIndex = idx
                        }
                    }
                }
                if dragTarget == nil {
                    if let picked = pickMask(at: value.startLocation, masks: masks, canvasSize: canvasSize, transform: transform, hitRadius: hitRadius) {
                        maskState.selectedMaskUid = picked.uid
                        maskState.selectedVertexIndex = nil
                    }
                }
            }

            guard let target = dragTarget, var path = liveEditPath else { return }
            switch target {
            case .vertex(let maskUid, let idx):
                guard idx < path.vertices.count else { return }
                path.vertices[idx] = currentLayer
                liveEditPath = path
                throttledSyncVertex(
                    layerId: lid,
                    maskUid: maskUid,
                    index: idx,
                    point: currentLayer.array,
                    inT: nil,
                    outT: nil,
                    mergeKey: "mask-vtx-\(maskUid)-\(idx)"
                )

            case .inHandle(let maskUid, let idx):
                guard idx < path.vertices.count else { return }
                let relIn = currentLayer - path.vertices[idx]
                let relOut = pairedOppositeTangent(dragged: relIn, existingOpposite: path.outTangents[idx])
                path.inTangents[idx] = relIn
                path.outTangents[idx] = relOut
                liveEditPath = path
                throttledSyncVertex(
                    layerId: lid,
                    maskUid: maskUid,
                    index: idx,
                    point: nil,
                    inT: relIn.array,
                    outT: relOut.array,
                    mergeKey: "mask-in-\(maskUid)-\(idx)"
                )

            case .outHandle(let maskUid, let idx):
                guard idx < path.vertices.count else { return }
                let relOut = currentLayer - path.vertices[idx]
                let relIn = pairedOppositeTangent(dragged: relOut, existingOpposite: path.inTangents[idx])
                path.outTangents[idx] = relOut
                path.inTangents[idx] = relIn
                liveEditPath = path
                throttledSyncVertex(
                    layerId: lid,
                    maskUid: maskUid,
                    index: idx,
                    point: nil,
                    inT: relIn.array,
                    outT: relOut.array,
                    mergeKey: "mask-out-\(maskUid)-\(idx)"
                )
            }

        case .rectangle, .ellipse:
            maskState.activeDragRectLayer = (startLayer, currentLayer)

        case .freehand, .rotoForeground, .rotoBackground, .rotoRefineEdge:
            if let last = maskState.activeStrokePointsLayer.last {
                if last.distance(to: currentLayer) >= 3.0 {
                    maskState.activeStrokePointsLayer.append(currentLayer)
                }
            } else {
                maskState.activeStrokePointsLayer = [currentLayer]
            }

        case .addVertex, .deleteVertex, .convertVertex, .autoRotoSelect:
            break
        }
    }

    private func handleDragEnded(
        value: DragGesture.Value,
        canvasSize: CGSize,
        masks: [LayerMaskState],
        transform: LayerTransform2D,
        invZoom: CGFloat
    ) {
        guard let lid = engine.selectedLayerId else {
            resetTransientEditState()
            return
        }
        let hitRadius: CGFloat = 22.0 * invZoom
        let endLayer = overlayToLayer(value.location, canvasSize: canvasSize, transform: transform)

        switch maskState.activeTool {
        case .autoRotoSelect:
            if let tracker = autoTracker {
                Task {
                    await tracker.selectObjectOnPreview(engine: engine, layerId: lid, layerPoint: endLayer)
                    maskState.syncRotoStatus(from: engine.snapshot)
                }
            }

        case .pen:
            let start = penStartLayer ?? endLayer
            let outT = penOutTangentLayer
            let inT = Vec2D(-outT.x, -outT.y)
            let shouldClose = penClosingHover
            penStartLayer = nil
            penOutTangentLayer = Vec2D(0, 0)
            penClosingHover = false

            if shouldClose, let sel = resolvedSelectedMask(in: masks), !sel.locked {
                Task {
                    await engine.setMaskClosed(layerId: lid, maskUid: sel.uid, closed: true)
                    maskState.selectedMaskUid = sel.uid
                }
            } else if let sel = resolvedSelectedMask(in: masks), !sel.locked, !sel.pathData.closed {
                let targetUid = sel.uid
                let newVertexIdx = sel.pathData.vertices.count
                Task {
                    await engine.addMaskVertex(
                        layerId: lid,
                        maskUid: targetUid,
                        point: start.array,
                        inTangent: inT.array,
                        outTangent: outT.array
                    )
                    maskState.selectedMaskUid = targetUid
                    maskState.selectedVertexIndex = newVertexIdx
                }
            } else {
                let existingUids = Set(masks.map(\.uid))
                Task {
                    let ok = await engine.createMaskFromPath(
                        vertices: [start.array],
                        inTangents: [inT.array],
                        outTangents: [outT.array],
                        closed: false,
                        mode: "Add"
                    )
                    if ok {
                        let updated = MaskEditorState.extractMasks(from: engine.snapshot)
                        if let created = updated.first(where: { !existingUids.contains($0.uid) }) ?? updated.last {
                            maskState.selectedMaskUid = created.uid
                            maskState.selectedVertexIndex = 0
                        }
                    }
                }
            }

        case .select:
            if let target = dragTarget, let path = liveEditPath {
                Task {
                    switch target {
                    case .vertex(let maskUid, let idx) where idx < path.vertices.count:
                        await engine.setMaskVertex(
                            layerId: lid,
                            maskUid: maskUid,
                            index: idx,
                            point: path.vertices[idx].array,
                            mergeKey: "mask-vtx-\(maskUid)-\(idx)"
                        )
                    case .inHandle(let maskUid, let idx) where idx < path.vertices.count:
                        await engine.setMaskVertex(
                            layerId: lid,
                            maskUid: maskUid,
                            index: idx,
                            inTangent: path.inTangents[idx].array,
                            outTangent: path.outTangents[idx].array,
                            mergeKey: "mask-in-\(maskUid)-\(idx)"
                        )
                    case .outHandle(let maskUid, let idx) where idx < path.vertices.count:
                        await engine.setMaskVertex(
                            layerId: lid,
                            maskUid: maskUid,
                            index: idx,
                            inTangent: path.inTangents[idx].array,
                            outTangent: path.outTangents[idx].array,
                            mergeKey: "mask-out-\(maskUid)-\(idx)"
                        )
                    default:
                        break
                    }
                    dragTarget = nil
                    liveEditMaskUid = nil
                    liveEditPath = nil
                }
            } else {
                dragTarget = nil
                liveEditMaskUid = nil
                liveEditPath = nil
            }

        case .addVertex:
            guard let targetMask = resolvedSelectedMask(in: masks), !targetMask.locked else { return }
            if let hit = targetMask.pathData.closestSegment(to: endLayer) {
                Task {
                    await engine.insertMaskVertex(
                        layerId: lid,
                        maskUid: targetMask.uid,
                        segment: hit.segment,
                        t: hit.t
                    )
                    maskState.selectedMaskUid = targetMask.uid
                    maskState.selectedVertexIndex = hit.segment + 1
                }
            }

        case .deleteVertex:
            guard let targetMask = resolvedSelectedMask(in: masks), !targetMask.locked else { return }
            if let idx = nearestVertexIndex(
                at: value.location,
                pathData: targetMask.pathData,
                canvasSize: canvasSize,
                transform: transform,
                maxDistance: hitRadius * 1.4
            ) {
                Task {
                    await engine.deleteMaskVertex(layerId: lid, maskUid: targetMask.uid, index: idx)
                    maskState.selectedVertexIndex = nil
                }
            }

        case .convertVertex:
            guard let targetMask = resolvedSelectedMask(in: masks), !targetMask.locked else { return }
            if let idx = nearestVertexIndex(
                at: value.location,
                pathData: targetMask.pathData,
                canvasSize: canvasSize,
                transform: transform,
                maxDistance: hitRadius * 1.4
            ) {
                let currentKind = targetMask.pathData.inferredKind(at: idx)
                let nextKind: MaskVertexKind
                switch currentKind {
                case .corner: nextKind = .smooth
                case .smooth: nextKind = .symmetric
                case .symmetric: nextKind = .corner
                }
                let (inT, outT) = targetMask.pathData.convertedTangents(at: idx, to: nextKind)
                Task {
                    await engine.setMaskVertex(
                        layerId: lid,
                        maskUid: targetMask.uid,
                        index: idx,
                        inTangent: inT.array,
                        outTangent: outT.array
                    )
                    maskState.selectedVertexIndex = idx
                    engine.statusMessage = "تم تحويل النقطة إلى \(nextKind.arabicLabel)"
                }
            }

        case .rectangle, .ellipse:
            let drag = maskState.activeDragRectLayer
            maskState.activeDragRectLayer = nil
            let isEllipse = (maskState.activeTool == .ellipse)
            let existingUids = Set(masks.map(\.uid))

            let rect: [Double]
            if let drag, drag.start.distance(to: drag.end) > 8.0 {
                let minX = min(drag.start.x, drag.end.x)
                let minY = min(drag.start.y, drag.end.y)
                let w = max(12.0, abs(drag.end.x - drag.start.x))
                let h = max(12.0, abs(drag.end.y - drag.start.y))
                rect = [minX, minY, w, h]
            } else {
                let lw = engine.snapshot?.selectedLayerSize?.first ?? compWidth
                let lh = (engine.snapshot?.selectedLayerSize?.count ?? 0) > 1 ? (engine.snapshot?.selectedLayerSize?[1] ?? compHeight) : compHeight
                let rw = max(40.0, lw * 0.42)
                let rh = max(40.0, lh * 0.42)
                rect = [endLayer.x - rw / 2.0, endLayer.y - rh / 2.0, rw, rh]
            }

            Task {
                await engine.addShapeMask(
                    shape: isEllipse ? "ellipse" : "rect",
                    rect: rect,
                    mode: "Add",
                    label: isEllipse ? "ماسك دائري" : "ماسك مستطيل"
                )
                let updated = MaskEditorState.extractMasks(from: engine.snapshot)
                if let created = updated.first(where: { !existingUids.contains($0.uid) }) ?? updated.last {
                    maskState.selectedMaskUid = created.uid
                }
            }

        case .freehand:
            let raw = maskState.activeStrokePointsLayer
            maskState.activeStrokePointsLayer = []
            guard raw.count >= 3 else { return }
            let fitted = MaskPathData.fromFreehandStroke(raw, tolerance: max(4.0, 7.0 * Double(invZoom)), closed: true)
            guard fitted.vertices.count >= 3 else { return }
            let existingUids = Set(masks.map(\.uid))
            Task {
                let ok = await engine.createMaskFromPath(
                    vertices: fitted.vertices.map(\.array),
                    inTangents: fitted.inTangents.map(\.array),
                    outTangents: fitted.outTangents.map(\.array),
                    closed: true,
                    mode: "Add"
                )
                if ok {
                    let updated = MaskEditorState.extractMasks(from: engine.snapshot)
                    if let created = updated.first(where: { !existingUids.contains($0.uid) }) ?? updated.last {
                        maskState.selectedMaskUid = created.uid
                        engine.statusMessage = "تم إنشاء ماسك بالرسم الحر (\(fitted.vertices.count) نقطة)"
                    }
                }
            }

        case .rotoForeground, .rotoBackground, .rotoRefineEdge:
            var pts = maskState.activeStrokePointsLayer
            maskState.activeStrokePointsLayer = []
            if pts.isEmpty { pts = [endLayer] }
            let radius: Double = (maskState.activeTool == .rotoRefineEdge)
                ? max(2.0, maskState.roto.refineDiameter * 0.5)
                : max(2.0, maskState.roto.brushDiameter * 0.5)

            if (maskState.activeTool == .rotoForeground || maskState.activeTool == .rotoBackground),
               let tracker = autoTracker
            {
                let isFg = (maskState.activeTool == .rotoForeground)
                Task {
                    await tracker.applyManualCorrectionStroke(
                        engine: engine,
                        layerId: lid,
                        pointsLayer: pts,
                        radiusLayer: radius,
                        isForeground: isFg
                    )
                    maskState.syncRotoStatus(from: engine.snapshot)
                }
            } else {
                Task {
                    await engine.paintRotoStroke(
                        layerId: lid,
                        kind: "refine",
                        points: pts.map(\.array),
                        radius: radius
                    )
                    maskState.syncRotoStatus(from: engine.snapshot)
                }
            }
        }
    }

    // MARK: - Hit Testing & Tangent Constraint Helpers

    private func pairedOppositeTangent(dragged: Vec2D, existingOpposite: Vec2D) -> Vec2D {
        switch maskState.tangentEditMode {
        case .corner:
            return existingOpposite
        case .symmetric:
            return Vec2D(-dragged.x, -dragged.y)
        case .smooth:
            let draggedLen = hypot(dragged.x, dragged.y)
            guard draggedLen > 1e-4 else { return existingOpposite }
            let oppLen = hypot(existingOpposite.x, existingOpposite.y)
            let preservedLen = oppLen > 1.0 ? oppLen : draggedLen
            return Vec2D((-dragged.x / draggedLen) * preservedLen, (-dragged.y / draggedLen) * preservedLen)
        }
    }

    private func hitTestHandlesAndVertices(
        at point: CGPoint,
        mask: LayerMaskState,
        canvasSize: CGSize,
        transform: LayerTransform2D,
        hitRadius: CGFloat
    ) -> DragTarget? {
        let path = mask.pathData
        // 1. Check tangent handles first so handles close to vertices are grabbable
        for i in 0..<path.vertices.count {
            let v = path.vertices[i]
            let inT = path.inTangents[i]
            if hypot(inT.x, inT.y) > 0.5 {
                let h = layerToOverlay(v + inT, canvasSize: canvasSize, transform: transform)
                if hypot(point.x - h.x, point.y - h.y) <= hitRadius {
                    return .inHandle(maskUid: mask.uid, index: i)
                }
            }
            let outT = path.outTangents[i]
            if hypot(outT.x, outT.y) > 0.5 {
                let h = layerToOverlay(v + outT, canvasSize: canvasSize, transform: transform)
                if hypot(point.x - h.x, point.y - h.y) <= hitRadius {
                    return .outHandle(maskUid: mask.uid, index: i)
                }
            }
        }
        // 2. Check vertices
        if let vIdx = nearestVertexIndex(at: point, pathData: path, canvasSize: canvasSize, transform: transform, maxDistance: hitRadius) {
            return .vertex(maskUid: mask.uid, index: vIdx)
        }
        return nil
    }

    private func nearestVertexIndex(
        at point: CGPoint,
        pathData: MaskPathData,
        canvasSize: CGSize,
        transform: LayerTransform2D,
        maxDistance: CGFloat
    ) -> Int? {
        var bestIdx: Int?
        var bestDist = maxDistance
        for i in 0..<pathData.vertices.count {
            let s = layerToOverlay(pathData.vertices[i], canvasSize: canvasSize, transform: transform)
            let d = hypot(point.x - s.x, point.y - s.y)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    private func pickMask(
        at point: CGPoint,
        masks: [LayerMaskState],
        canvasSize: CGSize,
        transform: LayerTransform2D,
        hitRadius: CGFloat
    ) -> LayerMaskState? {
        let queryLayer = overlayToLayer(point, canvasSize: canvasSize, transform: transform)
        let scale = max(0.01, overlayScalePerLayerPixel(canvasSize: canvasSize, transform: transform))
        let maxLayerDist = Double(hitRadius / scale)

        var bestMask: LayerMaskState?
        var bestDist = maxLayerDist
        for m in masks where m.enabled {
            if let hit = m.pathData.closestSegment(to: queryLayer, samplesPerSegment: 16), hit.distance < bestDist {
                bestDist = hit.distance
                bestMask = m
            } else if m.pathData.vertices.count == 1 {
                let d = m.pathData.vertices[0].distance(to: queryLayer)
                if d < bestDist {
                    bestDist = d
                    bestMask = m
                }
            }
        }
        return bestMask
    }

    private func throttledSyncVertex(
        layerId: UInt64,
        maskUid: UInt64,
        index: Int,
        point: [Double]?,
        inT: [Double]?,
        outT: [Double]?,
        mergeKey: String
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSyncTime >= 0.05 else { return }
        lastSyncTime = now
        Task {
            await engine.setMaskVertex(
                layerId: layerId,
                maskUid: maskUid,
                index: index,
                point: point,
                inTangent: inT,
                outTangent: outT,
                mergeKey: mergeKey
            )
        }
    }
}
