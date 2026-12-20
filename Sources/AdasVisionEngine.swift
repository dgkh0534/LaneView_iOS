import Foundation
import AVFoundation
import Vision
import CoreML
import UIKit

/// On-device Apple Neural Engine AI Vision Engine for LaneView Pro (iPhone 16 Pro / A18 Pro).
/// - Captures 720p back camera frames throttled to ~12 fps for cool windshield thermals.
/// - Stage 1 (Vehicle Detection): Uses bundled CoreML YOLO model if present, otherwise Apple Vision
///   Neural Engine Objectness Saliency constrained to the driving road corridor with temporal smoothing.
/// - Stage 2 (VN Speed Sign Reader): Uses Apple Vision fast OCR on the roadside sign ROI + red-ring
///   color verification (VN QCVN 41:2019 P.127) + 2-frame debounce to prevent false positives.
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

    // Temporal smoothing state
    private var smoothedCenterWidth: CGFloat = 0
    private var prevCenterWidth: CGFloat = 0
    private var candidateSignValue: Int?
    private var candidateSignCount: Int = 0
    private var lastSignCandidateTime: Date = .distantPast

    private let validVnLimits: Set<Int> = [30, 40, 50, 60, 70, 80, 90, 100, 120]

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
            self.smoothedCenterWidth = 0
            self.prevCenterWidth = 0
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

        // Optimize camera for driving: continuous auto-focus & low thermal 24fps sensor cap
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

    // MARK: - Frame Processing (~12 fps Vehicle Detection, ~4 fps Sign OCR)
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRunning, !isProcessingFrame else { return }
        let now = CACurrentMediaTime()
        if now - lastFrameTimestamp < 0.085 { return } // ~11-12 fps thermal-safe cap
        lastFrameTimestamp = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        isProcessingFrame = true
        defer { isProcessingFrame = false }

        let runSignOcr = (now - lastSignTimestamp) >= 0.25
        if runSignOcr { lastSignTimestamp = now }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var requests: [VNRequest] = []

        var detectedVehicles: [DetectedVehicle] = []
        var recognizedLimit: Int? = nil

        // 1. Vehicle Detection Request
        if let mlModel = coreMLModel {
            let mlReq = VNCoreMLRequest(model: mlModel) { req, _ in
                if let objs = req.results as? [VNRecognizedObjectObservation] {
                    detectedVehicles = self.parseCoreMLVehicles(objs)
                }
            }
            mlReq.imageCropAndScaleOption = .scaleFill
            requests.append(mlReq)
        } else {
            let salReq = VNGenerateObjectnessBasedSaliencyImageRequest { req, _ in
                if let obs = req.results?.first as? VNSaliencyImageObservation,
                   let boxes = obs.salientObjects {
                    detectedVehicles = self.parseSaliencyVehicles(boxes)
                }
            }
            // Focus strictly on the forward road corridor (exclude sky and car hood)
            salReq.regionOfInterest = CGRect(x: 0.08, y: 0.24, width: 0.84, height: 0.48)
            requests.append(salReq)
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
            // Roadside sign zone (upper half, favoring right & overhead gantry)
            ocrReq.regionOfInterest = CGRect(x: 0.20, y: 0.48, width: 0.78, height: 0.44)
            requests.append(ocrReq)
        }

        do {
            try handler.perform(requests)
        } catch {
            return
        }

        // 3. Evaluate Forward Collision Warning (FCW) on center-lane lead vehicle
        let egoSpeed = TelemetryStore.shared.snapshot.speedKmh ?? 0
        var fcw = false
        if let lead = detectedVehicles.first(where: { $0.laneOffset == 0 }) {
            let curW = lead.visionBox.width
            if smoothedCenterWidth == 0 {
                smoothedCenterWidth = curW
                prevCenterWidth = curW
            } else {
                prevCenterWidth = smoothedCenterWidth
                smoothedCenterWidth = smoothedCenterWidth * 0.65 + curW * 0.35
            }
            let growth = smoothedCenterWidth - prevCenterWidth
            if egoSpeed >= 18 && lead.estimatedMeters <= 12 && growth > 0.012 {
                fcw = true
            }
        } else {
            smoothedCenterWidth = 0
            prevCenterWidth = 0
        }

        // 4. Debounce Recognized Speed Sign (2 confirmations within 2s)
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
            snap.detectedVehicles = detectedVehicles
            snap.fcwWarning = fcw
            if let limit = confirmedLimit {
                snap.speedLimitKmh = limit
                snap.speedLimitFromSign = true
                snap.lastSignTime = Date()
                snap.aiStatusText = "Biển báo: \(limit) km/h"
            } else if !detectedVehicles.isEmpty {
                let nearest = detectedVehicles.map { $0.estimatedMeters }.min() ?? 0
                snap.aiStatusText = "Phát hiện \(detectedVehicles.count) xe • ~\(nearest)m"
            } else {
                snap.aiStatusText = "AI Vision đang quét"
            }
        }
    }

    // MARK: - Vehicle Parsers
    private func parseCoreMLVehicles(_ observations: [VNRecognizedObjectObservation]) -> [DetectedVehicle] {
        let vehicleLabels: Set<String> = ["car", "truck", "bus", "motorcycle", "motorbike", "van", "suv"]
        var result: [DetectedVehicle] = []
        var nextId = 1
        for obs in observations where obs.confidence >= 0.35 {
            guard let top = obs.labels.first, vehicleLabels.contains(top.identifier.lowercased()) else { continue }
            if let v = makeVehicle(id: nextId, box: obs.boundingBox) {
                result.append(v)
                nextId += 1
            }
        }
        return deduplicateByLane(result)
    }

    private func parseSaliencyVehicles(_ boxes: [VNRectangleObservation]) -> [DetectedVehicle] {
        var result: [DetectedVehicle] = []
        var nextId = 1
        for obs in boxes {
            let b = obs.boundingBox
            // Map ROI-relative coordinates back to full frame
            let fullBox = CGRect(
                x: 0.08 + b.origin.x * 0.84,
                y: 0.24 + b.origin.y * 0.48,
                width: b.width * 0.84,
                height: b.height * 0.48
            )
            // Filter out noise or giant sky/road blobs
            guard fullBox.width >= 0.055 && fullBox.width <= 0.52 else { continue }
            guard fullBox.height >= 0.045 && fullBox.height <= 0.42 else { continue }
            let aspect = fullBox.width / max(0.001, fullBox.height)
            guard aspect >= 0.65 && aspect <= 2.6 else { continue }

            if let v = makeVehicle(id: nextId, box: fullBox) {
                result.append(v)
                nextId += 1
            }
        }
        return deduplicateByLane(result)
    }

    private func makeVehicle(id: Int, box: CGRect) -> DetectedVehicle? {
        let cx = box.midX
        let laneOffset: Int
        if cx < 0.37 {
            laneOffset = -1
        } else if cx > 0.63 {
            laneOffset = 1
        } else {
            laneOffset = 0
        }

        // Monocular pinhole distance approximation for ~1.8m sedan width on iPhone 16 Pro Wide lens
        let estM = max(4, min(85, Int((2.2 / max(0.03, Double(box.width))).rounded())))
        // Map estimated distance (4m..70m) to normalized ADAS depth (0.08 near .. 0.82 horizon)
        let normDepth = max(0.08, min(0.82, CGFloat(estM) / 70.0))

        return DetectedVehicle(
            id: id,
            laneOffset: laneOffset,
            normalizedDepth: normDepth,
            estimatedMeters: estM,
            visionBox: box
        )
    }

    private func deduplicateByLane(_ items: [DetectedVehicle]) -> [DetectedVehicle] {
        var byLane: [Int: DetectedVehicle] = [:]
        for v in items {
            if let existing = byLane[v.laneOffset] {
                // Keep closest vehicle in each lane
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

            // Convert ROI box to full normalized frame box
            let b = obs.boundingBox
            let fullBox = CGRect(
                x: 0.20 + b.origin.x * 0.78,
                y: 0.48 + b.origin.y * 0.44,
                width: b.width * 0.78,
                height: b.height * 0.44
            )
            // Verify red circular border surrounding the digits (Vietnam P.127 speed sign)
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

        // Vision coordinates have origin at bottom-left; CVPixelBuffer has origin at top-left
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
            // Crisp red ring criterion: strong red channel dominating green & blue
            if r > 125 && r > g + 42 && r > b + 42 {
                redHits += 1
            }
        }
        // Require at least 4 of 16 ring perimeter samples to be red
        return redHits >= 4
    }
}
