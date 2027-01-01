import Foundation

/// Pure mathematical evaluator for keyframe tracks, cubic Bezier segments,
/// frame-accurate timing, and Graph Editor curve sampling.
public enum KeyframeCurveEvaluator {

    // MARK: - Frame-Accurate Timing Helpers

    public static func frameIndex(for time: Double, fps: Double) -> Int {
        let safeFps = max(1.0, fps)
        return max(0, Int((max(0.0, time) * safeFps).rounded()))
    }

    public static func time(forFrame frame: Int, fps: Double) -> Double {
        let safeFps = max(1.0, fps)
        return Double(max(0, frame)) / safeFps
    }

    public static func snapToFrame(_ time: Double, fps: Double, duration: Double) -> Double {
        let clamped = min(max(0.0, time), max(0.0, duration))
        let frame = frameIndex(for: clamped, fps: fps)
        return min(Self.time(forFrame: frame, fps: fps), max(0.0, duration))
    }

    public static func formattedTimecode(time: Double, fps: Double) -> String {
        let safeFps = max(1.0, fps)
        let totalFrames = frameIndex(for: time, fps: safeFps)
        let fpsInt = max(1, Int(safeFps.rounded()))
        let frames = totalFrames % fpsInt
        let totalSecs = totalFrames / fpsInt
        let secs = totalSecs % 60
        let mins = totalSecs / 60
        return String(format: "%02d:%02d:%02d", mins, secs, frames)
    }

    // MARK: - Track & Document Evaluation

    public static func evaluate(track: PropertyKeyframeTrack, at time: Double) -> Double {
        if track.isMuted || track.keyframes.isEmpty {
            return track.property.clamp(track.baseValue)
        }
        let keys = track.keyframes
        if keys.count == 1 {
            return track.property.clamp(keys[0].value)
        }
        if time <= keys[0].time {
            return track.property.clamp(keys[0].value)
        }
        if time >= keys[keys.count - 1].time {
            return track.property.clamp(keys[keys.count - 1].value)
        }

        // Binary search for the enclosing segment [keys[lo], keys[lo + 1]]
        var lo = 0
        var hi = keys.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if keys[mid].time <= time {
                lo = mid
            } else {
                hi = mid
            }
        }

        let k0 = keys[lo]
        let k1 = keys[lo + 1]
        let raw = evaluateSegment(from: k0, to: k1, at: time)
        return track.property.clamp(raw)
    }

    public static func evaluate(document: LayerAnimationDocument, at time: Double) -> EvaluatedLayerTransform {
        EvaluatedLayerTransform(
            positionX: evaluate(track: document.track(for: .positionX), at: time),
            positionY: evaluate(track: document.track(for: .positionY), at: time),
            scaleX: evaluate(track: document.track(for: .scaleX), at: time),
            scaleY: evaluate(track: document.track(for: .scaleY), at: time),
            rotation: evaluate(track: document.track(for: .rotation), at: time),
            opacity: evaluate(track: document.track(for: .opacity), at: time)
        )
    }

    public static func evaluate(effectTrack: EffectParameterTrack, at time: Double) -> Double {
        if effectTrack.isMuted || effectTrack.keyframes.isEmpty {
            return effectTrack.clamp(effectTrack.baseValue)
        }
        let keys = effectTrack.keyframes
        if keys.count == 1 { return effectTrack.clamp(keys[0].value) }
        if time <= keys[0].time { return effectTrack.clamp(keys[0].value) }
        if time >= keys[keys.count - 1].time { return effectTrack.clamp(keys[keys.count - 1].value) }

        var lo = 0
        var hi = keys.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if keys[mid].time <= time { lo = mid } else { hi = mid }
        }
        let raw = evaluateSegment(from: keys[lo], to: keys[lo + 1], at: time)
        return effectTrack.clamp(raw)
    }

    public static func evaluateEffectParameters(document: LayerAnimationDocument, at time: Double) -> [String: Double] {
        var result: [String: Double] = [:]
        for track in document.effectTracks where !track.isMuted {
            result[track.paramPath] = evaluate(effectTrack: track, at: time)
        }
        return result
    }

    public static func sampleEffectTrack(
        _ track: EffectParameterTrack,
        samplesPerSegment: Int = 24
    ) -> [(time: Double, value: Double)] {
        let keys = track.keyframes
        guard !keys.isEmpty else { return [] }
        if keys.count == 1 { return [(keys[0].time, keys[0].value)] }

        let steps = max(4, samplesPerSegment)
        var points: [(Double, Double)] = []
        points.reserveCapacity((keys.count - 1) * steps + 1)

        for i in 0..<(keys.count - 1) {
            let k0 = keys[i]
            let k1 = keys[i + 1]
            if k0.interpolation == .hold {
                points.append((k0.time, k0.value))
                points.append((k1.time, k0.value))
                if i == keys.count - 2 {
                    points.append((k1.time, k1.value))
                }
                continue
            }
            let count = (i == keys.count - 2) ? steps : steps - 1
            for s in 0...count {
                let frac = Double(s) / Double(steps)
                let t = k0.time + (k1.time - k0.time) * frac
                let v = evaluateSegment(from: k0, to: k1, at: t)
                points.append((t, v))
            }
        }
        return points
    }

    // MARK: - Segment Cubic Bezier Control Points & Evaluation

    /// Returns the 2D cubic Bezier control points `(p0, p1, p2, p3)` in `(time, value)` space
    /// for the segment from `k0` to `k1`.
    public static func segmentControlPoints(
        from k0: TimelineKeyframe,
        to k1: TimelineKeyframe
    ) -> (p0: (Double, Double), p1: (Double, Double), p2: (Double, Double), p3: (Double, Double)) {
        let dt = max(1e-6, k1.time - k0.time)
        let dv = k1.value - k0.value

        let p0 = (k0.time, k0.value)
        let p3 = (k1.time, k1.value)

        let outT: BezierTangent
        let inT: BezierTangent

        switch k0.interpolation {
        case .linear:
            outT = BezierTangent(dx: 0.333, dy: 0.333)
        case .easeIn:
            outT = BezierTangent(dx: 0.42, dy: 0.0)
        case .easeOut:
            outT = BezierTangent(dx: 0.12, dy: 0.42)
        case .easeInOut:
            outT = BezierTangent(dx: 0.38, dy: 0.0)
        case .customBezier:
            outT = k0.outTangent
        case .hold:
            return (p0, p0, p3, p3)
        }

        switch k1.interpolation {
        case .linear:
            inT = BezierTangent(dx: 0.333, dy: 0.333)
        case .easeIn:
            inT = BezierTangent(dx: 0.12, dy: 0.42)
        case .easeOut:
            inT = BezierTangent(dx: 0.58, dy: 0.0)
        case .easeInOut:
            inT = BezierTangent(dx: 0.38, dy: 0.0)
        case .customBezier:
            inT = k1.inTangent
        case .hold:
            inT = BezierTangent(dx: 0.333, dy: 0.333)
        }

        let p1 = (
            k0.time + dt * min(max(outT.dx, 0.01), 0.99),
            k0.value + dv * outT.dy
        )
        let p2 = (
            k1.time - dt * min(max(inT.dx, 0.01), 0.99),
            k1.value - dv * inT.dy
        )
        return (p0, p1, p2, p3)
    }

    /// Evaluates a single segment `[k0, k1]` at `time` using exact cubic Bezier root solving.
    public static func evaluateSegment(
        from k0: TimelineKeyframe,
        to k1: TimelineKeyframe,
        at time: Double
    ) -> Double {
        let dt = k1.time - k0.time
        if dt <= 1e-9 || time <= k0.time {
            return k0.value
        }
        if time >= k1.time {
            return k1.value
        }

        if k0.interpolation == .hold {
            return k0.value
        }
        if k0.interpolation == .linear && k1.interpolation == .linear {
            let u = (time - k0.time) / dt
            return k0.value + (k1.value - k0.value) * u
        }

        let (p0, p1, p2, p3) = segmentControlPoints(from: k0, to: k1)
        let u = solveCubicBezierParameter(
            targetX: time,
            x0: p0.0,
            x1: p1.0,
            x2: p2.0,
            x3: p3.0
        )
        return evalCubic(u: u, a: p0.1, b: p1.1, c: p2.1, d: p3.1)
    }

    /// Samples `(time, value)` points along a track for crisp Graph Editor rendering.
    public static func sampleTrack(
        _ track: PropertyKeyframeTrack,
        samplesPerSegment: Int = 24
    ) -> [(time: Double, value: Double)] {
        let keys = track.keyframes
        guard !keys.isEmpty else { return [] }
        if keys.count == 1 {
            return [(keys[0].time, keys[0].value)]
        }

        let steps = max(4, samplesPerSegment)
        var points: [(Double, Double)] = []
        points.reserveCapacity((keys.count - 1) * steps + 1)

        for i in 0..<(keys.count - 1) {
            let k0 = keys[i]
            let k1 = keys[i + 1]
            if k0.interpolation == .hold {
                points.append((k0.time, k0.value))
                points.append((k1.time, k0.value))
                if i == keys.count - 2 {
                    points.append((k1.time, k1.value))
                }
                continue
            }

            let count = (i == keys.count - 2) ? steps : steps - 1
            for s in 0...count {
                let frac = Double(s) / Double(steps)
                let t = k0.time + (k1.time - k0.time) * frac
                let v = evaluateSegment(from: k0, to: k1, at: t)
                points.append((t, v))
            }
        }
        return points
    }

    // MARK: - Cubic Bezier Math (Newton-Raphson + Bisection Fallback)

    @inline(__always)
    private static func evalCubic(u: Double, a: Double, b: Double, c: Double, d: Double) -> Double {
        let inv = 1.0 - u
        return inv * inv * inv * a
            + 3.0 * inv * inv * u * b
            + 3.0 * inv * u * u * c
            + u * u * u * d
    }

    @inline(__always)
    private static func evalCubicDerivative(u: Double, a: Double, b: Double, c: Double, d: Double) -> Double {
        let inv = 1.0 - u
        return 3.0 * inv * inv * (b - a)
            + 6.0 * inv * u * (c - b)
            + 3.0 * u * u * (d - c)
    }

    /// Solves monotonic cubic `B_x(u) = targetX` for `u` in `[0, 1]`.
    private static func solveCubicBezierParameter(
        targetX: Double,
        x0: Double,
        x1: Double,
        x2: Double,
        x3: Double
    ) -> Double {
        let span = max(1e-9, x3 - x0)
        var u = min(max((targetX - x0) / span, 0.0), 1.0)

        // 8 Newton-Raphson iterations
        for _ in 0..<8 {
            let x = evalCubic(u: u, a: x0, b: x1, c: x2, d: x3) - targetX
            if abs(x) < 1e-7 {
                return u
            }
            let dx = evalCubicDerivative(u: u, a: x0, b: x1, c: x2, d: x3)
            if abs(dx) < 1e-9 {
                break
            }
            let next = u - x / dx
            if next < 0.0 || next > 1.0 {
                break
            }
            u = next
        }

        // Guaranteed-convergent bisection fallback
        var lo = 0.0
        var hi = 1.0
        u = 0.5
        for _ in 0..<24 {
            u = 0.5 * (lo + hi)
            let x = evalCubic(u: u, a: x0, b: x1, c: x2, d: x3)
            if abs(x - targetX) < 1e-7 {
                return u
            }
            if x < targetX {
                lo = u
            } else {
                hi = u
            }
        }
        return u
    }
}
