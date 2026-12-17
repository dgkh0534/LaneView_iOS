import Foundation
import Combine
import CoreMotion

/// Lightweight Brown-Conrady inverse radial undistortion applied ONLY to 2-3 bounding-box
/// points (never full-frame). Keeps wide-angle dashcam geometry accurate near frame edges
/// with negligible CPU cost (<0.01 ms/frame).
enum RadialUndistort {
    /// Undistorts a normalized image point `(x, y)` in `[0, 1]` into normalized camera-plane
    /// coordinates `(x_u, y_u)` where `x_u = (x_undist - 0.5) / fx`, `y_u = (y_undist - 0.5) / fy`.
    static func normalizedRay(
        x: Double,
        y: Double,
        fx: Double,
        fy: Double,
        k1: Double,
        k2: Double
    ) -> (x: Double, y: Double) {
        guard fx.isFinite, fy.isFinite, fx > 0.05, fy > 0.05 else {
            return (0.0, 0.0)
        }
        let xd = (x - 0.5) / fx
        let yd = (y - 0.5) / fy
        guard abs(k1) > 1e-6 || abs(k2) > 1e-6 else {
            return (xd, yd)
        }
        var xu = xd
        var yu = yd
        // Fixed-point inversion of x_d = x_u * (1 + k1 * r^2 + k2 * r^4) with stability clamps.
        for _ in 0..<5 {
            let r2 = min(1.8, xu * xu + yu * yu)
            let radial = max(0.45, min(1.85, 1.0 + k1 * r2 + k2 * r2 * r2))
            xu = xd / radial
            yu = yd / radial
        }
        return (xu, yu)
    }

    static func defaultCoefficients(source: String) -> (k1: Double, k2: Double) {
        if source == "wifi" {
            // Conservative barrel-distortion profile for 110-130 deg wide-angle dashcams (e.g. JASSO).
            return (k1: -0.18, k2: 0.03)
        }
        // iPhone built-in wide camera already applies hardware ISP rectilinear distortion correction.
        return (k1: 0.0, k2: 0.0)
    }
}

/// Optional CoreMotion IMU dynamic pitch monitor (complementary/high-pass baseline tracker).
/// Strictly opt-in and ONLY active while camera is running; never runs in HUD-only mode.
final class PitchMonitor: ObservableObject {
    private let lock = NSLock()
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "vn.laneview.imu.pitch"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()

    private var running = false
    private var baselinePitch: Double?
    private var filteredDelta: Double = 0.0
    private var lastSampleDate: Date?

    /// Maximum dynamic pitch correction (±6 deg) to protect against hand movement or bumps.
    static let maxPitchDeltaRad: Double = 6.0 * .pi / 180.0

    var pitchDeltaRadians: Double {
        lock.lock()
        defer { lock.unlock() }
        guard running, let ts = lastSampleDate, Date().timeIntervalSince(ts) < 0.6 else {
            return 0.0
        }
        return filteredDelta
    }

    func start() {
        lock.lock()
        if running {
            lock.unlock()
            return
        }
        guard manager.isDeviceMotionAvailable else {
            lock.unlock()
            return
        }
        running = true
        baselinePitch = nil
        filteredDelta = 0.0
        lastSampleDate = nil
        lock.unlock()

        manager.deviceMotionUpdateInterval = 0.05 // 20 Hz lightweight polling
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] motion, _ in
            guard let self = self, let m = motion else { return }
            self.ingest(pitchRad: m.attitude.pitch, pitchRateRadPerSec: m.rotationRate.x, at: Date())
        }
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        baselinePitch = nil
        filteredDelta = 0.0
        lastSampleDate = nil
        lock.unlock()
        if wasRunning {
            manager.stopDeviceMotionUpdates()
        }
    }

    deinit {
        manager.stopDeviceMotionUpdates()
    }

    /// Pure-math complementary/high-pass pitch update (also testable offline).
    func ingest(pitchRad: Double, pitchRateRadPerSec: Double, at now: Date) {
        guard pitchRad.isFinite, pitchRateRadPerSec.isFinite else { return }
        lock.lock()
        defer { lock.unlock() }
        guard running else { return }

        if let base = baselinePitch {
            // Adapt slowly to steady road grade / mount settle; freeze baseline during sharp pitch events.
            let isSteady = abs(pitchRateRadPerSec) < 0.12 && abs(pitchRad - base) < 0.05
            let newBase = isSteady ? (0.985 * base + 0.015 * pitchRad) : base
            baselinePitch = newBase
            let rawDelta = pitchRad - newBase
            // Complementary smooth to suppress road micro-vibration while tracking nose-dive/bumps.
            let smoothed = 0.72 * filteredDelta + 0.28 * rawDelta
            filteredDelta = max(-Self.maxPitchDeltaRad, min(Self.maxPitchDeltaRad, smoothed))
        } else {
            baselinePitch = pitchRad
            filteredDelta = 0.0
        }
        lastSampleDate = now
    }
}

/// Hybrid monocular distance estimator combining calibrated ground-plane geometry (with
/// radial undistortion + optional IMU pitch delta) and pinhole vehicle-width cross-check.
enum HybridDistanceEstimator {
    /// Standard passenger car rear width (metres).
    /// Note: yolop.onnx outputs a single unified vehicle class without motorcycle/truck split.
    static let standardCarWidthMetres = 1.80

    struct Estimate: Equatable {
        let rawMetres: Double
        let geoMetres: Double
        let pinholeMetres: Double?
        let usedPinholeHeavyWeight: Bool
        let margin: Double
    }

    struct CalibrationParams {
        let horizon: Double
        let focalY: Double
        let cameraHeight: Double
        let setback: Double
        let aspect: Double
        let orientation: Int
        let baseErrorMetres: Double
        let isValidatedSixMark: Bool
    }

    /// Selects the closest valid in-lane vehicle using the exact same corridor gates as
    /// RangeValidation.swift and AutoCalibration.swift so target selection never diverges.
    static func selectLeadVehicle(boxes: [Detection], lane: LanePair) -> Detection? {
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
        return closest
    }

    static func estimate(
        boxes: [Detection],
        lane: LanePair?,
        aspect: Double,
        orientation: Int,
        calib: CalibrationParams,
        pitchDeltaRad: Double,
        k1: Double,
        k2: Double
    ) -> Estimate? {
        guard aspect.isFinite, aspect > 0,
              abs(aspect / calib.aspect - 1.0) < 0.03,
              orientation == calib.orientation,
              let lane = lane, RoadGeometry.nearlyStraight(lane),
              calib.focalY.isFinite, calib.focalY > 0.1,
              calib.cameraHeight.isFinite, calib.cameraHeight > 0.4,
              calib.horizon.isFinite, calib.horizon > 0.10, calib.horizon < 0.78 else {
            return nil
        }

        guard let lead = selectLeadVehicle(boxes: boxes, lane: lane) else { return nil }

        let fx = calib.focalY / aspect
        guard fx.isFinite, fx > 0.05 else { return nil }

        // Method A: Ground-plane geometry with undistorted bottom-center point + IMU pitch delta.
        let pBottom = RadialUndistort.normalizedRay(
            x: lead.center, y: lead.y2, fx: fx, fy: calib.focalY, k1: k1, k2: k2
        )
        let pHorizon = RadialUndistort.normalizedRay(
            x: 0.5, y: calib.horizon, fx: fx, fy: calib.focalY, k1: k1, k2: k2
        )

        let theta0 = atan(pHorizon.y)
        let alpha = atan(pBottom.y)
        let clampedPitch = max(-PitchMonitor.maxPitchDeltaRad, min(PitchMonitor.maxPitchDeltaRad, pitchDeltaRad))
        let depression = alpha - theta0 + clampedPitch

        var dGeoOpt: Double? = nil
        if depression >= 0.014, depression < 1.35 {
            let tanDep = tan(depression)
            if tanDep > 0.014 {
                let candidate = calib.cameraHeight / tanDep - calib.setback
                if candidate.isFinite, candidate >= 2.0, candidate <= 65.0 {
                    dGeoOpt = candidate
                }
            }
        }

        // Method B: Pinhole width cross-check using undistorted left/right box edges.
        var dPinhole: Double? = nil
        let boxW = lead.x2 - lead.x1
        let boxH = lead.y2 - lead.y1
        let whRatio = boxH > 0.01 ? (boxW * aspect) / boxH : 0.0
        if boxW >= 0.014, boxW <= 0.85, (0.55...2.50).contains(whRatio) {
            let pLeft = RadialUndistort.normalizedRay(
                x: lead.x1, y: lead.y2, fx: fx, fy: calib.focalY, k1: k1, k2: k2
            )
            let pRight = RadialUndistort.normalizedRay(
                x: lead.x2, y: lead.y2, fx: fx, fy: calib.focalY, k1: k1, k2: k2
            )
            let rayWidth = pRight.x - pLeft.x
            if rayWidth > 0.02 {
                let candidate = Self.standardCarWidthMetres / rayWidth - calib.setback
                if candidate.isFinite, candidate >= 2.0, candidate <= 70.0 {
                    dPinhole = candidate
                }
            }
        }

        // TDD Section 5.3 Weighted Fusion:
        // < 25% discrepancy -> trust ground plane 80% / pinhole 20%.
        // >= 25% discrepancy (slope, speed bump, occluded rear wheels) -> 30% geo / 70% pinhole.
        // If severe pitch bump pushes ground-plane out of range, fall back cleanly to valid pinhole.
        let dRaw: Double
        var heavyPinhole = false
        if let dg = dGeoOpt, let dp = dPinhole {
            let relDiff = abs(dg - dp) / max(1.0, dp)
            if relDiff < 0.25 {
                dRaw = 0.80 * dg + 0.20 * dp
            } else {
                dRaw = 0.30 * dg + 0.70 * dp
                heavyPinhole = true
            }
        } else if let dg = dGeoOpt {
            dRaw = dg
        } else if let dp = dPinhole {
            dRaw = dp
            heavyPinhole = true
        } else {
            return nil
        }
        guard dRaw.isFinite, dRaw >= 2.0, dRaw <= 65.0 else { return nil }

        // Conservative uncertainty margin (2-pixel vertical sensitivity + calibration residual).
        let pixelSpan: Double
        if let dg = dGeoOpt, depression >= 0.014 {
            let dy = 2.0 / (320.0 / min(max(aspect, 1.0), 10.0))
            let dAlpha = dy / max(0.2, calib.focalY)
            let nearDep = depression + dAlpha
            let farDep = max(0.008, depression - dAlpha)
            let dNear = max(0.0, calib.cameraHeight / tan(nearDep) - calib.setback)
            let dFar = calib.cameraHeight / tan(farDep) - calib.setback
            pixelSpan = max(abs(dg - dNear), abs(dFar - dg))
        } else {
            pixelSpan = 0.12 * dRaw
        }
        let extra = calib.isValidatedSixMark ? calib.baseErrorMetres : (calib.baseErrorMetres + 0.08 * dRaw)
        let fusionAllowance = heavyPinhole ? 0.08 * dRaw : 0.0
        let margin = min(max(1.0, pixelSpan + extra + fusionAllowance), max(4.0, 0.35 * dRaw))

        return Estimate(
            rawMetres: dRaw,
            geoMetres: dGeoOpt ?? dRaw,
            pinholeMetres: dPinhole,
            usedPinholeHeavyWeight: heavyPinhole,
            margin: margin
        )
    }
}

/// 1D Constant-Acceleration Kalman Filter [D, v_rel, a_rel]^T with Joseph-form covariance
/// updates and Forward Kinematic Latency Compensation (TDD Sections 3.3 & 5.4).
struct DistanceKalman1D {
    struct State: Equatable {
        let measuredMetres: Double      // Kalman-filtered D_meas at capture time
        let compensatedMetres: Double   // Forward-predicted D_now at display time
        let relVelocity: Double         // v_rel (m/s), < 0 closing, > 0 opening
        let relAccel: Double            // a_rel (m/s^2)
        let totalLatencySec: Double
        let highLatency: Bool           // true if Delta_t_total > 0.5 s
        let emergencyClamp: Bool        // true if D_now clamped to 0
    }

    private var initialized = false
    private var x0: Double = 0.0 // D
    private var x1: Double = 0.0 // v_rel
    private var x2: Double = 0.0 // a_rel
    // Symmetric 3x3 covariance matrix stored row-major.
    private var p: [Double] = [
        4.0, 0.0, 0.0,
        0.0, 9.0, 0.0,
        0.0, 0.0, 4.0
    ]
    private var lastTimestamp: Date?
    private var updateCount: Int = 0
    private var pendingFarSpikes: Int = 0

    static let maxGapSeconds: Double = 1.5
    static let maxLatencyFullOrderSeconds: Double = 0.50

    mutating func reset() {
        initialized = false
        x0 = 0.0; x1 = 0.0; x2 = 0.0
        p = [
            4.0, 0.0, 0.0,
            0.0, 9.0, 0.0,
            0.0, 0.0, 4.0
        ]
        lastTimestamp = nil
        updateCount = 0
        pendingFarSpikes = 0
    }

    mutating func update(
        rawDistance: Double,
        at timestamp: Date,
        totalLatencySec: Double
    ) -> State {
        let clampedLat = max(0.0, min(1.5, totalLatencySec.isFinite ? totalLatencySec : 0.0))

        guard initialized, let prevTime = lastTimestamp else {
            seed(distance: rawDistance, at: timestamp)
            return project(totalLatencySec: clampedLat)
        }

        let dt = timestamp.timeIntervalSince(prevTime)
        if !dt.isFinite || dt <= 0.005 || dt > Self.maxGapSeconds {
            seed(distance: rawDistance, at: timestamp)
            return project(totalLatencySec: clampedLat)
        }

        // 1. Predict step: x_pred = F * x
        let dt2 = 0.5 * dt * dt
        let px0 = x0 + x1 * dt + x2 * dt2
        let px1 = x1 + x2 * dt
        let px2 = x2 * 0.92 // gentle acceleration decay prevents runaway drift during steady cruise

        // Asymmetric cut-in / outlier gate:
        // - Sudden CLOSER jump (cut-in): snap immediately in 1 frame for safety.
        // - Sudden FARTHER spike (1-frame pixel noise): require 2 consecutive frames before snapping.
        let innovationGate = max(6.0, 0.32 * max(5.0, px0))
        let diff = rawDistance - px0
        var measuredInput = rawDistance
        if diff < -innovationGate {
            seed(distance: rawDistance, at: timestamp)
            return project(totalLatencySec: clampedLat)
        } else if diff > innovationGate {
            pendingFarSpikes += 1
            if pendingFarSpikes >= 2 {
                seed(distance: rawDistance, at: timestamp)
                return project(totalLatencySec: clampedLat)
            }
            measuredInput = px0 + innovationGate * 0.35
        } else {
            pendingFarSpikes = 0
        }

        // P_pred = F * P * F^T + Q
        let f00 = 1.0, f01 = dt, f02 = dt2
        let f10 = 0.0, f11 = 1.0, f12 = dt
        let f20 = 0.0, f21 = 0.0, f22 = 0.92

        let fp00 = f00 * p[0] + f01 * p[3] + f02 * p[6]
        let fp01 = f00 * p[1] + f01 * p[4] + f02 * p[7]
        let fp02 = f00 * p[2] + f01 * p[5] + f02 * p[8]

        let fp10 = f10 * p[0] + f11 * p[3] + f12 * p[6]
        let fp11 = f10 * p[1] + f11 * p[4] + f12 * p[7]
        let fp12 = f10 * p[2] + f11 * p[5] + f12 * p[8]

        let fp20 = f20 * p[0] + f21 * p[3] + f22 * p[6]
        let fp21 = f20 * p[1] + f21 * p[4] + f22 * p[7]
        let fp22 = f20 * p[2] + f21 * p[5] + f22 * p[8]

        // Discrete white-noise jerk process covariance Q = sigma_j^2 * G * G^T
        let sigmaJ2 = 3.24 // (1.8 m/s^3)^2
        let g0 = (dt * dt * dt) / 6.0
        let g1 = 0.5 * dt * dt
        let g2 = dt

        var pp00 = fp00 * f00 + fp01 * f01 + fp02 * f02 + sigmaJ2 * g0 * g0 + 0.02
        var pp01 = fp00 * f10 + fp01 * f11 + fp02 * f12 + sigmaJ2 * g0 * g1
        var pp02 = fp00 * f20 + fp01 * f21 + fp02 * f22 + sigmaJ2 * g0 * g2

        var pp10 = fp10 * f00 + fp11 * f01 + fp12 * f02 + sigmaJ2 * g1 * g0
        var pp11 = fp10 * f10 + fp11 * f11 + fp12 * f12 + sigmaJ2 * g1 * g1 + 0.08
        var pp12 = fp10 * f20 + fp11 * f21 + fp12 * f22 + sigmaJ2 * g1 * g2

        var pp20 = fp20 * f00 + fp21 * f01 + fp22 * f02 + sigmaJ2 * g2 * g0
        var pp21 = fp20 * f10 + fp21 * f11 + fp22 * f12 + sigmaJ2 * g2 * g1
        var pp22 = fp20 * f20 + fp21 * f21 + fp22 * f22 + sigmaJ2 * g2 * g2 + 0.16

        // Symmetrize predicted covariance.
        pp01 = 0.5 * (pp01 + pp10); pp10 = pp01
        pp02 = 0.5 * (pp02 + pp20); pp20 = pp02
        pp12 = 0.5 * (pp12 + pp21); pp21 = pp12

        // 2. Measurement update: H = [1, 0, 0]
        let sigmaZ = max(0.40, 0.055 * max(3.0, min(px0, measuredInput)))
        let rVar = sigmaZ * sigmaZ
        let sVar = max(1e-6, pp00 + rVar)

        let k0 = pp00 / sVar
        let k1 = pp10 / sVar
        let k2 = pp20 / sVar

        let innov = measuredInput - px0
        x0 = max(0.0, px0 + k0 * innov)
        x1 = max(-35.0, min(35.0, px1 + k1 * innov))
        x2 = max(-9.5, min(6.0, px2 + k2 * innov))

        // Joseph-form covariance update: P = (I - K H) P_pred (I - K H)^T + K R K^T
        let a00 = 1.0 - k0
        let a10 = -k1
        let a20 = -k2

        let m00 = a00 * pp00
        let m01 = a00 * pp01
        let m02 = a00 * pp02

        let m10 = a10 * pp00 + pp10
        let m11 = a10 * pp01 + pp11
        let m12 = a10 * pp02 + pp12

        let m20 = a20 * pp00 + pp20
        let m21 = a20 * pp01 + pp21
        let m22 = a20 * pp02 + pp22

        let n00 = m00 * a00 + k0 * k0 * rVar
        let n01 = m00 * a10 + m01 + k0 * k1 * rVar
        let n02 = m00 * a20 + m02 + k0 * k2 * rVar

        let n10 = m10 * a00 + k1 * k0 * rVar
        let n11 = m10 * a10 + m11 + k1 * k1 * rVar
        let n12 = m10 * a20 + m12 + k1 * k2 * rVar

        let n20 = m20 * a00 + k2 * k0 * rVar
        let n21 = m20 * a10 + m21 + k2 * k1 * rVar
        let n22 = m20 * a20 + m22 + k2 * k2 * rVar

        p = [
            max(1e-4, n00), 0.5 * (n01 + n10), 0.5 * (n02 + n20),
            0.5 * (n01 + n10), max(1e-4, n11), 0.5 * (n12 + n21),
            0.5 * (n02 + n20), 0.5 * (n12 + n21), max(1e-4, n22)
        ]

        lastTimestamp = timestamp
        updateCount += 1
        return project(totalLatencySec: clampedLat)
    }

    private mutating func seed(distance: Double, at timestamp: Date) {
        initialized = true
        x0 = max(0.0, distance)
        x1 = 0.0
        x2 = 0.0
        p = [
            2.0, 0.0, 0.0,
            0.0, 6.0, 0.0,
            0.0, 0.0, 3.0
        ]
        lastTimestamp = timestamp
        updateCount = 1
        pendingFarSpikes = 0
    }

    /// Forward kinematic latency compensation (TDD Section 3.3).
    private func project(totalLatencySec: Double) -> State {
        let highLatency = totalLatencySec > Self.maxLatencyFullOrderSeconds
        // Use 2nd-order acceleration term only when filter has converged (>=4 frames) and latency <= 0.5 s.
        let useAccel = !highLatency && updateCount >= 4
        let rawPred: Double
        if useAccel {
            rawPred = x0 + x1 * totalLatencySec + 0.5 * x2 * totalLatencySec * totalLatencySec
        } else {
            rawPred = x0 + x1 * totalLatencySec
        }
        let emergency = rawPred < 0.0
        let dNow = max(0.0, rawPred)
        return State(
            measuredMetres: x0,
            compensatedMetres: dNow,
            relVelocity: x1,
            relAccel: x2,
            totalLatencySec: totalLatencySec,
            highLatency: highLatency,
            emergencyClamp: emergency
        )
    }
}

/// Time Gap & TTC safety evaluator with 0.3 s hysteresis (TDD Section 6).
struct SafetyEvaluator {
    enum Level: Int, Equatable {
        case safe = 0
        case caution = 1
        case danger = 2
    }

    struct Assessment: Equatable {
        let level: Level
        let timeGapSeconds: Double?
        let ttcSeconds: Double?
    }

    static let hysteresisSeconds: TimeInterval = 0.30

    private(set) var activeLevel: Level = .safe
    private var pendingLevel: Level?
    private var pendingSince: Date?

    mutating func reset() {
        activeLevel = .safe
        pendingLevel = nil
        pendingSince = nil
    }

    mutating func evaluate(
        distanceNow: Double,
        relVelocity: Double,
        egoSpeedKmh: Double?,
        emergencyClamp: Bool,
        at now: Date
    ) -> Assessment {
        let egoKmh = egoSpeedKmh ?? 0.0
        let egoMs = egoKmh / 3.6
        let timeGap: Double? = (egoSpeedKmh != nil && egoKmh >= 5.0)
            ? (distanceNow / max(egoMs, 1.0))
            : nil
        let ttc: Double? = (relVelocity < -0.5)
            ? (distanceNow / abs(relVelocity))
            : nil

        let candidate: Level
        if emergencyClamp || (egoKmh > 30.0 && (timeGap ?? 99.0) <= 1.0) || (ttc ?? 99.0) <= 2.0 {
            candidate = .danger
        } else if (egoKmh >= 10.0 && (timeGap ?? 99.0) <= 1.8) || (ttc ?? 99.0) <= 3.5 {
            candidate = .caution
        } else {
            candidate = .safe
        }

        if emergencyClamp {
            activeLevel = .danger
            pendingLevel = nil
            pendingSince = nil
        } else if candidate == activeLevel {
            pendingLevel = nil
            pendingSince = nil
        } else if pendingLevel == candidate, let since = pendingSince {
            if now.timeIntervalSince(since) >= Self.hysteresisSeconds {
                activeLevel = candidate
                pendingLevel = nil
                pendingSince = nil
            }
        } else {
            pendingLevel = candidate
            pendingSince = now
        }

        return Assessment(level: activeLevel, timeGapSeconds: timeGap, ttcSeconds: ttc)
    }
}

/// Complete kinematic distance output cached per live non-coasted frame.
struct KinematicRangeOutput: Equatable {
    let reading: RangeReading          // Latency-compensated D_now + conservative margin
    let rawMetres: Double              // Pre-Kalman hybrid distance D_raw
    let measuredMetres: Double         // Post-Kalman D_meas before latency compensation
    let relVelocity: Double            // v_rel (m/s)
    let relAccel: Double               // a_rel (m/s^2)
    let totalLatencyMs: Double
    let highLatency: Bool
    let safetyLevel: SafetyEvaluator.Level
    let timeGapSeconds: Double?
    let ttcSeconds: Double?
    let captured: Date
    let profileKey: String
}

/// Orchestrates Undistortion -> Hybrid Geo/Pinhole + IMU Pitch -> 1D CA Kalman ->
/// Forward Kinematic Latency Compensation -> Time Gap / TTC Hysteresis.
struct KinematicRangeEngine {
    private var kalman = DistanceKalman1D()
    private var safety = SafetyEvaluator()
    private var lastProfileKey: String?

    mutating func reset() {
        kalman.reset()
        safety.reset()
        lastProfileKey = nil
    }

    mutating func process(
        frame: RoadFrame,
        sourceRaw: String,
        profileKey: String,
        sixMarkProfile: RangeProfile?,
        autoProfile: AutoCalibProfile?,
        egoSpeedKmh: Double?,
        baseLatencyMs: Double,
        pitchDeltaRad: Double,
        now: Date = Date()
    ) -> KinematicRangeOutput? {
        // Strict honesty: never compute calibrated distance from stale or coasted frames.
        guard LivePolicy.fresh(frame.captured, at: now, limit: 1.5),
              !frame.leadCoasted, !frame.laneCoasted else {
            return nil
        }

        if lastProfileKey != profileKey {
            reset()
            lastProfileKey = profileKey
        }

        let calib: HybridDistanceEstimator.CalibrationParams
        if let p = sixMarkProfile, let val = p.validation {
            // Preserve 6-mark validated horizon, scale, setback; infer focalY from camera defaults
            // and derive effective H = scale / focalY so D_geo matches 6-mark geometry at pitch=0.
            let fy = AutoCalibrator.verticalFocalLength(source: sourceRaw, aspect: p.aspect, deviceLongEdgeFOVDeg: nil)
            let effH = p.scale / max(0.2, fy)
            calib = HybridDistanceEstimator.CalibrationParams(
                horizon: p.horizon,
                focalY: fy,
                cameraHeight: effH,
                setback: p.setback,
                aspect: p.aspect,
                orientation: p.orientation,
                baseErrorMetres: val.maxError,
                isValidatedSixMark: true
            )
        } else if let ap = autoProfile {
            calib = HybridDistanceEstimator.CalibrationParams(
                horizon: ap.horizon,
                focalY: ap.focalY,
                cameraHeight: ap.cameraHeight,
                setback: ap.setback,
                aspect: ap.aspect,
                orientation: ap.orientation,
                baseErrorMetres: max(0.4, ap.horizonMAD * 20.0),
                isValidatedSixMark: false
            )
        } else {
            return nil
        }

        let coeff = RadialUndistort.defaultCoefficients(source: sourceRaw)
        guard let est = HybridDistanceEstimator.estimate(
            boxes: frame.boxes,
            lane: frame.lanes,
            aspect: frame.aspect,
            orientation: frame.orientation,
            calib: calib,
            pitchDeltaRad: pitchDeltaRad,
            k1: coeff.k1,
            k2: coeff.k2
        ) else {
            return nil
        }

        // Total latency = base capture/encode/network latency + measured AI inference + queue age.
        let inferSec = max(0.0, min(0.5, frame.millis / 1000.0))
        let ageSec = max(0.0, min(0.5, now.timeIntervalSince(frame.captured)))
        let dynamicProcessingSec = max(inferSec, ageSec)
        let totalLatencySec = max(0.0, baseLatencyMs / 1000.0) + dynamicProcessingSec

        let kState = kalman.update(
            rawDistance: est.rawMetres,
            at: frame.captured,
            totalLatencySec: totalLatencySec
        )
        let assess = safety.evaluate(
            distanceNow: kState.compensatedMetres,
            relVelocity: kState.relVelocity,
            egoSpeedKmh: egoSpeedKmh,
            emergencyClamp: kState.emergencyClamp,
            at: now
        )

        // Add small extra uncertainty allowance when latency exceeds 500 ms safety threshold.
        let latencyExtra = kState.highLatency ? max(1.0, abs(kState.relVelocity) * 0.25) : 0.0
        let finalMargin = est.margin + latencyExtra

        return KinematicRangeOutput(
            reading: RangeReading(metres: kState.compensatedMetres, margin: finalMargin),
            rawMetres: est.rawMetres,
            measuredMetres: kState.measuredMetres,
            relVelocity: kState.relVelocity,
            relAccel: kState.relAccel,
            totalLatencyMs: kState.totalLatencySec * 1000.0,
            highLatency: kState.highLatency,
            safetyLevel: assess.level,
            timeGapSeconds: assess.timeGapSeconds,
            ttcSeconds: assess.ttcSeconds,
            captured: frame.captured,
            profileKey: profileKey
        )
    }
}
