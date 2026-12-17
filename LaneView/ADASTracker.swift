import Foundation

// Stabilized single-lead ADAS tracker, lane smoother, automatic P/N/D gear policy,
// and time-of-day ambient lighting curve.
// Pure Foundation so all logic stays unit-testable via `swiftc` without UIKit/CoreImage.
// Coasted frames are explicitly marked so calibrated RangeProfile NEVER computes
// metric distance from a held/coasted observation.

enum SurroundingLaneSide: Equatable {
    case left
    case right
}

enum SurroundingKind: Equatable {
    case vehicle
    case motorbike
}

struct SurroundingVehicle: Equatable {
    let id: Int
    let box: Detection
    let side: SurroundingLaneSide
    let kind: SurroundingKind
    let inBlindSpot: Bool
}

struct ADASStabilizedOutput: Equatable {
    let leadVehicle: Detection?
    let leadCoasted: Bool
    let lanes: LanePair?
    let laneCoasted: Bool
    let surrounding: [SurroundingVehicle]
    var boxes: [Detection] { leadVehicle.map { [$0] } ?? [] }
}

// Gear indicator policy: P (camera off/disconnected), N (stopped / red light), D (GPS moving).
// Deliberately omits R.
enum DriveGear: String, Equatable {
    case park = "P"
    case neutral = "N"
    case drive = "D"

    static func resolve(cameraActive: Bool, speedKmh: Int?) -> DriveGear {
        guard cameraActive else { return .park }
        if let speed = speedKmh, speed >= 2 {
            return .drive
        }
        return .neutral
    }
}

// Smooth 24-hour ambient darkness curve (0.0 daytime -> 1.0 night) for automatic headlight effects.
enum AmbientLighting {
    static func nightFactor(for date: Date, calendar: Calendar = .current) -> Double {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = Double((comps.hour ?? 12) * 60 + (comps.minute ?? 0))
        return nightFactor(minutesOfDay: minutes)
    }

    static func nightFactor(minutesOfDay: Double) -> Double {
        let wrapped = minutesOfDay.truncatingRemainder(dividingBy: 1440)
        let norm = wrapped < 0 ? wrapped + 1440 : wrapped
        let h = norm / 60.0
        if h >= 18.75 || h <= 5.25 { return 1.0 }
        if h < 7.25 { return max(0, min(1, 1.0 - (h - 5.25) / 2.0)) }
        if h <= 16.5 { return 0.0 }
        return max(0, min(1, (h - 16.5) / 2.25))
    }
}

struct LeadVehicleTracker {
    // Extended continuous hold (up to 2.0s / 6 AI frames) eliminates flickering at 2-3 Hz Eco/RTSP rates.
    private static let maxCoastInterval: TimeInterval = 2.0
    private static let maxCoastFrames = 6
    private static let deadband = 0.008

    private var locked: Detection?
    private var vx: Double = 0
    private var vy: Double = 0
    private var vw: Double = 0
    private var vh: Double = 0
    private var misses = 0
    private var lastSeen: Date?

    private var candidate: Detection?
    private var candidateHits = 0

    private var pendingSwitch: Detection?
    private var switchHits = 0

    mutating func reset() {
        locked = nil
        vx = 0; vy = 0; vw = 0; vh = 0
        misses = 0
        lastSeen = nil
        candidate = nil
        candidateHits = 0
        pendingSwitch = nil
        switchHits = 0
    }

    mutating func update(boxes: [Detection], lanes: LanePair?, at now: Date) -> (lead: Detection?, coasted: Bool) {
        if let prevTime = lastSeen {
            let dt = now.timeIntervalSince(prevTime)
            if dt < 0 || dt > Self.maxCoastInterval {
                locked = nil
                vx = 0; vy = 0; vw = 0; vh = 0
                misses = 0
                lastSeen = nil
                pendingSwitch = nil
                switchHits = 0
            }
        }

        let inLane = boxes.filter { Self.isQualifyingLead($0, lanes: lanes, relaxed: false) }
        let closestInLane = inLane.max { Self.rankScore($0, lanes: lanes) < Self.rankScore($1, lanes: lanes) }

        if let current = locked {
            // Generous continuity gate for the already-locked vehicle prevents momentary dropouts.
            let continuityPool = boxes.filter { Self.isQualifyingLead($0, lanes: lanes, relaxed: true) }
            let matched = continuityPool
                .filter { Self.matches($0, current, generous: true) }
                .max { Self.associationScore($0, current) < Self.associationScore($1, current) }

            // Switch to a clearly closer vehicle in our lane only after 2 consecutive confirmations.
            if let closer = closestInLane,
               closer.iou(current) < 0.14,
               closer.y2 > current.y2 + 0.05 {
                if let pending = pendingSwitch, Self.matches(closer, pending, generous: false) {
                    switchHits += 1
                } else {
                    pendingSwitch = closer
                    switchHits = 1
                }
                if switchHits >= 2 {
                    locked = closer
                    vx = 0; vy = 0; vw = 0; vh = 0
                    misses = 0
                    lastSeen = now
                    pendingSwitch = nil
                    switchHits = 0
                    candidate = nil
                    candidateHits = 0
                    return (closer, false)
                }
            } else {
                pendingSwitch = nil
                switchHits = 0
            }

            if let hit = matched {
                let smoothed = Self.smooth(hit, previous: current)
                let oldCx = current.center, oldCy = (current.y1 + current.y2) / 2
                let newCx = smoothed.center, newCy = (smoothed.y1 + smoothed.y2) / 2
                let oldW = current.x2 - current.x1, oldH = current.y2 - current.y1
                let newW = smoothed.x2 - smoothed.x1, newH = smoothed.y2 - smoothed.y1
                // Damped constant-velocity estimate (clamped so noise never causes runaway drift).
                let rawVx = min(0.06, max(-0.06, newCx - oldCx))
                let rawVy = min(0.06, max(-0.06, newCy - oldCy))
                let rawVw = min(0.05, max(-0.05, newW - oldW))
                let rawVh = min(0.05, max(-0.05, newH - oldH))
                vx = 0.68 * vx + 0.32 * rawVx
                vy = 0.68 * vy + 0.32 * rawVy
                vw = 0.68 * vw + 0.32 * rawVw
                vh = 0.68 * vh + 0.32 * rawVh
                locked = smoothed
                misses = 0
                lastSeen = now
                return (smoothed, false)
            }

            // Smooth damped coasting across dropped YOLOP frames (up to 2.0s / 6 frames).
            if misses < Self.maxCoastFrames,
               let prevTime = lastSeen,
               now.timeIntervalSince(prevTime) <= Self.maxCoastInterval {
                misses += 1
                let damp = pow(0.75, Double(misses))
                let cx = min(0.92, max(0.08, current.center + vx * damp * 0.45))
                let cy = min(0.92, max(0.10, (current.y1 + current.y2) / 2 + vy * damp * 0.45))
                let w = min(0.76, max(0.045, (current.x2 - current.x1) + vw * damp * 0.35))
                let h = min(0.76, max(0.045, (current.y2 - current.y1) + vh * damp * 0.35))
                let coasted = Detection(
                    x1: max(0, cx - w / 2),
                    y1: max(0, cy - h / 2),
                    x2: min(1, cx + w / 2),
                    y2: min(1, cy + h / 2),
                    score: current.score * 0.94
                )
                locked = coasted
                return (coasted, true)
            }

            // Grace expired: release lock cleanly.
            locked = nil
            vx = 0; vy = 0; vw = 0; vh = 0
            misses = 0
            lastSeen = nil
            pendingSwitch = nil
            switchHits = 0
        }

        // Acquisition: lock exclusively onto the single closest in-lane vehicle.
        guard let target = closestInLane else {
            candidate = nil
            candidateHits = 0
            return (nil, false)
        }

        if target.score >= 0.50 {
            locked = target
            vx = 0; vy = 0; vw = 0; vh = 0
            misses = 0
            lastSeen = now
            candidate = nil
            candidateHits = 0
            return (target, false)
        }

        if let prevCandidate = candidate, Self.matches(target, prevCandidate, generous: false) {
            candidateHits += 1
            let confirmed = target.blended(with: prevCandidate, alpha: 0.55)
            if candidateHits >= 2 {
                locked = confirmed
                vx = 0; vy = 0; vw = 0; vh = 0
                misses = 0
                lastSeen = now
                candidate = nil
                candidateHits = 0
                return (confirmed, false)
            }
            candidate = confirmed
        } else {
            candidate = target
            candidateHits = 1
        }
        return (nil, false)
    }

    static func corridorBounds(at y: Double, lanes: LanePair?) -> (left: Double, right: Double) {
        if let lanes = lanes,
           let lFirst = lanes.left.first, let lLast = lanes.left.last,
           let rFirst = lanes.right.first, let rLast = lanes.right.last {
            let minY = max(lFirst.y, rFirst.y)
            let maxY = min(lLast.y, rLast.y)
            if y >= minY - 0.08 && y <= maxY + 0.08 {
                let sampleY = min(maxY, max(minY, y))
                if let l = RoadGeometry.x(at: sampleY, on: lanes.left),
                   let r = RoadGeometry.x(at: sampleY, on: lanes.right),
                   r - l >= 0.075 {
                    return (l, r)
                }
            }
        }
        let clampedY = min(0.98, max(0.40, y))
        let halfWidth = 0.11 + max(0, clampedY - 0.44) * 0.30
        return (max(0.12, 0.50 - halfWidth), min(0.88, 0.50 + halfWidth))
    }

    static func isQualifyingLead(_ b: Detection, lanes: LanePair?, relaxed: Bool) -> Bool {
        let w = b.x2 - b.x1
        let h = b.y2 - b.y1
        let minScore = relaxed ? 0.28 : 0.36
        let minWidth = relaxed ? 0.042 : 0.048
        let minHeight = relaxed ? 0.042 : 0.048
        let minY2 = relaxed ? 0.40 : 0.43

        guard b.score.isFinite, b.score >= minScore,
              w >= minWidth, h >= minHeight,
              w <= 0.78, h <= 0.78,
              b.y2 >= minY2, b.y2 <= 0.99 else {
            return false
        }

        let bounds = corridorBounds(at: b.y2, lanes: lanes)
        let span = max(0.08, bounds.right - bounds.left)
        let margin = span * (relaxed ? 0.22 : 0.14)
        guard b.center >= bounds.left - margin && b.center <= bounds.right + margin else {
            return false
        }

        let overlap = max(0, min(b.x2, bounds.right) - max(b.x1, bounds.left))
        let overlapRatio = w > 0 ? overlap / w : 0
        return overlapRatio >= (relaxed ? 0.26 : 0.36)
    }

    private static func rankScore(_ b: Detection, lanes: LanePair?) -> Double {
        let bounds = corridorBounds(at: b.y2, lanes: lanes)
        let laneCenter = (bounds.left + bounds.right) / 2
        return b.y2 - 0.16 * abs(b.center - laneCenter)
    }

    private static func matches(_ a: Detection, _ b: Detection, generous: Bool) -> Bool {
        if a.iou(b) >= (generous ? 0.12 : 0.18) { return true }
        let bw = max(0.06, b.x2 - b.x1)
        let bh = max(0.06, b.y2 - b.y1)
        let dx = abs(a.center - b.center)
        let dy = abs(a.y2 - b.y2)
        let limX = generous ? max(0.11, bw * 0.90) : max(0.075, bw * 0.70)
        let limY = generous ? max(0.10, bh * 0.85) : max(0.065, bh * 0.60)
        return dx <= limX && dy <= limY
    }

    private static func associationScore(_ a: Detection, _ b: Detection) -> Double {
        let dist = hypot(a.center - b.center, a.y2 - b.y2)
        return a.iou(b) * 2.0 - dist
    }

    private static func smooth(_ current: Detection, previous: Detection) -> Detection {
        let maxDelta = max(
            max(abs(current.x1 - previous.x1), abs(current.x2 - previous.x2)),
            max(abs(current.y1 - previous.y1), abs(current.y2 - previous.y2))
        )
        if maxDelta < deadband {
            return Detection(x1: previous.x1, y1: previous.y1, x2: previous.x2, y2: previous.y2, score: current.score)
        }
        let alpha: Double
        if maxDelta < 0.028 {
            alpha = 0.22
        } else if maxDelta < 0.075 {
            alpha = 0.36
        } else {
            alpha = 0.55
        }
        return current.blended(with: previous, alpha: alpha)
    }
}

struct LaneStabilizer {
    private static let maxCoastInterval: TimeInterval = 1.8
    private static let maxCoastFrames = 5
    private static let sampleCount = 12

    private var smoothed: LanePair?
    private var misses = 0
    private var lastSeen: Date?
    private var pendingJump: LanePair?
    private var jumpHits = 0

    mutating func reset() {
        smoothed = nil
        misses = 0
        lastSeen = nil
        pendingJump = nil
        jumpHits = 0
    }

    mutating func update(raw: LanePair?, at now: Date) -> (lanes: LanePair?, coasted: Bool) {
        if let prevTime = lastSeen {
            let dt = now.timeIntervalSince(prevTime)
            if dt < 0 || dt > Self.maxCoastInterval {
                smoothed = nil
                misses = 0
                lastSeen = nil
                pendingJump = nil
                jumpHits = 0
            }
        }

        if let raw = raw, let fitted = Self.fitAndResample(raw) {
            if let prev = smoothed {
                if Self.isWildJump(fitted, from: prev) {
                    if let pending = pendingJump, !Self.isWildJump(fitted, from: pending) {
                        jumpHits += 1
                    } else {
                        pendingJump = fitted
                        jumpHits = 1
                    }
                    if jumpHits >= 2 {
                        smoothed = fitted
                        misses = 0
                        lastSeen = now
                        pendingJump = nil
                        jumpHits = 0
                        return (fitted, false)
                    }
                    if misses < Self.maxCoastFrames,
                       let prevTime = lastSeen,
                       now.timeIntervalSince(prevTime) <= Self.maxCoastInterval {
                        misses += 1
                        return (prev, true)
                    }
                }
                pendingJump = nil
                jumpHits = 0
                let blended = Self.blend(current: fitted, previous: prev)
                smoothed = blended
                misses = 0
                lastSeen = now
                return (blended, false)
            } else {
                smoothed = fitted
                misses = 0
                lastSeen = now
                pendingJump = nil
                jumpHits = 0
                return (fitted, false)
            }
        }

        pendingJump = nil
        jumpHits = 0
        if let prev = smoothed,
           misses < Self.maxCoastFrames,
           let prevTime = lastSeen,
           now.timeIntervalSince(prevTime) <= Self.maxCoastInterval {
            misses += 1
            return (prev, true)
        }
        smoothed = nil
        misses = 0
        lastSeen = nil
        return (nil, false)
    }

    private struct QuadCurve {
        let a: Double
        let b: Double
        let c: Double
        let yRef: Double
        func eval(_ y: Double) -> Double {
            let u = y - yRef
            return a * u * u + b * u + c
        }
    }

    // Weighted ridge-regularized quadratic fit with one Huber-like outlier pass.
    // Never extrapolates beyond observed [minY, maxY].
    private static func fitCurve(_ points: [Point]) -> QuadCurve? {
        guard points.count >= 6,
              let first = points.first,
              let last = points.last,
              last.y - first.y >= 0.16 else {
            return nil
        }
        let minY = first.y
        let span = max(0.01, last.y - minY)
        let baseWeights = points.map { 0.6 + 1.4 * max(0, $0.y - minY) / span }

        guard let pass1 = solveRidgeQuad(points: points, weights: baseWeights, yRef: minY, lambdaA: 0.18) else {
            return nil
        }
        let robustWeights = zip(points, baseWeights).map { p, w -> Double in
            let residual = abs(p.x - pass1.eval(p.y))
            return residual > 0.024 ? w * 0.15 : w
        }
        return solveRidgeQuad(points: points, weights: robustWeights, yRef: minY, lambdaA: 0.18) ?? pass1
    }

    private static func solveRidgeQuad(points: [Point], weights: [Double], yRef: Double, lambdaA: Double) -> QuadCurve? {
        var s00 = lambdaA, s01 = 0.0, s02 = 0.0
        var s11 = 1e-6,    s12 = 0.0
        var s22 = 1e-6
        var t0 = 0.0, t1 = 0.0, t2 = 0.0

        for (p, w) in zip(points, weights) {
            let u = p.y - yRef
            let u2 = u * u
            let u3 = u2 * u
            let u4 = u2 * u2
            s00 += w * u4
            s01 += w * u3
            s02 += w * u2
            s11 += w * u2
            s12 += w * u
            s22 += w
            t0 += w * u2 * p.x
            t1 += w * u * p.x
            t2 += w * p.x
        }

        func det3(
            _ a00: Double, _ a01: Double, _ a02: Double,
            _ a10: Double, _ a11: Double, _ a12: Double,
            _ a20: Double, _ a21: Double, _ a22: Double
        ) -> Double {
            a00 * (a11 * a22 - a12 * a21)
                - a01 * (a10 * a22 - a12 * a20)
                + a02 * (a10 * a21 - a11 * a20)
        }

        let d = det3(s00, s01, s02, s01, s11, s12, s02, s12, s22)
        guard d.isFinite, abs(d) > 1e-12 else { return nil }

        let a = det3(t0, s01, s02, t1, s11, s12, t2, s12, s22) / d
        let b = det3(s00, t0, s02, s01, t1, s12, s02, t2, s22) / d
        let c = det3(s00, s01, t0, s01, s11, t1, s02, s12, t2) / d
        guard a.isFinite, b.isFinite, c.isFinite else { return nil }
        return QuadCurve(a: a, b: b, c: c, yRef: yRef)
    }

    static func fitAndResample(_ raw: LanePair) -> LanePair? {
        guard let lFirst = raw.left.first, let lLast = raw.left.last,
              let rFirst = raw.right.first, let rLast = raw.right.last else {
            return nil
        }
        let minY = max(lFirst.y, rFirst.y)
        let maxY = min(lLast.y, rLast.y)
        guard maxY - minY >= 0.16, maxY >= 0.75 else { return nil }
        guard let leftCurve = fitCurve(raw.left), let rightCurve = fitCurve(raw.right) else {
            return raw
        }

        var leftOut: [Point] = []
        var rightOut: [Point] = []
        leftOut.reserveCapacity(sampleCount)
        rightOut.reserveCapacity(sampleCount)

        for i in 0..<sampleCount {
            let frac = Double(i) / Double(sampleCount - 1)
            let y = minY + frac * (maxY - minY)
            let lx = min(0.95, max(0.0, leftCurve.eval(y)))
            let rx = min(1.0, max(0.05, rightCurve.eval(y)))
            guard rx - lx >= 0.06 && rx - lx <= 0.90 else { return nil }
            leftOut.append(Point(x: lx, y: y))
            rightOut.append(Point(x: rx, y: y))
        }

        guard let topL = leftOut.first, let topR = rightOut.first,
              let botL = leftOut.last, let botR = rightOut.last,
              (botR.x - botL.x) > (topR.x - topL.x) * 1.02 else {
            return nil
        }
        return LanePair(left: leftOut, right: rightOut)
    }

    private static func isWildJump(_ current: LanePair, from previous: LanePair) -> Bool {
        guard let cl = current.left.last, let cr = current.right.last,
              let pl = previous.left.last, let pr = previous.right.last else {
            return false
        }
        let lateral = max(abs(cl.x - pl.x), abs(cr.x - pr.x))
        let prevW = max(0.08, pr.x - pl.x)
        let currW = max(0.08, cr.x - cl.x)
        let widthChange = abs(currW - prevW) / prevW
        return lateral > 0.11 || widthChange > 0.32
    }

    private static func blend(current: LanePair, previous: LanePair) -> LanePair {
        func blendSide(_ cur: [Point], _ old: [Point]) -> [Point] {
            var maxShift = 0.0
            for p in cur {
                if let ox = RoadGeometry.x(at: p.y, on: old) {
                    maxShift = max(maxShift, abs(p.x - ox))
                }
            }
            let alpha = maxShift > 0.04 ? 0.36 : 0.22
            return cur.map { p in
                guard let ox = RoadGeometry.x(at: p.y, on: old), abs(ox - p.x) < 0.11 else {
                    return p
                }
                return Point(x: alpha * p.x + (1 - alpha) * ox, y: p.y)
            }
        }
        let l = blendSide(current.left, previous.left)
        let r = blendSide(current.right, previous.right)
        guard zip(l, r).allSatisfy({ $1.x - $0.x >= 0.055 }) else { return current }
        return LanePair(left: l, right: r)
    }
}

// Lightweight multi-object tracker for real adjacent-lane vehicles detected by YOLOP.
// Purely visual for the 3D surrounding-space display and blind-spot arcs; never fabricates
// vehicles and never affects calibrated lead-vehicle distance calculations.
struct SurroundingVehicleTracker {
    private struct Track {
        let id: Int
        var box: Detection
        var side: SurroundingLaneSide
        var kind: SurroundingKind
        var hits: Int
        var misses: Int
        var lastSeen: Date
    }

    private static let maxCoastInterval: TimeInterval = 0.90
    private static let maxCoastFrames = 2
    private static let maxDisplayedPerSide = 2

    private var tracks: [Track] = []
    private var nextID: Int = 1

    mutating func reset() {
        tracks.removeAll()
        nextID = 1
    }

    mutating func update(
        boxes: [Detection],
        lead: Detection?,
        lanes: LanePair?,
        at now: Date
    ) -> [SurroundingVehicle] {
        // Expire stale tracks after discontinuity
        tracks.removeAll { tr in
            let dt = now.timeIntervalSince(tr.lastSeen)
            return dt < 0 || dt > Self.maxCoastInterval
        }

        // Filter real non-lead adjacent-lane detections
        var candidates: [(box: Detection, side: SurroundingLaneSide, kind: SurroundingKind)] = []
        for b in boxes {
            let w = b.x2 - b.x1
            let h = b.y2 - b.y1
            guard b.score.isFinite, b.score >= 0.34,
                  w >= 0.036, h >= 0.036,
                  w <= 0.65, h <= 0.72,
                  b.y2 >= 0.42, b.y2 <= 0.99 else {
                continue
            }
            // Exclude locked lead vehicle
            if let ld = lead {
                if b.iou(ld) >= 0.22 { continue }
                if abs(b.center - ld.center) < 0.06 && abs(b.y2 - ld.y2) < 0.08 { continue }
            }
            let bounds = LeadVehicleTracker.corridorBounds(at: b.y2, lanes: lanes)
            let span = max(0.08, bounds.right - bounds.left)
            let egoCenter = (bounds.left + bounds.right) * 0.5
            // Must sit clearly outside ego lane core (adjacent left or right lane)
            let leftLimit = bounds.left + span * 0.10
            let rightLimit = bounds.right - span * 0.10
            let side: SurroundingLaneSide
            if b.center < leftLimit && b.center >= max(0.01, bounds.left - span * 1.45) {
                side = .left
            } else if b.center > rightLimit && b.center <= min(0.99, bounds.right + span * 1.45) {
                side = .right
            } else {
                // If no lead exists, ignore ego-center detections; if lead exists, classify strictly outside ego center
                guard lead != nil, abs(b.center - egoCenter) > span * 0.42 else { continue }
                side = b.center < egoCenter ? .left : .right
            }
            let aspect = w / max(0.001, h)
            let kind: SurroundingKind = (aspect < 0.72 && w < 0.14) ? .motorbike : .vehicle
            candidates.append((b, side, kind))
        }

        // Suppress duplicate overlapping raw candidates (NMS)
        candidates.sort { $0.box.score > $1.box.score }
        var cleanCandidates: [(box: Detection, side: SurroundingLaneSide, kind: SurroundingKind)] = []
        for c in candidates {
            if !cleanCandidates.contains(where: { $0.box.iou(c.box) >= 0.45 }) {
                cleanCandidates.append(c)
            }
        }

        // Greedy nearest association to existing tracks
        var matchedTrackIndices = Set<Int>()
        var usedCandidateIndices = Set<Int>()

        for ti in tracks.indices {
            var bestIdx: Int?
            var bestScore = -Double.infinity
            for (ci, cand) in cleanCandidates.enumerated() where !usedCandidateIndices.contains(ci) {
                guard cand.side == tracks[ti].side else { continue }
                let iou = cand.box.iou(tracks[ti].box)
                let dist = hypot(cand.box.center - tracks[ti].box.center, cand.box.y2 - tracks[ti].box.y2)
                guard iou >= 0.10 || dist <= 0.14 else { continue }
                let score = iou * 2.0 - dist
                if score > bestScore {
                    bestScore = score
                    bestIdx = ci
                }
            }
            if let ci = bestIdx {
                let cand = cleanCandidates[ci]
                let blended = cand.box.blended(with: tracks[ti].box, alpha: 0.42)
                tracks[ti].box = blended
                tracks[ti].kind = cand.kind
                tracks[ti].hits = min(10, tracks[ti].hits + 1)
                tracks[ti].misses = 0
                tracks[ti].lastSeen = now
                matchedTrackIndices.insert(ti)
                usedCandidateIndices.insert(ci)
            }
        }

        // Coast unmatched tracks briefly, drop expired ones
        var surviving: [Track] = []
        for (ti, existing) in tracks.enumerated() {
            var tr = existing
            if matchedTrackIndices.contains(ti) {
                surviving.append(tr)
            } else if tr.misses < Self.maxCoastFrames && now.timeIntervalSince(tr.lastSeen) <= Self.maxCoastInterval {
                tr.misses += 1
                surviving.append(tr)
            }
        }

        // Spawn tracks for remaining unmatched detections
        for (ci, cand) in cleanCandidates.enumerated() where !usedCandidateIndices.contains(ci) {
            let initialHits = cand.box.score >= 0.48 ? 2 : 1
            surviving.append(Track(
                id: nextID,
                box: cand.box,
                side: cand.side,
                kind: cand.kind,
                hits: initialHits,
                misses: 0,
                lastSeen: now
            ))
            nextID += 1
        }
        tracks = surviving

        // Emit confirmed tracks (capped cleanly per side, nearest-first)
        let confirmed = tracks.filter { $0.hits >= 2 }
        let leftTop = confirmed
            .filter { $0.side == .left }
            .sorted { $0.box.y2 > $1.box.y2 }
            .prefix(Self.maxDisplayedPerSide)
        let rightTop = confirmed
            .filter { $0.side == .right }
            .sorted { $0.box.y2 > $1.box.y2 }
            .prefix(Self.maxDisplayedPerSide)

        return (Array(leftTop) + Array(rightTop)).map { tr in
            SurroundingVehicle(
                id: tr.id,
                box: tr.box,
                side: tr.side,
                kind: tr.kind,
                inBlindSpot: tr.box.y2 >= 0.72
            )
        }
    }
}

struct ADASTracker {
    private var lead = LeadVehicleTracker()
    private var lane = LaneStabilizer()
    private var surroundingTracker = SurroundingVehicleTracker()

    mutating func reset() {
        lead.reset()
        lane.reset()
        surroundingTracker.reset()
    }

    mutating func process(boxes: [Detection], lanes: LanePair?, at now: Date) -> ADASStabilizedOutput {
        let stabilizedLanes = lane.update(raw: lanes, at: now)
        let stabilizedLead = lead.update(boxes: boxes, lanes: stabilizedLanes.lanes, at: now)
        let surrounding = surroundingTracker.update(
            boxes: boxes,
            lead: stabilizedLead.lead,
            lanes: stabilizedLanes.lanes,
            at: now
        )
        return ADASStabilizedOutput(
            leadVehicle: stabilizedLead.lead,
            leadCoasted: stabilizedLead.coasted,
            lanes: stabilizedLanes.lanes,
            laneCoasted: stabilizedLanes.coasted,
            surrounding: surrounding
        )
    }
}
