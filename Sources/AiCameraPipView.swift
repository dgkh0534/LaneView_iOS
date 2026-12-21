import UIKit
import AVFoundation

/// Compact Apple-style rounded PiP camera preview showing live road feed,
/// auto-calibrated optical horizon guide line, aspect-fill aligned vehicle boxes with
/// distance badges, and long-press to reset camera auto-calibration.
final class AiCameraPipView: UIView {

    private let previewLayer = AVCaptureVideoPreviewLayer()
    private let horizonLayer = CAShapeLayer()
    private let boxLayer = CAShapeLayer()
    private let badgeContainerLayer = CALayer()
    private var badgeLayers: [CATextLayer] = []
    private let statusBg = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()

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

        horizonLayer.fillColor = UIColor.clear.cgColor
        horizonLayer.strokeColor = UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.55).cgColor
        horizonLayer.lineWidth = 1.0
        horizonLayer.lineDashPattern = [4, 3]
        layer.addSublayer(horizonLayer)

        boxLayer.fillColor = UIColor.clear.cgColor
        boxLayer.strokeColor = UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95).cgColor
        boxLayer.lineWidth = 2.0
        layer.addSublayer(boxLayer)

        layer.addSublayer(badgeContainerLayer)
        for _ in 0..<3 {
            let tl = CATextLayer()
            tl.contentsScale = UIScreen.main.scale
            tl.fontSize = 9.5
            tl.font = UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            tl.alignmentMode = .center
            tl.foregroundColor = UIColor.white.cgColor
            tl.backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.85).cgColor
            tl.cornerRadius = 4
            tl.masksToBounds = true
            tl.isHidden = true
            badgeContainerLayer.addSublayer(tl)
            badgeLayers.append(tl)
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
        horizonLayer.frame = bounds
        boxLayer.frame = bounds
        badgeContainerLayer.frame = bounds
    }

    /// Maps a Vision normalized bottom-left rect to exact pixel coordinates inside the
    /// `.resizeAspectFill` 9:16 portrait preview layer.
    private func mappedLayerRect(for visionBox: CGRect) -> CGRect {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return .zero }

        let videoAspect: CGFloat = 9.0 / 16.0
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
        statusLabel.text = snapshot.aiStatusText
        statusDot.backgroundColor = snapshot.fcwWarning
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : (snapshot.aiCameraCalibrated
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                : UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1))

        let strokeColor = snapshot.fcwWarning
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.95).cgColor
            : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95).cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Draw subtle auto-calibrated optical horizon line
        let hRect = mappedLayerRect(for: CGRect(x: 0, y: snapshot.aiHorizonY, width: 1, height: 0.001))
        let hy = max(6, min(bounds.height - 28, hRect.minY))
        let hPath = UIBezierPath()
        hPath.move(to: CGPoint(x: 6, y: hy))
        hPath.addLine(to: CGPoint(x: bounds.width - 6, y: hy))
        horizonLayer.path = hPath.cgPath
        horizonLayer.strokeColor = snapshot.aiCameraCalibrated
            ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.45).cgColor
            : UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.55).cgColor

        boxLayer.strokeColor = strokeColor
        let path = UIBezierPath()

        for (idx, car) in snapshot.detectedVehicles.prefix(3).enumerated() {
            let rect = mappedLayerRect(for: car.visionBox)
            path.append(UIBezierPath(roundedRect: rect, cornerRadius: 4))

            if idx < badgeLayers.count {
                let badge = badgeLayers[idx]
                badge.string = "\(car.estimatedMeters)m"
                let bw: CGFloat = 32
                let bh: CGFloat = 13
                let bx = max(2, min(bounds.width - bw - 2, rect.midX - bw * 0.5))
                let by = max(2, rect.minY - bh - 2)
                badge.frame = CGRect(x: bx, y: by, width: bw, height: bh)
                badge.backgroundColor = (car.laneOffset == 0 && snapshot.fcwWarning)
                    ? UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.92).cgColor
                    : UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.86).cgColor
                badge.isHidden = false
            }
        }

        if snapshot.detectedVehicles.count < badgeLayers.count {
            for idx in snapshot.detectedVehicles.count..<badgeLayers.count {
                badgeLayers[idx].isHidden = true
            }
        }

        boxLayer.path = path.cgPath
        CATransaction.commit()
    }
}
