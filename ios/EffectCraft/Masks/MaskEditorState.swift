import Combine
import SwiftUI

/// Snapshot-backed UI model for a single mask on the selected layer.
struct LayerMaskState: Identifiable, Equatable {
    let uid: UInt64
    let name: String
    let groupPath: String
    let mode: MaskBlendMode
    let inverted: Bool
    let locked: Bool
    let enabled: Bool
    let rotoBezier: Bool
    let colorR: Double
    let colorG: Double
    let colorB: Double

    let pathData: MaskPathData
    let pathPropPath: String
    let pathKeyCount: Int

    let opacity: Double
    let opacityPropPath: String
    let opacityKeyCount: Int

    let featherX: Double
    let featherY: Double
    let featherPropPath: String
    let featherKeyCount: Int

    let expansion: Double
    let expansionPropPath: String
    let expansionKeyCount: Int

    var id: UInt64 { uid }

    var swiftUIColor: Color {
        Color(red: colorR, green: colorG, blue: colorB)
    }

    var isPathAnimated: Bool { pathKeyCount > 0 }
    var isOpacityAnimated: Bool { opacityKeyCount > 0 }
    var isFeatherAnimated: Bool { featherKeyCount > 0 }
    var isExpansionAnimated: Bool { expansionKeyCount > 0 }
}

/// Live Roto Brush tool configuration & status parsed from the Rust engine.
struct RotoToolState: Equatable {
    var brushDiameter: Double = 28.0
    var refineDiameter: Double = 18.0
    var viewMode: RotoViewMode = .alphaBoundary
    var isRunning: Bool = false
    var isFrozen: Bool = false
    var strokeCount: Int = 0
}

/// Coordinates on-canvas interactive Mask & Roto Brush editing without interfering
/// with existing viewport layer dragging when `isMaskEditMode == false`.
@MainActor
final class MaskEditorState: ObservableObject {
    @Published var isMaskEditMode: Bool = false
    @Published var activeTool: MaskToolMode = .pen
    @Published var selectedMaskUid: UInt64?
    @Published var selectedVertexIndex: Int?
    @Published var tangentEditMode: MaskVertexKind = .smooth
    @Published var roto: RotoToolState = RotoToolState()

    /// Live preview points in layer space while dragging freehand / roto / rect / ellipse.
    @Published var activeStrokePointsLayer: [Vec2D] = []
    @Published var activeDragRectLayer: (start: Vec2D, end: Vec2D)?

    /// Parses all masks on the currently selected layer from `StudioSnapshot`.
    static func extractMasks(from snapshot: StudioSnapshot?) -> [LayerMaskState] {
        guard let tree = snapshot?.selectedLayerTree,
              let masksGroup = tree.properties.findGroup(named: "masks"),
              let children = masksGroup.children
        else { return [] }

        let extraMap = snapshot?.maskMeta ?? [:]
        var result: [LayerMaskState] = []

        for (idx, maskNode) in children.enumerated() {
            let modeStr = maskNode.mask?.mode ?? "Add"
            let mode = MaskBlendMode(rawValue: modeStr) ?? .add
            let inverted = maskNode.mask?.inverted ?? false
            let extra = extraMap["\(maskNode.uid)"]
            let locked = extra?.locked ?? false
            let rotoBezier = extra?.rotoBezier ?? false
            let enabled = maskNode.enabled ?? true

            let rgb: (Double, Double, Double) = {
                if let col = extra?.color, col.count >= 3 {
                    return (Double(col[0]) / 255.0, Double(col[1]) / 255.0, Double(col[2]) / 255.0)
                }
                let fallback: [(Double, Double, Double)] = [
                    (0.98, 0.82, 0.22),
                    (0.24, 0.78, 0.98),
                    (0.96, 0.36, 0.62),
                    (0.32, 0.88, 0.54),
                    (0.74, 0.46, 0.98),
                ]
                return fallback[idx % fallback.count]
            }()

            let pathNode = maskNode.children?.first(where: { $0.matchId == "path" || $0.path.lowercased().hasSuffix("/path") })
            let opacityNode = maskNode.children?.first(where: { $0.matchId == "opacity" || $0.path.lowercased().hasSuffix("/opacity") })
            let featherNode = maskNode.children?.first(where: { $0.matchId == "feather" || $0.path.lowercased().hasSuffix("/feather") })
            let expansionNode = maskNode.children?.first(where: { $0.matchId == "expansion" || $0.path.lowercased().hasSuffix("/expansion") })

            let pathData = Self.decodePath(from: pathNode?.value)
            let opacity = opacityNode?.value?.doubleValue ?? 100.0
            let featherArr = featherNode?.value?.doubleArray ?? [0.0, 0.0]
            let fx = featherArr.first ?? 0.0
            let fy = featherArr.count > 1 ? featherArr[1] : fx
            let expansion = expansionNode?.value?.doubleValue ?? 0.0

            result.append(LayerMaskState(
                uid: maskNode.uid,
                name: maskNode.name,
                groupPath: maskNode.path,
                mode: mode,
                inverted: inverted,
                locked: locked,
                enabled: enabled,
                rotoBezier: rotoBezier,
                colorR: rgb.0,
                colorG: rgb.1,
                colorB: rgb.2,
                pathData: pathData,
                pathPropPath: pathNode?.path ?? "\(maskNode.path)/path",
                pathKeyCount: pathNode?.keys?.count ?? 0,
                opacity: opacity,
                opacityPropPath: opacityNode?.path ?? "\(maskNode.path)/opacity",
                opacityKeyCount: opacityNode?.keys?.count ?? 0,
                featherX: fx,
                featherY: fy,
                featherPropPath: featherNode?.path ?? "\(maskNode.path)/feather",
                featherKeyCount: featherNode?.keys?.count ?? 0,
                expansion: expansion,
                expansionPropPath: expansionNode?.path ?? "\(maskNode.path)/expansion",
                expansionKeyCount: expansionNode?.keys?.count ?? 0
            ))
        }
        return result
    }

    /// Extracts the selected layer's current 2D transform for exact screen <-> layer coordinate mapping.
    static func extractLayerTransform(from snapshot: StudioSnapshot?) -> LayerTransform2D {
        let compW = Double(snapshot?.comp?.width ?? 1080)
        let compH = Double(snapshot?.comp?.height ?? 1920)
        let layerSize = snapshot?.selectedLayerSize ?? [compW, compH]
        let lw = layerSize.first ?? compW
        let lh = layerSize.count > 1 ? layerSize[1] : compH

        guard let tree = snapshot?.selectedLayerTree else {
            return LayerTransform2D(
                anchor: Vec2D(lw / 2.0, lh / 2.0),
                position: Vec2D(compW / 2.0, compH / 2.0)
            )
        }

        let anchorArr = (tree.properties.find(path: "transform/anchor") ?? tree.properties.find(path: "transform/anchorPoint"))?.value?.doubleArray
        let posArr = tree.properties.find(path: "transform/position")?.value?.doubleArray
        let scaleArr = tree.properties.find(path: "transform/scale")?.value?.doubleArray
        let rot = tree.properties.find(path: "transform/rotation")?.value?.doubleValue ?? 0.0

        let anchor = (anchorArr?.count ?? 0) >= 2 ? Vec2D(anchorArr![0], anchorArr![1]) : Vec2D(lw / 2.0, lh / 2.0)
        let pos = (posArr?.count ?? 0) >= 2 ? Vec2D(posArr![0], posArr![1]) : Vec2D(compW / 2.0, compH / 2.0)
        let scale = (scaleArr?.count ?? 0) >= 2 ? Vec2D(scaleArr![0], scaleArr![1]) : Vec2D(100.0, 100.0)

        return LayerTransform2D(anchor: anchor, position: pos, scalePercent: scale, rotationDegrees: rot)
    }

    /// Decodes Rust `Value::Path(ShapePath)` JSON (`{"t":"Path","v":{...}}` or flat `{vertices:...}`).
    static func decodePath(from json: JSONValue?) -> MaskPathData {
        guard case .object(let root) = json else { return MaskPathData() }
        let obj: [String: JSONValue]
        if case .object(let inner) = root["v"] {
            obj = inner
        } else {
            obj = root
        }

        func parsePoints(_ val: JSONValue?) -> [Vec2D] {
            guard case .array(let arr) = val else { return [] }
            return arr.compactMap { item in
                guard let pair = item.doubleArray, pair.count >= 2 else { return nil }
                return Vec2D(pair[0], pair[1])
            }
        }

        let verts = parsePoints(obj["vertices"])
        let ins = parsePoints(obj["in_tangents"] ?? obj["inTangents"])
        let outs = parsePoints(obj["out_tangents"] ?? obj["outTangents"])
        let closed = obj["closed"]?.boolValue ?? false
        return MaskPathData(vertices: verts, inTangents: ins, outTangents: outs, closed: closed)
    }

    func syncRotoStatus(from snapshot: StudioSnapshot?) {
        guard case .object(let obj) = snapshot?.rotoStatus else { return }
        if let running = obj["running"]?.boolValue { roto.isRunning = running }
        if let frozen = obj["frozen"]?.boolValue { roto.isFrozen = frozen }
        if let strokes = obj["strokes"]?.intValue { roto.strokeCount = strokes }
        if case .object(let opts) = obj["options"] {
            if let d = opts["diameter"]?.doubleValue { roto.brushDiameter = d }
            if let rd = opts["refineDiameter"]?.doubleValue { roto.refineDiameter = rd }
            if let v = opts["view"]?.stringValue, let vm = RotoViewMode(rawValue: v) {
                roto.viewMode = vm
            }
        }
    }
}
