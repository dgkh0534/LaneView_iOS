import UIKit
import AVFoundation

/// Compact Apple-style rounded PiP camera preview showing live road feed,
/// auto-calibrated optical horizon guide line, color-coded per-class vehicle boxes
/// (`Xe con`, `Xe máy`, `Xe tải`, `Xe khách`, `Xe đạp`) with distance badges,
/// and long-press to reset camera auto-calibration.
final class AiCameraPipView: UIView {

    private let previewLayer = AVCaptureVideoPreviewLayer()
    private let dashcamVideoLayer = CALayer()
    private let horizonLayer = CAShapeLayer()
    private var dashcamFrameObserver: NSObjectProtocol?
    private let overlayContainerLayer = CALayer()
    private var boxLayers: [CAShapeLayer] = []
    private var badgeLayers: [CATextLayer] = []
    private var signBoxLayers: [CAShapeLayer] = []
    private var signBadgeLayers: [CATextLayer] = []
    private let maxVisibleVehicles = 3
    private let maxVisibleSigns = 3

    private let statusBg = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private var isLandscapeFeed = false
    var onTapToggleCompact: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = UIColor(red: 12/255, green: 18/255, blue: 28/255, alpha: 1)
        layer.cornerRadius = 18
        layer.borderWidth = 1.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        clipsToBounds = true

        previewLayer.session = AdasVisionEngine.shared.captureSession
        previewLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(previewLayer)

        dashcamVideoLayer.contentsGravity = .resizeAspectFill
        dashcamVideoLayer.masksToBounds = true
        dashcamVideoLayer.isHidden = true
        layer.addSublayer(dashcamVideoLayer)

        horizonLayer.fillColor = UIColor.clear.cgColor
        horizonLayer.strokeColor = UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.55).cgColor
        horizonLayer.lineWidth = 1.0
        horizonLayer.lineDashPattern = [4, 3]
        layer.addSublayer(horizonLayer)

        layer.addSublayer(overlayContainerLayer)
        for _ in 0..<maxVisibleVehicles {
            let bl = CAShapeLayer()
            bl.fillColor = UIColor.clear.cgColor
            bl.lineWidth = 1.8
            bl.isHidden = true
            overlayContainerLayer.addSublayer(bl)
            boxLayers.append(bl)

            let tl = CATextLayer()
            tl.contentsScale = UIScreen.main.scale
            tl.fontSize = 8.5
            tl.font = UIFont.systemFont(ofSize: 8.5, weight: .bold)
            tl.alignmentMode = .center
            tl.foregroundColor = UIColor.white.cgColor
            tl.backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.88).cgColor
            tl.cornerRadius = 4
            tl.masksToBounds = true
            tl.isHidden = true
            overlayContainerLayer.addSublayer(tl)
            badgeLayers.append(tl)
        }
        for _ in 0..<maxVisibleSigns {
            let bl = CAShapeLayer()
            bl.fillColor = UIColor.clear.cgColor
            bl.lineWidth = 1.6
            bl.isHidden = true
            overlayContainerLayer.addSublayer(bl)
            signBoxLayers.append(bl)

            let tl = CATextLayer()
            tl.contentsScale = UIScreen.main.scale
            tl.fontSize = 8.0
            tl.font = UIFont.systemFont(ofSize: 8.0, weight: .bold)
            tl.alignmentMode = .center
            tl.foregroundColor = UIColor.white.cgColor
            tl.cornerRadius = 4
            tl.masksToBounds = true
            tl.isHidden = true
            overlayContainerLayer.addSublayer(tl)
            signBadgeLayers.append(tl)
        }

        statusBg.translatesAutoresizingMaskIntoConstraints = false
        statusBg.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        addSubview(statusBg)

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
        statusDot.layer.cornerRadius = 3.5

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        statusLabel.textColor = .white
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.text = "AI Vision"

        statusBg.addSubview(statusDot)
        statusBg.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            statusBg.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBg.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBg.bottomAnchor.constraint(equalTo: bottomAnchor),
            statusBg.heightAnchor.constraint(equalToConstant: 24),

            statusDot.leadingAnchor.constraint(equalTo: statusBg.leadingAnchor, constant: 7),
            statusDot.centerYAnchor.constraint(equalTo: statusBg.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 7),
            statusDot.heightAnchor.constraint(equalToConstant: 7),

            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 5),
            statusLabel.trailingAnchor.constraint(equalTo: statusBg.trailingAnchor, constant: -6),
            statusLabel.centerYAnchor.constraint(equalTo: statusBg.centerYAnchor)
        ])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPressRecalibrate(_:)))
        longPress.minimumPressDuration = 0.8
        addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapResize))
        tap.require(toFail: longPress)
        addGestureRecognizer(tap)

        dashcamFrameObserver = NotificationCenter.default.addObserver(
            forName: DashcamStreamEngine.frameDidUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshDashcamFrameLayer()
        }
    }

    deinit {
        if let obs = dashcamFrameObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func refreshDashcamFrameLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if AppTheme.useWifiDashcam, let img = DashcamStreamEngine.shared.latestPreviewImage, let cg = img.cgImage {
            dashcamVideoLayer.contents = cg
            dashcamVideoLayer.isHidden = false
            isLandscapeFeed = (img.size.width >= img.size.height)
        } else {
            dashcamVideoLayer.contents = nil
            dashcamVideoLayer.isHidden = true
        }
        CATransaction.commit()
    }

    @objc private func handleTapResize() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onTapToggleCompact?()
    }

    func updateOrientation(_ orientation: UIInterfaceOrientation) {
        let angle: CGFloat
        switch orientation {
        case .landscapeRight:
            angle = 0
            isLandscapeFeed = true
        case .landscapeLeft:
            angle = 180
            isLandscapeFeed = true
        case .portraitUpsideDown:
            angle = 270
            isLandscapeFeed = false
        default:
            angle = 90
            isLandscapeFeed = false
        }
        if let conn = previewLayer.connection, conn.isVideoRotationAngleSupported(angle) {
            conn.videoRotationAngle = angle
        }
    }

    @objc private func handleLongPressRecalibrate(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        AdasVisionEngine.shared.resetCameraCalibration()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
        dashcamVideoLayer.frame = bounds
        horizonLayer.frame = bounds
        overlayContainerLayer.frame = bounds
        for bl in boxLayers {
            bl.frame = bounds
        }
        for bl in signBoxLayers {
            bl.frame = bounds
        }
    }

    private func color(for type: DetectedVehicleType, isDanger: Bool) -> UIColor {
        if isDanger {
            return UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.96)
        }
        switch type {
        case .car:
            return UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95) // Cyan
        case .motorbike:
            return UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.95) // Emerald
        case .truck:
            return UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.95) // Amber/Orange
        case .bus:
            return UIColor(red: 168/255, green: 85/255, blue: 247/255, alpha: 0.95) // Purple
        case .bicycle:
            return UIColor(red: 20/255, green: 184/255, blue: 166/255, alpha: 0.95) // Teal
        }
    }

    private func mappedLayerRect(for visionBox: CGRect) -> CGRect {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return .zero }

        let videoAspect: CGFloat = isLandscapeFeed ? (16.0 / 9.0) : (9.0 / 16.0)
        let viewAspect = w / h

        let scaledW: CGFloat
        let scaledH: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat

        if viewAspect > videoAspect {
            scaledW = w
            scaledH = w / videoAspect
            offsetX = 0
            offsetY = (h - scaledH) * 0.5
        } else {
            scaledH = h
            scaledW = h * videoAspect
            offsetX = (w - scaledW) * 0.5
            offsetY = 0
        }

        return CGRect(
            x: offsetX + visionBox.origin.x * scaledW,
            y: offsetY + (1.0 - visionBox.origin.y - visionBox.height) * scaledH,
            width: visionBox.width * scaledW,
            height: visionBox.height * scaledH
        )
    }

    func update(with snapshot: TelemetrySnapshot) {
        if let thermalTxt = snapshot.thermalStatusLabel, !snapshot.fcwWarning && !snapshot.pedestrianWarning {
            statusLabel.text = thermalTxt
            statusDot.backgroundColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        } else {
            statusLabel.text = snapshot.aiStatusText
            statusDot.backgroundColor = snapshot.fcwWarning
                ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
                : (snapshot.thermalStatusLabel != nil
                    ? UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
                    : (snapshot.aiCameraCalibrated
                        ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                        : UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Subtle auto-calibrated optical horizon line
        let hRect = mappedLayerRect(for: CGRect(x: 0, y: snapshot.aiHorizonY, width: 1, height: 0.001))
        let hy = max(6, min(bounds.height - 28, hRect.minY))
        let hPath = UIBezierPath()
        hPath.move(to: CGPoint(x: 6, y: hy))
        hPath.addLine(to: CGPoint(x: bounds.width - 6, y: hy))
        horizonLayer.path = hPath.cgPath
        horizonLayer.strokeColor = snapshot.aiCameraCalibrated
            ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.45).cgColor
            : UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.55).cgColor

        let vehicles = Array(snapshot.detectedVehicles.prefix(maxVisibleVehicles))
        for idx in 0..<maxVisibleVehicles {
            let bl = boxLayers[idx]
            let badge = badgeLayers[idx]

            if idx < vehicles.count {
                let car = vehicles[idx]
                let isDanger = (car.laneOffset == 0 && snapshot.fcwWarning)
                let boxColor = color(for: car.vehicleType, isDanger: isDanger)
                let rect = mappedLayerRect(for: car.visionBox)

                bl.strokeColor = boxColor.cgColor
                bl.path = UIBezierPath(roundedRect: rect, cornerRadius: 4).cgPath
                bl.isHidden = false

                let labelText = "\(car.vehicleType.shortLabel) \(car.estimatedMeters)m"
                badge.string = labelText
                let bw: CGFloat = min(bounds.width - 6, max(48, CGFloat(labelText.count) * 5.0 + 10))
                let bh: CGFloat = 13
                let bx = max(2, min(bounds.width - bw - 2, rect.midX - bw * 0.5))
                let by = max(2, rect.minY - bh - 2)
                badge.frame = CGRect(x: bx, y: by, width: bw, height: bh)
                badge.backgroundColor = isDanger
                    ? UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.92).cgColor
                    : boxColor.withAlphaComponent(0.86).cgColor
                badge.isHidden = false
            } else {
                bl.isHidden = true
                badge.isHidden = true
            }
        }

        let signs = Array(snapshot.detectedSigns.prefix(maxVisibleSigns))
        for idx in 0..<maxVisibleSigns {
            let bl = signBoxLayers[idx]
            let badge = signBadgeLayers[idx]
            if idx < signs.count {
                let s = signs[idx]
                let signColor: UIColor = s.category == 2
                    ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.96)
                    : (s.category == 1
                        ? UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.96)
                        : UIColor(red: 37/255, green: 99/255, blue: 235/255, alpha: 0.96))
                let rect = mappedLayerRect(for: s.visionBox)
                bl.strokeColor = signColor.cgColor
                bl.path = UIBezierPath(roundedRect: rect, cornerRadius: 3).cgPath
                bl.isHidden = false

                let shortText: String
                if case .speedLimit(let v) = s.kind {
                    shortText = "\(v) km/h"
                } else if case .minSpeedLimit(let v) = s.kind {
                    shortText = "Tối thiểu \(v)"
                } else if s.kind == .stop {
                    shortText = "STOP"
                } else {
                    shortText = s.label.count > 14 ? String(s.label.prefix(13)) + "…" : s.label
                }
                badge.string = shortText
                let bw: CGFloat = min(bounds.width - 6, max(38, CGFloat(shortText.count) * 4.8 + 8))
                let bh: CGFloat = 12
                let bx = max(2, min(bounds.width - bw - 2, rect.midX - bw * 0.5))
                let by = max(2, rect.minY - bh - 2)
                badge.frame = CGRect(x: bx, y: by, width: bw, height: bh)
                badge.backgroundColor = signColor.withAlphaComponent(0.90).cgColor
                badge.isHidden = false
            } else {
                bl.isHidden = true
                badge.isHidden = true
            }
        }

        CATransaction.commit()
    }
}
