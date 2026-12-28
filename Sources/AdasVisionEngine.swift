import Foundation
import AVFoundation
import Vision
import CoreML
import UIKit
import CoreMotion

/// Lightweight 8-state Constant-Velocity 2D Kalman Filter for ByteTrack vehicle tracking.
/// State: (cx, cy, w, h) + velocity (vcx, vcy, vw, vh) in Vision normalized [0..1] coordinates.
private struct KalmanBox2D {
    var cx: Double
    var cy: Double
    var w: Double
    var h: Double
    var vcx: Double = 0
    var vcy: Double = 0
    var vw: Double = 0
    var vh: Double = 0

    // Diagonal state covariance (position & velocity uncertainty)
    var pPos: Double = 0.02
    var pVel: Double = 0.01

    init(box: CGRect) {
        self.cx = Double(box.midX)
        self.cy = Double(box.midY)
        self.w = Double(box.width)
        self.h = Double(box.height)
    }

    var rect: CGRect {
        let clampedW = max(0.015, min(0.85, w))
        let clampedH = max(0.015, min(0.80, h))
        let x = max(0.0, min(1.0 - clampedW, cx - clampedW * 0.5))
        let y = max(0.0, min(1.0 - clampedH, cy - clampedH * 0.5))
        return CGRect(x: x, y: y, width: clampedW, height: clampedH)
    }

    mutating func predict(dt: Double = 1.0, coasting: Bool = false) {
        let damp = coasting ? 0.72 : 0.90
        cx += vcx * dt
        cy += vcy * dt
        w = max(0.015, w + vw * dt * 0.5)
        h = max(0.015, h + vh * dt * 0.5)
        vcx *= damp
        vcy *= damp
        vw *= damp
        vh *= damp

        // Process noise Q
        pPos += pVel * dt + 0.0018
        pVel += 0.0008
    }

    mutating func update(with box: CGRect, isLowConfidence: Bool) {
        // Measurement noise R: higher R for low-confidence ByteTrack stage-2 matches
        let rPos = isLowConfidence ? 0.022 : 0.0075
        let rSize = isLowConfidence ? 0.032 : 0.012

        let kPos = pPos / (pPos + rPos)
        let kSize = pPos / (pPos + rSize)
        let kVel = pVel / (pVel + rPos * 2.5)

        let measCx = Double(box.midX)
        let measCy = Double(box.midY)
        let measW = Double(box.width)
        let measH = Double(box.height)

        let innovCx = measCx - cx
        let innovCy = measCy - cy
        let innovW = measW - w
        let innovH = measH - h

        cx += kPos * innovCx
        cy += kPos * innovCy
        w += kSize * innovW
        h += kSize * innovH

        vcx += kVel * innovCx
        vcy += kVel * innovCy
        vw += kVel * innovW * 0.5
        vh += kVel * innovH * 0.5

        pPos = max(0.001, (1.0 - kPos) * pPos)
        pVel = max(0.0005, (1.0 - kVel) * pVel)
    }
}

/// Real-Time IPM Bird's-Eye RANSAC Quadratic Lane & Multi-Boundary Curve Detector.
/// Masks out detected vehicles, transforms 14 perspective scanlines into Inverse-Perspective-Mapped (IPM)
/// metric ground coordinates `(X_m, Z_m)`, and fits a Kalman-filtered quadratic parabola `X(Z) = c0 + c1*Z + c2*Z^2`:
/// - `curvature`: -1.0 (sharp left curve) ... 0.0 (straight) ... +1.0 (sharp right curve)
/// - `egoDrift`:  -1.0 (drifting left across lane line) ... +1.0 (drifting right)
private final class LaneGeometryDetector {

    private(set) var smoothedCurvature: Double = 0.0
    private(set) var smoothedDrift: Double = 0.0
    private var kalmanC0: Double = 0.0
    private var kalmanC1: Double = 0.0
    private var kalmanC2: Double = 0.0
    private var ldwHoldFrames: Int = 0
    private(set) var ldwDirection: Int = 0 // -1 left, 0 safe, +1 right

    func analyze(
        pixelBuffer: CVPixelBuffer,
        horizonY: Double,
        egoSpeedKmh: Int,
        isLowLight: Bool = false,
        vehicleBoxes: [CGRect] = [],
        horizonRollRad: Double = 0.0
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= 160, height >= 160 else { return }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        // Scan 14 perspective bands from near hood (y=0.10) up toward horizon (horizonY - 0.045)
        let yMinVis = 0.10
        let yMaxVis = max(0.24, min(0.52, horizonY - 0.045))
        let bands = 14

        var ipmMidSamples: [(zNorm: Double, xIpm: Double)] = []
        ipmMidSamples.reserveCapacity(bands)

        for b in 0..<bands {
            let frac = Double(b) / Double(bands - 1)
            let yVis = yMinVis + (yMaxVis - yMinVis) * frac
            let py = max(2, min(height - 3, Int(((1.0 - yVis) * Double(height)).rounded())))
            let rowPtr = ptr + py * bytesPerRow

            // Exclude horizontal spans covered by detected vehicles on this scanline so white bumpers never skew lane fit
            var maskedSpans: [(Double, Double)] = []
            for vb in vehicleBoxes where yVis >= Double(vb.minY) - 0.02 && yVis <= Double(vb.maxY) + 0.02 {
                maskedSpans.append((Double(vb.minX) - 0.02, Double(vb.maxX) + 0.02))
            }

            let lx = findLanePeak(rowPtr: rowPtr, width: width, startFrac: 0.06, endFrac: 0.48, preferInner: true, isLowLight: isLowLight, maskedSpans: maskedSpans)
            let rx = findLanePeak(rowPtr: rowPtr, width: width, startFrac: 0.52, endFrac: 0.94, preferInner: false, isLowLight: isLowLight, maskedSpans: maskedSpans)

            if let l = lx, let r = rx {
                let laneSpan = r - l
                if laneSpan >= 0.10 && laneSpan <= 0.84 {
                    let midImg = (l + r) * 0.5 + horizonRollRad * (frac - 0.3) * 0.18
                    // Inverse Perspective Mapping (IPM): scale lateral image offset by 1 / perspective foreshortening
                    let perspScale = 1.0 / max(0.18, 1.0 - frac * 0.76)
                    let xIpm = (midImg - 0.50) * perspScale
                    ipmMidSamples.append((frac, xIpm))
                }
            }
        }

        if ipmMidSamples.count >= 4 {
            // RANSAC / Huber-robust 2nd-order polynomial fit: xIpm(z) = c0 + c1*z + c2*z^2
            let nearSamples = ipmMidSamples.filter { $0.zNorm <= 0.38 }
            let midSamples = ipmMidSamples.filter { $0.zNorm > 0.30 && $0.zNorm <= 0.68 }
            let farSamples = ipmMidSamples.filter { $0.zNorm > 0.60 }

            let nearMedian = Self.medianValue(nearSamples.map { $0.xIpm }) ?? ipmMidSamples.first!.xIpm
            let midMedian = Self.medianValue(midSamples.map { $0.xIpm }) ?? nearMedian
            let farMedian = Self.medianValue(farSamples.map { $0.xIpm }) ?? midMedian

            // Reject any outlier > 0.22 IPM units from piecewise trend
            let inliers = ipmMidSamples.filter { sp in
                let expected = nearMedian + (farMedian - nearMedian) * sp.zNorm
                return abs(sp.xIpm - expected) <= 0.22
            }

            if inliers.count >= 3 {
                let c0Meas = nearMedian
                let c1Meas = (midMedian - nearMedian) * 2.0
                let c2Meas = ((farMedian - midMedian) - (midMedian - nearMedian)) * 3.4

                kalmanC0 = kalmanC0 * 0.76 + c0Meas * 0.24
                kalmanC1 = kalmanC1 * 0.80 + c1Meas * 0.20
                kalmanC2 = kalmanC2 * 0.84 + c2Meas * 0.16

                let rawCurve = max(-1.0, min(1.0, kalmanC1 * 0.85 + kalmanC2 * 1.15))
                smoothedCurvature = smoothedCurvature * 0.80 + rawCurve * 0.20

                let rawDrift = max(-1.0, min(1.0, -kalmanC0 * 3.6))
                smoothedDrift = smoothedDrift * 0.78 + rawDrift * 0.22
            } else {
                smoothedCurvature *= 0.93
                smoothedDrift *= 0.89
            }
        } else {
            smoothedCurvature *= 0.92
            smoothedDrift *= 0.88
            kalmanC0 *= 0.90
            kalmanC1 *= 0.90
            kalmanC2 *= 0.90
        }

        // Lane Departure Warning (LDW): only active at highway/arterial speed >= 45 km/h
        if egoSpeedKmh >= 45 && abs(smoothedDrift) >= 0.72 {
            ldwHoldFrames = min(12, ldwHoldFrames + 1)
            if ldwHoldFrames >= 4 {
                ldwDirection = smoothedDrift < 0 ? -1 : 1
            }
        } else {
            ldwHoldFrames = max(0, ldwHoldFrames - 2)
            if ldwHoldFrames == 0 {
                ldwDirection = 0
            }
        }
    }

    private static func medianValue(_ arr: [Double]) -> Double? {
        guard !arr.isEmpty else { return nil }
        let s = arr.sorted()
        return s[s.count / 2]
    }

    /// Finds strongest white/yellow lane-marking pixel with sharp local edge contrast against asphalt (skipping vehicle masks).
    private func findLanePeak(
        rowPtr: UnsafeMutablePointer<UInt8>,
        width: Int,
        startFrac: Double,
        endFrac: Double,
        preferInner: Bool,
        isLowLight: Bool,
        maskedSpans: [(Double, Double)] = []
    ) -> Double? {
        let x0 = max(6, Int(Double(width) * startFrac))
        let x1 = min(width - 7, Int(Double(width) * endFrac))
        guard x1 > x0 + 8 else { return nil }

        let whiteLumMin = isLowLight ? 118 : 166
        let whiteDiffMax = isLowLight ? 46 : 38
        let yellowRMin = isLowLight ? 105 : 148
        let yellowGMin = isLowLight ? 86 : 124
        let yellowBMax = isLowLight ? 80 : 96
        let minEdgeContrast: Double = isLowLight ? 18.0 : 25.0

        var bestScore = 0.0
        var bestX = -1

        var x = x0
        while x <= x1 {
            let frac = Double(x) / Double(width)
            if !maskedSpans.isEmpty && maskedSpans.contains(where: { frac >= $0.0 && frac <= $0.1 }) {
                x += 3
                continue
            }
            let o = x * 4
            let b = Int(rowPtr[o])
            let g = Int(rowPtr[o + 1])
            let r = Int(rowPtr[o + 2])
            let lum = (r * 3 + g * 6 + b) / 10

            let isWhitePaint = (lum >= whiteLumMin && abs(r - b) <= whiteDiffMax)
            let isYellowPaint = (r >= yellowRMin && g >= yellowGMin && b <= yellowBMax && (r - b) >= 42)

            if isWhitePaint || isYellowPaint {
                let ol = (x - 5) * 4
                let orr = (x + 5) * 4
                let lumL = (Int(rowPtr[ol + 2]) * 3 + Int(rowPtr[ol + 1]) * 6 + Int(rowPtr[ol])) / 10
                let lumR = (Int(rowPtr[orr + 2]) * 3 + Int(rowPtr[orr + 1]) * 6 + Int(rowPtr[orr])) / 10
                let edgeContrast = Double(lum - min(lumL, lumR))

                if edgeContrast >= minEdgeContrast {
                    let innerBias = preferInner ? (1.0 - abs(0.42 - frac)) : (1.0 - abs(frac - 0.58))
                    let score = edgeContrast * (0.65 + 0.35 * max(0.0, innerBias))
                    if score > bestScore {
                        bestScore = score
                        bestX = x
                    }
                }
            }
            x += 2
        }

        return bestX >= 0 ? (Double(bestX) / Double(width)) : nil
    }
}

/// Universal Self-Calibrating Camera Optics & Geometry Engine.
final class AutoCameraCalibrator {

    private struct CalibSample {
        let scale: Double
        let bottomY: Double
        let aspectRatio: Double
    }

    private struct PersistedProfile: Codable {
        let horizonY: Double
        let mountHeightM: Double
        let longFovDeg: Double
        let isCalibrated: Bool
    }

    private(set) var sourceId: String = "iphone_back_wide"
    private(set) var horizonY: Double = 0.52
    private(set) var mountHeightM: Double = 1.22
    private(set) var longFovDeg: Double = 69.4
    private(set) var hasHardwareFov: Bool = false
    private(set) var isCalibrated: Bool = false

    private var samples: [CalibSample] = []
    private var consecutiveOutliers: Int = 0
    private var samplesSinceSolve: Int = 0
    private var lastSaveTime: CFTimeInterval = 0
    private let maxSamples = 84
    private let minSamplesForLock = 14

    var progress: Double {
        if isCalibrated { return 1.0 }
        return min(0.95, Double(samples.count) / Double(minSamplesForLock))
    }

    func configure(sourceId: String, hardwareFovDeg: Double?, defaultMountHeightM: Double) {
        self.sourceId = sourceId
        self.samples.removeAll()
        self.consecutiveOutliers = 0

        if let saved = loadProfile(for: sourceId) {
            self.horizonY = saved.horizonY
            self.mountHeightM = saved.mountHeightM
            self.longFovDeg = hardwareFovDeg ?? saved.longFovDeg
            self.hasHardwareFov = (hardwareFovDeg != nil)
            self.isCalibrated = saved.isCalibrated
        } else {
            self.horizonY = 0.52
            self.mountHeightM = defaultMountHeightM
            self.longFovDeg = hardwareFovDeg ?? 95.0
            self.hasHardwareFov = (hardwareFovDeg != nil)
            self.isCalibrated = false
        }
    }

    func updateHardwareFov(_ fovDeg: Double) {
        guard fovDeg >= 35.0 && fovDeg <= 155.0 else { return }
        self.longFovDeg = fovDeg
        self.hasHardwareFov = true
    }

    func reset() {
        samples.removeAll()
        consecutiveOutliers = 0
        isCalibrated = false
        horizonY = 0.52
        mountHeightM = VehicleProfileStore.shared.selectedPreset.defaultCameraHeightM
        UserDefaults.standard.removeObject(forKey: storageKey(for: sourceId))
    }

    func observeConfirmedVehicle(
        box: CGRect,
        realWidthM: Double,
        frameW: Double,
        frameH: Double
    ) {
        guard frameW > 10, frameH > 10, realWidthM > 0.4 else { return }
        guard box.minX >= 0.04 && box.maxX <= 0.96 && box.minY >= 0.04 else { return }
        guard box.width >= 0.035 && box.width <= 0.55 else { return }

        let aspect = frameW / frameH
        let s = Double(box.width) / realWidthM
        let yBot = Double(box.minY)

        if isCalibrated {
            let predictedY = horizonY - (mountHeightM * aspect) * s
            if abs(yBot - predictedY) > 0.085 {
                consecutiveOutliers += 1
                if consecutiveOutliers >= 10 {
                    samples.removeAll()
                    isCalibrated = false
                    consecutiveOutliers = 0
                } else {
                    return
                }
            } else {
                consecutiveOutliers = 0
            }
        }

        samples.append(CalibSample(scale: s, bottomY: yBot, aspectRatio: aspect))
        samplesSinceSolve += 1
        if samples.count > maxSamples {
            samples.removeFirst()
        }

        if samples.count >= minSamplesForLock && (!isCalibrated || samplesSinceSolve >= 8) {
            samplesSinceSolve = 0
            solveRobustGeometry()
        }
    }

    func refineExternalFovFromMotion(
        prevWidth: Double,
        currWidth: Double,
        dtSec: Double,
        egoSpeedMps: Double,
        realWidthM: Double,
        frameW: Double,
        frameH: Double
    ) {
        guard !hasHardwareFov else { return }
        guard dtSec >= 0.15 && dtSec <= 0.60, egoSpeedMps >= 4.0 else { return }
        guard prevWidth >= 0.04 && currWidth >= 0.04 else { return }
        let dw = currWidth - prevWidth
        guard dw > 0.008 else { return }

        let invDiff = (1.0 / prevWidth) - (1.0 / currWidth)
        guard invDiff > 0.05 else { return }
        let estFNormX = (egoSpeedMps * dtSec) / (realWidthM * invDiff)
        guard estFNormX >= 0.35 && estFNormX <= 2.20 else { return }

        let aspect = (frameW < frameH) ? (frameW / max(1.0, frameH)) : 1.0
        let tanHalfLong = 0.5 / (estFNormX * aspect)
        let estLongFovDeg = (2.0 * atan(tanHalfLong)) * 180.0 / .pi
        guard estLongFovDeg >= 55.0 && estLongFovDeg <= 145.0 else { return }

        longFovDeg = longFovDeg * 0.94 + estLongFovDeg * 0.06
        saveProfile()
    }

    func focalLengths(frameW: Double, frameH: Double) -> (fNormX: Double, fNormY: Double) {
        let longFovRad = longFovDeg * .pi / 180.0
        let tanHalfLong = max(0.15, tan(longFovRad * 0.5))
        if frameW < frameH {
            let aspect = frameW / max(1.0, frameH)
            let fNormY = 0.5 / tanHalfLong
            let fNormX = 0.5 / (tanHalfLong * aspect)
            return (fNormX, fNormY)
        } else {
            let aspect = frameH / max(1.0, frameW)
            let fNormX = 0.5 / tanHalfLong
            let fNormY = 0.5 / (tanHalfLong * aspect)
            return (fNormX, fNormY)
        }
    }

    private func solveRobustGeometry() {
        let xs = samples.map { $0.scale * $0.aspectRatio }
        let ys = samples.map { $0.bottomY }
        guard let minX = xs.min(), let maxX = xs.max(), (maxX - minX) >= 0.022 else { return }

        var weights = Array(repeating: 1.0, count: samples.count)
        var estH = horizonY
        var estCamH = mountHeightM

        for _ in 0..<3 {
            var sumW = 0.0, sumX = 0.0, sumY = 0.0
            for i in 0..<xs.count {
                let w = weights[i]
                sumW += w; sumX += w * xs[i]; sumY += w * ys[i]
            }
            guard sumW > 1e-6 else { return }
            let meanX = sumX / sumW
            let meanY = sumY / sumW

            var covXY = 0.0, varX = 0.0
            for i in 0..<xs.count {
                let w = weights[i]
                let dx = xs[i] - meanX
                let dy = ys[i] - meanY
                covXY += w * dx * dy
                varX += w * dx * dx
            }
            guard varX > 1e-6 else { return }

            let slope = covXY / varX
            let intercept = meanY - slope * meanX

            estH = max(0.30, min(0.72, intercept))
            estCamH = max(0.85, min(2.40, -slope))

            let delta = 0.025
            for i in 0..<xs.count {
                let pred = estH - estCamH * xs[i]
                let r = abs(ys[i] - pred)
                weights[i] = (r <= delta) ? 1.0 : (delta / r)
            }
        }

        let wasCalibrated = isCalibrated
        let blend = isCalibrated ? 0.15 : 0.45
        horizonY = horizonY * (1.0 - blend) + estH * blend
        mountHeightM = mountHeightM * (1.0 - blend) + estCamH * blend
        isCalibrated = true
        let now = CACurrentMediaTime()
        if !wasCalibrated || (now - lastSaveTime) >= 15.0 {
            lastSaveTime = now
            saveProfile()
        }
    }

    private func storageKey(for id: String) -> String { "lv181_cam_calib_\(id)" }

    private func saveProfile() {
        let profile = PersistedProfile(
            horizonY: horizonY,
            mountHeightM: mountHeightM,
            longFovDeg: longFovDeg,
            isCalibrated: isCalibrated
        )
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: storageKey(for: sourceId))
        }
    }

    private func loadProfile(for id: String) -> PersistedProfile? {
        guard let data = UserDefaults.standard.data(forKey: storageKey(for: id)) else { return nil }
        return try? JSONDecoder().decode(PersistedProfile.self, from: data)
    }
}

/// Pure-Swift IEEE 754 Float16 bit decoder (no Accelerate/SIMD version quirks on older toolchains).
private func float16BitsToFloat(_ bits: UInt16) -> Float {
    let sign = (bits & 0x8000) >> 15
    let exp = (bits & 0x7C00) >> 10
    let mant = bits & 0x03FF
    var result: Float
    if exp == 0 {
        result = mant == 0 ? 0.0 : Float(mant) * pow(2.0, -24.0)
    } else if exp == 31 {
        result = mant == 0 ? Float.infinity : Float.nan
    } else {
        result = (1.0 + Float(mant) / 1024.0) * pow(2.0, Float(Int(exp) - 15))
    }
    return sign == 1 ? -result : result
}

/// Self-Calibrating Neural Monocular Depth Fuser (Depth Anything V2 Small CoreML).
/// Converts relative inverse-depth (disparity) maps into calibrated metric distances using
/// trusted pinhole+ground-plane vehicle anchors, drastically improving accuracy on partial/cut-in boxes.
private final class MonocularDepthFuser {
    private var width: Int = 0
    private var height: Int = 0
    private var disparityGrid: [Float] = [] // row-major top-down normalized inverse-depth
    private var anchorProducts: [Double] = [] // metricDistanceM * disparity
    private(set) var scaleK: Double? = nil

    var hasValidMap: Bool { !disparityGrid.isEmpty && width > 16 && height > 16 }
    var isCalibrated: Bool { scaleK != nil }

    func reset() {
        disparityGrid.removeAll()
        width = 0
        height = 0
        anchorProducts.removeAll()
        scaleK = nil
    }

    func update(from observation: VNObservation) {
        if let pbObs = observation as? VNPixelBufferObservation {
            extract(from: pbObs.pixelBuffer)
        } else if let fvObs = observation as? VNCoreMLFeatureValueObservation {
            if let pb = fvObs.featureValue.imageBufferValue {
                extract(from: pb)
            } else if let arr = fvObs.featureValue.multiArrayValue {
                extract(from: arr)
            }
        }
    }

    private func extract(from pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let srcW = CVPixelBufferGetWidth(pb)
        let srcH = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        guard srcW >= 32, srcH >= 32 else { return }

        let targetW = 64
        let targetH = 48
        var grid = [Float](repeating: 0, count: targetW * targetH)
        for ty in 0..<targetH {
            let sy = min(srcH - 1, (ty * srcH) / targetH)
            let rowPtr = base.advanced(by: sy * bpr)
            for tx in 0..<targetW {
                let sx = min(srcW - 1, (tx * srcW) / targetW)
                let val: Float
                switch fmt {
                case kCVPixelFormatType_OneComponent32Float:
                    val = rowPtr.assumingMemoryBound(to: Float.self)[sx]
                case kCVPixelFormatType_OneComponent16Half:
                    let bits = rowPtr.assumingMemoryBound(to: UInt16.self)[sx]
                    val = float16BitsToFloat(bits)
                case kCVPixelFormatType_OneComponent8:
                    val = Float(rowPtr.assumingMemoryBound(to: UInt8.self)[sx]) / 255.0
                default:
                    // Fallback BGRA/ARGB grayscale luminance
                    val = Float(rowPtr.assumingMemoryBound(to: UInt8.self)[sx * 4]) / 255.0
                }
                grid[ty * targetW + tx] = val.isFinite && val > 0 ? val : 0
            }
        }
        self.width = targetW
        self.height = targetH
        self.disparityGrid = grid
    }

    private func extract(from arr: MLMultiArray) {
        let shape = arr.shape.map { $0.intValue }
        let srcH: Int
        let srcW: Int
        let hStride: Int
        let wStride: Int
        let strides = arr.strides.map { $0.intValue }
        if shape.count == 2 {
            srcH = shape[0]; srcW = shape[1]; hStride = strides[0]; wStride = strides[1]
        } else if shape.count == 3 {
            srcH = shape[1]; srcW = shape[2]; hStride = strides[1]; wStride = strides[2]
        } else if shape.count == 4 {
            srcH = shape[2]; srcW = shape[3]; hStride = strides[2]; wStride = strides[3]
        } else {
            return
        }
        guard srcW >= 32, srcH >= 32 else { return }

        let targetW = 64
        let targetH = 48
        var grid = [Float](repeating: 0, count: targetW * targetH)
        let isF32 = (arr.dataType == .float32)
        let isF16 = (arr.dataType == .float16)
        let f32Ptr = isF32 ? arr.dataPointer.assumingMemoryBound(to: Float32.self) : nil
        let f16Ptr = isF16 ? arr.dataPointer.assumingMemoryBound(to: UInt16.self) : nil

        for ty in 0..<targetH {
            let sy = min(srcH - 1, (ty * srcH) / targetH)
            for tx in 0..<targetW {
                let sx = min(srcW - 1, (tx * srcW) / targetW)
                let off = sy * hStride + sx * wStride
                let val: Float
                if let p = f32Ptr {
                    val = p[off]
                } else if let p = f16Ptr {
                    val = float16BitsToFloat(p[off])
                } else {
                    val = arr[off].floatValue
                }
                grid[ty * targetW + tx] = val.isFinite && val > 0 ? val : 0
            }
        }
        self.width = targetW
        self.height = targetH
        self.disparityGrid = grid
    }

    /// Samples a 5×5 grid inside the central 40% of a Vision box (origin bottom-left) and returns median disparity.
    func sampleDisparity(in normBox: CGRect) -> Double? {
        guard hasValidMap else { return nil }
        let cx = normBox.midX
        let cyTop = 1.0 - normBox.midY
        let halfW = max(0.008, normBox.width * 0.20)
        let halfH = max(0.008, normBox.height * 0.20)
        var vals: [Double] = []
        vals.reserveCapacity(25)
        for iy in -2...2 {
            let fy = max(0.0, min(0.999, cyTop + (CGFloat(iy) / 2.0) * halfH))
            let gy = Int(fy * CGFloat(height))
            for ix in -2...2 {
                let fx = max(0.0, min(0.999, cx + (CGFloat(ix) / 2.0) * halfW))
                let gx = Int(fx * CGFloat(width))
                let v = Double(disparityGrid[gy * width + gx])
                if v > 0.001 {
                    vals.append(v)
                }
            }
        }
        guard vals.count >= 5 else { return nil }
        vals.sort()
        return vals[vals.count / 2]
    }

    func observeMetricAnchor(disparity: Double, metricDistanceM: Double) {
        guard disparity > 0.005, metricDistanceM >= 3.0, metricDistanceM <= 75.0 else { return }
        let product = metricDistanceM * disparity
        guard product.isFinite, product > 0.01 else { return }
        anchorProducts.append(product)
        if anchorProducts.count > 24 {
            anchorProducts.removeFirst()
        }
        if anchorProducts.count >= 5 {
            var sorted = anchorProducts
            sorted.sort()
            let med = sorted[sorted.count / 2]
            if let cur = scaleK {
                scaleK = cur * 0.85 + med * 0.15
            } else {
                scaleK = med
            }
        }
    }

    func estimatedDistanceMeters(forDisparity d: Double) -> Double? {
        guard let k = scaleK, d > 0.005 else { return nil }
        let dist = k / d
        guard dist.isFinite else { return nil }
        return max(2.0, min(90.0, dist))
    }
}

/// On-device Apple Neural Engine ADAS Vision Suite for LaneView Pro (v2.7.0 — iPhone 16 Pro / A18 Pro).
/// - YOLO11s CoreML FP16+NMS: Multi-class Vehicles (`car`, `motorbike`, `truck`, `bus`, `bicycle`),
///   Traffic Lights (`Đỏ`, `Vàng`, `Xanh`), and `STOP` signs.
/// - Two-Stage ByteTrack + 8-state 2D Kalman Filter: High-confidence + low-confidence occlusion recovery.
/// - Real-Time Perspective Lane & Curve Detector + LDW + curve-compensated lane assignment.
/// - Vietnam QCVN 41:2019 Sign Reader: Speed limits (P.127) + Urban Zone (R.420/R.421) + Stop/Traffic Light.
/// - Universal Auto-Calibrating Camera Optics (`AutoCameraCalibrator`) for iPhone & future dashcams.
final class AdasVisionEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    static let shared = AdasVisionEngine()

    let captureSession = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "vn.laneview.vision.session", qos: .userInitiated)
    private let inferenceQueue = DispatchQueue(label: "vn.laneview.vision.inference", qos: .userInitiated)

    private var isConfigured = false
    private var isRunning = false
    private var isProcessingFrame = false
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var lastSignTimestamp: CFTimeInterval = 0
    private var lastVnSignTimestamp: CFTimeInterval = 0
    private var lastDepthTimestamp: CFTimeInterval = 0
    private var lastLaneTimestamp: CFTimeInterval = 0
    private var lastZoomUpdateTime: CFTimeInterval = 0
    private var currentTargetZoom: CGFloat = 1.0
    private var lastLumaTimestamp: CFTimeInterval = 0
    private var smoothedSceneLuma: Double = 128.0
    private var isLowLightScene: Bool = false
    private var hasLoadedModels: Bool = false
    private var currentSensorFps: Int32 = 0
    private var lastSensorFpsCheckTime: CFTimeInterval = 0
    private var frameCounter: Int = 0
    private var signTileToggle: Bool = false

    private let calibrator = AutoCameraCalibrator()
    private let laneDetector = LaneGeometryDetector()
    private let depthFuser = MonocularDepthFuser()
    private weak var activeCaptureDevice: AVCaptureDevice?
    private weak var videoDataOutput: AVCaptureVideoDataOutput?
    private var currentVideoRotationAngle: CGFloat = 90
    private var baseDeviceFovDeg: Double = 69.4

    private var coreMLModel: VNCoreMLModel?
    private var loadedVehicleModelName: String = "Vision"
    private var vnSignCoreMLModel: VNCoreMLModel?
    private var depthCoreMLModel: VNCoreMLModel?
    private var laneSegCoreMLModel: VNCoreMLModel?
    private var lastLaneSegTimestamp: CFTimeInterval = 0
    private var lastHorizonTimestamp: CFTimeInterval = 0
    private var smoothedHorizonRollRad: Double = 0.0
    private var laneSegCorridorActive: Bool = false

    // CoreMotion IMU Sensor Fusion (20Hz, ~0% battery)
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "vn.laneview.imu"
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private let imuLock = NSLock()
    private var imuBaselinePitchRad: Double = 0.0
    private var imuHasBaselinePitch: Bool = false
    private var imuPitchDeltaRad: Double = 0.0
    private var imuIntentionalSteerUntil: CFTimeInterval = 0

    private struct RawVehicleDetection {
        let box: CGRect
        let kind: DetectedVehicleType
        let confidence: Float
        let isHighConfidence: Bool
    }

    private struct ByteTrackedVehicle {
        let id: Int
        var kalman: KalmanBox2D
        var kind: DetectedVehicleType
        var classScores: [DetectedVehicleType: Float]
        var prevWidthForFov: Double
        var prevTimestampForFov: CFTimeInterval
        var normalizedDepth: CGFloat
        var estimatedMeters: Double
        var displayedMeters: Int
        var laneOffset: Int
        var continuousLaneOffset: CGFloat
        var hits: Int
        var missed: Int
        var isBraking: Bool
        var brakeHits: Int
        var prevDistForTtc: Double
        var prevTimeForTtc: CFTimeInterval
        var closingSpeedMps: Double
    }
    private var trackedVehicles: [ByteTrackedVehicle] = []
    private var nextTrackId: Int = 1

    private struct RawSignDetection {
        let key: String
        let kind: VnSignVisualKind
        let label: String
        let category: Int
        let speedLimit: Int?
        let trafficLightColor: String?
        let box: CGRect
        let confidence: Float
    }
    private struct SignVoteEntry {
        let key: String
        let kind: VnSignVisualKind
        let label: String
        let category: Int
        var score: Float
        var hits: Int
        var box: CGRect
    }
    private struct TrackedSignSlot {
        let side: Int
        var anchorBox: CGRect
        var votes: [String: SignVoteEntry]
        var lastSeen: Date
    }
    private var trackedSignSlots: [TrackedSignSlot] = []
    private var smoothedVisualLanes: Int? = nil
    private var visualLaneCandidate: Int = 0
    private var visualLaneHits: Int = 0
    private var activeGantryBoards: [DetectedGantrySign] = []
    private var lastGantryBoardTime: Date = .distantPast

    // FCW, Traffic Light & VN Speed/Urban Sign temporal state
    private var smoothedCenterWidth: CGFloat = 0
    private var prevCenterWidth: CGFloat = 0
    private var candidateSignValue: Int?
    private var candidateSignCount: Int = 0
    private var lastSignCandidateTime: Date = .distantPast
    private var candidateMinSpeedValue: Int?
    private var candidateMinSpeedCount: Int = 0
    private var lastMinSpeedCandidateTime: Date = .distantPast
    private var activeMinSpeedLimit: Int? = nil

    private var candidateTrafficLight: String?
    private var trafficLightCount: Int = 0
    private var lastTrafficLightTime: Date = .distantPast
    private var activeTrafficLight: String?

    private var activeSignAlert: String?
    private var activeSignAlertCategory: Int = 0
    private var activeSignAlertExpiry: Date = .distantPast
    private var candidateVnSignAlert: String?
    private var candidateVnSignCategory: Int = 0
    private var vnSignAlertCount: Int = 0
    private var lastVnSignAlertTime: Date = .distantPast

    // FVSA (Front Vehicle Start Alert) state
    private var egoStoppedSince: Date? = nil
    private var fvsaLeadTrackId: Int? = nil
    private var fvsaLeadStartMeters: Double? = nil
    private var fvsaAlertUntil: Date = .distantPast

    // VRU (Pedestrian Crossing) state
    private var pedestrianHits: Int = 0

    // Driver Fatigue & Attention Monitor state (repeated unintentional LDW weaving)
    private var recentLdwEventTimes: [Date] = []
    private var lastLdwEventRecordedAt: Date = .distantPast
    private var fatigueBannerText: String? = nil
    private var fatigueBannerUntil: Date = .distantPast
    private var lastLdwFatigueTriggerAt: Date = .distantPast

    // Priority-queued Vietnamese Voice Cue cooldowns
    private var nextVoiceCueId: Int = 1
    private var lastVoiceCueTimes: [String: Date] = [:]
    private var lastSpokenSignLimit: Int? = nil
    private var lastSpokenMinSpeedLimit: Int? = nil
    private var lastSpokenSignText: String? = nil
    private var lastSpokenGantryKey: String? = nil
    private var lastSpokenGantryTime: Date = .distantPast

    private let validVnLimits: Set<Int> = [20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120]
    private let validVnMinLimits: Set<Int> = [50, 60, 70, 80, 90]

    private let carClassTokens: Set<String> = [
        "car", "automobile", "sedan", "suv", "van", "minivan", "taxi", "cab", "pickup",
        "coupe", "hatchback", "limousine", "jeep", "ambulance", "police_van",
        "sports_car", "convertible", "station_wagon", "recreational_vehicle", "motor_vehicle"
    ]
    private let motorbikeClassTokens: Set<String> = ["motorcycle", "motorbike", "scooter", "moped"]
    private let bicycleClassTokens: Set<String> = ["bicycle", "bike"]
    private let truckClassTokens: Set<String> = [
        "truck", "fire_engine", "tractor", "trailer", "moving_van", "tow_truck", "pickup_truck"
    ]
    private let busClassTokens: Set<String> = ["bus", "school_bus", "trolleybus", "coach", "minibus"]

    private let nonVehicleRejectTokens: Set<String> = [
        "keyboard", "computer_keyboard", "laptop", "notebook_computer", "computer",
        "monitor", "screen", "television", "desk", "furniture", "indoor", "room",
        "electronics", "mouse", "document", "text", "hand", "finger", "person", "face",
        "road", "street", "highway", "asphalt", "pavement", "sidewalk", "building",
        "architecture", "house", "skyscraper", "sky", "cloud", "tree", "plant", "foliage",
        "sign", "street_sign", "traffic_sign", "billboard", "poster", "wall", "fence",
        "dashboard", "steering_wheel", "windshield", "interior", "mirror", "window"
    ]

    private override init() {
        super.init()
    }

    private func loadOptionalCoreMLModelIfNeeded() {
        guard !hasLoadedModels else { return }
        hasLoadedModels = true
        let candidateNames = [
            "YOLO26s", "yolo26s", "YOLO26n", "yolo26n",
            "YOLO11m", "yolo11m", "YOLO11s", "yolo11s", "YOLOv8s", "yolov8s",
            "YOLO11n", "yolo11n", "YOLOv8n", "yolov8n", "VehicleDetector"
        ]
        for name in candidateNames {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndNeuralEngine
                if let ml = try? MLModel(contentsOf: url, configuration: cfg),
                   let vn = try? VNCoreMLModel(for: ml) {
                    coreMLModel = vn
                    loadedVehicleModelName = name.uppercased().replacingOccurrences(of: "VEHICLEDETECTOR", with: "CoreML")
                    break
                }
            }
        }
        let vnSignCandidates = ["VnTrafficSign", "vntrafficsign", "vtsr", "vn_traffic_sign"]
        for name in vnSignCandidates {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndNeuralEngine
                if let ml = try? MLModel(contentsOf: url, configuration: cfg),
                   let vn = try? VNCoreMLModel(for: ml) {
                    vnSignCoreMLModel = vn
                    break
                }
            }
        }
        let depthCandidates = [
            "DepthAnythingV2", "DepthAnythingV2SmallF16INT8", "DepthAnythingV2SmallF16",
            "DepthAnythingV2SmallF32INT8", "depth_anything_v2"
        ]
        for name in depthCandidates {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndNeuralEngine
                if let ml = try? MLModel(contentsOf: url, configuration: cfg),
                   let vn = try? VNCoreMLModel(for: ml) {
                    depthCoreMLModel = vn
                    break
                }
            }
        }
        let laneSegCandidates = [
            "LaneSeg", "YOLO11nSeg", "YOLOv8nSeg", "TwinLiteNet", "laneseg"
        ]
        for name in laneSegCandidates {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndNeuralEngine
                if let ml = try? MLModel(contentsOf: url, configuration: cfg),
                   let vn = try? VNCoreMLModel(for: ml) {
                    laneSegCoreMLModel = vn
                    break
                }
            }
        }
    }

    func updateVideoOrientation(for orientation: UIInterfaceOrientation) {
        let angle: CGFloat
        switch orientation {
        case .landscapeRight: angle = 0
        case .landscapeLeft: angle = 180
        case .portraitUpsideDown: angle = 270
        default: angle = 90
        }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.currentVideoRotationAngle = angle
            if let conn = self.videoDataOutput?.connection(with: .video),
               conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
        }
    }

    func resetCameraCalibration() {
        inferenceQueue.async { [weak self] in
            guard let self = self else { return }
            self.calibrator.reset()
            TelemetryStore.shared.update {
                $0.aiHorizonY = CGFloat(self.calibrator.horizonY)
                $0.aiCameraCalibrated = false
                $0.aiCalibrationProgress = 0.0
                $0.aiStatusText = "Đang tự căn góc camera…"
            }
        }
    }

    /// Universal entry point for external dashcam / Wi-Fi Jieli / Viidure / RTSP video feeds (thermal-gated!).
    func processExternalFrame(
        _ pixelBuffer: CVPixelBuffer,
        sourceId: String,
        knownLongFovDeg: Double? = nil,
        timestamp: CFTimeInterval = CACurrentMediaTime()
    ) {
        inferenceQueue.async { [weak self] in
            guard let self = self, self.isRunning, !self.isProcessingFrame else { return }
            let thermal = ProcessInfo.processInfo.thermalState
            let egoSpeedKmh = TelemetryStore.shared.snapshot.speedKmh ?? 0
            let cool = AppTheme.coolThermalMode
            let minInterval: CFTimeInterval
            switch thermal {
            case .critical: minInterval = 0.55
            case .serious: minInterval = 0.33
            default:
                if egoSpeedKmh <= 3 {
                    minInterval = 0.40
                } else if thermal == .fair {
                    minInterval = cool ? 0.24 : 0.19
                } else {
                    minInterval = cool ? 0.18 : 0.145
                }
            }
            if timestamp - self.lastFrameTimestamp < minInterval { return }
            self.lastFrameTimestamp = timestamp

            if self.calibrator.sourceId != sourceId {
                self.calibrator.configure(
                    sourceId: sourceId,
                    hardwareFovDeg: knownLongFovDeg,
                    defaultMountHeightM: VehicleProfileStore.shared.selectedPreset.defaultCameraHeightM
                )
            }
            self.processPixelBufferInternal(pixelBuffer, now: timestamp)
        }
    }

    func start(completion: ((Bool) -> Void)? = nil) {
        if AppTheme.useWifiDashcam {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.loadOptionalCoreMLModelIfNeeded()
                if self.captureSession.isRunning {
                    self.captureSession.stopRunning()
                }
                self.isRunning = true
                self.startImuFusion()
                TelemetryStore.shared.update {
                    $0.aiCameraActive = true
                    $0.isDashcamFeedActive = true
                    $0.aiHorizonY = CGFloat(self.calibrator.horizonY)
                    $0.aiCameraCalibrated = self.calibrator.isCalibrated
                    $0.aiCalibrationProgress = self.calibrator.progress
                    $0.aiStatusText = "Đang kết nối Dashcam…"
                }
                DashcamStreamEngine.shared.startAutoConnect(
                    host: AppTheme.dashcamHost,
                    customUrl: AppTheme.dashcamCustomUrl
                )
                DispatchQueue.main.async { completion?(true) }
            }
            return
        }

        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        switch auth {
        case .authorized:
            startSessionInternal(completion: completion)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.startSessionInternal(completion: completion)
                } else {
                    TelemetryStore.shared.update {
                        $0.aiCameraActive = false
                        $0.aiStatusText = "Chưa cấp quyền Camera"
                    }
                    DispatchQueue.main.async { completion?(false) }
                }
            }
        default:
            TelemetryStore.shared.update {
                $0.aiCameraActive = false
                $0.aiStatusText = "Hãy bật quyền Camera trong Cài đặt"
            }
            DispatchQueue.main.async { completion?(false) }
        }
    }

    func stop() {
        DashcamStreamEngine.shared.stop()
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            if let dev = self.activeCaptureDevice, dev.videoZoomFactor > 1.01 {
                if (try? dev.lockForConfiguration()) != nil {
                    dev.cancelVideoZoomRamp()
                    dev.videoZoomFactor = 1.0
                    dev.unlockForConfiguration()
                }
            }
            self.currentTargetZoom = 1.0
            self.lastZoomUpdateTime = 0
            self.currentSensorFps = 0
            self.lastSensorFpsCheckTime = 0
            self.isRunning = false
            self.inferenceQueue.async {
                self.smoothedSceneLuma = 128.0
                self.isLowLightScene = false
                self.lastLumaTimestamp = 0
                self.frameCounter = 0
                self.signTileToggle = false
                self.trackedVehicles.removeAll()
                self.trackedSignSlots.removeAll()
                self.smoothedVisualLanes = nil
                self.visualLaneCandidate = 0
                self.visualLaneHits = 0
                self.activeGantryBoards.removeAll()
                self.lastGantryBoardTime = .distantPast
                self.lastSpokenGantryKey = nil
                self.lastSpokenGantryTime = .distantPast
                self.depthFuser.reset()
                self.smoothedCenterWidth = 0
                self.prevCenterWidth = 0
                self.activeTrafficLight = nil
                self.activeSignAlert = nil
                self.activeSignAlertCategory = 0
                self.candidateVnSignAlert = nil
                self.vnSignAlertCount = 0
                self.candidateSignValue = nil
                self.candidateSignCount = 0
                self.candidateMinSpeedValue = nil
                self.candidateMinSpeedCount = 0
                self.activeMinSpeedLimit = nil
                self.lastSpokenMinSpeedLimit = nil
                self.egoStoppedSince = nil
                self.fvsaLeadTrackId = nil
                self.fvsaLeadStartMeters = nil
                self.fvsaAlertUntil = .distantPast
                self.pedestrianHits = 0
                self.recentLdwEventTimes.removeAll()
                self.fatigueBannerText = nil
                self.fatigueBannerUntil = .distantPast
            }
            self.stopImuFusion()
            TelemetryStore.shared.update {
                $0.aiCameraActive = false
                $0.aiStatusText = "AI Camera tắt"
                $0.detectedVehicles = []
                $0.detectedSigns = []
                $0.minSpeedLimitKmh = nil
                $0.lastMinSpeedSignTime = nil
                $0.neuralDepthActive = false
                $0.aiZoomFactor = 1.0
                $0.isNightVisionActive = false
                $0.thermalStatusLabel = nil
                $0.isDashcamFeedActive = false
                $0.dashcamProtocolLabel = nil
                $0.fcwWarning = false
                $0.leadVehicleBraking = false
                $0.leadTtcSeconds = nil
                $0.fvsaLeadDeparted = false
                $0.pedestrianWarning = false
                $0.fatigueWarningText = nil
                $0.roadCurvature = 0
                $0.ldwDirection = 0
                $0.aiTrafficLightState = nil
                $0.aiSignAlertText = nil
                $0.aiSignAlertCategory = 0
            }
        }
    }

    private func startSessionInternal(completion: ((Bool) -> Void)?) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.loadOptionalCoreMLModelIfNeeded()
            if !self.isConfigured {
                self.configureSession()
            }
            guard self.isConfigured else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
            self.isRunning = true
            self.startImuFusion()
            TelemetryStore.shared.update {
                $0.aiCameraActive = true
                $0.aiHorizonY = CGFloat(self.calibrator.horizonY)
                $0.aiCameraCalibrated = self.calibrator.isCalibrated
                $0.aiCalibrationProgress = self.calibrator.progress
                $0.aiStatusText = (self.coreMLModel != nil && self.vnSignCoreMLModel != nil) ? "AI \(self.loadedVehicleModelName) • Biển báo VN" : (self.coreMLModel != nil ? "AI \(self.loadedVehicleModelName) • ByteTrack" : "AI Vision • ByteTrack")
            }
            DispatchQueue.main.async { completion?(true) }
        }
    }

    private func startImuFusion() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 0.05 // 20 Hz, ultra-low power
        imuLock.lock()
        imuHasBaselinePitch = false
        imuPitchDeltaRad = 0
        imuIntentionalSteerUntil = 0
        imuLock.unlock()

        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self = self, let m = motion else { return }
            let pitch = m.attitude.pitch
            // Yaw rate around gravity-aligned vertical axis (handles portrait or landscape mount)
            let yawRate = abs(m.rotationRate.y * m.gravity.y + m.rotationRate.z * m.gravity.z + m.rotationRate.x * m.gravity.x)
            let now = CACurrentMediaTime()

            self.imuLock.lock()
            if !self.imuHasBaselinePitch {
                self.imuBaselinePitchRad = pitch
                self.imuHasBaselinePitch = true
                self.imuPitchDeltaRad = 0
            } else {
                // Slow EMA tracks steady road slope; fast delta captures bumps / brake nose-dive
                self.imuBaselinePitchRad = self.imuBaselinePitchRad * 0.985 + pitch * 0.015
                self.imuPitchDeltaRad = max(-0.12, min(0.12, pitch - self.imuBaselinePitchRad))
            }
            // Intentional steering / lane change (> ~8 deg/s) suppresses false LDW for 2.2s
            if yawRate >= 0.14 {
                self.imuIntentionalSteerUntil = now + 2.2
            }
            self.imuLock.unlock()
        }
    }

    private func stopImuFusion() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        imuLock.lock()
        imuPitchDeltaRad = 0
        imuIntentionalSteerUntil = 0
        imuHasBaselinePitch = false
        imuLock.unlock()
    }

    private func currentImuState(now: CFTimeInterval) -> (pitchDeltaRad: Double, isIntentionalSteer: Bool) {
        imuLock.lock()
        let p = imuPitchDeltaRad
        let steer = now < imuIntentionalSteerUntil
        imuLock.unlock()
        return (p, steer)
    }

    private func configureSession() {
        captureSession.beginConfiguration()
        // Use Full HD 1080p so small roadside traffic signs & OCR digits remain razor-sharp
        if captureSession.canSetSessionPreset(.hd1920x1080) {
            captureSession.sessionPreset = .hd1920x1080
        } else {
            captureSession.sessionPreset = .hd1280x720
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addInput(input)
        activeCaptureDevice = device

        let reportedFov = Double(device.activeFormat.videoFieldOfView)
        if reportedFov >= 40.0 && reportedFov <= 125.0 {
            baseDeviceFovDeg = reportedFov
        }
        let camId = "iphone_\(device.uniqueID)"
        calibrator.configure(
            sourceId: camId,
            hardwareFovDeg: effectiveDeviceFovDeg(device: device),
            defaultMountHeightM: VehicleProfileStore.shared.selectedPreset.defaultCameraHeightM
        )

        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            // Cap initial sensor capture at 10 fps (fallback 12 / 15) for cool windshield operation on iPhone 16 Pro
            let preferredCandidates: [Int32] = [10, 12, 15]
            let ranges = device.activeFormat.videoSupportedFrameRateRanges
            for fps in preferredCandidates {
                if ranges.contains(where: { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }) {
                    let dur = CMTime(value: 1, timescale: fps)
                    device.activeVideoMinFrameDuration = dur
                    device.activeVideoMaxFrameDuration = dur
                    currentSensorFps = fps
                    break
                }
            }
            device.unlockForConfiguration()
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: inferenceQueue)

        guard captureSession.canAddOutput(output) else {
            captureSession.commitConfiguration()
            return
        }
        captureSession.addOutput(output)
        videoDataOutput = output
        if let conn = output.connection(with: .video), conn.isVideoRotationAngleSupported(currentVideoRotationAngle) {
            conn.videoRotationAngle = currentVideoRotationAngle
        }

        captureSession.commitConfiguration()
        isConfigured = true
    }

    private func effectiveDeviceFovDeg(device: AVCaptureDevice) -> Double {
        let zoom = max(1.0, Double(device.videoZoomFactor))
        let baseRad = baseDeviceFovDeg * .pi / 180.0
        let effRad = 2.0 * atan(tan(baseRad * 0.5) / zoom)
        return effRad * 180.0 / .pi
    }

    private func adjustCameraSensorFrameRateIfNeeded(for thermal: ProcessInfo.ThermalState, stationary: Bool, now: CFTimeInterval) {
        guard (now - lastSensorFpsCheckTime) >= 4.0 else { return }
        lastSensorFpsCheckTime = now

        let targetFps: Int32
        switch thermal {
        case .critical: targetFps = 6
        case .serious: targetFps = 8
        default:
            if stationary {
                targetFps = 8
            } else {
                targetFps = AppTheme.coolThermalMode ? 10 : 12
            }
        }
        guard targetFps != currentSensorFps else { return }

        sessionQueue.async { [weak self] in
            guard let self = self, let dev = self.activeCaptureDevice else { return }
            let ranges = dev.activeFormat.videoSupportedFrameRateRanges
            var chosen: Int32? = nil
            for cand in [targetFps, 8, 10, 12, 15] where cand >= targetFps {
                if ranges.contains(where: { $0.minFrameRate <= Double(cand) && $0.maxFrameRate >= Double(cand) }) {
                    chosen = cand
                    break
                }
            }
            guard let fps = chosen, fps != self.currentSensorFps else { return }
            if (try? dev.lockForConfiguration()) != nil {
                let dur = CMTime(value: 1, timescale: fps)
                dev.activeVideoMinFrameDuration = dur
                dev.activeVideoMaxFrameDuration = dur
                dev.unlockForConfiguration()
                self.currentSensorFps = fps
            }
        }
    }

    // MARK: - Frame Processing (Staggered Time-Sliced ANE Pipeline for Cool Windshield Operation)
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRunning, !isProcessingFrame else { return }
        let now = CACurrentMediaTime()
        let thermal = ProcessInfo.processInfo.thermalState
        let snap = TelemetryStore.shared.snapshot
        let egoSpeedKmh = snap.speedKmh ?? 0
        let cool = AppTheme.coolThermalMode

        adjustCameraSensorFrameRateIfNeeded(for: thermal, stationary: egoSpeedKmh <= 2, now: now)

        let minInterval: CFTimeInterval
        switch thermal {
        case .critical:
            minInterval = 0.55   // ~1.8 fps thermal protection
        case .serious:
            minInterval = 0.33   // ~3.0 fps cool-down mode
        default:
            if egoSpeedKmh <= 3 {
                minInterval = 0.40   // ~2.5 fps stationary (FVSA + pedestrian preserved, ~65% cooler)
            } else if thermal == .fair {
                minInterval = cool ? 0.24 : 0.19   // ~4.2 / 5.2 fps
            } else {
                minInterval = cool ? 0.18 : 0.145  // ~5.5 / 6.9 fps
            }
        }
        if now - lastFrameTimestamp < minInterval { return }
        lastFrameTimestamp = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let dev = activeCaptureDevice {
            calibrator.updateHardwareFov(effectiveDeviceFovDeg(device: dev))
        }
        processPixelBufferInternal(pixelBuffer, now: now)
    }

    private func processPixelBufferInternal(_ pixelBuffer: CVPixelBuffer, now: CFTimeInterval) {
        isProcessingFrame = true
        defer { isProcessingFrame = false }

        let pxW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let pxH = Double(CVPixelBufferGetHeight(pixelBuffer))
        let snapNow = TelemetryStore.shared.snapshot
        let egoSpeedKmh = snapNow.speedKmh ?? 0
        let currentSpeedLimit = snapNow.speedLimitKmh
        let cool = AppTheme.coolThermalMode
        frameCounter &+= 1

        if (now - lastLumaTimestamp) >= 0.60 {
            lastLumaTimestamp = now
            let luma = estimateSceneMeanLuma(pixelBuffer: pixelBuffer)
            smoothedSceneLuma = smoothedSceneLuma * 0.72 + luma * 0.28
            if !isLowLightScene && smoothedSceneLuma < 82.0 {
                isLowLightScene = true
            } else if isLowLightScene && smoothedSceneLuma > 98.0 {
                isLowLightScene = false
            }
        }
        updateOpticalZoomIfNeeded(egoSpeedKmh: egoSpeedKmh, now: now)

        let thermalState = ProcessInfo.processInfo.thermalState
        let laneInterval: CFTimeInterval
        switch thermalState {
        case .serious, .critical: laneInterval = 0.70
        case .fair: laneInterval = 0.48
        default: laneInterval = 0.36
        }
        if egoSpeedKmh >= 8 && (now - lastLaneTimestamp) >= laneInterval {
            lastLaneTimestamp = now
            let activeVehicleBoxes = trackedVehicles.map { $0.kalman.rect }
            laneDetector.analyze(
                pixelBuffer: pixelBuffer,
                horizonY: calibrator.horizonY,
                egoSpeedKmh: egoSpeedKmh,
                isLowLight: isLowLightScene,
                vehicleBoxes: activeVehicleBoxes,
                horizonRollRad: smoothedHorizonRollRad
            )
        }

        // Single-Slot Heavy Extra Scheduler: run at most ONE of {VnTrafficSign 1-tile, DepthAnythingV2, Expressway OCR} per frame
        var didScheduleHeavyExtra = false

        let hasVnSignModel = (vnSignCoreMLModel != nil)
        let vnSignInterval: CFTimeInterval
        if egoSpeedKmh <= 2 {
            vnSignInterval = 1.60
        } else if thermalState == .serious {
            vnSignInterval = 0.95
        } else if thermalState == .fair {
            vnSignInterval = 0.60
        } else {
            vnSignInterval = cool ? 0.42 : 0.34
        }
        let runVnSignModel = hasVnSignModel && !didScheduleHeavyExtra && (thermalState != .critical) && ((now - lastVnSignTimestamp) >= vnSignInterval)
        if runVnSignModel {
            lastVnSignTimestamp = now
            didScheduleHeavyExtra = true
        }

        let hasDepthModel = (depthCoreMLModel != nil)
        let depthThermalAllowed = (thermalState == .nominal) || (thermalState == .fair && !cool)
        let depthInterval: CFTimeInterval = cool ? 0.85 : 0.50
        let depthNeeded = (!depthFuser.isCalibrated || !trackedVehicles.isEmpty)
        let runDepthModel = hasDepthModel && !didScheduleHeavyExtra && egoSpeedKmh > 3 && depthThermalAllowed && depthNeeded && ((now - lastDepthTimestamp) >= depthInterval)
        if runDepthModel {
            lastDepthTimestamp = now
            didScheduleHeavyExtra = true
        }

        let ocrThermalAllowed = (thermalState == .nominal || thermalState == .fair)
        let signInterval: CFTimeInterval = (thermalState == .fair) ? 1.65 : (cool ? 1.25 : 0.90)
        let runSignOcr = !didScheduleHeavyExtra && ocrThermalAllowed && ((now - lastSignTimestamp) >= signInterval)
        if runSignOcr {
            lastSignTimestamp = now
            didScheduleHeavyExtra = true
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var stage1Requests: [VNRequest] = []

        var rawDetections: [RawVehicleDetection] = []
        var saliencyCandidates: [CGRect] = []
        var recognizedLimit: Int? = nil
        var ocrBackupMaxLimit: Int? = nil
        var recognizedMinLimit: Int? = nil
        var detectedMinSpeedBox: CGRect? = nil
        var detectedTrafficLightBox: CGRect? = nil
        var detectedStopSign = false
        var detectedPedestrianHazard = false
        var rawSignDetections: [RawSignDetection] = []
        var vnModelLightColor: String? = nil

        // 1A. CoreML YOLO26s / YOLO11s — Dual-Pass: Full-Frame (.scaleFit) + Road-Band Zoom (SAHI-Lite for distant bikes/cars)
        if let mlModel = coreMLModel {
            let fullROI = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
            let mlReq = VNCoreMLRequest(model: mlModel) { req, _ in
                if let objs = req.results as? [VNRecognizedObjectObservation] {
                    let parsed = self.extractCoreMLObjects(objs, tileROI: fullROI)
                    rawDetections.append(contentsOf: parsed.vehicles)
                    if detectedTrafficLightBox == nil { detectedTrafficLightBox = parsed.trafficLightBox }
                    if parsed.hasStopSign { detectedStopSign = true }
                    if parsed.hasPedestrianHazard { detectedPedestrianHazard = true }
                } else if let feats = req.results as? [VNCoreMLFeatureValueObservation] {
                    let parsed = self.extractEndToEndYoloObjects(feats, frameW: pxW, frameH: pxH, tileROI: fullROI)
                    rawDetections.append(contentsOf: parsed.vehicles)
                    if detectedTrafficLightBox == nil { detectedTrafficLightBox = parsed.trafficLightBox }
                    if parsed.hasStopSign { detectedStopSign = true }
                    if parsed.hasPedestrianHazard { detectedPedestrianHazard = true }
                }
            }
            mlReq.imageCropAndScaleOption = .scaleFit
            stage1Requests.append(mlReq)

            // Secondary Road-Band Zoom pass (time-sliced while moving) magnifies distant motorbikes & adjacent lanes
            let runRoadBandPass: Bool
            if egoSpeedKmh <= 3 {
                runRoadBandPass = false
            } else if thermalState == .nominal {
                runRoadBandPass = cool ? (frameCounter % 2 == 0) : true
            } else if thermalState == .fair {
                runRoadBandPass = (frameCounter % 3 == 0)
            } else {
                runRoadBandPass = false
            }
            if runRoadBandPass {
                let roadBandROI = CGRect(x: 0.0, y: 0.14, width: 1.0, height: 0.58)
                let bandReq = VNCoreMLRequest(model: mlModel) { req, _ in
                    if let objs = req.results as? [VNRecognizedObjectObservation] {
                        let parsed = self.extractCoreMLObjects(objs, tileROI: roadBandROI)
                        rawDetections.append(contentsOf: parsed.vehicles)
                        if detectedTrafficLightBox == nil { detectedTrafficLightBox = parsed.trafficLightBox }
                        if parsed.hasStopSign { detectedStopSign = true }
                        if parsed.hasPedestrianHazard { detectedPedestrianHazard = true }
                    } else if let feats = req.results as? [VNCoreMLFeatureValueObservation] {
                        let parsed = self.extractEndToEndYoloObjects(feats, frameW: pxW, frameH: pxH, tileROI: roadBandROI)
                        rawDetections.append(contentsOf: parsed.vehicles)
                        if detectedTrafficLightBox == nil { detectedTrafficLightBox = parsed.trafficLightBox }
                        if parsed.hasStopSign { detectedStopSign = true }
                        if parsed.hasPedestrianHazard { detectedPedestrianHazard = true }
                    }
                }
                bandReq.regionOfInterest = roadBandROI
                bandReq.imageCropAndScaleOption = .scaleFit
                stage1Requests.append(bandReq)
            }
        } else {
            let salReq = VNGenerateObjectnessBasedSaliencyImageRequest { req, _ in
                if let obs = req.results?.first as? VNSaliencyImageObservation,
                   let boxes = obs.salientObjects {
                    saliencyCandidates = self.extractSaliencyCandidateBoxes(boxes)
                }
            }
            salReq.regionOfInterest = CGRect(x: 0.06, y: 0.22, width: 0.88, height: 0.50)
            stage1Requests.append(salReq)
        }

        // 1D. Apple Depth Anything V2 Small CoreML (Neural Monocular Disparity, ~3 Hz when cool)
        if runDepthModel, let depthModel = depthCoreMLModel {
            let dReq = VNCoreMLRequest(model: depthModel) { req, _ in
                if let firstObs = req.results?.first {
                    self.depthFuser.update(from: firstObs)
                }
            }
            dReq.imageCropAndScaleOption = .scaleFill
            stage1Requests.append(dReq)
        }

        // 1E. Dedicated CoreML Road/Instance Segmentation (`LaneSeg.mlmodelc` — YOLO11n-seg FP16) + Apple Vision Horizon Roll Lock
        let segAllowed = (thermalState == .nominal) && !didScheduleHeavyExtra && ((now - lastLaneSegTimestamp) >= (cool ? 1.10 : 0.75))
        if segAllowed, let segModel = laneSegCoreMLModel, egoSpeedKmh >= 5 {
            lastLaneSegTimestamp = now
            didScheduleHeavyExtra = true
            let sReq = VNCoreMLRequest(model: segModel) { req, _ in
                if let res = req.results, !res.isEmpty {
                    self.laneSegCorridorActive = true
                }
            }
            sReq.imageCropAndScaleOption = .scaleFit
            stage1Requests.append(sReq)
        }
        if (thermalState == .nominal || thermalState == .fair) && (now - lastHorizonTimestamp) >= 1.35 {
            lastHorizonTimestamp = now
            let hReq = VNDetectHorizonRequest { req, _ in
                if let hObs = req.results?.first as? VNHorizonObservation {
                    let clampedAngle = max(-0.22, min(0.22, Double(hObs.angle)))
                    self.smoothedHorizonRollRad = self.smoothedHorizonRollRad * 0.75 + clampedAngle * 0.25
                }
            }
            stage1Requests.append(hReq)
        }

        // 2A. Alternating 1-Tile Upper-Roadside Vietnam QCVN 41:2019 Sign Scanner (Right / Left+Overhead)
        if runVnSignModel, let signModel = vnSignCoreMLModel {
            signTileToggle.toggle()
            let tileROI: CGRect = signTileToggle
                ? CGRect(x: 0.42, y: 0.28, width: 0.58, height: 0.70) // Right roadside primary
                : CGRect(x: 0.00, y: 0.28, width: 0.58, height: 0.70) // Left median & overhead
            let signReq = VNCoreMLRequest(model: signModel) { req, _ in
                if let objs = req.results as? [VNRecognizedObjectObservation] {
                    let parsed = self.extractVietnamTrafficSigns(objs, tileROI: tileROI)
                    rawSignDetections.append(contentsOf: parsed)
                }
            }
            signReq.regionOfInterest = tileROI
            signReq.imageCropAndScaleOption = .scaleFit
            stage1Requests.append(signReq)
        }

        // 2B. Expressway R.306 Minimum Speed + High-Gantry P.127 + Overhead Guide Boards (Giá long môn)
        var detectedGantryCandidates: [DetectedGantrySign] = []
        if runSignOcr {
            let ocrReq = VNRecognizeTextRequest { req, _ in
                if let obs = req.results as? [VNRecognizedTextObservation] {
                    let parsed = self.parseExpresswaySpeedSigns(obs, pixelBuffer: pixelBuffer)
                    ocrBackupMaxLimit = parsed.maxSpeed
                    recognizedMinLimit = parsed.minSpeed
                    detectedMinSpeedBox = parsed.minSpeedBox
                    detectedGantryCandidates = self.parseOverheadGantryBoards(obs, pixelBuffer: pixelBuffer)
                }
            }
            ocrReq.recognitionLevel = .fast
            ocrReq.recognitionLanguages = ["vi-VN", "en-US"]
            ocrReq.usesLanguageCorrection = false
            ocrReq.minimumTextHeight = 0.014
            ocrReq.regionOfInterest = CGRect(x: 0.03, y: 0.38, width: 0.94, height: 0.58)
            stage1Requests.append(ocrReq)
        }

        do {
            try handler.perform(stage1Requests)
        } catch {
            return
        }

        // Merge & class-aware NMS across full-frame + road-band passes (protects motorbikes/bicycles)
        if !rawDetections.isEmpty {
            rawDetections = mergeVehicleDetections(rawDetections)
        }

        // 2C. Deduplicate overlapping tile signs, verify color consistency & 1080p Crop-OCR speed digits
        var mergedSigns: [RawSignDetection] = []
        if !rawSignDetections.isEmpty {
            let sortedSigns = rawSignDetections.sorted { $0.confidence > $1.confidence }
            for cand in sortedSigns {
                if let tl = cand.trafficLightColor {
                    if vnModelLightColor == nil || cand.confidence >= 0.55 {
                        vnModelLightColor = tl
                    }
                    continue
                }
                if !verifySignColorConsistency(kind: cand.kind, category: cand.category, in: cand.box, pixelBuffer: pixelBuffer) {
                    continue
                }
                if mergedSigns.contains(where: { boxIoU($0.box, cand.box) >= 0.40 }) {
                    continue
                }
                mergedSigns.append(cand)
            }

            // High-Res 1080p Crop-OCR verifies digits inside detected P.127 speed signs (prevents 50/60/80 confusion!)
            var bestSpeed: (val: Int, conf: Float)? = nil
            for idx in mergedSigns.indices {
                var s = mergedSigns[idx]
                if case .speedLimit(let yoloLimit) = s.kind {
                    var finalLimit = yoloLimit
                    if let ocrDigits = verifySpeedSignDigitsViaCropOCR(in: s.box, handler: handler) {
                        finalLimit = ocrDigits
                    }
                    s = RawSignDetection(
                        key: "speed_\(finalLimit)",
                        kind: .speedLimit(finalLimit),
                        label: "Tốc độ tối đa \(finalLimit) km/h",
                        category: 2,
                        speedLimit: finalLimit,
                        trafficLightColor: nil,
                        box: s.box,
                        confidence: s.confidence
                    )
                    mergedSigns[idx] = s
                    if bestSpeed == nil || s.confidence > bestSpeed!.conf {
                        bestSpeed = (finalLimit, s.confidence)
                    }
                }
            }
            if let spd = bestSpeed {
                recognizedLimit = spd.val
            }
        }
        // Fallback to high-gantry OCR max-speed sign if YOLO missed it (e.g. expressway 100/120 km/h)
        if recognizedLimit == nil, let backupMax = ocrBackupMaxLimit {
            recognizedLimit = backupMax
        }
        // Inject OCR-confirmed R.306 minimum speed sign into mergedSigns so it renders on fixed 3D pole
        if let minSpd = recognizedMinLimit, let mBox = detectedMinSpeedBox {
            mergedSigns.append(RawSignDetection(
                key: "minspeed_\(minSpd)",
                kind: .minSpeedLimit(minSpd),
                label: "Tối thiểu \(minSpd) km/h",
                category: 0,
                speedLimit: nil,
                trafficLightColor: nil,
                box: mBox,
                confidence: 0.78
            ))
        }

        let detectedVnSignAlert: String?
        let detectedVnSignCategory: Int
        let detectedVnSignConfidence: Float
        if let topAlertSign = mergedSigns
            .filter({ $0.speedLimit == nil })
            .sorted(by: { a, b in a.category != b.category ? a.category > b.category : a.confidence > b.confidence })
            .first {
            detectedVnSignAlert = topAlertSign.label
            detectedVnSignCategory = topAlertSign.category
            detectedVnSignConfidence = topAlertSign.confidence
        } else {
            detectedVnSignAlert = nil
            detectedVnSignCategory = 0
            detectedVnSignConfidence = 0
        }

        // 1B. Native Vision Fallback (when CoreML absent)
        if coreMLModel == nil && !saliencyCandidates.isEmpty {
            let topCandidates = Array(saliencyCandidates.prefix(4))
            var classifyReqs: [VNRequest] = []
            var verifiedKinds: [DetectedVehicleType?] = Array(repeating: nil, count: topCandidates.count)

            for (idx, box) in topCandidates.enumerated() {
                let padded = paddedROI(for: box)
                let clsReq = VNClassifyImageRequest { req, _ in
                    if let obs = req.results as? [VNClassificationObservation] {
                        verifiedKinds[idx] = self.classifyStrictVehicleKind(obs)
                    }
                }
                clsReq.regionOfInterest = padded
                classifyReqs.append(clsReq)
            }

            if !classifyReqs.isEmpty {
                do { try handler.perform(classifyReqs) } catch {}
                for (idx, kindOpt) in verifiedKinds.enumerated() {
                    if let kind = kindOpt {
                        rawDetections.append(
                            RawVehicleDetection(box: topCandidates[idx], kind: kind, confidence: 0.55, isHighConfidence: true)
                        )
                    }
                }
            }
        }

        // 1C. Two-Stage ByteTrack + 2D Kalman Filter + Ego-Lane Brake Light Detection
        let imuState = currentImuState(now: now)
        let stableVehicles = updateByteTracks(
            with: rawDetections,
            pixelBuffer: pixelBuffer,
            frameW: pxW,
            frameH: pxH,
            now: now,
            egoSpeedKmh: egoSpeedKmh,
            imuPitchRad: imuState.pitchDeltaRad
        )

        let nowDate = Date()

        // 3. Forward Collision Warning (FCW) using real Time-To-Collision (TTC) + Brake Light Boost
        var fcw = false
        var leadBraking = false
        var leadTtcSec: Double? = nil
        let leadVehicle = stableVehicles.first(where: { $0.laneOffset == 0 })

        if let lead = leadVehicle {
            leadBraking = lead.isBraking
            let curW = lead.visionBox.width
            if smoothedCenterWidth == 0 {
                smoothedCenterWidth = curW
                prevCenterWidth = curW
            } else {
                prevCenterWidth = smoothedCenterWidth
                smoothedCenterWidth = smoothedCenterWidth * 0.75 + curW * 0.25
            }
            let growth = smoothedCenterWidth - prevCenterWidth

            // Compute live TTC (seconds) from Kalman closing speed
            if let track = trackedVehicles.first(where: { $0.id == lead.id }), track.closingSpeedMps >= 1.2 {
                let rawTtc = max(0.3, min(9.9, track.estimatedMeters / track.closingSpeedMps))
                leadTtcSec = rawTtc
                let ttcThreshold = leadBraking ? 2.6 : 2.1
                if egoSpeedKmh >= 20 && rawTtc <= ttcThreshold && lead.estimatedMeters <= 55 {
                    fcw = true
                }
            }

            let fcwDistLimit = leadBraking ? 16 : 12
            let fcwGrowthThresh: CGFloat = leadBraking ? 0.008 : 0.012
            if egoSpeedKmh >= 18 && lead.estimatedMeters <= fcwDistLimit && growth > fcwGrowthThresh {
                fcw = true
            }
        } else {
            smoothedCenterWidth = 0
            prevCenterWidth = 0
        }

        // 3B. FVSA (Front Vehicle Start Alert — Nhắc xe trước đã đi khi dừng đèn đỏ / kẹt xe)
        if egoSpeedKmh <= 2 {
            if egoStoppedSince == nil {
                egoStoppedSince = nowDate
            }
            let stoppedSec = nowDate.timeIntervalSince(egoStoppedSince ?? nowDate)
            if stoppedSec >= 2.2 {
                if let lead = leadVehicle {
                    if fvsaLeadTrackId == nil && lead.estimatedMeters <= 16 {
                        fvsaLeadTrackId = lead.id
                        fvsaLeadStartMeters = Double(lead.estimatedMeters)
                    } else if fvsaLeadTrackId == lead.id, let startM = fvsaLeadStartMeters {
                        if Double(lead.estimatedMeters) - startM >= 2.8 {
                            fvsaAlertUntil = nowDate.addingTimeInterval(3.5)
                            fvsaLeadTrackId = nil
                            fvsaLeadStartMeters = nil
                        }
                    }
                } else if let startM = fvsaLeadStartMeters, startM <= 14 {
                    // Lead vehicle pulled away cleanly out of close range while we stayed stopped
                    fvsaAlertUntil = nowDate.addingTimeInterval(3.5)
                    fvsaLeadTrackId = nil
                    fvsaLeadStartMeters = nil
                }
            }
        } else if egoSpeedKmh >= 5 {
            egoStoppedSince = nil
            fvsaLeadTrackId = nil
            fvsaLeadStartMeters = nil
            fvsaAlertUntil = .distantPast
        }
        let fvsaActive = nowDate < fvsaAlertUntil

        // 3C. VRU (Vulnerable Road User — Cảnh báo người đi bộ băng ngang đường)
        if detectedPedestrianHazard && (egoSpeedKmh <= 60) {
            pedestrianHits = min(5, pedestrianHits + 1)
        } else {
            pedestrianHits = max(0, pedestrianHits - 1)
        }
        let pedWarn = (pedestrianHits >= 2)

        // 4. Traffic Light Color Classification (fuses YOLO26 + VnTrafficSign Red/Green Light classes)
        let fusedLightState: String?
        if let tlBox = detectedTrafficLightBox,
           let tlState = classifyTrafficLightColor(in: tlBox, pixelBuffer: pixelBuffer) {
            fusedLightState = tlState
        } else {
            fusedLightState = vnModelLightColor
        }
        if let tlState = fusedLightState {
            if tlState == candidateTrafficLight && nowDate.timeIntervalSince(lastTrafficLightTime) <= 1.8 {
                trafficLightCount += 1
            } else {
                candidateTrafficLight = tlState
                trafficLightCount = 1
            }
            lastTrafficLightTime = nowDate
            if trafficLightCount >= 2 || vnModelLightColor != nil {
                activeTrafficLight = tlState
            }
        } else if nowDate.timeIntervalSince(lastTrafficLightTime) > 2.2 {
            activeTrafficLight = nil
            trafficLightCount = 0
        }

        // 4B. Spatial-Slot Class Voting for Roadside Signs (prevents transient misclassifications from overriding real signs!)
        if runVnSignModel || recognizedMinLimit != nil {
            for s in mergedSigns {
                let side = s.box.midX >= 0.50 ? 1 : -1
                if let slotIdx = trackedSignSlots.firstIndex(where: { $0.side == side && boxIoU($0.anchorBox, s.box) >= 0.35 }) {
                    var slot = trackedSignSlots[slotIdx]
                    slot.anchorBox = s.box
                    slot.lastSeen = nowDate
                    if var entry = slot.votes[s.key] {
                        entry.score += s.confidence
                        entry.hits = min(20, entry.hits + 1)
                        entry.box = s.box
                        slot.votes[s.key] = entry
                    } else {
                        slot.votes[s.key] = SignVoteEntry(key: s.key, kind: s.kind, label: s.label, category: s.category, score: s.confidence, hits: 1, box: s.box)
                    }
                    trackedSignSlots[slotIdx] = slot
                } else {
                    let initialVote = SignVoteEntry(key: s.key, kind: s.kind, label: s.label, category: s.category, score: s.confidence, hits: 1, box: s.box)
                    trackedSignSlots.append(TrackedSignSlot(side: side, anchorBox: s.box, votes: [s.key: initialVote], lastSeen: nowDate))
                }
            }
        } else if detectedStopSign {
            let stopBox = CGRect(x: 0.72, y: 0.58, width: 0.12, height: 0.12)
            let stopVote = SignVoteEntry(key: "stop", kind: .stop, label: "Biển STOP", category: 2, score: 1.0, hits: 2, box: stopBox)
            if let idx = trackedSignSlots.firstIndex(where: { $0.votes["stop"] != nil }) {
                trackedSignSlots[idx].lastSeen = nowDate
                trackedSignSlots[idx].votes["stop"] = stopVote
            } else {
                trackedSignSlots.append(TrackedSignSlot(side: 1, anchorBox: stopBox, votes: ["stop": stopVote], lastSeen: nowDate))
            }
        }
        trackedSignSlots.removeAll { nowDate.timeIntervalSince($0.lastSeen) > 4.5 }

        // Keep up to 2 winning signs per roadside pole (max 4 total) once confirmed across >=2 frames or topScore >= 0.84
        var confirmedSlots: [(sign: DetectedTrafficSign, lastSeen: Date)] = []
        for slot in trackedSignSlots {
            guard let winner = slot.votes.values.max(by: { a, b in
                if a.hits != b.hits && abs(a.score - b.score) < 0.35 { return a.hits < b.hits }
                return a.score < b.score
            }) else { continue }
            guard winner.hits >= 2 || winner.score >= 0.84 else { continue }
            let obj = DetectedTrafficSign(
                id: "\(slot.side)_\(winner.key)",
                kind: winner.kind,
                label: winner.label,
                category: winner.category,
                side: slot.side,
                normalizedDepth: 0.5,
                visionBox: winner.box
            )
            confirmedSlots.append((obj, slot.lastSeen))
        }
        // Deduplicate by exact sign kind+side so same sign isn't duplicated on one pole
        var seenPoleKeys = Set<String>()
        var leftPicked: [DetectedTrafficSign] = []
        var rightPicked: [DetectedTrafficSign] = []
        for item in confirmedSlots.sorted(by: { a, b in
            if a.sign.category != b.sign.category { return a.sign.category > b.sign.category }
            return a.lastSeen > b.lastSeen
        }) {
            if seenPoleKeys.contains(item.sign.id) { continue }
            seenPoleKeys.insert(item.sign.id)
            if item.sign.side < 0 && leftPicked.count < 2 {
                leftPicked.append(item.sign)
            } else if item.sign.side >= 0 && rightPicked.count < 2 {
                rightPicked.append(item.sign)
            }
        }
        let activeRoadsideSigns = rightPicked + leftPicked

        if let vnAlert = detectedVnSignAlert {
            if vnAlert == candidateVnSignAlert && nowDate.timeIntervalSince(lastVnSignAlertTime) <= 2.6 {
                vnSignAlertCount += 1
            } else {
                candidateVnSignAlert = vnAlert
                candidateVnSignCategory = detectedVnSignCategory
                vnSignAlertCount = 1
            }
            lastVnSignAlertTime = nowDate
            if vnSignAlertCount >= 2 || detectedVnSignConfidence >= 0.78 {
                activeSignAlert = vnAlert
                activeSignAlertCategory = detectedVnSignCategory
                activeSignAlertExpiry = nowDate.addingTimeInterval(3.8)
            }
        } else if detectedStopSign {
            activeSignAlert = "Biển STOP"
            activeSignAlertCategory = 2
            activeSignAlertExpiry = nowDate.addingTimeInterval(3.0)
        } else if runSignOcr, egoSpeedKmh >= 15, thermalState != .serious, thermalState != .critical, let urbanSign = detectVietnamUrbanZoneSign(in: pixelBuffer) {
            activeSignAlert = urbanSign
            activeSignAlertCategory = 0
            activeSignAlertExpiry = nowDate.addingTimeInterval(4.0)
        } else if nowDate > activeSignAlertExpiry {
            activeSignAlert = nil
            activeSignAlertCategory = 0
        }

        // 5. Debounce Recognized Speed Limit Sign (P.127: 2 confirmations within 2.8s)
        var confirmedLimit: Int? = nil
        if let val = recognizedLimit {
            if val == candidateSignValue && nowDate.timeIntervalSince(lastSignCandidateTime) <= 2.8 {
                candidateSignCount += 1
            } else {
                candidateSignValue = val
                candidateSignCount = 1
            }
            lastSignCandidateTime = nowDate
            if candidateSignCount >= 2 {
                confirmedLimit = val
                candidateSignCount = 0
            }
        }

        // 5A. Debounce Expressway Minimum Speed Sign (R.306 blue disc: 2 confirmations within 3.0s)
        var confirmedMinLimit: Int? = nil
        if let minVal = recognizedMinLimit {
            if minVal == candidateMinSpeedValue && nowDate.timeIntervalSince(lastMinSpeedCandidateTime) <= 3.0 {
                candidateMinSpeedCount += 1
            } else {
                candidateMinSpeedValue = minVal
                candidateMinSpeedCount = 1
            }
            lastMinSpeedCandidateTime = nowDate
            if candidateMinSpeedCount >= 2 {
                confirmedMinLimit = minVal
                activeMinSpeedLimit = minVal
                candidateMinSpeedCount = 0
            }
        }

        let currentHorizon = CGFloat(calibrator.horizonY)
        let calibrated = calibrator.isCalibrated
        let calibProgress = calibrator.progress
        let curveVal = CGFloat(laneDetector.smoothedCurvature)
        let ldwVal = imuState.isIntentionalSteer ? 0 : laneDetector.ldwDirection

        // 5B. Driver Fatigue Monitor — detect repeated unintentional lane departures (weaving >= 3 times in 3 min)
        var weavingFatigueTriggered = false
        if ldwVal != 0 && nowDate.timeIntervalSince(lastLdwEventRecordedAt) >= 12.0 {
            lastLdwEventRecordedAt = nowDate
            recentLdwEventTimes.append(nowDate)
            recentLdwEventTimes.removeAll { nowDate.timeIntervalSince($0) > 180.0 }
            if recentLdwEventTimes.count >= 3 && nowDate.timeIntervalSince(lastLdwFatigueTriggerAt) >= 240.0 {
                lastLdwFatigueTriggerAt = nowDate
                recentLdwEventTimes.removeAll()
                fatigueBannerText = "Cảnh báo buồn ngủ • Nghỉ ngơi!"
                fatigueBannerUntil = nowDate.addingTimeInterval(8.0)
                weavingFatigueTriggered = true
            }
        }
        let activeFatigueText: String? = (nowDate < fatigueBannerUntil) ? fatigueBannerText : nil
        let tlBadge = activeTrafficLight
        let signAlert = activeSignAlert
        let signCategory = activeSignAlertCategory
        let dualReady = (self.coreMLModel != nil && self.vnSignCoreMLModel != nil)

        // 6. Smart Priority-Queued Vietnamese ADAS Voice Cue (anti-spam cooldowns)
        var newVoiceText: String? = nil
        var newVoicePriority: Int = 0
        func tryEmitVoice(key: String, text: String, priority: Int, cooldown: TimeInterval) {
            guard newVoiceText == nil else { return }
            let last = lastVoiceCueTimes[key] ?? .distantPast
            if nowDate.timeIntervalSince(last) >= cooldown {
                lastVoiceCueTimes[key] = nowDate
                newVoiceText = text
                newVoicePriority = priority
            }
        }

        if fcw {
            tryEmitVoice(key: "fcw", text: "Cảnh báo va chạm phía trước", priority: 3, cooldown: 4.5)
        } else if pedWarn {
            tryEmitVoice(key: "vru", text: "Chú ý người đi bộ phía trước", priority: 3, cooldown: 5.5)
        } else if weavingFatigueTriggered {
            tryEmitVoice(key: "fatigue_ldw", text: "Cảnh báo mất tập trung hoặc buồn ngủ, bạn hãy chú ý lái xe và tìm chỗ nghỉ ngơi", priority: 3, cooldown: 180.0)
        } else if fvsaActive {
            tryEmitVoice(key: "fvsa", text: "Xe trước đã đi", priority: 2, cooldown: 10.0)
        } else if leadBraking && egoSpeedKmh >= 15 && (leadVehicle?.estimatedMeters ?? 99) <= 26 {
            tryEmitVoice(key: "brake", text: "Xe trước đang phanh", priority: 2, cooldown: 7.0)
        } else if ldwVal != 0 {
            tryEmitVoice(key: "ldw", text: ldwVal < 0 ? "Chú ý lệch làn trái" : "Chú ý lệch làn phải", priority: 2, cooldown: 8.0)
        } else if let tl = tlBadge, tl == "Đỏ", egoSpeedKmh >= 10 {
            tryEmitVoice(key: "redlight", text: "Phía trước đèn đỏ", priority: 2, cooldown: 15.0)
        } else if let limit = confirmedLimit, limit != lastSpokenSignLimit {
            lastSpokenSignLimit = limit
            tryEmitVoice(key: "speed_\(limit)", text: "Biển giới hạn \(limit) ki lô mét trên giờ", priority: 1, cooldown: 12.0)
        } else if let minLim = confirmedMinLimit, minLim != lastSpokenMinSpeedLimit {
            lastSpokenMinSpeedLimit = minLim
            tryEmitVoice(key: "minspeed_\(minLim)", text: "Tốc độ tối thiểu \(minLim) ki lô mét trên giờ", priority: 1, cooldown: 15.0)
        } else if let alert = signAlert, alert != lastSpokenSignText, (signCategory == 2 || alert.contains("Khu đông dân cư") || alert.contains("Hết")) {
            lastSpokenSignText = alert
            tryEmitVoice(key: "sign_\(alert)", text: "Phía trước \(alert)", priority: 1, cooldown: 14.0)
        } else if !activeGantryBoards.isEmpty {
            let actionableKeys = ["LỐI RA", "LOI RA", "EXIT", "TRẠM", "TRAM", "ETC", "CAO TỐC", "CAO TOC", "RẼ TRÁI", "RẼ PHẢI", "QUAY ĐẦU", "CẦU", "HẦM"]
            if let board = activeGantryBoards.first(where: { b in
                let up = b.title.uppercased()
                return actionableKeys.contains { up.contains($0) }
            }) {
                let gKey = "gantry_\(board.title.uppercased())"
                if gKey != lastSpokenGantryKey || nowDate.timeIntervalSince(lastSpokenGantryTime) >= 25.0 {
                    lastSpokenGantryKey = gKey
                    lastSpokenGantryTime = nowDate
                    tryEmitVoice(key: gKey, text: "Phía trước, \(board.title)", priority: 2, cooldown: 25.0)
                }
            }
        }

        var emitCueId: Int? = nil
        if newVoiceText != nil {
            emitCueId = nextVoiceCueId
            nextVoiceCueId += 1
        }

        let neuralDepthReady = self.depthFuser.isCalibrated
        let activeZoom = Double(self.currentTargetZoom)
        let nightActive = self.isLowLightScene
        let thermalLabel: String?
        switch thermalState {
        case .critical: thermalLabel = "Quá nhiệt • Bảo vệ"
        case .serious: thermalLabel = "Máy ấm • Giảm tải"
        default: thermalLabel = nil
        }

        if !detectedGantryCandidates.isEmpty {
            activeGantryBoards = detectedGantryCandidates
            lastGantryBoardTime = nowDate
        } else if nowDate.timeIntervalSince(lastGantryBoardTime) > 4.5 {
            activeGantryBoards.removeAll()
        }
        let latestVisualLaneCount = estimateVisualLaneCount(in: pixelBuffer, vehicles: stableVehicles)

        // UN R79 §5.6.4.7 Adjacent-Lane Change Safety Gap Check (xADAS standard: dynamic speed-dependent safe clearance!)
        let speedMpsNow = max(6.0, Double(egoSpeedKmh) / 3.6)
        let unR79RequiredGapM = max(18, Int((speedMpsNow * 1.45 + 6.0).rounded()))
        let leftAdjClosest = stableVehicles
            .filter { $0.laneOffset < 0 || $0.continuousLaneOffset < -0.52 }
            .map { $0.estimatedMeters }
            .min()
        let rightAdjClosest = stableVehicles
            .filter { $0.laneOffset > 0 || $0.continuousLaneOffset > 0.52 }
            .map { $0.estimatedMeters }
            .min()
        let adjSafety = AdjacentLaneSafetyInfo(
            leftClosestMeters: leftAdjClosest,
            rightClosestMeters: rightAdjClosest,
            requiredSafeGapMeters: unR79RequiredGapM,
            leftLaneSafe: (leftAdjClosest == nil) || (leftAdjClosest! >= unR79RequiredGapM),
            rightLaneSafe: (rightAdjClosest == nil) || (rightAdjClosest! >= unR79RequiredGapM)
        )
        let segReady = self.laneSegCorridorActive || (self.laneSegCoreMLModel != nil)

        TelemetryStore.shared.update { snap in
            snap.detectedVehicles = stableVehicles
            snap.detectedSigns = activeRoadsideSigns
            snap.detectedGantryBoards = activeGantryBoards
            snap.visualLaneCount = latestVisualLaneCount
            snap.laneSegmentationActive = segReady
            snap.adjacentLaneSafety = adjSafety
            if let minLim = confirmedMinLimit {
                snap.minSpeedLimitKmh = minLim
                snap.lastMinSpeedSignTime = nowDate
            } else if snap.minSpeedLimitKmh != activeMinSpeedLimit {
                snap.minSpeedLimitKmh = activeMinSpeedLimit
            }
            snap.neuralDepthActive = neuralDepthReady
            snap.aiZoomFactor = activeZoom
            snap.isNightVisionActive = nightActive
            snap.thermalStatusLabel = thermalLabel
            snap.fcwWarning = fcw
            snap.leadVehicleBraking = leadBraking
            snap.leadTtcSeconds = leadTtcSec
            snap.fvsaLeadDeparted = fvsaActive
            snap.pedestrianWarning = pedWarn
            if let fText = activeFatigueText {
                snap.fatigueWarningText = fText
            } else if snap.fatigueWarningText == "Cảnh báo buồn ngủ • Nghỉ ngơi!" {
                snap.fatigueWarningText = nil
            }
            snap.aiHorizonY = currentHorizon
            snap.aiCameraCalibrated = calibrated
            snap.aiCalibrationProgress = calibProgress
            snap.roadCurvature = curveVal
            snap.ldwDirection = ldwVal
            snap.aiTrafficLightState = tlBadge
            snap.aiSignAlertText = signAlert
            snap.aiSignAlertCategory = signCategory
            if let cueTxt = newVoiceText, let cid = emitCueId {
                snap.aiVoiceCue = cueTxt
                snap.aiVoiceCueId = cid
                snap.aiVoicePriority = newVoicePriority
            }

            if fcw {
                if let ttc = leadTtcSec {
                    snap.aiStatusText = String(format: "Va chạm • %.1fs!", ttc)
                } else {
                    snap.aiStatusText = "Cảnh báo va chạm!"
                }
            } else if pedWarn {
                snap.aiStatusText = "Chú ý người đi bộ!"
            } else if fvsaActive {
                snap.aiStatusText = "Xe trước đã đi"
            } else if let limit = confirmedLimit {
                snap.speedLimitKmh = limit
                snap.speedLimitFromSign = true
                snap.speedLimitSource = self.vnSignCoreMLModel != nil ? "AI Biển báo VN" : "Biển báo AI"
                snap.lastSignTime = nowDate
                snap.aiStatusText = "Biển báo: \(limit) km/h"
            } else if let tl = tlBadge, tl == "Đỏ" {
                snap.aiStatusText = "Đèn đỏ phía trước"
            } else if leadBraking {
                snap.aiStatusText = "Xe trước đang phanh!"
            } else if let alert = signAlert {
                snap.aiStatusText = alert
            } else if ldwVal != 0 {
                snap.aiStatusText = ldwVal < 0 ? "Lệch làn trái!" : "Lệch làn phải!"
            } else if !stableVehicles.isEmpty {
                let tag = calibrated ? "" : " • căn góc"
                if stableVehicles.count == 1, let v = stableVehicles.first {
                    snap.aiStatusText = "\(v.vehicleType.shortLabel)\(tag)"
                } else {
                    snap.aiStatusText = "\(stableVehicles.count) phương tiện\(tag)"
                }
            } else if !calibrated {
                let pct = Int((calibProgress * 100).rounded())
                snap.aiStatusText = pct > 0 ? "Tự căn góc \(pct)%" : "AI đang tự căn góc"
            } else {
                snap.aiStatusText = dualReady ? "AI \(self.loadedVehicleModelName) • Biển báo VN" : (self.coreMLModel != nil ? "AI \(self.loadedVehicleModelName) • ByteTrack" : "AI Vision • Đã căn góc")
            }
        }
    }

    // MARK: - Stage 1A: CoreML YOLO26s/YOLO11s Extraction (Class-Aware Gates + Rider Boost + Dual-Pass ROI Mapping)
    private func isRiderAssociated(personBoxes: [CGRect], bikeBox: CGRect) -> Bool {
        return personBoxes.contains { p in
            let dx = abs(p.midX - bikeBox.midX)
            let maxHalf = max(bikeBox.width, p.width) * 0.90
            let verticalMatch = (p.minY <= bikeBox.maxY + bikeBox.height * 0.25) && (p.maxY >= bikeBox.midY)
            return dx <= maxHalf && verticalMatch
        }
    }

    private func mergeVehicleDetections(_ candidates: [RawVehicleDetection]) -> [RawVehicleDetection] {
        let sorted = candidates.sorted { $0.confidence > $1.confidence }
        var kept: [RawVehicleDetection] = []
        for det in sorted {
            let detIsTwoWheeler = (det.kind == .motorbike || det.kind == .bicycle)
            var matched = false
            for existingIdx in kept.indices {
                let existing = kept[existingIdx]
                let iou = boxIoU(existing.box, det.box)
                if iou < 0.45 { continue }

                let existingIsTwoWheeler = (existing.kind == .motorbike || existing.kind == .bicycle)
                if existing.kind == det.kind {
                    if iou >= 0.50 {
                        matched = true
                        break
                    }
                } else if !existingIsTwoWheeler && detIsTwoWheeler {
                    let aspect = det.box.width / max(0.001, det.box.height)
                    // Never let a larger vehicle swallow a motorbike/bicycle unless heavily overlapping
                    if existing.kind == .car && det.kind == .motorbike && aspect < 0.80 && iou >= 0.55 {
                        kept[existingIdx] = det
                        matched = true
                        break
                    } else if iou >= 0.74 {
                        matched = true
                        break
                    }
                } else if existingIsTwoWheeler && !detIsTwoWheeler {
                    if iou >= 0.74 {
                        matched = true
                        break
                    }
                } else {
                    // Car vs Truck vs Bus
                    if iou >= 0.62 {
                        let aspect = det.box.width / max(0.001, det.box.height)
                        if existing.kind == .car && (det.kind == .truck || det.kind == .bus) && (aspect <= 1.25 || det.box.width >= 0.15) {
                            kept[existingIdx] = det
                        }
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                kept.append(det)
            }
        }
        return kept
    }

    private func extractCoreMLObjects(_ observations: [VNRecognizedObjectObservation], tileROI: CGRect) -> (
        vehicles: [RawVehicleDetection],
        trafficLightBox: CGRect?,
        hasStopSign: Bool,
        hasPedestrianHazard: Bool
    ) {
        var personBoxes: [CGRect] = []
        var bestTrafficLight: (box: CGRect, conf: Float)? = nil
        var hasStopSign = false

        func toFullFrame(_ local: CGRect) -> CGRect {
            return CGRect(
                x: tileROI.origin.x + local.origin.x * tileROI.width,
                y: tileROI.origin.y + local.origin.y * tileROI.height,
                width: local.width * tileROI.width,
                height: local.height * tileROI.height
            )
        }

        for obs in observations where obs.confidence >= 0.25 {
            guard let lbl = obs.labels.first?.identifier.lowercased() else { continue }
            let fb = toFullFrame(obs.boundingBox)
            if lbl == "person" {
                personBoxes.append(fb)
            } else if lbl == "traffic light" && obs.confidence >= 0.40 && fb.midY >= 0.45 {
                if bestTrafficLight == nil || obs.confidence > bestTrafficLight!.conf {
                    bestTrafficLight = (fb, obs.confidence)
                }
            } else if lbl == "stop sign" && obs.confidence >= 0.48 && fb.midY >= 0.35 {
                hasStopSign = true
            }
        }

        var candidates: [RawVehicleDetection] = []
        let maxMidY = min(0.84, CGFloat(calibrator.horizonY) + 0.26)

        for obs in observations {
            guard let top = obs.labels.first else { continue }
            let label = top.identifier.lowercased()
            let conf = obs.confidence
            guard conf >= 0.12 else { continue }

            let b = toFullFrame(obs.boundingBox)
            guard b.minY >= 0.015 && b.midY <= maxMidY else { continue }

            var kind: DetectedVehicleType
            let highThresh: Float
            if label == "motorcycle" || label == "motorbike" {
                guard b.width >= 0.011 && b.width <= 0.65 && b.height >= 0.020 && b.height <= 0.72 else { continue }
                kind = .motorbike
                highThresh = 0.22
            } else if label == "bicycle" {
                guard b.width >= 0.011 && b.width <= 0.65 && b.height >= 0.020 && b.height <= 0.72 else { continue }
                kind = .bicycle
                highThresh = 0.24
            } else if label == "truck" {
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                kind = .truck
                highThresh = 0.30
            } else if label == "bus" {
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                kind = .bus
                highThresh = 0.30
            } else if label == "car" || label == "van" || label == "suv" {
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                highThresh = 0.36
                let aspect = b.width / max(0.001, b.height)
                let hasRider = isRiderAssociated(personBoxes: personBoxes, bikeBox: b)
                kind = (aspect < 0.72 && hasRider) ? .motorbike : .car
            } else {
                continue
            }

            let boostedConf: Float
            if (kind == .motorbike || kind == .bicycle) && isRiderAssociated(personBoxes: personBoxes, bikeBox: b) {
                boostedConf = min(0.98, conf + 0.22)
            } else {
                boostedConf = conf
            }

            candidates.append(RawVehicleDetection(
                box: b,
                kind: kind,
                confidence: boostedConf,
                isHighConfidence: boostedConf >= highThresh
            ))
        }

        let kept = mergeVehicleDetections(candidates)
        // VRU Pedestrian Crossing Check: standalone person in forward ego corridor (~<= 15m), not riding a motorbike/bike
        let twoWheelers = kept.filter { $0.kind == .motorbike || $0.kind == .bicycle }
        let hasPedestrianHazard = personBoxes.contains { pBox in
            guard pBox.midX >= 0.24 && pBox.midX <= 0.76 else { return false }
            guard pBox.height >= 0.11 && pBox.minY >= 0.08 && pBox.midY <= 0.68 else { return false }
            let isRider = twoWheelers.contains { boxIoU(pBox, $0.box) >= 0.12 }
            return !isRider
        }
        return (kept, bestTrafficLight?.box, hasStopSign, hasPedestrianHazard)
    }

    /// Native End-to-End YOLO26 [1, N, 6] (`x1, y1, x2, y2, conf, class_id`) tensor decoder with .scaleFit un-letterboxing.
    /// Ensures YOLO26s/n preserves true aspect ratio on Apple Neural Engine even without CoreML NMS pipeline wrapping.
    private func extractEndToEndYoloObjects(
        _ observations: [VNCoreMLFeatureValueObservation],
        frameW: Double,
        frameH: Double,
        tileROI: CGRect
    ) -> (
        vehicles: [RawVehicleDetection],
        trafficLightBox: CGRect?,
        hasStopSign: Bool,
        hasPedestrianHazard: Bool
    ) {
        guard let arr = observations.compactMap({ $0.featureValue.multiArrayValue }).first else {
            return ([], nil, false, false)
        }
        let shape = arr.shape.map { $0.intValue }
        let numDets: Int
        let is3D: Bool
        if shape.count == 3 && shape[2] >= 6 {
            numDets = min(300, shape[1])
            is3D = true
        } else if shape.count == 2 && shape[1] >= 6 {
            numDets = min(300, shape[0])
            is3D = false
        } else {
            return ([], nil, false, false)
        }

        let strides = arr.strides.map { $0.intValue }
        let isFloat32 = (arr.dataType == .float32)
        let f32Ptr = isFloat32 ? arr.dataPointer.assumingMemoryBound(to: Float32.self) : nil

        func readVal(_ row: Int, _ col: Int) -> Float {
            if let ptr = f32Ptr {
                let offset = is3D ? (row * strides[1] + col * strides[2]) : (row * strides[0] + col * strides[1])
                return ptr[offset]
            }
            if is3D {
                return arr[[0, row, col] as [NSNumber]].floatValue
            }
            return arr[[row, col] as [NSNumber]].floatValue
        }

        // Exact .scaleFit un-letterboxing parameters for this ROI inside 640×640 input
        let roiW = max(1.0, frameW * Double(tileROI.width))
        let roiH = max(1.0, frameH * Double(tileROI.height))
        let gain = min(640.0 / roiW, 640.0 / roiH)
        let padX = (640.0 - roiW * gain) * 0.5
        let padY = (640.0 - roiH * gain) * 0.5

        // COCO 80-class IDs relevant to ADAS
        let cocoMap: [Int: String] = [
            0: "person", 1: "bicycle", 2: "car", 3: "motorcycle",
            5: "bus", 7: "truck", 9: "traffic light", 11: "stop sign"
        ]

        var personBoxes: [CGRect] = []
        var bestTrafficLight: (box: CGRect, conf: Float)? = nil
        var hasStopSign = false
        var rawObjs: [(box: CGRect, label: String, conf: Float)] = []
        let maxMidY = min(0.84, CGFloat(calibrator.horizonY) + 0.26)

        for i in 0..<numDets {
            let conf = readVal(i, 4)
            if conf < 0.12 { continue }
            let clsId = Int(readVal(i, 5).rounded())
            guard let label = cocoMap[clsId] else { continue }

            let x1 = Double(readVal(i, 0))
            let y1 = Double(readVal(i, 1))
            let x2 = Double(readVal(i, 2))
            let y2 = Double(readVal(i, 3))
            guard x2 > x1 && y2 > y1 else { continue }

            let sToPx: Double = (max(x2, y2) > 1.5) ? 1.0 : 640.0
            let rx1 = max(0.0, min(roiW, (x1 * sToPx - padX) / gain))
            let ry1 = max(0.0, min(roiH, (y1 * sToPx - padY) / gain))
            let rx2 = max(0.0, min(roiW, (x2 * sToPx - padX) / gain))
            let ry2 = max(0.0, min(roiH, (y2 * sToPx - padY) / gain))
            guard rx2 > rx1 && ry2 > ry1 else { continue }

            let lx1 = rx1 / roiW
            let ly1Top = ry1 / roiH
            let lx2 = rx2 / roiW
            let ly2Top = ry2 / roiH
            let b = CGRect(
                x: tileROI.origin.x + CGFloat(lx1) * tileROI.width,
                y: tileROI.origin.y + CGFloat(max(0.0, 1.0 - ly2Top)) * tileROI.height,
                width: CGFloat(max(0.0, lx2 - lx1)) * tileROI.width,
                height: CGFloat(max(0.0, ly2Top - ly1Top)) * tileROI.height
            )

            if label == "person" {
                if conf >= 0.25 { personBoxes.append(b) }
                continue
            } else if label == "traffic light" {
                if conf >= 0.40 && b.midY >= 0.45 {
                    if bestTrafficLight == nil || conf > bestTrafficLight!.conf {
                        bestTrafficLight = (b, conf)
                    }
                }
                continue
            } else if label == "stop sign" {
                if conf >= 0.48 && b.midY >= 0.35 { hasStopSign = true }
                continue
            }

            rawObjs.append((b, label, conf))
        }

        var candidates: [RawVehicleDetection] = []
        for obj in rawObjs {
            let b = obj.box
            let label = obj.label
            let conf = obj.conf
            guard b.minY >= 0.015 && b.midY <= maxMidY else { continue }

            let kind: DetectedVehicleType
            let highThresh: Float
            switch label {
            case "motorcycle":
                guard b.width >= 0.011 && b.width <= 0.65 && b.height >= 0.020 && b.height <= 0.72 else { continue }
                kind = .motorbike; highThresh = 0.22
            case "bicycle":
                guard b.width >= 0.011 && b.width <= 0.65 && b.height >= 0.020 && b.height <= 0.72 else { continue }
                kind = .bicycle; highThresh = 0.24
            case "truck":
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                kind = .truck; highThresh = 0.30
            case "bus":
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                kind = .bus; highThresh = 0.30
            default:
                guard b.width >= 0.022 && b.width <= 0.82 && b.height >= 0.020 && b.height <= 0.75 else { continue }
                highThresh = 0.36
                let aspect = b.width / max(0.001, b.height)
                let hasRider = isRiderAssociated(personBoxes: personBoxes, bikeBox: b)
                kind = (aspect < 0.72 && hasRider) ? .motorbike : .car
            }

            let boostedConf: Float
            if (kind == .motorbike || kind == .bicycle) && isRiderAssociated(personBoxes: personBoxes, bikeBox: b) {
                boostedConf = min(0.98, conf + 0.22)
            } else {
                boostedConf = conf
            }

            candidates.append(RawVehicleDetection(
                box: b,
                kind: kind,
                confidence: boostedConf,
                isHighConfidence: boostedConf >= highThresh
            ))
        }

        let kept = mergeVehicleDetections(candidates)
        let twoWheelers = kept.filter { $0.kind == .motorbike || $0.kind == .bicycle }
        let hasPedestrianHazard = personBoxes.contains { pBox in
            guard pBox.midX >= 0.24 && pBox.midX <= 0.76 else { return false }
            guard pBox.height >= 0.11 && pBox.minY >= 0.08 && pBox.midY <= 0.68 else { return false }
            let isRider = twoWheelers.contains { boxIoU(pBox, $0.box) >= 0.12 }
            return !isRider
        }
        return (kept, bestTrafficLight?.box, hasStopSign, hasPedestrianHazard)
    }

    private func extractSaliencyCandidateBoxes(_ boxes: [VNRectangleObservation]) -> [CGRect] {
        var result: [CGRect] = []
        for obs in boxes {
            let b = obs.boundingBox
            let fullBox = CGRect(
                x: 0.06 + b.origin.x * 0.88,
                y: 0.22 + b.origin.y * 0.50,
                width: b.width * 0.88,
                height: b.height * 0.50
            )
            guard fullBox.width >= 0.065 && fullBox.width <= 0.48 else { continue }
            guard fullBox.height >= 0.050 && fullBox.height <= 0.36 else { continue }
            guard fullBox.midY >= 0.20 && fullBox.midY <= 0.74 else { continue }
            let aspect = fullBox.width / max(0.001, fullBox.height)
            guard aspect >= 0.75 && aspect <= 2.30 else { continue }
            result.append(fullBox)
        }
        return result.sorted { ($0.width * $0.height) > ($1.width * $1.height) }
    }

    private func paddedROI(for box: CGRect) -> CGRect {
        let padX = box.width * 0.14
        let padY = box.height * 0.14
        let minX = max(0.0, box.origin.x - padX)
        let minY = max(0.0, box.origin.y - padY)
        let maxX = min(1.0, box.maxX + padX)
        let maxY = min(1.0, box.maxY + padY)
        return CGRect(x: minX, y: minY, width: max(0.02, maxX - minX), height: max(0.02, maxY - minY))
    }

    private func classifyStrictVehicleKind(_ observations: [VNClassificationObservation]) -> DetectedVehicleType? {
        var bestVehicleConf: Float = 0
        var bestKind: DetectedVehicleType = .car
        var bestRejectConf: Float = 0

        for obs in observations.prefix(20) {
            if obs.confidence < 0.10 { break }
            let id = obs.identifier.lowercased()
            if carClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf { bestVehicleConf = obs.confidence; bestKind = .car }
            } else if motorbikeClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf { bestVehicleConf = obs.confidence; bestKind = .motorbike }
            } else if bicycleClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf { bestVehicleConf = obs.confidence; bestKind = .bicycle }
            } else if truckClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf { bestVehicleConf = obs.confidence; bestKind = .truck }
            } else if busClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf { bestVehicleConf = obs.confidence; bestKind = .bus }
            } else if nonVehicleRejectTokens.contains(id) {
                if obs.confidence > bestRejectConf { bestRejectConf = obs.confidence }
            }
        }

        guard bestVehicleConf >= 0.42 else { return nil }
        if bestRejectConf > 0.35 && bestRejectConf > bestVehicleConf * 0.90 { return nil }
        return bestKind
    }

    // MARK: - Stage 1C: Self-Calibrating Pinhole + Ground-Plane + Neural Depth Fusion
    private func estimateCalibratedDistanceMeters(
        box: CGRect,
        kind: DetectedVehicleType,
        frameW: Double,
        frameH: Double,
        imuPitchRad: Double
    ) -> Double {
        let (fNormX, fNormY) = calibrator.focalLengths(frameW: frameW, frameH: frameH)
        let widthDistM = (kind.realWidthMeters * fNormX) / max(0.025, Double(box.width))

        var geomDistM = widthDistM
        let compensatedHorizonY = max(0.28, min(0.74, calibrator.horizonY + imuPitchRad * fNormY * 0.55))
        let belowHorizon = compensatedHorizonY - Double(box.minY)
        if belowHorizon >= 0.016 && belowHorizon <= 0.48 {
            let groundDistM = (calibrator.mountHeightM * fNormY) / belowHorizon
            if groundDistM >= widthDistM * 0.48 && groundDistM <= widthDistM * 2.05 {
                let groundWeight: Double = calibrator.isCalibrated
                    ? ((kind == .motorbike || kind == .bicycle) ? 0.42 : 0.30)
                    : 0.18
                geomDistM = widthDistM * (1.0 - groundWeight) + groundDistM * groundWeight
            }
        }

        var rawCamDistM = geomDistM
        let touchesEdge = (box.minX < 0.03 || box.maxX > 0.97)
        if let disp = depthFuser.sampleDisparity(in: box) {
            if !touchesEdge && box.width >= 0.06 && box.width <= 0.52 {
                depthFuser.observeMetricAnchor(disparity: disp, metricDistanceM: geomDistM)
            }
            if let neuralDistM = depthFuser.estimatedDistanceMeters(forDisparity: disp) {
                if neuralDistM >= geomDistM * 0.45 && neuralDistM <= geomDistM * 2.20 {
                    let neuralW: Double = touchesEdge ? 0.68 : 0.42
                    rawCamDistM = geomDistM * (1.0 - neuralW) + neuralDistM * neuralW
                }
            }
        }

        let bumperOffsetM = VehicleProfileStore.shared.cameraToBumperMeters
        return max(2.0, min(90.0, rawCamDistM - bumperOffsetM))
    }

    // MARK: - Stage 1D: Two-Stage ByteTrack + 2D Kalman Filter
    private func updateByteTracks(
        with detections: [RawVehicleDetection],
        pixelBuffer: CVPixelBuffer,
        frameW: Double,
        frameH: Double,
        now: CFTimeInterval,
        egoSpeedKmh: Int,
        imuPitchRad: Double
    ) -> [DetectedVehicle] {
        let requiredHits = (coreMLModel != nil) ? 2 : 3
        let highDets = detections.filter { $0.isHighConfidence }
        let lowDets = detections.filter { !$0.isHighConfidence }

        // Step 1: Kalman predict for all existing tracks
        for idx in trackedVehicles.indices {
            trackedVehicles[idx].kalman.predict(dt: 1.0, coasting: trackedVehicles[idx].missed > 0)
        }

        var matchedTrackIndices = Set<Int>()
        var matchedHighDetIndices = Set<Int>()

        // Step 2 (ByteTrack Stage 1): Associate high-confidence detections to predicted tracks
        for (dIdx, det) in highDets.enumerated() {
            var bestTIdx: Int? = nil
            var bestScore: CGFloat = 0
            for tIdx in trackedVehicles.indices where !matchedTrackIndices.contains(tIdx) {
                let predBox = trackedVehicles[tIdx].kalman.rect
                let iou = boxIoU(predBox, det.box)
                let dist = hypot(predBox.midX - det.box.midX, predBox.midY - det.box.midY)
                if iou >= 0.18 || dist <= 0.14 {
                    let score = iou + max(0, 0.18 - dist)
                    if score > bestScore {
                        bestScore = score
                        bestTIdx = tIdx
                    }
                }
            }
            if let tIdx = bestTIdx {
                matchedTrackIndices.insert(tIdx)
                matchedHighDetIndices.insert(dIdx)
                applyDetectionUpdate(
                    trackIndex: tIdx,
                    det: det,
                    isLowConf: false,
                    frameW: frameW,
                    frameH: frameH,
                    now: now,
                    egoSpeedKmh: egoSpeedKmh,
                    requiredHits: requiredHits,
                    imuPitchRad: imuPitchRad
                )
            }
        }

        // Step 3 (ByteTrack Stage 2): Recover remaining confirmed tracks using low-confidence detections
        var matchedLowDetIndices = Set<Int>()
        for tIdx in trackedVehicles.indices where !matchedTrackIndices.contains(tIdx) && trackedVehicles[tIdx].hits >= requiredHits {
            let predBox = trackedVehicles[tIdx].kalman.rect
            var bestDIdx: Int? = nil
            var bestIoU: CGFloat = 0.28
            for (dIdx, det) in lowDets.enumerated() where !matchedLowDetIndices.contains(dIdx) {
                let iou = boxIoU(predBox, det.box)
                if iou > bestIoU {
                    bestIoU = iou
                    bestDIdx = dIdx
                }
            }
            if let dIdx = bestDIdx {
                matchedTrackIndices.insert(tIdx)
                matchedLowDetIndices.insert(dIdx)
                applyDetectionUpdate(
                    trackIndex: tIdx,
                    det: lowDets[dIdx],
                    isLowConf: true,
                    frameW: frameW,
                    frameH: frameH,
                    now: now,
                    egoSpeedKmh: egoSpeedKmh,
                    requiredHits: requiredHits,
                    imuPitchRad: imuPitchRad
                )
            }
        }

        // Step 4: Spawn new tentative tracks ONLY from unmatched high-confidence detections
        for (dIdx, det) in highDets.enumerated() where !matchedHighDetIndices.contains(dIdx) {
            guard trackedVehicles.count < 20 else { break }
            let estMeters = estimateCalibratedDistanceMeters(box: det.box, kind: det.kind, frameW: frameW, frameH: frameH, imuPitchRad: imuPitchRad)
            let normDepth = max(0.06, min(0.86, CGFloat(estMeters) / 72.0))
            let laneResult = laneOffsetWithHysteresis(
                midX: det.box.midX,
                estimatedBumperMeters: estMeters,
                frameW: frameW,
                frameH: frameH,
                previousLane: nil
            )
            let newTrack = ByteTrackedVehicle(
                id: nextTrackId,
                kalman: KalmanBox2D(box: det.box),
                kind: det.kind,
                classScores: [det.kind: det.confidence],
                prevWidthForFov: Double(det.box.width),
                prevTimestampForFov: now,
                normalizedDepth: normDepth,
                estimatedMeters: estMeters,
                displayedMeters: max(2, min(90, Int(estMeters.rounded()))),
                laneOffset: laneResult.discreteLane,
                continuousLaneOffset: laneResult.continuousLane,
                hits: det.confidence >= 0.55 ? 2 : 1,
                missed: 0,
                isBraking: false,
                brakeHits: 0,
                prevDistForTtc: estMeters,
                prevTimeForTtc: now,
                closingSpeedMps: 0.0
            )
            nextTrackId += 1
            trackedVehicles.append(newTrack)
            matchedTrackIndices.insert(trackedVehicles.count - 1)
        }

        // Step 5: Age unmatched tracks (Kalman already predicted their coasted position!)
        for idx in trackedVehicles.indices where !matchedTrackIndices.contains(idx) {
            trackedVehicles[idx].missed += 1
        }
        trackedVehicles.removeAll { tr in
            if tr.hits < requiredHits { return tr.missed >= 2 }
            return tr.missed > 10
        }

        // Step 6: Evaluate rear brake lights ONLY on confirmed ego-lane vehicles within 42m (zero extra heat!)
        for idx in trackedVehicles.indices {
            if trackedVehicles[idx].hits >= requiredHits &&
               trackedVehicles[idx].laneOffset == 0 &&
               trackedVehicles[idx].estimatedMeters <= 42.0 &&
               trackedVehicles[idx].missed <= 1 {
                let rawBrake = detectBrakeLights(
                    in: trackedVehicles[idx].kalman.rect,
                    kind: trackedVehicles[idx].kind,
                    pixelBuffer: pixelBuffer,
                    isLowLight: isLowLightScene
                )
                if rawBrake {
                    trackedVehicles[idx].brakeHits = min(5, trackedVehicles[idx].brakeHits + 1)
                    if trackedVehicles[idx].brakeHits >= 2 {
                        trackedVehicles[idx].isBraking = true
                    }
                } else {
                    trackedVehicles[idx].brakeHits = max(0, trackedVehicles[idx].brakeHits - 1)
                    if trackedVehicles[idx].brakeHits == 0 {
                        trackedVehicles[idx].isBraking = false
                    }
                }
            } else {
                trackedVehicles[idx].brakeHits = 0
                trackedVehicles[idx].isBraking = false
            }
        }

        let confirmed = trackedVehicles
            .filter { $0.hits >= requiredHits }
            .map { tr in
                DetectedVehicle(
                    id: tr.id,
                    laneOffset: tr.laneOffset,
                    continuousLaneOffset: tr.continuousLaneOffset,
                    normalizedDepth: tr.normalizedDepth,
                    estimatedMeters: tr.displayedMeters,
                    visionBox: tr.kalman.rect,
                    vehicleType: tr.kind,
                    isBraking: tr.isBraking
                )
            }

        return deduplicateByLane(confirmed)
    }

    private func applyDetectionUpdate(
        trackIndex: Int,
        det: RawVehicleDetection,
        isLowConf: Bool,
        frameW: Double,
        frameH: Double,
        now: CFTimeInterval,
        egoSpeedKmh: Int,
        requiredHits: Int,
        imuPitchRad: Double
    ) {
        var tr = trackedVehicles[trackIndex]
        tr.kalman.update(with: det.box, isLowConfidence: isLowConf)

        // Class-vote hysteresis (weight high-conf stronger than low-conf recovery)
        for (k, v) in tr.classScores {
            tr.classScores[k] = v * 0.78
        }
        tr.classScores[det.kind, default: 0] += isLowConf ? (det.confidence * 0.45) : det.confidence
        if let winner = tr.classScores.max(by: { $0.value < $1.value })?.key {
            tr.kind = winner
        }

        let smoothedBox = tr.kalman.rect
        let estMeters = estimateCalibratedDistanceMeters(box: smoothedBox, kind: tr.kind, frameW: frameW, frameH: frameH, imuPitchRad: imuPitchRad)
        let normDepth = max(0.06, min(0.86, CGFloat(estMeters) / 72.0))
        let distAlpha = isLowConf ? 0.08 : 0.18

        tr.estimatedMeters = tr.estimatedMeters * (1.0 - distAlpha) + estMeters * distAlpha
        let dtTtc = now - tr.prevTimeForTtc
        if dtTtc >= 0.20 {
            let rawClosing = (tr.prevDistForTtc - tr.estimatedMeters) / dtTtc
            let clampedClosing = max(-15.0, min(35.0, rawClosing))
            tr.closingSpeedMps = tr.closingSpeedMps * 0.65 + clampedClosing * 0.35
            tr.prevDistForTtc = tr.estimatedMeters
            tr.prevTimeForTtc = now
        }
        if abs(tr.estimatedMeters - Double(tr.displayedMeters)) >= 0.75 {
            tr.displayedMeters = max(2, min(90, Int(tr.estimatedMeters.rounded())))
        }
        tr.normalizedDepth = tr.normalizedDepth * CGFloat(1.0 - distAlpha) + normDepth * CGFloat(distAlpha)
        let laneResult = laneOffsetWithHysteresis(
            midX: smoothedBox.midX,
            estimatedBumperMeters: tr.estimatedMeters,
            frameW: frameW,
            frameH: frameH,
            previousLane: tr.laneOffset,
            lateralVelocityX: tr.kalman.vcx
        )
        tr.laneOffset = laneResult.discreteLane
        tr.continuousLaneOffset = tr.continuousLaneOffset * 0.72 + laneResult.continuousLane * 0.28
        tr.hits = min(60, tr.hits + 1)
        tr.missed = 0

        if !isLowConf && tr.hits >= requiredHits {
            calibrator.observeConfirmedVehicle(
                box: smoothedBox,
                realWidthM: tr.kind.realWidthMeters,
                frameW: frameW,
                frameH: frameH
            )
            if (now - tr.prevTimestampForFov) >= 0.25 {
                calibrator.refineExternalFovFromMotion(
                    prevWidth: tr.prevWidthForFov,
                    currWidth: Double(smoothedBox.width),
                    dtSec: now - tr.prevTimestampForFov,
                    egoSpeedMps: Double(egoSpeedKmh) / 3.6,
                    realWidthM: tr.kind.realWidthMeters,
                    frameW: frameW,
                    frameH: frameH
                )
                tr.prevWidthForFov = Double(smoothedBox.width)
                tr.prevTimestampForFov = now
            }
        }

        trackedVehicles[trackIndex] = tr
    }

    /// Ego-lane & multi-lane corridor classifier with curve compensation + continuous lateral coordinate.
    /// Returns both discrete lane (`-1`, `0`, `+1`) for FCW/braking logic and smooth `continuousLane` (in lane-widths).
    private func laneOffsetWithHysteresis(
        midX: CGFloat,
        estimatedBumperMeters: Double,
        frameW: Double,
        frameH: Double,
        previousLane: Int?,
        lateralVelocityX: Double = 0.0
    ) -> (discreteLane: Int, continuousLane: CGFloat) {
        let (fNormX, _) = calibrator.focalLengths(frameW: frameW, frameH: frameH)
        let camDistM = estimatedBumperMeters + VehicleProfileStore.shared.cameraToBumperMeters

        let depthNorm = max(0.0, min(1.0, camDistM / 65.0))
        let curveShiftX = laneDetector.smoothedCurvature * (depthNorm * depthNorm) * 0.16
        let correctedMidX = Double(midX) - curveShiftX

        let normOffset = correctedMidX - 0.5
        let hardSideByAngle = (estimatedBumperMeters <= 18.0) && (abs(normOffset) >= 0.21)
        let lateralM = (normOffset * camDistM) / max(0.35, fNormX)
        let continuousLane: CGFloat
        if hardSideByAngle {
            let angleLane = normOffset / 0.24
            continuousLane = CGFloat(max(-1.15, min(1.15, angleLane)))
        } else {
            continuousLane = CGFloat(max(-1.15, min(1.15, lateralM / 3.25)))
        }

        // Check if vehicle is actively cutting in toward our lane centerline
        let isCuttingInFromLeft = (lateralM < 0 && lateralVelocityX > 0.004)
        let isCuttingInFromRight = (lateralM > 0 && lateralVelocityX < -0.004)
        let egoHalfWidth: Double = (isCuttingInFromLeft || isCuttingInFromRight) ? 1.62 : 1.36
        let exitHalfWidth: Double = 1.68 // tight hysteresis so adjacent-lane cars stay out of ego lane

        let discrete: Int
        if hardSideByAngle {
            discrete = normOffset < 0 ? -1 : 1
        } else if previousLane == 0 {
            if abs(lateralM) <= exitHalfWidth { discrete = 0 }
            else { discrete = lateralM < 0 ? -1 : 1 }
        } else {
            if abs(lateralM) <= egoHalfWidth { discrete = 0 }
            else { discrete = lateralM < 0 ? -1 : 1 }
        }
        return (discrete, continuousLane)
    }

    private func boxIoU(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        if inter.isNull || inter.isEmpty { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        guard unionArea > 0.0001 else { return 0 }
        return interArea / unionArea
    }

    /// Clean Closest-Only Multi-Lane Filter: keeps ONLY vehicles within 38m,
    /// at most 1 closest vehicle per lane (0 ego, -1 left, +1 right) → max 3 vehicles total.
    private func deduplicateByLane(_ items: [DetectedVehicle]) -> [DetectedVehicle] {
        var kept: [DetectedVehicle] = []
        for lane in [0, -1, 1] {
            if let closest = items
                .filter({ $0.laneOffset == lane && $0.estimatedMeters <= 38 })
                .min(by: { $0.estimatedMeters < $1.estimatedMeters }) {
                kept.append(closest)
            }
        }
        return kept.sorted { $0.estimatedMeters < $1.estimatedMeters }
    }

    // MARK: - Auto Optical Zoom (Expressway Speed-Adaptive) & Adaptive Day/Night Vision (v2.8.0)
    private func updateOpticalZoomIfNeeded(egoSpeedKmh: Int, now: CFTimeInterval) {
        guard !AppTheme.useWifiDashcam, activeCaptureDevice != nil else { return }
        guard (now - lastZoomUpdateTime) >= 1.5 else { return }
        lastZoomUpdateTime = now

        let desiredZoom: CGFloat
        if !AppTheme.autoOpticalZoom {
            desiredZoom = 1.0
        } else if egoSpeedKmh >= 90 {
            desiredZoom = 1.70
        } else if egoSpeedKmh >= 85 && currentTargetZoom >= 1.55 {
            desiredZoom = 1.70
        } else if egoSpeedKmh >= 65 {
            desiredZoom = 1.35
        } else if egoSpeedKmh >= 60 && currentTargetZoom >= 1.25 {
            desiredZoom = 1.35
        } else if egoSpeedKmh <= 55 {
            desiredZoom = 1.0
        } else {
            desiredZoom = currentTargetZoom
        }

        guard abs(desiredZoom - currentTargetZoom) >= 0.08 else { return }
        currentTargetZoom = desiredZoom

        sessionQueue.async { [weak self] in
            guard let self = self, let dev = self.activeCaptureDevice else { return }
            let clamped = max(1.0, min(dev.activeFormat.videoMaxZoomFactor, desiredZoom))
            if (try? dev.lockForConfiguration()) != nil {
                dev.ramp(toVideoZoomFactor: clamped, withRate: 1.8)
                dev.unlockForConfiguration()
            }
        }
    }

    private func estimateSceneMeanLuma(pixelBuffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return 128.0 }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width >= 32, height >= 24 else { return 128.0 }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cols = 16
        let rows = 12
        var sum = 0.0
        var count = 0
        for r in 0..<rows {
            let py = max(0, min(height - 1, (height * (r * 2 + 1)) / (rows * 2)))
            let rowPtr = ptr + py * bytesPerRow
            for c in 0..<cols {
                let px = max(0, min(width - 1, (width * (c * 2 + 1)) / (cols * 2)))
                let o = px * 4
                let lum = (Int(rowPtr[o + 2]) * 3 + Int(rowPtr[o + 1]) * 6 + Int(rowPtr[o])) / 10
                sum += Double(lum)
                count += 1
            }
        }
        return count > 0 ? (sum / Double(count)) : 128.0
    }

    // MARK: - Lead-Vehicle Rear Brake Light Detector (ROI-only, red-car-safe adaptive contrast)
    private func detectBrakeLights(in normBox: CGRect, kind: DetectedVehicleType, pixelBuffer: CVPixelBuffer, isLowLight: Bool = false) -> Bool {
        guard kind != .bicycle else { return false }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let bx0 = max(0, Int(normBox.minX * CGFloat(width)))
        let bx1 = min(width - 1, Int(normBox.maxX * CGFloat(width)))
        // Vision Y is bottom-up; pixel buffer Y is top-down
        let byTop = max(0, Int((1.0 - normBox.maxY) * CGFloat(height)))
        let byBot = min(height - 1, Int((1.0 - normBox.minY) * CGFloat(height)))
        let bw = bx1 - bx0
        let bh = byBot - byTop
        guard bw >= 22, bh >= 18 else { return false }

        func measureRedGlow(fx0: Double, fx1: Double, fy0: Double, fy1: Double) -> (brightRedCount: Int, hotCoreCount: Int, meanRedExcess: Double, samples: Int) {
            let x0 = max(bx0, bx0 + Int(Double(bw) * fx0))
            let x1 = min(bx1, bx0 + Int(Double(bw) * fx1))
            let y0 = max(byTop, byTop + Int(Double(bh) * fy0))
            let y1 = min(byBot, byTop + Int(Double(bh) * fy1))
            guard x1 > x0 + 1, y1 > y0 + 1 else { return (0, 0, 0, 0) }
            let stepX = max(1, (x1 - x0) / 10)
            let stepY = max(1, (y1 - y0) / 8)
            var brightRed = 0
            var hotCore = 0
            var redExcessSum = 0.0
            var count = 0
            for y in stride(from: y0, through: y1, by: stepY) {
                let row = ptr + y * bytesPerRow
                for x in stride(from: x0, through: x1, by: stepX) {
                    count += 1
                    let o = x * 4
                    let b = Int(row[o])
                    let g = Int(row[o + 1])
                    let r = Int(row[o + 2])
                    let excess = max(0, r - max(g, b))
                    redExcessSum += Double(excess)
                    // Vivid glowing red LED / halogen brake lamp (stricter at night to suppress normal taillights)
                    let minR = isLowLight ? 235 : 200
                    let minEx = isLowLight ? 95 : 70
                    if r >= minR && excess >= minEx {
                        brightRed += 1
                    }
                    // Over-exposed bright pink-white LED core inside red brake lamp
                    if r >= 240 && g >= (isLowLight ? 168 : 145) && (r - b) >= 55 {
                        hotCore += 1
                    }
                }
            }
            let meanEx = count > 0 ? (redExcessSum / Double(count)) : 0
            return (brightRed, hotCore, meanEx, count)
        }

        // Measure vehicle rear center body baseline to reject red-painted cars
        let body = measureRedGlow(fx0: 0.34, fx1: 0.66, fy0: 0.44, fy1: 0.72)

        if kind == .motorbike {
            // Motorbike has a single bright center-rear tail/brake lamp
            let centerLamp = measureRedGlow(fx0: 0.30, fx1: 0.70, fy0: 0.36, fy1: 0.68)
            guard centerLamp.samples >= 6 else { return false }
            let redFrac = Double(centerLamp.brightRedCount) / Double(centerLamp.samples)
            return (centerLamp.brightRedCount >= 3 && redFrac >= 0.14) || (centerLamp.brightRedCount >= 2 && centerLamp.hotCoreCount >= 1)
        }

        // Cars, Trucks, Buses: symmetric left + right tail lamps (+ optional center high-mount CHMSL)
        let leftLamp = measureRedGlow(fx0: 0.04, fx1: 0.28, fy0: 0.34, fy1: 0.74)
        let rightLamp = measureRedGlow(fx0: 0.72, fx1: 0.96, fy0: 0.34, fy1: 0.74)
        let chmsl = measureRedGlow(fx0: 0.36, fx1: 0.64, fy0: 0.14, fy1: 0.36)

        guard leftLamp.samples >= 6, rightLamp.samples >= 6 else { return false }

        let leftLit = (leftLamp.brightRedCount >= 2 && (leftLamp.meanRedExcess > body.meanRedExcess * 1.35 + 8.0 || leftLamp.hotCoreCount >= 1))
        let rightLit = (rightLamp.brightRedCount >= 2 && (rightLamp.meanRedExcess > body.meanRedExcess * 1.35 + 8.0 || rightLamp.hotCoreCount >= 1))
        let chmslLit = (chmsl.samples >= 4 && chmsl.brightRedCount >= 2 && chmsl.meanRedExcess > body.meanRedExcess * 1.40 + 10.0)

        // Require symmetric twin brake lights OR one side + high-mount 3rd brake light
        return (leftLit && rightLit) || (chmslLit && (leftLit || rightLit))
    }

    // MARK: - Stage 2A: Dedicated Vietnam QCVN 41:2019 Traffic Sign CoreML Parser (All 82 Classes + SAHI-Lite Tile Mapping)
    private func extractVietnamTrafficSigns(_ observations: [VNRecognizedObjectObservation], tileROI: CGRect) -> [RawSignDetection] {
        var detections: [RawSignDetection] = []
        for obs in observations {
            guard obs.confidence >= 0.46, let rawLabel = obs.labels.first?.identifier else { continue }
            let localBox = obs.boundingBox
            // Map tile-normalized box back into full-frame Vision normalized [0..1] coordinates
            let fullBox = CGRect(
                x: tileROI.origin.x + localBox.origin.x * tileROI.width,
                y: tileROI.origin.y + localBox.origin.y * tileROI.height,
                width: localBox.width * tileROI.width,
                height: localBox.height * tileROI.height
            )
            // Ignore tiny background specks or bottom hood reflections
            guard fullBox.width >= 0.015 && fullBox.height >= 0.015 && fullBox.midY >= 0.25 else { continue }

            let mapped = mapVietnamSignLabel(rawLabel)
            if let tlColor = mapped.trafficLightColor {
                detections.append(RawSignDetection(
                    key: "tl_\(tlColor)",
                    kind: .trafficLightAhead,
                    label: "Đèn \(tlColor)",
                    category: tlColor == "Đỏ" ? 2 : 0,
                    speedLimit: nil,
                    trafficLightColor: tlColor,
                    box: fullBox,
                    confidence: obs.confidence
                ))
                continue
            }
            if let spd = mapped.speedLimit {
                detections.append(RawSignDetection(
                    key: "speed_\(spd)",
                    kind: .speedLimit(spd),
                    label: "Tốc độ tối đa \(spd) km/h",
                    category: 2,
                    speedLimit: spd,
                    trafficLightColor: nil,
                    box: fullBox,
                    confidence: obs.confidence
                ))
            } else if obs.confidence >= 0.58, let txt = mapped.label, let vKind = mapped.visualKind {
                detections.append(RawSignDetection(
                    key: txt.lowercased().replacingOccurrences(of: " ", with: "_"),
                    kind: vKind,
                    label: txt,
                    category: mapped.category,
                    speedLimit: nil,
                    trafficLightColor: nil,
                    box: fullBox,
                    confidence: obs.confidence
                ))
            }
        }
        return detections
    }

    /// Chromatic consistency filter for Vietnamese QCVN 41:2019 signs (eliminates false yellow/red/blue misreads).
    private func verifySignColorConsistency(
        kind: VnSignVisualKind,
        category: Int,
        in normBox: CGRect,
        pixelBuffer: CVPixelBuffer
    ) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return true }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(normBox.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(normBox.maxX * CGFloat(width)))
        let yTop = max(0, Int((1.0 - normBox.maxY) * CGFloat(height)))
        let yBot = min(height - 1, Int((1.0 - normBox.minY) * CGFloat(height)))
        guard x1 > x0 + 4, yBot > yTop + 4 else { return true }

        let stepX = max(1, (x1 - x0) / 14)
        let stepY = max(1, (yBot - yTop) / 14)
        var yellowHits = 0
        var redHits = 0
        var blueHits = 0
        var samples = 0

        for y in stride(from: yTop, through: yBot, by: stepY) {
            let row = ptr + y * bpr
            for x in stride(from: x0, through: x1, by: stepX) {
                samples += 1
                let o = x * 4
                let b = Int(row[o])
                let g = Int(row[o + 1])
                let r = Int(row[o + 2])
                if r >= 135 && g >= 110 && (r - b) >= 40 { yellowHits += 1 }
                if r >= 120 && (r - max(g, b)) >= 35 { redHits += 1 }
                if b >= 110 && Double(b) > Double(r) * 1.35 { blueHits += 1 }
            }
        }
        guard samples >= 12 else { return true }

        if category == 1 {
            // Yellow warning triangles (W.224, W.225, curve, slippery...) must show yellow paint + red border
            return yellowHits >= max(3, samples / 14) && redHits >= max(2, samples / 22)
        }
        if category == 2 {
            // Red prohibition/STOP/max-speed must show red border/fill
            return redHits >= max(3, samples / 16)
        }
        switch kind {
        case .urbanStart, .urbanEnd, .roundabout, .cameraZone, .minSpeedLimit:
            return blueHits >= max(4, samples / 12)
        default:
            return true
        }
    }

    /// Fast tight OCR verification on a detected P.127 speed-limit sign crop at full 1080p resolution.
    /// Prevents YOLO class confusion between visually similar digits (e.g., 50 vs 60 vs 80 km/h).
    private func verifySpeedSignDigitsViaCropOCR(in signBox: CGRect, handler: VNImageRequestHandler) -> Int? {
        guard signBox.width >= 0.022 && signBox.height >= 0.022 else { return nil }
        let roi = paddedROI(for: signBox)
        var verified: Int? = nil
        let ocr = VNRecognizeTextRequest { req, _ in
            guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
            for o in obs {
                guard let cand = o.topCandidates(1).first, cand.confidence >= 0.45 else { continue }
                let digits = cand.string.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                if (digits.count == 2 || digits.count == 3),
                   let num = Int(digits),
                   self.validVnLimits.contains(num) {
                    verified = num
                    return
                }
            }
        }
        ocr.recognitionLevel = .accurate
        ocr.usesLanguageCorrection = false
        ocr.regionOfInterest = roi
        try? handler.perform([ocr])
        return verified
    }

    /// Universal parser covering ALL 82 classes of `star092304/traffic-sign-detection-vietnam-yolo` (`data.yaml`)
    /// plus standard QCVN 41:2019 codes (`P.127`, `W.224`, `R.420`, ...) and Vietnamese/English names.
    /// Category: 2 = Prohibition/STOP (Red), 1 = Warning (Amber), 0 = Mandatory/Indication (Blue).
    private func mapVietnamSignLabel(_ raw: String) -> (
        speedLimit: Int?,
        label: String?,
        category: Int,
        visualKind: VnSignVisualKind?,
        trafficLightColor: String?
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil, 0, nil, nil) }
        let lower = trimmed.lowercased()
        let norm = lower
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "*", with: " ")
            .replacingOccurrences(of: "&", with: " and ")

        // 0. Traffic Light classes inside VnTrafficSign dataset (classes 54, 55)
        if norm == "red light" || norm.contains("den do") || norm.contains("đèn đỏ") {
            return (nil, "Đèn Đỏ", 2, .trafficLightAhead, "Đỏ")
        }
        if norm == "green light" || norm.contains("den xanh") || norm.contains("đèn xanh") {
            return (nil, "Đèn Xanh", 0, .trafficLightAhead, "Xanh")
        }

        // 1. Check END signs FIRST so "End of 50km/h speed limit" (class 78) isn't misread as "50 km/h"!
        if norm.contains("dp.134") || norm.contains("dp134") || norm.contains("end of") && norm.contains("speed") || norm.contains("end speed") || norm.contains("het gioi han toc do") || norm.contains("hết giới hạn tốc độ") {
            return (nil, "Hết giới hạn tốc độ", 0, .endSpeedLimit, nil)
        }
        if norm.contains("dp.135") || norm.contains("dp135") || norm.contains("end of all prohibition") || norm.contains("hết mọi lệnh cấm") {
            return (nil, "Hết mọi lệnh cấm", 0, .endAllProhibition, nil)
        }
        if norm.contains("dp.133") || norm.contains("dp133") || norm.contains("end overtaking") || norm.contains("hết cấm vượt") {
            return (nil, "Hết cấm vượt", 0, .endAllProhibition, nil)
        }

        // 2. Speed Limit signs (classes 2, 12, 39, 40, 41, 57..63 + P.127*XX)
        let isSpeedToken = norm.contains("p.127") || norm.contains("p127") || norm.contains("speed limit") || norm.contains("toc do") || norm.contains("tốc độ") || norm.contains("max speed") || norm.contains("km/h") || norm.contains("km h")
        if isSpeedToken {
            let digitParts = norm.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
            for part in digitParts {
                if let num = Int(part), validVnLimits.contains(num) {
                    return (num, "Tốc độ tối đa \(num) km/h", 2, .speedLimit(num), nil)
                }
            }
        }

        // 3. Prohibition & STOP signs (Category 2 - Red)
        if norm.contains("r.122") || norm.contains("r122") || norm == "stop" || norm.contains("stop sign") || norm.contains("dừng lại") {
            return (nil, "Biển STOP", 2, .stop, nil)
        }
        if norm.contains("p.102") || norm.contains("p102") || norm.contains("no entry") || norm.contains("ngược chiều") || norm.contains("nguoc chieu") {
            return (nil, "Cấm đi ngược chiều", 2, .noEntry, nil)
        }
        if norm.contains("p.125") || norm.contains("p125") || norm.contains("no overtaking") || norm.contains("cấm vượt") || norm.contains("cam vuot") {
            return (nil, "Cấm vượt", 2, .noOvertaking, nil)
        }
        if norm.contains("p.126") || norm.contains("p126") {
            return (nil, "Cấm xe tải vượt", 2, .noOvertaking, nil)
        }
        if norm.contains("no u turn and") && norm.contains("left") {
            return (nil, norm.contains("car") ? "Cấm ô tô quay đầu & rẽ trái" : "Cấm quay đầu & rẽ trái", 2, .noUTurn, nil)
        }
        if norm.contains("no u turn and") && norm.contains("right") {
            return (nil, "Cấm quay đầu & rẽ phải", 2, .noUTurn, nil)
        }
        if norm.contains("no left or right") {
            return (nil, "Cấm rẽ trái & phải", 2, .noLeftTurn, nil)
        }
        if norm.contains("no straight and right") {
            return (nil, "Cấm đi thẳng & rẽ phải", 2, .noRightTurn, nil)
        }
        if norm.contains("no motobike left") || norm.contains("no motorbike left") {
            return (nil, "Cấm xe máy rẽ trái", 2, .noMoto, nil)
        }
        if norm.contains("no left turn for cars") {
            return (nil, "Cấm ô tô rẽ trái", 2, .noLeftTurn, nil)
        }
        if norm.contains("p.123a") || norm.contains("p123a") || norm.contains("no left") || norm.contains("cấm rẽ trái") || norm.contains("cam re trai") {
            return (nil, "Cấm rẽ trái", 2, .noLeftTurn, nil)
        }
        if norm.contains("p.123b") || norm.contains("p123b") || norm.contains("no right") || norm.contains("cấm rẽ phải") || norm.contains("cam re phai") {
            return (nil, "Cấm rẽ phải", 2, .noRightTurn, nil)
        }
        if norm.contains("p.124") || norm.contains("p124") || norm.contains("no u turn") || norm.contains("u turn") && norm.contains("no") || norm.contains("quay đầu") || norm.contains("quay dau") {
            return (nil, norm.contains("car") ? "Cấm ô tô quay đầu" : "Cấm quay đầu", 2, .noUTurn, nil)
        }
        if norm.contains("no trucks and bus") || norm.contains("p.107") || norm.contains("p107") {
            return (nil, "Cấm xe tải & xe khách", 2, .noTruck, nil)
        }
        if norm.contains("p.106") || norm.contains("p106") || norm.contains("no truck") || norm.contains("cấm xe tải") {
            return (nil, "Cấm xe tải", 2, .noTruck, nil)
        }
        if norm.contains("no bus") {
            return (nil, "Cấm xe khách", 2, .noTruck, nil)
        }
        if norm.contains("p.103") || norm.contains("p103") || norm.contains("no car") || norm.contains("cấm ô tô") || norm.contains("cam o to") {
            return (nil, "Cấm ô tô", 2, .noCars, nil)
        }
        if norm.contains("no two or three") {
            return (nil, "Cấm xe 2-3 bánh", 2, .noMoto, nil)
        }
        if norm.contains("p.104") || norm.contains("p104") || norm.contains("no moto") || norm.contains("no motor") || norm.contains("cấm xe máy") {
            return (nil, "Cấm xe máy", 2, .noMoto, nil)
        }
        if norm.contains("p.130") || norm.contains("p130") || norm.contains("no stopping") || norm.contains("cấm dừng") {
            return (nil, "Cấm dừng & đỗ xe", 2, .noStopping, nil)
        }
        if norm.contains("no parking on odd") {
            return (nil, "Cấm đỗ ngày lẻ", 2, .noParking, nil)
        }
        if norm.contains("no parking on even") {
            return (nil, "Cấm đỗ ngày chẵn", 2, .noParking, nil)
        }
        if norm.contains("p.131") || norm.contains("p131") || norm.contains("no parking") || norm.contains("cấm đỗ") {
            return (nil, "Cấm đỗ xe", 2, .noParking, nil)
        }
        if norm.contains("p.128") || norm.contains("p128") || norm.contains("no horn") || norm.contains("cấm bóp còi") {
            return (nil, "Cấm bóp còi", 2, .noHorn, nil)
        }
        if norm.contains("height limit") || norm.contains("low clearance") {
            return (nil, "Giới hạn chiều cao", 2, .genericProhibition, nil)
        }

        // 4. Warning signs (Category 1 - Amber)
        if norm.contains("w.224") || norm.contains("w224") || norm.contains("pedestrian crossing") || norm.contains("pedestrian lane") || norm.contains("người đi bộ") {
            return (nil, "Người đi bộ cắt ngang", 1, .pedestrianWarning, nil)
        }
        if norm.contains("w.225") || norm.contains("w225") || norm.contains("children") || norm.contains("school") || norm.contains("trẻ em") {
            return (nil, "Chú ý trẻ em", 1, .childrenWarning, nil)
        }
        if norm.contains("double curve") || norm.contains("sharp left") || norm.contains("sharp right") || norm.contains("w.201") || norm.contains("w201") || norm.contains("w.202") || norm.contains("w202") || norm.contains("curve") || norm.contains("ngoặt") {
            return (nil, "Chỗ ngoặt nguy hiểm", 1, .curveWarning, nil)
        }
        if norm.contains("narrow bridge") {
            return (nil, "Cầu hẹp", 1, .genericWarning, nil)
        }
        if norm.contains("w.203") || norm.contains("w203") || norm.contains("narrow") || norm.contains("thu hẹp") {
            return (nil, "Đường thu hẹp", 1, .genericWarning, nil)
        }
        if norm.contains("intersection with a priority") || norm.contains("w.208") || norm.contains("w208") || norm.contains("yield") || norm.contains("nhường đường") {
            return (nil, "Giao đường ưu tiên", 1, .genericWarning, nil)
        }
        if norm.contains("intersection") || norm.contains("w.205") || norm.contains("w205") || norm.contains("w.207") || norm.contains("w207") || norm.contains("giao nhau") {
            return (nil, "Đường giao nhau", 1, .genericWarning, nil)
        }
        if norm.contains("traffic light ahead") || norm.contains("w.209") || norm.contains("w209") || norm.contains("traffic signal") || norm.contains("tín hiệu đèn") {
            return (nil, "Phía trước có đèn giao thông", 1, .trafficLightAhead, nil)
        }
        if norm.contains("level crossing") || norm.contains("w.210") || norm.contains("w210") || norm.contains("w.211") || norm.contains("railway") || norm.contains("đường sắt") {
            return (nil, "Giao đường sắt", 1, .genericWarning, nil)
        }
        if norm.contains("road work") || norm.contains("w.227") || norm.contains("w227") || norm.contains("construction") || norm.contains("công trường") {
            return (nil, "Công trường phía trước", 1, .roadWork, nil)
        }
        if norm.contains("speed bump") || norm.contains("uneven road") || norm.contains("w.221") || norm.contains("w221") || norm.contains("bump") || norm.contains("gồ giảm tốc") || norm.contains("không bằng phẳng") {
            return (nil, "Gờ giảm tốc / Đường gồ ghề", 1, .speedBump, nil)
        }
        if norm.contains("steep") || norm.contains("w.219") || norm.contains("w.220") || norm.contains("slope") || norm.contains("dốc") {
            return (nil, "Đường dốc nguy hiểm", 1, .genericWarning, nil)
        }
        if norm.contains("slippery") {
            return (nil, "Đường trơn trượt", 1, .genericWarning, nil)
        }
        if norm.contains("obstacle") {
            return (nil, "Chướng ngại vật phía trước", 1, .genericWarning, nil)
        }
        if norm.contains("accident area") {
            return (nil, "Đoạn đường hay xảy ra tai nạn", 1, .genericWarning, nil)
        }
        if norm.contains("danger") {
            return (nil, "Nguy hiểm khác", 1, .genericWarning, nil)
        }
        if norm.contains("w.245") || norm.contains("w245") || norm.contains("slow down") || norm.contains("đi chậm") {
            return (nil, "Đi chậm", 1, .genericWarning, nil)
        }

        // 5. Mandatory & Indication signs (Category 0 - Blue) — including exact dataset names!
        if norm.contains("sparsely populated") || norm.contains("r.421") || norm.contains("r421") || norm.contains("hết khu đông dân cư") {
            return (nil, "Hết khu đông dân cư", 0, .urbanEnd, nil)
        }
        if norm.contains("residential area") || norm.contains("r.420") || norm.contains("r420") || norm.contains("khu đông dân cư") || norm.contains("urban") {
            if norm.contains("hết") || norm.contains("end") || norm.contains("421") {
                return (nil, "Hết khu đông dân cư", 0, .urbanEnd, nil)
            }
            return (nil, "Khu đông dân cư", 0, .urbanStart, nil)
        }
        if norm.contains("surveillance camera") {
            return (nil, "Đường có camera giám sát", 0, .cameraZone, nil)
        }
        if norm.contains("r.303") || norm.contains("r303") || norm.contains("roundabout") || norm.contains("vòng xuyến") {
            return (nil, "Vòng xuyến phía trước", 0, .roundabout, nil)
        }
        if norm.contains("r.407") || norm.contains("r407") || norm.contains("one way") || norm.contains("một chiều") {
            return (nil, "Đường một chiều", 0, .genericInfo, nil)
        }
        if norm.contains("u turn area") {
            return (nil, "Nơi quay đầu xe", 0, .genericInfo, nil)
        }
        if norm.contains("dual carriageway") {
            return (nil, "Đường đôi", 0, .genericInfo, nil)
        }
        if norm.contains("lane allocation") {
            return (nil, "Phân làn đường", 0, .genericInfo, nil)
        }
        if norm.contains("turn right only") || norm.contains("turn right") || norm.contains("turn left") || norm.contains("keep left") || norm.contains("r.301") || norm.contains("r301") || norm.contains("r.302") {
            return (nil, "Hướng đi phải theo", 0, .genericInfo, nil)
        }
        if norm == "parking" {
            return (nil, "Nơi đỗ xe", 0, .genericInfo, nil)
        }
        if norm.contains("bus stop") {
            return (nil, "Trạm xe buýt", 0, .genericInfo, nil)
        }
        if norm.contains("hospital") {
            return (nil, "Bệnh viện phía trước", 0, .genericInfo, nil)
        }
        if norm.contains("i.423") || norm.contains("i423") {
            return (nil, "Đường người đi bộ", 0, .pedestrianWarning, nil)
        }

        // Fallback: infer category from QCVN prefix
        if lower.hasPrefix("p.") || lower.hasPrefix("cấm") {
            return (nil, trimmed.count <= 28 ? trimmed : "Biển cấm phía trước", 2, .genericProhibition, nil)
        }
        if lower.hasPrefix("w.") || lower.hasPrefix("cảnh báo") {
            return (nil, trimmed.count <= 28 ? trimmed : "Cảnh báo phía trước", 1, .genericWarning, nil)
        }
        return (nil, nil, 0, nil, nil)
    }

    // MARK: - Traffic Light Color & Vietnam QCVN 41:2019 Sign Detectors
    private func classifyTrafficLightColor(in normBox: CGRect, pixelBuffer: CVPixelBuffer) -> String? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(normBox.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(normBox.maxX * CGFloat(width)))
        let yTop = max(0, Int((1.0 - normBox.maxY) * CGFloat(height)))
        let yBot = min(height - 1, Int((1.0 - normBox.minY) * CGFloat(height)))
        guard x1 > x0 + 3, yBot > yTop + 5 else { return nil }

        var redScore = 0
        var yellowScore = 0
        var greenScore = 0

        for y in stride(from: yTop, through: yBot, by: 2) {
            for x in stride(from: x0, through: x1, by: 2) {
                let o = y * bytesPerRow + x * 4
                let b = Int(ptr[o])
                let g = Int(ptr[o + 1])
                let r = Int(ptr[o + 2])
                if r >= 175 && r > g + 55 && r > b + 55 {
                    redScore += 1
                } else if r >= 175 && g >= 150 && b <= 95 {
                    yellowScore += 1
                } else if g >= 165 && g > r + 35 && b >= 60 {
                    greenScore += 1
                }
            }
        }

        let maxScore = max(redScore, max(yellowScore, greenScore))
        guard maxScore >= 4 else { return nil }
        if redScore == maxScore { return "Đỏ" }
        if yellowScore == maxScore { return "Vàng" }
        return "Xanh"
    }

    /// Detects Vietnamese R.420 ("Khu đông dân cư" — vivid blue rectangular sign) and R.421 ("Hết KĐDC" — red diagonal slash)
    /// along the upper-right roadside sign corridor.
    private func detectVietnamUrbanZoneSign(in pixelBuffer: CVPixelBuffer) -> String? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        // Scan compact 32x24 grid across right-roadside sign zone (x: 62%..95%, y: 15%..48% from top)
        let xStart = Int(Double(width) * 0.62)
        let xEnd = Int(Double(width) * 0.95)
        let yStart = Int(Double(height) * 0.15)
        let yEnd = Int(Double(height) * 0.48)
        guard xEnd > xStart + 20, yEnd > yStart + 20 else { return nil }

        var blueHits = 0
        var whiteInside = 0
        var redSlash = 0
        var totalSamples = 0

        let stepX = max(4, (xEnd - xStart) / 20)
        let stepY = max(4, (yEnd - yStart) / 16)

        for y in stride(from: yStart, to: yEnd, by: stepY) {
            for x in stride(from: xStart, to: xEnd, by: stepX) {
                totalSamples += 1
                let o = y * bytesPerRow + x * 4
                let b = Int(ptr[o])
                let g = Int(ptr[o + 1])
                let r = Int(ptr[o + 2])
                if b >= 125 && Double(b) > Double(r) * 1.65 && Double(b) > Double(g) * 1.18 {
                    blueHits += 1
                } else if r >= 180 && g >= 180 && b >= 180 {
                    whiteInside += 1
                } else if r >= 145 && r > g + 55 && r > b + 55 {
                    redSlash += 1
                }
            }
        }

        // Require substantial distinct traffic-sign blue cluster + white interior silhouette
        guard totalSamples > 0, blueHits >= 28, whiteInside >= 8, blueHits < (totalSamples / 2) else {
            return nil
        }
        return (redSlash >= 4) ? "Hết khu đông dân cư" : "Khu đông dân cư"
    }

    /// Visual lane-count fusion from bright road-divider peaks + multi-lane vehicle spread (3-frame hysteresis).
    private func estimateVisualLaneCount(in pixelBuffer: CVPixelBuffer, vehicles: [DetectedVehicle]) -> Int? {
        let hasLeft = vehicles.contains { $0.laneOffset < 0 }
        let hasRight = vehicles.contains { $0.laneOffset > 0 }

        var dividerPeakCount = 0
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let xStart = max(0, Int(Double(width) * 0.08))
            let xEnd = min(width - 1, Int(Double(width) * 0.92))
            let minGap = max(24, Int(Double(width) * 0.14))

            if xEnd > xStart + 40 && height > 40 {
                var bestRowPeaks = 0
                for rowFrac in [0.70, 0.78] {
                    let y = min(height - 1, max(0, Int(Double(height) * rowFrac)))
                    let row = ptr + y * bpr
                    var lumSum = 0.0
                    var samples = 0
                    for x in stride(from: xStart, through: xEnd, by: 4) {
                        let o = x * 4
                        lumSum += (Double(row[o]) + Double(row[o + 1]) + Double(row[o + 2])) / 3.0
                        samples += 1
                    }
                    let rowAvg = samples > 0 ? lumSum / Double(samples) : 120.0
                    let thresh = rowAvg + 30.0
                    var peaks = 0
                    var inRun = false
                    var runStart = 0
                    var lastPeakX = -minGap
                    for x in xStart...xEnd {
                        let o = x * 4
                        let lum = (Double(row[o]) + Double(row[o + 1]) + Double(row[o + 2])) / 3.0
                        if lum >= thresh {
                            if !inRun {
                                inRun = true
                                runStart = x
                            }
                        } else if inRun {
                            let runW = x - runStart
                            let center = (runStart + x) / 2
                            if runW >= 2 && runW <= 18 && (center - lastPeakX) >= minGap {
                                peaks += 1
                                lastPeakX = center
                            }
                            inRun = false
                        }
                    }
                    if peaks > bestRowPeaks { bestRowPeaks = peaks }
                }
                dividerPeakCount = bestRowPeaks
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)

        var rawCandidate = dividerPeakCount >= 3 ? 4 : (dividerPeakCount == 2 ? 3 : (dividerPeakCount == 1 ? 2 : 0))
        if hasLeft && hasRight && rawCandidate < 3 {
            rawCandidate = 3
        }
        guard rawCandidate >= 2 else { return smoothedVisualLanes }

        if rawCandidate == visualLaneCandidate {
            visualLaneHits = min(10, visualLaneHits + 1)
        } else {
            visualLaneCandidate = rawCandidate
            visualLaneHits = 1
        }
        if visualLaneHits >= 3 {
            smoothedVisualLanes = rawCandidate
        }
        return smoothedVisualLanes
    }

    /// Scans upper highway gantries (Giá long môn) & blue/green directional guide boards.
    private func parseOverheadGantryBoards(
        _ observations: [VNRecognizedTextObservation],
        pixelBuffer: CVPixelBuffer
    ) -> [DetectedGantrySign] {
        let keywords = [
            "XE CON", "Ô TÔ", "O TO", "XE TẢI", "XE TAI", "XE KHÁCH", "XE KHACH",
            "XE MÁY", "XE MAY", "MÔ TÔ", "MO TO", "LÀN", "LAN ", "CAO TỐC", "CAO TOC",
            "LỐI RA", "LOI RA", "EXIT", "TRẠM", "TRAM", "ETC", "ĐI THẲNG", "DI THANG",
            "RẼ", "RE ", "QUAY ĐẦU", "CẦU", "HẦM", "QL", "CT", "HCM", "HÀ NỘI",
            "ĐỒNG NAI", "BIÊN HÒA", "VŨNG TÀU", "SÂN BAY", "KM", "500M", "1000M"
        ]
        var slotBest: [Int: (sign: DetectedGantrySign, conf: Float)] = [:]

        for obs in observations {
            let box = obs.boundingBox
            guard box.midY >= 0.44 else { continue }
            guard let cand = obs.topCandidates(1).first, cand.confidence >= 0.40 else { continue }
            let collapsed = cand.string
                .replacingOccurrences(of: "\n", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard collapsed.count >= 2 && collapsed.count <= 28 else { continue }

            // Skip standalone speed limit numbers already handled by P.127 / R.306 OCR
            let digitsOnly = collapsed.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            if digitsOnly.count == collapsed.count && digitsOnly.count <= 3 { continue }

            guard let isGreen = classifyGantryBoardColor(around: box, in: pixelBuffer) else { continue }
            let upper = collapsed.uppercased()
            let hasKeyword = keywords.contains { upper.contains($0) }
            let highConfClean = (cand.confidence >= 0.55 && box.midY >= 0.50 && collapsed.count >= 3 && collapsed.count <= 26)
            guard hasKeyword || highConfClean else { continue }

            let slot: Int = box.midX < 0.36 ? -1 : (box.midX > 0.64 ? 1 : 0)
            let displayTitle = collapsed.count > 18 ? String(collapsed.prefix(17)) + "…" : collapsed
            let board = DetectedGantrySign(
                id: "gantry_\(slot)_\(upper.prefix(8))",
                title: displayTitle,
                subtitle: isGreen ? "Cao tốc" : "Chỉ dẫn",
                isExpresswayGreen: isGreen,
                slot: slot
            )
            if let prev = slotBest[slot], prev.conf >= cand.confidence {
                continue
            }
            slotBest[slot] = (board, cand.confidence)
        }
        return [-1, 0, 1].compactMap { slotBest[$0]?.sign }
    }

    /// Returns `true` for expressway green (IE.414), `false` for highway blue (R.412/I.414), or `nil`.
    private func classifyGantryBoardColor(around normBox: CGRect, in pixelBuffer: CVPixelBuffer) -> Bool? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let padX = max(0.012, normBox.width * 0.25)
        let padY = max(0.012, normBox.height * 0.35)
        let x0 = max(0, Int((normBox.minX - padX) * CGFloat(width)))
        let x1 = min(width - 1, Int((normBox.maxX + padX) * CGFloat(width)))
        let y0 = max(0, Int((1.0 - min(1.0, normBox.maxY + padY)) * CGFloat(height)))
        let y1 = min(height - 1, Int((1.0 - max(0.0, normBox.minY - padY)) * CGFloat(height)))
        let stepX = max(1, (x1 - x0) / 10)
        let stepY = max(1, (y1 - y0) / 8)

        var greenHits = 0
        var blueHits = 0
        var total = 0
        for y in stride(from: y0, through: y1, by: stepY) {
            let row = ptr + y * bpr
            for x in stride(from: x0, through: x1, by: stepX) {
                let o = x * 4
                let b = Double(row[o])
                let g = Double(row[o + 1])
                let r = Double(row[o + 2])
                total += 1
                if g > 95 && g > r * 1.28 && g > b * 1.15 {
                    greenHits += 1
                } else if b > 105 && b > r * 1.38 && b >= g * 1.05 {
                    blueHits += 1
                }
            }
        }
        guard total >= 6 else { return nil }
        if greenHits >= 4 && greenHits > blueHits { return true }
        if blueHits >= 4 && blueHits >= greenHits { return false }
        return nil
    }

    /// Expressway Speed Sign OCR: detects Vietnam QCVN 41:2019 R.306 minimum speed signs (solid blue circle)
    /// and acts as high-gantry backup for P.127 maximum speed signs (`100` / `120`).
    private func parseExpresswaySpeedSigns(
        _ observations: [VNRecognizedTextObservation],
        pixelBuffer: CVPixelBuffer
    ) -> (maxSpeed: Int?, minSpeed: Int?, minSpeedBox: CGRect?) {
        var foundMax: Int? = nil
        var foundMin: Int? = nil
        var foundMinBox: CGRect? = nil

        for obs in observations {
            guard let cand = obs.topCandidates(1).first, cand.confidence >= 0.48 else { continue }
            let raw = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let digitsOnly = raw.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            guard digitsOnly.count == 2 || digitsOnly.count == 3,
                  let num = Int(digitsOnly),
                  validVnLimits.contains(num) else { continue }

            let fullBox = obs.boundingBox
            guard fullBox.width >= 0.011 && fullBox.width <= 0.25 else { continue }
            guard fullBox.height >= 0.011 && fullBox.height <= 0.22 else { continue }

            if foundMin == nil && validVnMinLimits.contains(num) &&
               hasVietnamBlueMinSpeedDisc(around: fullBox, in: pixelBuffer) {
                foundMin = num
                foundMinBox = fullBox
            } else if foundMax == nil && hasVietnamSpeedSignRing(around: fullBox, in: pixelBuffer) {
                foundMax = num
            }
        }
        return (foundMax, foundMin, foundMinBox)
    }

    /// Detects Vietnam QCVN 41:2019 R.306 Minimum Speed Limit disc: vivid solid-blue circular fill
    /// around bright white digits, with NO red outer ring (separates R.306 from P.127).
    private func hasVietnamBlueMinSpeedDisc(around normBox: CGRect, in pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cx = normBox.midX * CGFloat(width)
        let cy = (1.0 - normBox.midY) * CGFloat(height)
        let baseR = max(8.0, max(normBox.width * CGFloat(width), normBox.height * CGFloat(height)) * 0.56)

        var blueHits = 0
        var redHits = 0
        var blueQuadrants = Set<Int>()
        let anglesPerRing = 16
        for rRadius in [baseR * 1.15, baseR * 1.48] {
            for i in 0..<anglesPerRing {
                let angle = (CGFloat(i) / CGFloat(anglesPerRing)) * (.pi * 2.0)
                let sx = Int((cx + cos(angle) * rRadius).rounded())
                let sy = Int((cy + sin(angle) * rRadius).rounded())
                guard sx >= 0 && sx < width && sy >= 0 && sy < height else { continue }
                let o = sy * bpr + sx * 4
                let b = Double(ptr[o])
                let g = Double(ptr[o + 1])
                let r = Double(ptr[o + 2])
                if b >= 115 && b > r * 1.42 && b > g * 1.08 {
                    blueHits += 1
                    blueQuadrants.insert(i / 4)
                } else if r >= 100 && r > g * 1.40 && r > b * 1.40 && (r - max(g, b)) >= 30 {
                    redHits += 1
                }
            }
        }
        guard blueHits >= 10 && blueQuadrants.count >= 3 && redHits <= 2 else { return false }

        // Confirm bright white digit pixels inside the blue circle
        var whiteInner = 0
        let x0 = max(0, Int(normBox.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(normBox.maxX * CGFloat(width)))
        let y0 = max(0, Int((1.0 - normBox.maxY) * CGFloat(height)))
        let y1 = min(height - 1, Int((1.0 - normBox.minY) * CGFloat(height)))
        let sxStep = max(1, (x1 - x0) / 8)
        let syStep = max(1, (y1 - y0) / 8)
        for y in stride(from: y0, through: y1, by: syStep) {
            let row = ptr + y * bpr
            for x in stride(from: x0, through: x1, by: sxStep) {
                let o = x * 4
                let b = Int(row[o]), g = Int(row[o + 1]), r = Int(row[o + 2])
                let lum = (r + g + b) / 3
                let spread = max(r, max(g, b)) - min(r, min(g, b))
                if lum >= 165 && spread <= 50 { whiteInner += 1 }
            }
        }
        return whiteInner >= 2
    }

    private func hasVietnamSpeedSignRing(around normBox: CGRect, in pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cx = normBox.midX * CGFloat(width)
        let cy = (1.0 - normBox.midY) * CGFloat(height)
        let baseR = max(8.0, max(normBox.width * CGFloat(width), normBox.height * CGFloat(height)) * 0.58)

        let radii: [CGFloat] = [baseR * 1.28, baseR * 1.62]
        var redHits = 0
        var redQuadrants = Set<Int>()
        let anglesPerRing = 16

        for rRadius in radii {
            for i in 0..<anglesPerRing {
                let angle = (CGFloat(i) / CGFloat(anglesPerRing)) * (.pi * 2.0)
                let sx = Int((cx + cos(angle) * rRadius).rounded())
                let sy = Int((cy + sin(angle) * rRadius).rounded())
                guard sx >= 0 && sx < width && sy >= 0 && sy < height else { continue }
                let offset = sy * bytesPerRow + sx * 4
                let b = Double(ptr[offset])
                let g = Double(ptr[offset + 1])
                let r = Double(ptr[offset + 2])
                if r >= 85 && r > g * 1.38 && r > b * 1.38 && (r - max(g, b)) >= 28 {
                    redHits += 1
                    redQuadrants.insert(i / 4)
                }
            }
        }

        guard redHits >= 5 && redQuadrants.count >= 2 else { return false }

        var whiteHits = 0
        let innerR = baseR * 0.78
        for i in 0..<8 {
            let angle = (CGFloat(i) / 8.0) * (.pi * 2.0)
            let sx = Int((cx + cos(angle) * innerR).rounded())
            let sy = Int((cy + sin(angle) * innerR).rounded())
            guard sx >= 0 && sx < width && sy >= 0 && sy < height else { continue }
            let offset = sy * bytesPerRow + sx * 4
            let b = Int(ptr[offset])
            let g = Int(ptr[offset + 1])
            let r = Int(ptr[offset + 2])
            let lum = (r + g + b) / 3
            let spread = max(r, max(g, b)) - min(r, min(g, b))
            if lum >= 115 && spread <= 55 {
                whiteHits += 1
            }
        }

        return whiteHits >= 2
    }
}
