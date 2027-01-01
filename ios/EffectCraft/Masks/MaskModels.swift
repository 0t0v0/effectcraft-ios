import Foundation

// MARK: - Mask Operations & Tool Enums

/// Mask boolean compositing modes matching Rust `effectcraft_project::MaskMode::label()`.
public enum MaskBlendMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case add = "Add"
    case subtract = "Subtract"
    case intersect = "Intersect"
    case difference = "Difference"
    case lighten = "Lighten"
    case darken = "Darken"
    case none = "None"

    public var id: String { rawValue }

    public var arabicLabel: String {
        switch self {
        case .add: return "إضافة (Add)"
        case .subtract: return "طرح (Subtract)"
        case .intersect: return "تقاطع (Intersect)"
        case .difference: return "فرق (Difference)"
        case .lighten: return "تفتيح (Lighten)"
        case .darken: return "تعتيم (Darken)"
        case .none: return "بدون (None)"
        }
    }
}

/// Vertex tangent constraint mode for Pen & Bezier editing.
public enum MaskVertexKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case corner
    case smooth
    case symmetric

    public var id: String { rawValue }

    public var arabicLabel: String {
        switch self {
        case .corner: return "زاوية (Corner)"
        case .smooth: return "ناعم (Smooth)"
        case .symmetric: return "متماثل (Symmetric)"
        }
    }
}

/// Interactive on-canvas Mask & Roto Brush tools.
public enum MaskToolMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case select
    case pen
    case addVertex
    case deleteVertex
    case convertVertex
    case rectangle
    case ellipse
    case freehand
    case autoRotoSelect
    case rotoForeground
    case rotoBackground
    case rotoRefineEdge

    public var id: String { rawValue }

    public var arabicName: String {
        switch self {
        case .select: return "تحديد/تعديل"
        case .pen: return "قلم (Pen)"
        case .addVertex: return "+ نقطة"
        case .deleteVertex: return "- نقطة"
        case .convertVertex: return "تحويل نقطة"
        case .rectangle: return "مستطيل"
        case .ellipse: return "دائرة"
        case .freehand: return "رسم حر"
        case .autoRotoSelect: return "تحديد تلقائي"
        case .rotoForeground: return "روتو +"
        case .rotoBackground: return "روتو -"
        case .rotoRefineEdge: return "حواف"
        }
    }

    public var systemIcon: String {
        switch self {
        case .select: return "cursorarrow.and.square.on.square.dashed"
        case .pen: return "pencil.tip"
        case .addVertex: return "plus.circle"
        case .deleteVertex: return "minus.circle"
        case .convertVertex: return "point.topleft.down.to.point.bottomright.curvepath"
        case .rectangle: return "rectangle.dashed"
        case .ellipse: return "circle.dashed"
        case .freehand: return "scribble.variable"
        case .autoRotoSelect: return "sparkles.rectangle.stack"
        case .rotoForeground: return "paintbrush.pointed.fill"
        case .rotoBackground: return "eraser.fill"
        case .rotoRefineEdge: return "wand.and.rays"
        }
    }

    public var isRotoTool: Bool {
        switch self {
        case .autoRotoSelect, .rotoForeground, .rotoBackground, .rotoRefineEdge: return true
        default: return false
        }
    }
}

/// Roto Brush viewport visualization modes matching Rust `roto.options` `view`.
public enum RotoViewMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case alphaBoundary = "alphaBoundary"
    case alphaOverlay = "alphaOverlay"
    case alpha = "alpha"
    case none = "none"

    public var id: String { rawValue }

    public var arabicLabel: String {
        switch self {
        case .alphaBoundary: return "حدود الألفا"
        case .alphaOverlay: return "تغطية ملونة"
        case .alpha: return "قناع ألفا"
        case .none: return "معاينة نهائية"
        }
    }
}

// MARK: - 2D Point & Layer <-> Comp Coordinate Transform

public struct Vec2D: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public var array: [Double] { [x, y] }

    public func distance(to other: Vec2D) -> Double {
        hypot(x - other.x, y - other.y)
    }

    public static func + (lhs: Vec2D, rhs: Vec2D) -> Vec2D {
        Vec2D(lhs.x + rhs.x, lhs.y + rhs.y)
    }

    public static func - (lhs: Vec2D, rhs: Vec2D) -> Vec2D {
        Vec2D(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    public static func * (lhs: Vec2D, scalar: Double) -> Vec2D {
        Vec2D(lhs.x * scalar, lhs.y * scalar)
    }
}

/// Exact 2D affine transform mapping between layer pixel space and composition pixel space.
public struct LayerTransform2D: Equatable, Sendable {
    public let anchor: Vec2D
    public let position: Vec2D
    /// Scale in percent (default 100%, 100%).
    public let scalePercent: Vec2D
    /// Rotation in degrees.
    public let rotationDegrees: Double

    public init(
        anchor: Vec2D,
        position: Vec2D,
        scalePercent: Vec2D = Vec2D(100, 100),
        rotationDegrees: Double = 0
    ) {
        self.anchor = anchor
        self.position = position
        self.scalePercent = scalePercent
        self.rotationDegrees = rotationDegrees
    }

    public func layerToComp(_ pt: Vec2D) -> Vec2D {
        let sx = scalePercent.x / 100.0
        let sy = scalePercent.y / 100.0
        let dx = (pt.x - anchor.x) * sx
        let dy = (pt.y - anchor.y) * sy
        let rad = rotationDegrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return Vec2D(
            position.x + dx * c - dy * s,
            position.y + dx * s + dy * c
        )
    }

    public func compToLayer(_ pt: Vec2D) -> Vec2D {
        let rx = pt.x - position.x
        let ry = pt.y - position.y
        let rad = -rotationDegrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        let ux = rx * c - ry * s
        let uy = rx * s + ry * c
        let sx = abs(scalePercent.x) > 1e-4 ? (scalePercent.x / 100.0) : 1.0
        let sy = abs(scalePercent.y) > 1e-4 ? (scalePercent.y / 100.0) : 1.0
        return Vec2D(
            ux / sx + anchor.x,
            uy / sy + anchor.y
        )
    }
}

// MARK: - Bezier Mask Path Geometry (Pure Foundation, Unit-Testable)

/// Complete cubic Bezier mask path matching Rust `effectcraft_keyframe::ShapePath`.
/// `inTangents[i]` and `outTangents[i]` are relative offsets from `vertices[i]` in layer space.
public struct MaskPathData: Codable, Equatable, Hashable, Sendable {
    public var vertices: [Vec2D]
    public var inTangents: [Vec2D]
    public var outTangents: [Vec2D]
    public var closed: Bool

    public init(
        vertices: [Vec2D] = [],
        inTangents: [Vec2D]? = nil,
        outTangents: [Vec2D]? = nil,
        closed: Bool = false
    ) {
        self.vertices = vertices
        let zeros = Array(repeating: Vec2D(0, 0), count: vertices.count)
        var ins = inTangents ?? zeros
        var outs = outTangents ?? zeros
        while ins.count < vertices.count { ins.append(Vec2D(0, 0)) }
        while outs.count < vertices.count { outs.append(Vec2D(0, 0)) }
        self.inTangents = Array(ins.prefix(vertices.count))
        self.outTangents = Array(outs.prefix(vertices.count))
        self.closed = closed
    }

    public var segmentCount: Int {
        if vertices.count < 2 { return 0 }
        return closed ? vertices.count : vertices.count - 1
    }

    /// Evaluates a cubic Bezier segment `[p0, p1, p2, p3]` at `t` in `[0, 1]`.
    public static func evalCubic(p0: Vec2D, p1: Vec2D, p2: Vec2D, p3: Vec2D, t: Double) -> Vec2D {
        let u = min(max(t, 0.0), 1.0)
        let inv = 1.0 - u
        let b0 = inv * inv * inv
        let b1 = 3.0 * inv * inv * u
        let b2 = 3.0 * inv * u * u
        let b3 = u * u * u
        return Vec2D(
            b0 * p0.x + b1 * p1.x + b2 * p2.x + b3 * p3.x,
            b0 * p0.y + b1 * p1.y + b2 * p2.y + b3 * p3.y
        )
    }

    public func segmentControlPoints(segment index: Int) -> (Vec2D, Vec2D, Vec2D, Vec2D)? {
        guard index >= 0 && index < segmentCount else { return nil }
        let next = (index + 1) % vertices.count
        let p0 = vertices[index]
        let p3 = vertices[next]
        let p1 = p0 + outTangents[index]
        let p2 = p3 + inTangents[next]
        return (p0, p1, p2, p3)
    }

    /// Samples dense polyline points along the entire Bezier path for accurate rendering & hit testing.
    public func samplePolyline(stepsPerSegment: Int = 18) -> [Vec2D] {
        guard !vertices.isEmpty else { return [] }
        if vertices.count == 1 { return [vertices[0]] }
        let steps = max(4, stepsPerSegment)
        var out: [Vec2D] = []
        for seg in 0..<segmentCount {
            guard let (p0, p1, p2, p3) = segmentControlPoints(segment: seg) else { continue }
            let startStep = (seg == 0) ? 0 : 1
            for s in startStep...steps {
                let t = Double(s) / Double(steps)
                out.append(Self.evalCubic(p0: p0, p1: p1, p2: p2, p3: p3, t: t))
            }
        }
        return out
    }

    /// Finds the closest curve segment and parameter `t` to a query point in layer space.
    public func closestSegment(to query: Vec2D, samplesPerSegment: Int = 24) -> (segment: Int, t: Double, distance: Double)? {
        guard segmentCount > 0 else { return nil }
        var bestSeg = 0
        var bestT = 0.5
        var bestDist = Double.greatestFiniteMagnitude
        let steps = max(6, samplesPerSegment)

        for seg in 0..<segmentCount {
            guard let (p0, p1, p2, p3) = segmentControlPoints(segment: seg) else { continue }
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                let pt = Self.evalCubic(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
                let d = pt.distance(to: query)
                if d < bestDist {
                    bestDist = d
                    bestSeg = seg
                    bestT = t
                }
            }
        }
        return (bestSeg, bestT, bestDist)
    }

    /// Infers whether vertex `index` currently has Corner, Symmetric, or Smooth tangents.
    public func inferredKind(at index: Int) -> MaskVertexKind {
        guard index >= 0 && index < vertices.count else { return .corner }
        let tin = inTangents[index]
        let tout = outTangents[index]
        let inLen = hypot(tin.x, tin.y)
        let outLen = hypot(tout.x, tout.y)
        if inLen < 0.5 && outLen < 0.5 { return .corner }
        // Symmetric: opposite direction AND equal length
        let sumLen = hypot(tin.x + tout.x, tin.y + tout.y)
        if sumLen < 0.8 && abs(inLen - outLen) < 1.0 {
            return .symmetric
        }
        return .smooth
    }

    /// Computes paired `(inTangent, outTangent)` when converting vertex `index` to `targetKind`.
    public func convertedTangents(at index: Int, to targetKind: MaskVertexKind) -> (Vec2D, Vec2D) {
        guard index >= 0 && index < vertices.count else { return (Vec2D(0, 0), Vec2D(0, 0)) }
        switch targetKind {
        case .corner:
            return (Vec2D(0, 0), Vec2D(0, 0))
        case .smooth, .symmetric:
            let n = vertices.count
            let prev = index > 0 ? vertices[index - 1] : (closed ? vertices[n - 1] : vertices[index])
            let next = index + 1 < n ? vertices[index + 1] : (closed ? vertices[0] : vertices[index])
            let chord = next - prev
            let chordLen = hypot(chord.x, chord.y)
            guard chordLen > 1e-4 else {
                return (Vec2D(-24, 0), Vec2D(24, 0))
            }
            let dir = Vec2D(chord.x / chordLen, chord.y / chordLen)
            if targetKind == .symmetric {
                let handleLen = max(12.0, chordLen * 0.22)
                return (dir * (-handleLen), dir * handleLen)
            } else {
                let dPrev = vertices[index].distance(to: prev)
                let dNext = vertices[index].distance(to: next)
                let inLen = max(8.0, dPrev * 0.30)
                let outLen = max(8.0, dNext * 0.30)
                return (dir * (-inLen), dir * outLen)
            }
        }
    }

    /// Converts a raw freehand stroke into a clean, simplified, smooth closed cubic Bezier mask path
    /// using Ramer-Douglas-Peucker simplification + Catmull-Rom tangent fitting.
    public static func fromFreehandStroke(_ rawPoints: [Vec2D], tolerance: Double = 6.0, closed: Bool = true) -> MaskPathData {
        guard rawPoints.count >= 2 else {
            return MaskPathData(vertices: rawPoints, closed: false)
        }
        let simplified = simplifyRDP(rawPoints, epsilon: max(1.0, tolerance))
        var verts = simplified
        if closed && verts.count > 3, let first = verts.first, let last = verts.last, first.distance(to: last) < tolerance * 2.0 {
            verts.removeLast()
        }
        guard verts.count >= 3 else {
            return MaskPathData(vertices: verts, closed: closed && verts.count >= 3)
        }

        let n = verts.count
        var ins: [Vec2D] = []
        var outs: [Vec2D] = []
        ins.reserveCapacity(n)
        outs.reserveCapacity(n)

        for i in 0..<n {
            let prev = verts[(i - 1 + n) % n]
            let curr = verts[i]
            let next = verts[(i + 1) % n]
            let tangentDir = next - prev
            let tLen = hypot(tangentDir.x, tangentDir.y)
            if tLen > 1e-4 {
                let ux = tangentDir.x / tLen
                let uy = tangentDir.y / tLen
                let dPrev = curr.distance(to: prev) * 0.25
                let dNext = curr.distance(to: next) * 0.25
                ins.append(Vec2D(-ux * dPrev, -uy * dPrev))
                outs.append(Vec2D(ux * dNext, uy * dNext))
            } else {
                ins.append(Vec2D(0, 0))
                outs.append(Vec2D(0, 0))
            }
        }
        return MaskPathData(vertices: verts, inTangents: ins, outTangents: outs, closed: closed)
    }

    private static func simplifyRDP(_ points: [Vec2D], epsilon: Double) -> [Vec2D] {
        guard points.count > 2 else { return points }
        let first = points[0]
        let last = points[points.count - 1]
        var maxDist = 0.0
        var maxIdx = 0

        for i in 1..<(points.count - 1) {
            let d = perpendicularDistance(point: points[i], lineStart: first, lineEnd: last)
            if d > maxDist {
                maxDist = d
                maxIdx = i
            }
        }

        if maxDist > epsilon {
            let left = simplifyRDP(Array(points[0...maxIdx]), epsilon: epsilon)
            let right = simplifyRDP(Array(points[maxIdx..<points.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }

    private static func perpendicularDistance(point: Vec2D, lineStart: Vec2D, lineEnd: Vec2D) -> Double {
        let dx = lineEnd.x - lineStart.x
        let dy = lineEnd.y - lineStart.y
        let mag = hypot(dx, dy)
        if mag < 1e-6 { return point.distance(to: lineStart) }
        return abs(dy * point.x - dx * point.y + lineEnd.x * lineStart.y - lineEnd.y * lineStart.x) / mag
    }
}
