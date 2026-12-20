import Foundation
import AVFoundation
import Vision
import CoreML
import UIKit

/// On-device Apple Neural Engine AI Vision Engine for LaneView Pro (v1.5.3 — iPhone 16 Pro / A18 Pro).
/// - Captures 720p back camera frames throttled to ~10 fps for cool windshield thermals.
/// - Stage 1 (Two-Stage Vehicle Verification):
///     1A) Candidate proposals via CoreML YOLO (if bundled) or Apple Vision Objectness Saliency
///         constrained to the forward road corridor.
///     1B) Per-candidate Apple Neural Engine `VNClassifyImageRequest` verification requiring real
///         vehicle taxonomy labels (car, vehicle, truck, bus, motorcycle, etc.) to eliminate false
///         positives on non-vehicles (keyboards, dashboards, signs, buildings).
///     1C) Multi-frame temporal tracker (`hits >= 3` confirmation, EMA `alpha = 0.22` box & distance
///         smoothing, lane hysteresis, and `missed <= 4` coasting grace) for rock-steady ADAS 3D rendering.
/// - Stage 2 (VN Speed Sign Reader): Apple Vision fast OCR on roadside sign ROI + red-ring color
///   verification (VN QCVN 41:2019 P.127) + 2-frame debounce.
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

    // Optional CoreML detector (automatically used if YOLO11n.mlmodelc is bundled in future)
    private var coreMLModel: VNCoreMLModel?

    // Multi-frame temporal vehicle tracker state
    private struct TrackedVehicle {
        let id: Int
        var box: CGRect
        var normalizedDepth: CGFloat
        var estimatedMeters: Double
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

    // Apple Vision VNClassifyImageRequest taxonomy identifiers for real road vehicles
    private let vehicleClassTokens: Set<String> = [
        "car", "vehicle", "automobile", "sedan", "suv", "truck", "bus", "van", "minivan",
        "taxi", "cab", "pickup", "motorcycle", "motorbike", "scooter", "motor_vehicle",
        "land_vehicle", "wheeled_vehicle", "coupe", "hatchback", "limousine", "jeep",
        "ambulance", "police_van", "fire_engine", "tractor", "trailer", "sports_car",
        "convertible", "station_wagon", "recreational_vehicle", "moving_van", "tow_truck",
        "school_bus", "trolleybus", "moped", "bicycle", "transport", "traffic"
    ]

    // Strong non-vehicle indoor/office tokens to reject accidental desk/keyboard false triggers
    private let nonVehicleIndoorTokens: Set<String> = [
        "keyboard", "computer_keyboard", "laptop", "notebook_computer", "computer",
        "monitor", "screen", "television", "desk", "furniture", "indoor", "room",
        "electronics", "mouse", "document", "text", "hand", "finger", "person", "face"
    ]

    private override init() {
        super.init()
        loadOptionalCoreMLModel()
    }

    private func loadOptionalCoreMLModel() {
        let candidateNames = ["YOLO11n", "YOLOv8n", "VehicleDetector"]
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
                $0.aiStatusText = self.coreMLModel != nil ? "AI YOLO + Biển báo" : "AI Vision đang quét"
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

    // MARK: - Frame Processing (~10 fps Two-Stage Vehicle Detection, ~4 fps Sign OCR)
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRunning, !isProcessingFrame else { return }
        let now = CACurrentMediaTime()
        if now - lastFrameTimestamp < 0.095 { return } // ~10 fps thermal-safe cap
        lastFrameTimestamp = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        isProcessingFrame = true
        defer { isProcessingFrame = false }

        let runSignOcr = (now - lastSignTimestamp) >= 0.25
        if runSignOcr { lastSignTimestamp = now }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var stage1Requests: [VNRequest] = []

        var rawVerifiedBoxes: [CGRect] = []
        var saliencyCandidates: [CGRect] = []
        var recognizedLimit: Int? = nil

        // 1A. Vehicle Candidate Proposal
        if let mlModel = coreMLModel {
            let mlReq = VNCoreMLRequest(model: mlModel) { req, _ in
                if let objs = req.results as? [VNRecognizedObjectObservation] {
                    rawVerifiedBoxes = self.extractCoreMLBoxes(objs)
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
            salReq.regionOfInterest = CGRect(x: 0.08, y: 0.24, width: 0.84, height: 0.48)
            stage1Requests.append(salReq)
        }

        // 2. Vietnam Speed Limit Sign Recognition (Upper-Right & Upper-Center roadside ROI)
        if runSignOcr {
            let ocrReq = VNRecognizeTextRequest { req, _ in
                if let obs = req.results as? [VNRecognizedTextObservation] {
                    recognizedLimit = self.parseVietnamSpeedSign(obs, pixelBuffer: pixelBuffer)
                }
            }
            ocrReq.recognitionLevel = .fast
            ocrReq.usesLanguageCorrection = false
            ocrReq.minimumTextHeight = 0.035
            ocrReq.regionOfInterest = CGRect(x: 0.20, y: 0.48, width: 0.78, height: 0.44)
            stage1Requests.append(ocrReq)
        }

        do {
            try handler.perform(stage1Requests)
        } catch {
            return
        }

        // 1B. Two-Stage Neural Engine Vehicle Classifier Verification (eliminates non-vehicles like keyboards/walls)
        if coreMLModel == nil && !saliencyCandidates.isEmpty {
            let topCandidates = Array(saliencyCandidates.prefix(4))
            var classifyReqs: [VNRequest] = []
            var verifiedFlags = Array(repeating: false, count: topCandidates.count)

            for (idx, box) in topCandidates.enumerated() {
                let padded = paddedROI(for: box)
                let clsReq = VNClassifyImageRequest { req, _ in
                    if let obs = req.results as? [VNClassificationObservation] {
                        verifiedFlags[idx] = self.isVerifiedVehicleClassification(obs)
                    }
                }
                clsReq.regionOfInterest = padded
                classifyReqs.append(clsReq)
            }

            if !classifyReqs.isEmpty {
                do {
                    try handler.perform(classifyReqs)
                } catch {
                    // Leave verifiedFlags false on error
                }
                for (idx, ok) in verifiedFlags.enumerated() where ok {
                    rawVerifiedBoxes.append(topCandidates[idx])
                }
            }
        }

        // 1C. Multi-Frame Temporal Tracking & EMA Smoothing (rock-steady, zero wild jitter)
        let stableVehicles = updateVehicleTracks(with: rawVerifiedBoxes)

        // 3. Evaluate Forward Collision Warning (FCW) on confirmed center-lane lead vehicle
        let egoSpeed = TelemetryStore.shared.snapshot.speedKmh ?? 0
        var fcw = false
        if let lead = stableVehicles.first(where: { $0.laneOffset == 0 }) {
            let curW = lead.visionBox.width
            if smoothedCenterWidth == 0 {
                smoothedCenterWidth = curW
                prevCenterWidth = curW
            } else {
                prevCenterWidth = smoothedCenterWidth
                smoothedCenterWidth = smoothedCenterWidth * 0.72 + curW * 0.28
            }
            let growth = smoothedCenterWidth - prevCenterWidth
            if egoSpeed >= 18 && lead.estimatedMeters <= 12 && growth > 0.012 {
                fcw = true
            }
        } else {
            smoothedCenterWidth = 0
            prevCenterWidth = 0
        }

        // 4. Debounce Recognized Speed Sign (2 confirmations within 2.2s)
        var confirmedLimit: Int? = nil
        if let val = recognizedLimit {
            let nowDate = Date()
            if val == candidateSignValue && nowDate.timeIntervalSince(lastSignCandidateTime) <= 2.2 {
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

        TelemetryStore.shared.update { snap in
            snap.detectedVehicles = stableVehicles
            snap.fcwWarning = fcw
            if let limit = confirmedLimit {
                snap.speedLimitKmh = limit
                snap.speedLimitFromSign = true
                snap.speedLimitSource = "Biển báo AI"
                snap.lastSignTime = Date()
                snap.aiStatusText = "Biển báo: \(limit) km/h"
            } else if !stableVehicles.isEmpty {
                let nearest = stableVehicles.map { $0.estimatedMeters }.min() ?? 0
                snap.aiStatusText = "Phát hiện \(stableVehicles.count) xe • ~\(nearest)m"
            } else {
                snap.aiStatusText = "AI Vision đang quét"
            }
        }
    }

    // MARK: - Stage 1A/1B: Candidate Extraction & Neural Engine Vehicle Classification
    private func extractCoreMLBoxes(_ observations: [VNRecognizedObjectObservation]) -> [CGRect] {
        let vehicleLabels: Set<String> = ["car", "truck", "bus", "motorcycle", "motorbike", "van", "suv"]
        var boxes: [CGRect] = []
        for obs in observations where obs.confidence >= 0.40 {
            guard let top = obs.labels.first, vehicleLabels.contains(top.identifier.lowercased()) else { continue }
            let b = obs.boundingBox
            guard b.midY >= 0.26 && b.midY <= 0.74 else { continue }
            boxes.append(b)
        }
        return boxes
    }

    private func extractSaliencyCandidateBoxes(_ boxes: [VNRectangleObservation]) -> [CGRect] {
        var result: [CGRect] = []
        for obs in boxes {
            let b = obs.boundingBox
            let fullBox = CGRect(
                x: 0.08 + b.origin.x * 0.84,
                y: 0.24 + b.origin.y * 0.48,
                width: b.width * 0.84,
                height: b.height * 0.48
            )
            // Strict geometric bounds inside the forward driving road corridor
            guard fullBox.width >= 0.065 && fullBox.width <= 0.50 else { continue }
            guard fullBox.height >= 0.050 && fullBox.height <= 0.40 else { continue }
            guard fullBox.midY >= 0.26 && fullBox.midY <= 0.74 else { continue }
            let aspect = fullBox.width / max(0.001, fullBox.height)
            guard aspect >= 0.70 && aspect <= 2.40 else { continue }
            result.append(fullBox)
        }
        // Prioritize larger (closer) road candidates
        return result.sorted { ($0.width * $0.height) > ($1.width * $1.height) }
    }

    private func paddedROI(for box: CGRect) -> CGRect {
        let padX = box.width * 0.16
        let padY = box.height * 0.16
        let minX = max(0.0, box.origin.x - padX)
        let minY = max(0.0, box.origin.y - padY)
        let maxX = min(1.0, box.maxX + padX)
        let maxY = min(1.0, box.maxY + padY)
        return CGRect(x: minX, y: minY, width: max(0.02, maxX - minX), height: max(0.02, maxY - minY))
    }

    private func isVerifiedVehicleClassification(_ observations: [VNClassificationObservation]) -> Bool {
        var bestVehicleConf: Float = 0
        var bestNonVehicleConf: Float = 0

        for obs in observations.prefix(24) {
            if obs.confidence < 0.08 { break }
            let id = obs.identifier.lowercased()
            if vehicleClassTokens.contains(id) {
                if obs.confidence > bestVehicleConf {
                    bestVehicleConf = obs.confidence
                }
            } else if nonVehicleIndoorTokens.contains(id) {
                if obs.confidence > bestNonVehicleConf {
                    bestNonVehicleConf = obs.confidence
                }
            }
        }

        // Require clear vehicle classification >= 0.22 and reject strong indoor/keyboard scenes
        if bestVehicleConf < 0.22 { return false }
        if bestNonVehicleConf > 0.45 && bestNonVehicleConf > bestVehicleConf + 0.20 {
            return false
        }
        return true
    }

    // MARK: - Stage 1C: Multi-Frame Temporal Tracker + EMA Smoother
    private func updateVehicleTracks(with boxes: [CGRect]) -> [DetectedVehicle] {
        var matchedTrackIndices: Set<Int> = []
        let alpha: CGFloat = 0.22

        for box in boxes {
            let rawCamDistM = 2.2 / max(0.03, Double(box.width))
            let bumperOffsetM = VehicleProfileStore.shared.cameraToBumperMeters
            let estMeters = max(2.0, min(85.0, rawCamDistM - bumperOffsetM))
            let normDepth = max(0.08, min(0.82, CGFloat(estMeters) / 70.0))

            var bestIdx: Int? = nil
            var bestScore: CGFloat = 0

            for idx in trackedVehicles.indices where !matchedTrackIndices.contains(idx) {
                let tr = trackedVehicles[idx]
                let iou = boxIoU(tr.box, box)
                let dist = hypot(tr.box.midX - box.midX, tr.box.midY - box.midY)
                if iou >= 0.20 || dist <= 0.16 {
                    let score = iou + max(0, 0.20 - dist)
                    if score > bestScore {
                        bestScore = score
                        bestIdx = idx
                    }
                }
            }

            if let idx = bestIdx {
                matchedTrackIndices.insert(idx)
                var tr = trackedVehicles[idx]
                tr.box = CGRect(
                    x: tr.box.origin.x * (1 - alpha) + box.origin.x * alpha,
                    y: tr.box.origin.y * (1 - alpha) + box.origin.y * alpha,
                    width: tr.box.width * (1 - alpha) + box.width * alpha,
                    height: tr.box.height * (1 - alpha) + box.height * alpha
                )
                tr.estimatedMeters = tr.estimatedMeters * Double(1 - alpha) + estMeters * Double(alpha)
                tr.normalizedDepth = tr.normalizedDepth * (1 - alpha) + normDepth * alpha
                tr.laneOffset = laneOffsetWithHysteresis(midX: tr.box.midX, previousLane: tr.laneOffset)
                tr.hits = min(30, tr.hits + 1)
                tr.missed = 0
                trackedVehicles[idx] = tr
            } else if trackedVehicles.count < 8 {
                let lane = laneOffsetWithHysteresis(midX: box.midX, previousLane: nil)
                let newTrack = TrackedVehicle(
                    id: nextTrackId,
                    box: box,
                    normalizedDepth: normDepth,
                    estimatedMeters: estMeters,
                    laneOffset: lane,
                    hits: 1,
                    missed: 0
                )
                nextTrackId += 1
                trackedVehicles.append(newTrack)
                matchedTrackIndices.insert(trackedVehicles.count - 1)
            }
        }

        // Increment missed counter for unmatched tracks and drop stale ones
        for idx in trackedVehicles.indices where !matchedTrackIndices.contains(idx) {
            trackedVehicles[idx].missed += 1
        }
        trackedVehicles.removeAll { tr in
            // Drop unconfirmed tracks immediately after 1 miss; coast confirmed tracks up to 4 frames
            if tr.hits < 3 {
                return tr.missed >= 2
            }
            return tr.missed > 4
        }

        // Emit only confirmed tracks (hits >= 3), deduplicated to closest 1 per lane (max 3 vehicles)
        let confirmed = trackedVehicles
            .filter { $0.hits >= 3 }
            .map { tr in
                DetectedVehicle(
                    id: tr.id,
                    laneOffset: tr.laneOffset,
                    normalizedDepth: tr.normalizedDepth,
                    estimatedMeters: max(2, min(85, Int(tr.estimatedMeters.rounded()))),
                    visionBox: tr.box
                )
            }

        return deduplicateByLane(confirmed)
    }

    private func laneOffsetWithHysteresis(midX: CGFloat, previousLane: Int?) -> Int {
        guard let prev = previousLane else {
            if midX < 0.37 { return -1 }
            if midX > 0.63 { return 1 }
            return 0
        }
        switch prev {
        case -1:
            return midX > 0.42 ? 0 : -1
        case 1:
            return midX < 0.58 ? 0 : 1
        default:
            if midX < 0.33 { return -1 }
            if midX > 0.67 { return 1 }
            return 0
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
        var byLane: [Int: DetectedVehicle] = [:]
        for v in items {
            if let existing = byLane[v.laneOffset] {
                if v.estimatedMeters < existing.estimatedMeters {
                    byLane[v.laneOffset] = v
                }
            } else {
                byLane[v.laneOffset] = v
            }
        }
        return Array(byLane.values).sorted { $0.laneOffset < $1.laneOffset }
    }

    // MARK: - Vietnam Speed Sign Parser (OCR + Red-Border Ring Verification)
    private func parseVietnamSpeedSign(_ observations: [VNRecognizedTextObservation], pixelBuffer: CVPixelBuffer) -> Int? {
        for obs in observations {
            guard let cand = obs.topCandidates(1).first, cand.confidence >= 0.55 else { continue }
            let digits = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard digits.count == 2 || digits.count == 3,
                  let num = Int(digits),
                  validVnLimits.contains(num) else { continue }

            let b = obs.boundingBox
            let fullBox = CGRect(
                x: 0.20 + b.origin.x * 0.78,
                y: 0.48 + b.origin.y * 0.44,
                width: b.width * 0.78,
                height: b.height * 0.44
            )
            if hasRedBorderRing(around: fullBox, in: pixelBuffer) {
                return num
            }
        }
        return nil
    }

    private func hasRedBorderRing(around normBox: CGRect, in pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cx = normBox.midX * CGFloat(width)
        let cy = (1.0 - normBox.midY) * CGFloat(height)
        let rx = max(10, normBox.width * CGFloat(width) * 0.85)
        let ry = max(10, normBox.height * CGFloat(height) * 0.95)

        var redHits = 0
        let sampleCount = 16
        for i in 0..<sampleCount {
            let angle = (CGFloat(i) / CGFloat(sampleCount)) * (.pi * 2.0)
            let sx = Int((cx + cos(angle) * rx).rounded())
            let sy = Int((cy + sin(angle) * ry).rounded())
            guard sx >= 0 && sx < width && sy >= 0 && sy < height else { continue }
            let offset = sy * bytesPerRow + sx * 4
            let b = Int(ptr[offset])
            let g = Int(ptr[offset + 1])
            let r = Int(ptr[offset + 2])
            if r > 125 && r > g + 42 && r > b + 42 {
                redHits += 1
            }
        }
        return redHits >= 4
    }
}
