import Foundation
import AVFoundation
import Vision
import CoreML
import UIKit

/// Universal Self-Calibrating Camera Optics & Geometry Engine.
/// Automatically learns vanishing-point horizon (`horizonY`), effective camera mount height
/// (`mountHeightM`), and optical FOV (`longFovDeg`) from observed road traffic for ANY camera
/// (iPhone built-in wide/ultra-wide OR external dashcam / UVC / Wi-Fi camera stream).
final class AutoCameraCalibrator {

    private struct CalibSample {
        let scale: Double       // box.width / realWidthMeters (angular inverse-depth proxy)
        let bottomY: Double     // box.minY (tire ground-contact line in Vision bottom-left coords)
        let aspectRatio: Double // frameW / frameH at capture time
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
            self.longFovDeg = hardwareFovDeg ?? 95.0 // sensible dashcam prior if unknown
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

    /// Feed a confirmed, steady road vehicle box to refine vanishing-point horizon & mount height.
    /// Uses projective flat-road identity:
    ///   bottomY = horizonY - (mountHeightM * (frameW / frameH)) * (box.width / realWidthM)
    func observeConfirmedVehicle(
        box: CGRect,
        realWidthM: Double,
        frameW: Double,
        frameH: Double
    ) {
        guard frameW > 10, frameH > 10, realWidthM > 0.4 else { return }
        // Use clean mid-frame vehicles (avoid cropped edges at left/right/bottom)
        guard box.minX >= 0.04 && box.maxX <= 0.96 && box.minY >= 0.04 else { return }
        guard box.width >= 0.035 && box.width <= 0.55 else { return }

        let aspect = frameW / frameH
        let s = Double(box.width) / realWidthM
        let yBot = Double(box.minY)

        // Detect sudden camera tilt / mount shift (e.g. user moved phone or connected new dashcam angle)
        if isCalibrated {
            let predictedY = horizonY - (mountHeightM * aspect) * s
            if abs(yBot - predictedY) > 0.085 {
                consecutiveOutliers += 1
                if consecutiveOutliers >= 10 {
                    // Camera angle genuinely changed -> auto-recalibrate smoothly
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
        if samples.count > maxSamples {
            samples.removeFirst()
        }

        if samples.count >= minSamplesForLock {
            solveRobustGeometry()
        }
    }

    /// Cross-calibrates unknown FOV for external dashcams using GPS displacement vs optical expansion
    /// when approaching or separating from a lead vehicle.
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
        // Only refine when approaching strongly (e.g. slowing behind stopped car at red light)
        guard dw > 0.008 else { return }

        // If target is near-stationary: deltaZ ≈ egoSpeedMps * dtSec = W * fNormX * (1/w1 - 1/w2)
        let invDiff = (1.0 / prevWidth) - (1.0 / currWidth)
        guard invDiff > 0.05 else { return }
        let estFNormX = (egoSpeedMps * dtSec) / (realWidthM * invDiff)
        guard estFNormX >= 0.35 && estFNormX <= 2.20 else { return }

        let aspect = (frameW < frameH) ? (frameW / max(1.0, frameH)) : 1.0
        let tanHalfLong = 0.5 / (estFNormX * aspect)
        let estLongFovDeg = (2.0 * atan(tanHalfLong)) * 180.0 / .pi
        guard estLongFovDeg >= 55.0 && estLongFovDeg <= 145.0 else { return }

        // Gentle EMA blend so moving lead cars never pull FOV wildly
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

    /// Huber-weighted linear regression solving `bottomY = horizonY - mountHeightM * (aspect * scale)`
    private func solveRobustGeometry() {
        let xs = samples.map { $0.scale * $0.aspectRatio }
        let ys = samples.map { $0.bottomY }

        guard let minX = xs.min(), let maxX = xs.max(), (maxX - minX) >= 0.022 else {
            return
        }

        var weights = Array(repeating: 1.0, count: samples.count)
        var estH = horizonY
        var estCamH = mountHeightM

        // 3 iterations of IRLS with Huber weights to reject bumps/hills/outliers
        for _ in 0..<3 {
            var sumW = 0.0
            var sumX = 0.0
            var sumY = 0.0
            for i in 0..<xs.count {
                let w = weights[i]
                sumW += w
                sumX += w * xs[i]
                sumY += w * ys[i]
            }
            guard sumW > 1e-6 else { return }
            let meanX = sumX / sumW
            let meanY = sumY / sumW

            var covXY = 0.0
            var varX = 0.0
            for i in 0..<xs.count {
                let w = weights[i]
                let dx = xs[i] - meanX
                let dy = ys[i] - meanY
                covXY += w * dx * dy
                varX += w * dx * dx
            }
            guard varX > 1e-6 else { return }

            let slope = covXY / varX // expected negative: -mountHeightM
            let intercept = meanY - slope * meanX

            let candidateH = max(0.30, min(0.72, intercept))
            let candidateCamH = max(0.85, min(2.40, -slope))

            estH = candidateH
            estCamH = candidateCamH

            let delta = 0.025
            for i in 0..<xs.count {
                let pred = estH - estCamH * xs[i]
                let r = abs(ys[i] - pred)
                weights[i] = (r <= delta) ? 1.0 : (delta / r)
            }
        }

        // Smoothly converge calibrated parameters (zero sudden jumps!)
        let blend = isCalibrated ? 0.15 : 0.45
        horizonY = horizonY * (1.0 - blend) + estH * blend
        mountHeightM = mountHeightM * (1.0 - blend) + estCamH * blend
        isCalibrated = true
        saveProfile()
    }

    private func storageKey(for id: String) -> String {
        return "lv181_cam_calib_\(id)"
    }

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

/// On-device Apple Neural Engine AI Vision Engine for LaneView Pro (v1.8.1 — Universal Self-Calibrating ADAS).
/// - Stage 1 (Precision Vehicle Detection):
///     1A) Real CoreML YOLOv8n / YOLO11n object detector (auto-bundled in release IPA) detecting
///         COCO vehicle classes (`car`, `motorcycle`, `bus`, `truck`, `bicycle`) with strict confidence
///         >= 0.45 and NMS deduplication.
///     1B) Strict Native Vision Fallback (when CoreML is not bundled): Objectness Saliency +
///         Neural Engine `VNClassifyImageRequest` with strict vehicle-only taxonomy (>= 0.42).
///     1C) Universal Auto-Calibrating Camera Optics & Geometry (`AutoCameraCalibrator`):
///         Automatically learns vanishing-point `horizonY`, `mountHeightM`, and `longFovDeg` for
///         ANY camera (iPhone built-in OR future external dashcam stream), fusing calibrated pinhole
///         width + ground-plane contact and subtracting selected vehicle's `cameraToBumperMeters`.
///     1D) Zero-Jitter Multi-Frame Tracker: Adaptive 1-Euro-style box smoother (`alpha 0.10..0.34`),
///         velocity coasting (`missed <= 6`), 0.75m distance display deadband, and lane hysteresis.
/// - Stage 2 (VN QCVN 41:2019 P.127 Speed Sign Reader):
///     Accurate OCR on full-width roadside + overhead gantry ROI (using full-image Vision bbox),
///     dual-ring illumination-resilient red-border + white-interior verification, and 2-frame debounce.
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

    // Universal self-calibrating optical & geometric camera calibrator
    private let calibrator = AutoCameraCalibrator()
    private weak var activeCaptureDevice: AVCaptureDevice?
    private var baseDeviceFovDeg: Double = 69.4

    // CoreML YOLO object detector (YOLOv8n.mlmodelc auto-compiled & bundled in CI)
    private var coreMLModel: VNCoreMLModel?

    private struct RawVehicleDetection {
        let box: CGRect
        let kind: DetectedVehicleType
        let confidence: Float
    }

    // Multi-frame temporal vehicle tracker state with class-vote hysteresis & velocity coasting
    private struct TrackedVehicle {
        let id: Int
        var box: CGRect
        var kind: DetectedVehicleType
        var classScores: [DetectedVehicleType: Float]
        var vx: CGFloat
        var vy: CGFloat
        var prevWidthForFov: Double
        var prevTimestampForFov: CFTimeInterval
        var normalizedDepth: CGFloat
        var estimatedMeters: Double
        var displayedMeters: Int
        var laneOffset: Int
        var hits: Int
        var missed: Int
    }
    private var trackedVehicles: [TrackedVehicle] = []
    private var nextTrackId: Int = 1

    // FCW & Speed Sign temporal state
    private var smoothedCenterWidth: CGFloat = 0
    private var prevCenterWidth: CGFloat = 0
    private var candidateSignValue: Int?
    private var candidateSignCount: Int = 0
    private var lastSignCandidateTime: Date = .distantPast

    private let validVnLimits: Set<Int> = [30, 40, 50, 60, 70, 80, 90, 100, 120]

    // Strict Apple Vision VNClassifyImageRequest taxonomy identifiers for real vehicles ONLY
    private let carClassTokens: Set<String> = [
        "car", "automobile", "sedan", "suv", "van", "minivan", "taxi", "cab", "pickup",
        "coupe", "hatchback", "limousine", "jeep", "ambulance", "police_van",
        "sports_car", "convertible", "station_wagon", "recreational_vehicle", "motor_vehicle"
    ]
    private let motorbikeClassTokens: Set<String> = [
        "motorcycle", "motorbike", "scooter", "moped"
    ]
    private let bicycleClassTokens: Set<String> = [
        "bicycle", "bike"
    ]
    private let truckClassTokens: Set<String> = [
        "truck", "fire_engine", "tractor", "trailer", "moving_van", "tow_truck", "pickup_truck"
    ]
    private let busClassTokens: Set<String> = [
        "bus", "school_bus", "trolleybus", "coach", "minibus"
    ]

    // Strong non-vehicle tokens to reject buildings, roads, dashboards, signs, and indoor objects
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
        loadOptionalCoreMLModel()
    }

    private func loadOptionalCoreMLModel() {
        let candidateNames = ["YOLOv8n", "yolov8n", "YOLO11n", "yolo11n", "VehicleDetector"]
        for name in candidateNames {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .all
                if let ml = try? MLModel(contentsOf: url, configuration: cfg),
                   let vn = try? VNCoreMLModel(for: ml) {
                    coreMLModel = vn
                    break
                }
            }
        }
    }

    /// Manually reset auto-calibration (e.g. after moving phone mount or switching dashcam angle).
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

    /// Universal entry point for future external dashcam / Wi-Fi RTSP / USB-C UVC video feeds.
    /// Automatically switches calibration profile to `sourceId` and self-calibrates geometry + FOV.
    func processExternalFrame(
        _ pixelBuffer: CVPixelBuffer,
        sourceId: String,
        knownLongFovDeg: Double? = nil,
        timestamp: CFTimeInterval = CACurrentMediaTime()
    ) {
        inferenceQueue.async { [weak self] in
            guard let self = self, !self.isProcessingFrame else { return }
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
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            self.isRunning = false
            self.inferenceQueue.async {
                self.trackedVehicles.removeAll()
                self.smoothedCenterWidth = 0
                self.prevCenterWidth = 0
            }
            TelemetryStore.shared.update {
                $0.aiCameraActive = false
                $0.aiStatusText = "AI Camera tắt"
                $0.detectedVehicles = []
                $0.fcwWarning = false
            }
        }
    }

    private func startSessionInternal(completion: ((Bool) -> Void)?) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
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
            TelemetryStore.shared.update {
                $0.aiCameraActive = true
                $0.aiHorizonY = CGFloat(self.calibrator.horizonY)
                $0.aiCameraCalibrated = self.calibrator.isCalibrated
                $0.aiCalibrationProgress = self.calibrator.progress
                $0.aiStatusText = self.coreMLModel != nil ? "AI YOLO + Tự căn góc" : "AI Vision + Tự căn góc"
            }
            DispatchQueue.main.async { completion?(true) }
        }
    }

    private func configureSession() {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1280x720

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
        if let conn = output.connection(with: .video), conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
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

    // MARK: - Frame Processing (~12 fps YOLO / ~10 fps Vision, ~3.5 fps Accurate Sign OCR)
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRunning, !isProcessingFrame else { return }
        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = (coreMLModel != nil) ? 0.080 : 0.095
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

        let runSignOcr = (now - lastSignTimestamp) >= 0.28
        if runSignOcr { lastSignTimestamp = now }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var stage1Requests: [VNRequest] = []

        var rawVerifiedDetections: [RawVehicleDetection] = []
        var saliencyCandidates: [CGRect] = []
        var recognizedLimit: Int? = nil

        // 1A. Vehicle Detection (CoreML YOLOv8n preferred; strict Vision fallback if absent)
        if let mlModel = coreMLModel {
            let mlReq = VNCoreMLRequest(model: mlModel) { req, _ in
                if let objs = req.results as? [VNRecognizedObjectObservation] {
                    rawVerifiedDetections = self.extractCoreMLVehicles(objs)
                }
            }
            mlReq.imageCropAndScaleOption = .scaleFill
            stage1Requests.append(mlReq)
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

        // 2. Vietnam Speed Limit Sign Recognition (Right roadside + overhead gantry ROI)
        if runSignOcr {
            let ocrReq = VNRecognizeTextRequest { req, _ in
                if let obs = req.results as? [VNRecognizedTextObservation] {
                    recognizedLimit = self.parseVietnamSpeedSign(obs, pixelBuffer: pixelBuffer)
                }
            }
            ocrReq.recognitionLevel = .accurate
            ocrReq.usesLanguageCorrection = false
            ocrReq.minimumTextHeight = 0.015
            ocrReq.regionOfInterest = CGRect(x: 0.05, y: 0.34, width: 0.90, height: 0.56)
            stage1Requests.append(ocrReq)
        }

        do {
            try handler.perform(stage1Requests)
        } catch {
            return
        }

        // 1B. Strict Neural Engine Vehicle Verification (Fallback path only when CoreML absent)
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
                do {
                    try handler.perform(classifyReqs)
                } catch {
                    // Leave verifiedKinds nil on error
                }
                for (idx, kindOpt) in verifiedKinds.enumerated() {
                    if let kind = kindOpt {
                        rawVerifiedDetections.append(
                            RawVehicleDetection(box: topCandidates[idx], kind: kind, confidence: 0.55)
                        )
                    }
                }
            }
        }

        // 1C. Universal Auto-Calibrating Distance & Zero-Jitter Temporal Tracking
        let egoSpeedKmh = TelemetryStore.shared.snapshot.speedKmh ?? 0
        let stableVehicles = updateVehicleTracks(
            with: rawVerifiedDetections,
            frameW: pxW,
            frameH: pxH,
            now: now,
            egoSpeedKmh: egoSpeedKmh
        )

        // 3. Evaluate Forward Collision Warning (FCW) on confirmed center-lane lead vehicle
        var fcw = false
        if let lead = stableVehicles.first(where: { $0.laneOffset == 0 }) {
            let curW = lead.visionBox.width
            if smoothedCenterWidth == 0 {
                smoothedCenterWidth = curW
                prevCenterWidth = curW
            } else {
                prevCenterWidth = smoothedCenterWidth
                smoothedCenterWidth = smoothedCenterWidth * 0.75 + curW * 0.25
            }
            let growth = smoothedCenterWidth - prevCenterWidth
            if egoSpeedKmh >= 18 && lead.estimatedMeters <= 12 && growth > 0.012 {
                fcw = true
            }
        } else {
            smoothedCenterWidth = 0
            prevCenterWidth = 0
        }

        // 4. Debounce Recognized Speed Sign (2 confirmations within 2.8s)
        var confirmedLimit: Int? = nil
        if let val = recognizedLimit {
            let nowDate = Date()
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

        let currentHorizon = CGFloat(calibrator.horizonY)
        let calibrated = calibrator.isCalibrated
        let calibProgress = calibrator.progress

        TelemetryStore.shared.update { snap in
            snap.detectedVehicles = stableVehicles
            snap.fcwWarning = fcw
            snap.aiHorizonY = currentHorizon
            snap.aiCameraCalibrated = calibrated
            snap.aiCalibrationProgress = calibProgress

            if let limit = confirmedLimit {
                snap.speedLimitKmh = limit
                snap.speedLimitFromSign = true
                snap.speedLimitSource = "Biển báo AI"
                snap.lastSignTime = Date()
                snap.aiStatusText = "Biển báo: \(limit) km/h"
            } else if !stableVehicles.isEmpty {
                let nearestCar = stableVehicles.min { $0.estimatedMeters < $1.estimatedMeters }
                let tag = calibrated ? "" : " (căn góc…)"
                if stableVehicles.count == 1, let v = nearestCar {
                    snap.aiStatusText = "\(v.vehicleType.shortLabel) • \(v.estimatedMeters)m\(tag)"
                } else if let v = nearestCar {
                    snap.aiStatusText = "\(stableVehicles.count) xe • \(v.vehicleType.shortLabel) \(v.estimatedMeters)m"
                } else {
                    snap.aiStatusText = "\(stableVehicles.count) xe\(tag)"
                }
            } else if !calibrated {
                let pct = Int((calibProgress * 100).rounded())
                snap.aiStatusText = pct > 0 ? "Tự căn góc \(pct)%" : "AI đang tự căn góc"
            } else {
                snap.aiStatusText = self.coreMLModel != nil ? "AI YOLO • Đã căn góc" : "AI Vision • Đã căn góc"
            }
        }
    }

    // MARK: - Stage 1A/1B: CoreML YOLO + Strict Native Vision Classification
    private func extractCoreMLVehicles(_ observations: [VNRecognizedObjectObservation]) -> [RawVehicleDetection] {
        var candidates: [RawVehicleDetection] = []
        for obs in observations where obs.confidence >= 0.45 {
            guard let top = obs.labels.first else { continue }
            let label = top.identifier.lowercased()
            let kind: DetectedVehicleType
            if label == "car" || label == "van" || label == "suv" {
                kind = .car
            } else if label == "motorcycle" || label == "motorbike" {
                kind = .motorbike
            } else if label == "bicycle" {
                kind = .bicycle
            } else if label == "truck" {
                kind = .truck
            } else if label == "bus" {
                kind = .bus
            } else {
                continue
            }

            let b = obs.boundingBox
            guard b.width >= 0.032 && b.width <= 0.78 else { continue }
            guard b.height >= 0.028 && b.height <= 0.65 else { continue }
            // Adapt road-corridor ceiling dynamically to calibrated horizon
            let maxMidY = min(0.84, CGFloat(calibrator.horizonY) + 0.28)
            guard b.midY >= 0.14 && b.midY <= maxMidY else { continue }
            candidates.append(RawVehicleDetection(box: b, kind: kind, confidence: obs.confidence))
        }

        // Greedy NMS (IoU >= 0.45)
        let sorted = candidates.sorted { $0.confidence > $1.confidence }
        var kept: [RawVehicleDetection] = []
        for det in sorted {
            let overlaps = kept.contains { boxIoU($0.box, det.box) >= 0.45 }
            if !overlaps {
                kept.append(det)
            }
        }
        return kept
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
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                    bestKind = .car
                }
            } else if motorbikeClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                    bestKind = .motorbike
                }
            } else if bicycleClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                    bestKind = .bicycle
                }
            } else if truckClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                    bestKind = .truck
                }
            } else if busClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                    bestKind = .bus
                }
            } else if nonVehicleRejectTokens.contains(id) {
                if obs.confidence > bestRejectConf {
                    bestRejectConf = obs.confidence
                }
            }
        }

        guard bestVehicleConf >= 0.42 else { return nil }
        if bestRejectConf > 0.35 && bestRejectConf > bestVehicleConf * 0.90 {
            return nil
        }
        return bestKind
    }

    // MARK: - Stage 1C: Self-Calibrating Pinhole + Ground-Plane Distance Fusion
    private func estimateCalibratedDistanceMeters(
        box: CGRect,
        kind: DetectedVehicleType,
        frameW: Double,
        frameH: Double
    ) -> Double {
        let (fNormX, fNormY) = calibrator.focalLengths(frameW: frameW, frameH: frameH)

        // 1. Optical pinhole distance from per-class real-world width
        let widthDistM = (kind.realWidthMeters * fNormX) / max(0.025, Double(box.width))

        // 2. Ground-plane tire-contact distance using auto-calibrated horizonY & mountHeightM
        var rawCamDistM = widthDistM
        let belowHorizon = calibrator.horizonY - Double(box.minY)
        if belowHorizon >= 0.016 && belowHorizon <= 0.48 {
            let groundDistM = (calibrator.mountHeightM * fNormY) / belowHorizon
            if groundDistM >= widthDistM * 0.48 && groundDistM <= widthDistM * 2.05 {
                let groundWeight: Double
                if calibrator.isCalibrated {
                    // Motorbikes have narrower width boxes -> lean more on calibrated ground contact
                    groundWeight = (kind == .motorbike || kind == .bicycle) ? 0.42 : 0.30
                } else {
                    groundWeight = 0.18
                }
                rawCamDistM = widthDistM * (1.0 - groundWeight) + groundDistM * groundWeight
            }
        }

        // Subtract front bumper offset for selected vehicle profile (e.g. Honda City RS = 1.8m)
        let bumperOffsetM = VehicleProfileStore.shared.cameraToBumperMeters
        return max(2.0, min(90.0, rawCamDistM - bumperOffsetM))
    }

    // MARK: - Stage 1D: Zero-Jitter Adaptive Temporal Tracker + Coasting + Online Calibration Feed
    private func updateVehicleTracks(
        with detections: [RawVehicleDetection],
        frameW: Double,
        frameH: Double,
        now: CFTimeInterval,
        egoSpeedKmh: Int
    ) -> [DetectedVehicle] {
        var matchedTrackIndices: Set<Int> = []
        let requiredHits = (coreMLModel != nil) ? 3 : 4

        for det in detections {
            let box = det.box
            let estMeters = estimateCalibratedDistanceMeters(
                box: box,
                kind: det.kind,
                frameW: frameW,
                frameH: frameH
            )
            let normDepth = max(0.06, min(0.86, CGFloat(estMeters) / 72.0))

            var bestIdx: Int? = nil
            var bestScore: CGFloat = 0

            for idx in trackedVehicles.indices where !matchedTrackIndices.contains(idx) {
                let tr = trackedVehicles[idx]
                let iou = boxIoU(tr.box, box)
                let dist = hypot(tr.box.midX - box.midX, tr.box.midY - box.midY)
                if iou >= 0.18 || dist <= 0.14 {
                    let score = iou + max(0, 0.18 - dist)
                    if score > bestScore {
                        bestScore = score
                        bestIdx = idx
                    }
                }
            }

            if let idx = bestIdx {
                matchedTrackIndices.insert(idx)
                var tr = trackedVehicles[idx]

                let moveDelta = hypot(box.midX - tr.box.midX, box.midY - tr.box.midY)
                let alpha: CGFloat
                if moveDelta < 0.012 {
                    alpha = 0.10
                } else if moveDelta < 0.035 {
                    alpha = 0.20
                } else {
                    alpha = 0.34
                }

                let newX = tr.box.origin.x * (1 - alpha) + box.origin.x * alpha
                let newY = tr.box.origin.y * (1 - alpha) + box.origin.y * alpha
                let newW = tr.box.width * (1 - alpha) + box.width * alpha
                let newH = tr.box.height * (1 - alpha) + box.height * alpha

                tr.vx = tr.vx * 0.70 + (newX - tr.box.origin.x) * 0.30
                tr.vy = tr.vy * 0.70 + (newY - tr.box.origin.y) * 0.30
                tr.box = CGRect(x: newX, y: newY, width: newW, height: newH)
                // Exponentially decayed class-vote hysteresis prevents label flickering
                for (k, v) in tr.classScores {
                    tr.classScores[k] = v * 0.78
                }
                tr.classScores[det.kind, default: 0] += det.confidence
                if let winner = tr.classScores.max(by: { $0.value < $1.value })?.key {
                    tr.kind = winner
                }

                let distAlpha = Double(alpha)
                tr.estimatedMeters = tr.estimatedMeters * (1 - distAlpha) + estMeters * distAlpha
                if abs(tr.estimatedMeters - Double(tr.displayedMeters)) >= 0.75 {
                    tr.displayedMeters = max(2, min(90, Int(tr.estimatedMeters.rounded())))
                }
                tr.normalizedDepth = tr.normalizedDepth * (1 - alpha) + normDepth * alpha
                tr.laneOffset = laneOffsetWithHysteresis(midX: tr.box.midX, estimatedBumperMeters: tr.estimatedMeters, frameW: frameW, frameH: frameH, previousLane: tr.laneOffset)
                tr.hits = min(40, tr.hits + 1)
                tr.missed = 0

                // Feed confirmed steady tracks into universal AutoCameraCalibrator
                if tr.hits >= requiredHits {
                    calibrator.observeConfirmedVehicle(
                        box: tr.box,
                        realWidthM: tr.kind.realWidthMeters,
                        frameW: frameW,
                        frameH: frameH
                    )
                    if (now - tr.prevTimestampForFov) >= 0.25 {
                        calibrator.refineExternalFovFromMotion(
                            prevWidth: tr.prevWidthForFov,
                            currWidth: Double(tr.box.width),
                            dtSec: now - tr.prevTimestampForFov,
                            egoSpeedMps: Double(egoSpeedKmh) / 3.6,
                            realWidthM: tr.kind.realWidthMeters,
                            frameW: frameW,
                            frameH: frameH
                        )
                        tr.prevWidthForFov = Double(tr.box.width)
                        tr.prevTimestampForFov = now
                    }
                }

                trackedVehicles[idx] = tr
            } else if trackedVehicles.count < 12 {
                let lane = laneOffsetWithHysteresis(midX: box.midX, estimatedBumperMeters: estMeters, frameW: frameW, frameH: frameH, previousLane: nil)
                let roundedM = max(2, min(90, Int(estMeters.rounded())))
                let newTrack = TrackedVehicle(
                    id: nextTrackId,
                    box: box,
                    kind: det.kind,
                    classScores: [det.kind: det.confidence],
                    vx: 0,
                    vy: 0,
                    prevWidthForFov: Double(box.width),
                    prevTimestampForFov: now,
                    normalizedDepth: normDepth,
                    estimatedMeters: estMeters,
                    displayedMeters: roundedM,
                    laneOffset: lane,
                    hits: 1,
                    missed: 0
                )
                nextTrackId += 1
                trackedVehicles.append(newTrack)
                matchedTrackIndices.insert(trackedVehicles.count - 1)
            }
        }

        // Smooth velocity coasting for briefly missed tracks
        for idx in trackedVehicles.indices where !matchedTrackIndices.contains(idx) {
            var tr = trackedVehicles[idx]
            tr.missed += 1
            if tr.hits >= requiredHits && tr.missed <= 6 {
                let damp: CGFloat = 0.65
                tr.vx *= damp
                tr.vy *= damp
                tr.box.origin.x = max(0, min(1.0 - tr.box.width, tr.box.origin.x + tr.vx))
                tr.box.origin.y = max(0, min(1.0 - tr.box.height, tr.box.origin.y + tr.vy))
            }
            trackedVehicles[idx] = tr
        }

        trackedVehicles.removeAll { tr in
            if tr.hits < requiredHits {
                return tr.missed >= 2
            }
            return tr.missed > 6
        }

        let confirmed = trackedVehicles
            .filter { $0.hits >= requiredHits }
            .map { tr in
                DetectedVehicle(
                    id: tr.id,
                    laneOffset: tr.laneOffset,
                    normalizedDepth: tr.normalizedDepth,
                    estimatedMeters: tr.displayedMeters,
                    visionBox: tr.box,
                    vehicleType: tr.kind
                )
            }

        return deduplicateByLane(confirmed)
    }

    /// Perspective-accurate lane classifier using real-world lateral offset in meters:
    /// lateralM = ((box.midX - 0.5) * camDistM) / fNormX (standard VN lane width ≈ 3.5m).
    private func laneOffsetWithHysteresis(
        midX: CGFloat,
        estimatedBumperMeters: Double,
        frameW: Double,
        frameH: Double,
        previousLane: Int?
    ) -> Int {
        let (fNormX, _) = calibrator.focalLengths(frameW: frameW, frameH: frameH)
        let camDistM = estimatedBumperMeters + VehicleProfileStore.shared.cameraToBumperMeters
        let lateralM = ((Double(midX) - 0.5) * camDistM) / max(0.35, fNormX)
        let halfLane = 1.75   // 3.5m standard lane width
        let hyst = 0.38       // hysteresis prevents flickering near dashed line

        let rawLane: Int
        if lateralM < -(halfLane + 3.5) {
            rawLane = -2
        } else if lateralM < -halfLane {
            rawLane = -1
        } else if lateralM > (halfLane + 3.5) {
            rawLane = 2
        } else if lateralM > halfLane {
            rawLane = 1
        } else {
            rawLane = 0
        }

        guard let prev = previousLane, prev != rawLane else { return rawLane }
        // Require crossing the lane boundary by at least `hyst` meters before switching lanes
        let boundaryM = (Double(prev) + (rawLane > prev ? 0.5 : -0.5)) * 3.5
        if rawLane > prev {
            return (lateralM > boundaryM + hyst) ? rawLane : prev
        } else {
            return (lateralM < boundaryM - hyst) ? rawLane : prev
        }
    }

    private func boxIoU(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        if inter.isNull || inter.isEmpty { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        guard unionArea > 0.0001 else { return 0 }
        return interArea / unionArea
    }

    private func deduplicateByLane(_ items: [DetectedVehicle]) -> [DetectedVehicle] {
        // Keep up to 2 distinct vehicles per lane (separated by >= 7m) so multi-car highways show multiple vehicles
        var grouped: [Int: [DetectedVehicle]] = [:]
        for v in items.sorted(by: { $0.estimatedMeters < $1.estimatedMeters }) {
            var list = grouped[v.laneOffset] ?? []
            if list.count < 2 && !list.contains(where: { abs($0.estimatedMeters - v.estimatedMeters) < 7 }) {
                list.append(v)
                grouped[v.laneOffset] = list
            }
        }
        return grouped.values.flatMap { $0 }
            .sorted { $0.estimatedMeters < $1.estimatedMeters }
            .prefix(6)
            .map { $0 }
    }

    // MARK: - Vietnam Speed Sign Parser (QCVN 41:2019 P.127: Accurate OCR + Dual-Ring Red/White Check)
    private func parseVietnamSpeedSign(_ observations: [VNRecognizedTextObservation], pixelBuffer: CVPixelBuffer) -> Int? {
        for obs in observations {
            guard let cand = obs.topCandidates(1).first, cand.confidence >= 0.50 else { continue }
            let raw = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let digitsOnly = raw.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            guard digitsOnly.count == 2 || digitsOnly.count == 3,
                  let num = Int(digitsOnly),
                  validVnLimits.contains(num) else { continue }

            let fullBox = obs.boundingBox
            guard fullBox.width >= 0.012 && fullBox.width <= 0.25 else { continue }
            guard fullBox.height >= 0.012 && fullBox.height <= 0.22 else { continue }

            if hasVietnamSpeedSignRing(around: fullBox, in: pixelBuffer) {
                return num
            }
        }
        return nil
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
