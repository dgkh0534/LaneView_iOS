import UIKit
import AVFoundation

/// Compact Apple-style rounded PiP camera preview showing live road feed,
/// real-time detected vehicle bounding boxes, and AI status footer.
final class AiCameraPipView: UIView {

    private let previewLayer = AVCaptureVideoPreviewLayer()
    private let boxLayer = CAShapeLayer()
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

        boxLayer.fillColor = UIColor.clear.cgColor
        boxLayer.strokeColor = UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95).cgColor
        boxLayer.lineWidth = 2.0
        layer.addSublayer(boxLayer)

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
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
        boxLayer.frame = bounds
    }

    func update(with snapshot: TelemetrySnapshot) {
        statusLabel.text = snapshot.aiStatusText
        statusDot.backgroundColor = snapshot.fcwWarning
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)

        boxLayer.strokeColor = snapshot.fcwWarning
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.95).cgColor
            : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95).cgColor

        let path = UIBezierPath()
        let w = bounds.width
        let h = bounds.height
        for car in snapshot.detectedVehicles {
            let b = car.visionBox
            let rect = CGRect(
                x: b.origin.x * w,
                y: (1.0 - b.origin.y - b.height) * h,
                width: b.width * w,
                height: b.height * h
            )
            path.append(UIBezierPath(roundedRect: rect, cornerRadius: 4))
        }
        boxLayer.path = path.cgPath
    }
}
