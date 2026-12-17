import Foundation

/// On-road automatic ground-plane calibration from straight lane convergence (vanishing point),
/// camera mounting height, setback to front bumper, and lens vertical focal length.
/// Never replaces a validated 6-mark tape calibration and never fabricates distances without real lanes.
struct AutoCalibProfile: Codable, Equatable {
    let horizon: Double          // Normalized vanishing-line y in (0.15...0.72)
    let vanishX: Double          // Normalized vanishing-point x in (0.22...0.78)
    let focalY: Double           // Normalized vertical focal length f_y = f_px / height
    var cameraHeight: Double     // Mounting height above flat road in metres (Honda City RS default: 1.25 m)
    var setback: Double          // Horizontal distance from camera to front bumper in metres (default: 1.80 m)
    let aspect: Double           // Frame aspect ratio width / height
    let orientation: Int         // CGImagePropertyOrientation raw value
    let sampleCount: Int
    let horizonMAD: Double       // Median absolute deviation of horizon samples (stability metric)
    let calibratedAt: Date

    var scale: Double { focalY * cameraHeight }

    /// Conservative experimental distance reading from a live non-coasted frame.
    func reading(boxes: [Detection], lane: LanePair?, aspect: Double, orientation: Int) -> RangeReading? {
        guard aspect.isFinite, aspect > 0,
              abs(aspect / self.aspect - 1) < 0.03,
              orientation == self.orientation,
              let lane = lane, RoadGeometry.nearlyStraight(lane),
              scale.isFinite, scale > 0.05,
              horizon.isFinite, horizon > 0.10, horizon < 0.78 else { return nil }

        // Select the closest in-lane candidate first; never substitute a farther vehicle if the closest fails gates.
        let possible = boxes.filter { b in
            guard b.score >= 0.5 else { return false }
            guard let l = RoadGeometry.x(at: b.y2, on: lane.left),
                  let r = RoadGeometry.x(at: b.y2, on: lane.right),
                  r > l else { return true }
            return b.center >= l && b.center <= r
        }
        guard let closest = possible.max(by: { $0.y2 < $1.y2 }) else { return nil }

        guard closest.score >= 0.6,
              closest.y2 < 0.97,
              closest.x1 > 0.01, closest.x2 < 0.99,
              let l = RoadGeometry.x(at: closest.y2, on: lane.left),
              let r = RoadGeometry.x(at: closest.y2, on: lane.right),
              r - l > 0.08,
              closest.center > l + (r - l) * 0.18,
              closest.center < r - (r - l) * 0.18 else { return nil }

        let dyFromHorizon = closest.y2 - horizon
        guard dyFromHorizon >= 0.014 else { return nil }

        let d = scale / dyFromHorizon - setback
        guard d.isFinite, d >= 2.5, d <= 65.0 else { return nil }

        // 2-pixel vertical sensitivity + measured horizon spread + 12% monocular auto-calibration allowance.
        let dy = 2.0 / (320.0 / min(max(aspect, 1), 10))
        let hUncertainty = max(0.004, horizonMAD)
        let nearDenom = dyFromHorizon + dy + hUncertainty
        let farDenom = dyFromHorizon - dy - hUncertainty
        guard farDenom > 0.006 else { return nil }

        let near = max(0, scale / nearDenom - setback)
        let far = scale / farDenom - setback
        let margin = max(d - near, far - d) + 0.12 * d
        guard margin.isFinite, margin <= max(4.0, 0.35 * d) else { return nil }

        return RangeReading(metres: d, margin: margin)
    }

    func updatedGeometry(cameraHeight: Double, setback: Double) -> AutoCalibProfile {
        var copy = self
        copy.cameraHeight = max(0.8, min(2.5, cameraHeight))
        copy.setback = max(0.4, min(3.5, setback))
        return copy
    }
}

/// Accumulates straight-road lane pairs while driving (>= 15 km/h) and solves a robust median vanishing line.
struct AutoCalibrator {
    struct Sample: Equatable {
        let horizon: Double
        let vanishX: Double
    }

    static let requiredSamples = 20
    static let minimumSpeedKmh = 15.0
    static let maxHorizonMAD = 0.035

    private(set) var samples: [Sample] = []
    private(set) var activeAspect: Double?
    private(set) var activeOrientation: Int?
    private(set) var lastHint: String = "Chạy thẳng >15 km/h để tự hiệu chuẩn"

    var progress: Double {
        min(1.0, Double(samples.count) / Double(Self.requiredSamples))
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        activeAspect = nil
        activeOrientation = nil
        lastHint = "Chạy thẳng >15 km/h để tự hiệu chuẩn"
    }

    /// Computes normalized vertical focal length f_y = f_px / height from lens FOV or camera defaults.
    static func verticalFocalLength(source: String, aspect: Double, deviceLongEdgeFOVDeg: Double?) -> Double {
        let safeAspect = max(0.3, min(3.5, aspect))
        if let fov = deviceLongEdgeFOVDeg, fov.isFinite, (30...140).contains(fov) {
            let halfRad = (fov * .pi / 180.0) * 0.5
            let base = 1.0 / (2.0 * tan(halfRad))
            // AVCaptureDevice.Format.videoFieldOfView is along the sensor's longer axis.
            return safeAspect >= 1.0 ? base * safeAspect : base
        }
        if source == "wifi" {
            // Wide-angle 1296P/1080P dashcam (e.g., JASSO JAS-200S+): ~112 deg horizontal FOV.
            let halfRad = (112.0 * .pi / 180.0) * 0.5
            return safeAspect / (2.0 * tan(halfRad))
        }
        // iPhone wide 1x camera (~73.7 deg along sensor long edge).
        let halfRad = (73.7 * .pi / 180.0) * 0.5
        let base = 1.0 / (2.0 * tan(halfRad))
        return safeAspect >= 1.0 ? base * safeAspect : base
    }

    /// Fits x(y) = a * y + b using ordinary least squares; returns (a, b, maxResidual).
    static func fitLine(_ pts: [Point]) -> (a: Double, b: Double, maxResidual: Double)? {
        guard pts.count >= 5 else { return nil }
        let n = Double(pts.count)
        var sy = 0.0, sx = 0.0, syy = 0.0, syx = 0.0
        for p in pts {
            guard p.x.isFinite, p.y.isFinite else { return nil }
            sy += p.y; sx += p.x; syy += p.y * p.y; syx += p.y * p.x
        }
        let denom = n * syy - sy * sy
        guard abs(denom) > 1e-8 else { return nil }
        let a = (n * syx - sy * sx) / denom
        let b = (sx - a * sy) / n
        guard a.isFinite, b.isFinite else { return nil }
        var maxErr = 0.0
        for p in pts {
            let err = abs((a * p.y + b) - p.x)
            if err > maxErr { maxErr = err }
        }
        return (a, b, maxErr)
    }

    /// Extracts a single vanishing-point observation from a straight lane pair.
    static func vanishingPoint(from lane: LanePair) -> Sample? {
        guard RoadGeometry.nearlyStraight(lane),
              let left = fitLine(lane.left),
              let right = fitLine(lane.right) else { return nil }
        // In normalized image coordinates (y down): left lane moves left as y increases (a < 0), right moves right (a > 0).
        guard left.a < -0.05, right.a > 0.05 else { return nil }
        guard left.maxResidual < 0.025, right.maxResidual < 0.025 else { return nil }

        let slopeDiff = right.a - left.a
        guard slopeDiff >= 0.35, slopeDiff <= 4.5 else { return nil }

        let yh = (left.b - right.b) / slopeDiff
        let xv = left.a * yh + left.b
        guard yh.isFinite, xv.isFinite,
              (0.15...0.72).contains(yh),
              (0.22...0.78).contains(xv) else { return nil }
        return Sample(horizon: yh, vanishX: xv)
    }

    /// Feeds one live non-coasted frame; returns a finalized AutoCalibProfile once 20 consistent frames converge.
    mutating func observe(
        lane: LanePair?,
        coasted: Bool,
        speedKmh: Double?,
        aspect: Double,
        orientation: Int,
        source: String,
        cameraHeight: Double,
        setback: Double,
        deviceLongEdgeFOVDeg: Double?,
        now: Date = Date()
    ) -> AutoCalibProfile? {
        guard aspect.isFinite, aspect > 0 else { return nil }

        if let prevA = activeAspect, let prevO = activeOrientation,
           (abs(aspect / prevA - 1) >= 0.03 || orientation != prevO) {
            reset()
        }
        activeAspect = aspect
        activeOrientation = orientation

        guard let speed = speedKmh, speed >= Self.minimumSpeedKmh else {
            lastHint = samples.isEmpty ? "Chạy thẳng >15 km/h để tự hiệu chuẩn" : "Đang chờ chạy thẳng >15 km/h"
            return nil
        }
        guard !coasted, let lane = lane, let sample = Self.vanishingPoint(from: lane) else {
            lastHint = samples.isEmpty ? "Chạy thẳng trên đường có 2 vạch làn" : "Giữ thẳng làn để hoàn tất"
            return nil
        }

        samples.append(sample)
        lastHint = "Đang tự hiệu chuẩn"

        guard samples.count >= Self.requiredSamples else { return nil }

        let horizons = samples.map(\.horizon).sorted()
        let vanishXs = samples.map(\.vanishX).sorted()
        let medH = Self.median(horizons)
        let medX = Self.median(vanishXs)
        let mad = Self.median(horizons.map { abs($0 - medH) }.sorted())

        guard mad <= Self.maxHorizonMAD else {
            // Road was bumpy or curved; keep the newest half as a sliding window instead of locking a noisy horizon.
            samples = Array(samples.suffix(Self.requiredSamples / 2))
            lastHint = "Đường gồ ghề · đang gom lại làn thẳng"
            return nil
        }

        let fy = Self.verticalFocalLength(source: source, aspect: aspect, deviceLongEdgeFOVDeg: deviceLongEdgeFOVDeg)
        let profile = AutoCalibProfile(
            horizon: medH,
            vanishX: medX,
            focalY: fy,
            cameraHeight: max(0.8, min(2.5, cameraHeight)),
            setback: max(0.4, min(3.5, setback)),
            aspect: aspect,
            orientation: orientation,
            sampleCount: samples.count,
            horizonMAD: mad,
            calibratedAt: now
        )
        samples.removeAll(keepingCapacity: true)
        return profile
    }

    private static func median(_ sorted: [Double]) -> Double {
        let c = sorted.count
        guard c > 0 else { return 0 }
        return c % 2 == 1 ? sorted[c / 2] : 0.5 * (sorted[c / 2 - 1] + sorted[c / 2])
    }
}
