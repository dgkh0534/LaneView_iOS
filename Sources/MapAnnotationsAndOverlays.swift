import UIKit
import MapKit
import CoreLocation

// MARK: - Map Annotations
/// Waze-style 3D Cyan Chevron User Location Puck (rotates smoothly with GPS heading)
final class WazeChevronPuckView: MKAnnotationView {
    private let haloLayer = CAShapeLayer()
    private let chevronContainer = UIView()
    private let extrudeLayer = CAShapeLayer()
    private let faceLayer = CAShapeLayer()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 58, height: 58)
        centerOffset = .zero
        canShowCallout = false
        displayPriority = .required
        zPriority = .max

        // Soft circular radar halo
        let haloPath = UIBezierPath(ovalIn: CGRect(x: 3, y: 3, width: 52, height: 52))
        haloLayer.path = haloPath.cgPath
        haloLayer.fillColor = UIColor(red: 0/255, green: 180/255, blue: 235/255, alpha: 0.22).cgColor
        layer.addSublayer(haloLayer)

        chevronContainer.frame = bounds
        chevronContainer.backgroundColor = .clear
        chevronContainer.isUserInteractionEnabled = false
        addSubview(chevronContainer)

        // Iconic Waze 3D cyan arrow path pointing UP (north = 0 deg)
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: 29, y: 12))
        arrow.addLine(to: CGPoint(x: 42, y: 39))
        arrow.addQuadCurve(to: CGPoint(x: 38, y: 42), controlPoint: CGPoint(x: 42, y: 42.5))
        arrow.addLine(to: CGPoint(x: 29, y: 36.5))
        arrow.addLine(to: CGPoint(x: 20, y: 42))
        arrow.addQuadCurve(to: CGPoint(x: 16, y: 39), controlPoint: CGPoint(x: 16, y: 42.5))
        arrow.close()

        // 3D bottom extrusion lip
        let lip = arrow.copy() as! UIBezierPath
        lip.apply(CGAffineTransform(translationX: 0, y: 3.0))
        extrudeLayer.path = lip.cgPath
        extrudeLayer.fillColor = UIColor(red: 0/255, green: 132/255, blue: 178/255, alpha: 1).cgColor
        extrudeLayer.shadowColor = UIColor.black.cgColor
        extrudeLayer.shadowOpacity = 0.28
        extrudeLayer.shadowRadius = 4
        extrudeLayer.shadowOffset = CGSize(width: 0, height: 2)
        chevronContainer.layer.addSublayer(extrudeLayer)

        // Top glossy Waze cyan face with crisp white border
        faceLayer.path = arrow.cgPath
        faceLayer.fillColor = UIColor(red: 0/255, green: 200/255, blue: 248/255, alpha: 1).cgColor
        faceLayer.strokeColor = UIColor.white.cgColor
        faceLayer.lineWidth = 2.4
        faceLayer.lineJoin = .round
        chevronContainer.layer.addSublayer(faceLayer)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var lastAppliedRelRad: CGFloat?

    func updateHeading(courseDeg: Double, mapHeadingDeg: Double) {
        guard courseDeg >= 0 else { return }
        let relRad = CGFloat((courseDeg - mapHeadingDeg) * .pi / 180.0)
        if let prev = lastAppliedRelRad, abs(sin(relRad - prev)) < 0.025 && cos(relRad - prev) > 0.99 {
            return
        }
        lastAppliedRelRad = relRad
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
            self.chevronContainer.transform = CGAffineTransform(rotationAngle: relRad)
        }
    }
}

/// Waze-style Checkered Flag Circular Destination Pin
final class WazeDestinationPinView: MKAnnotationView {
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 38, height: 46)
        centerOffset = CGPoint(x: 0, y: -21)
        canShowCallout = true
        displayPriority = .required
        zPriority = .max

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 38, height: 46))
        image = renderer.image { ctx in
            let cg = ctx.cgContext
            // Drop shadow
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.32).cgColor)
            // White outer teardrop pin
            let pin = UIBezierPath()
            pin.addArc(withCenter: CGPoint(x: 19, y: 18), radius: 15.5, startAngle: .pi * 0.22, endAngle: .pi * 0.78, clockwise: false)
            pin.addLine(to: CGPoint(x: 19, y: 43))
            pin.close()
            UIColor.white.setFill()
            pin.fill()

            // Clip inner circle for racing checkerboard
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            let circleRect = CGRect(x: 6.5, y: 5.5, width: 25, height: 25)
            let circle = UIBezierPath(ovalIn: circleRect)
            cg.saveGState()
            circle.addClip()
            UIColor.white.setFill()
            cg.fill(circleRect)
            UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1).setFill()
            let cell: CGFloat = 5.0
            for r in 0..<5 {
                for c in 0..<5 where (r + c) % 2 == 0 {
                    cg.fill(CGRect(x: circleRect.minX + CGFloat(c) * cell, y: circleRect.minY + CGFloat(r) * cell, width: cell, height: cell))
                }
            }
            cg.restoreGState()
            UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.2).setStroke()
            circle.lineWidth = 1
            circle.stroke()
        }
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Waze-style Circular White-Rimmed Alert Badge (Speed Cam / Red-Light Cam / Traffic / Hazard)
final class WazeAlertBadgeView: MKAnnotationView {
    private let bgCircle = UIView()
    private let iconView = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        centerOffset = CGPoint(x: 0, y: -4)
        canShowCallout = true
        displayPriority = .defaultHigh

        bgCircle.frame = bounds
        bgCircle.layer.cornerRadius = 16
        bgCircle.layer.borderWidth = 2.5
        bgCircle.layer.borderColor = UIColor.white.cgColor
        bgCircle.layer.shadowColor = UIColor.black.cgColor
        bgCircle.layer.shadowOpacity = 0.28
        bgCircle.layer.shadowRadius = 4
        bgCircle.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(bgCircle)

        iconView.frame = CGRect(x: 7, y: 7, width: 18, height: 18)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .white
        bgCircle.addSubview(iconView)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(kind: RoadAlertKind) {
        let symCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        switch kind {
        case .speedCam:
            bgCircle.backgroundColor = UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1)
            iconView.image = UIImage(systemName: "camera.metering.center.weighted", withConfiguration: symCfg)
        case .redLightCam:
            bgCircle.backgroundColor = UIColor(red: 255/255, green: 87/255, blue: 34/255, alpha: 1)
            iconView.image = UIImage(systemName: "video.badge.exclamationmark", withConfiguration: symCfg)
        case .trafficLight:
            bgCircle.backgroundColor = UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1)
            iconView.image = UIImage(systemName: "light.beacon.max.fill", withConfiguration: symCfg)
        case .roadwork:
            bgCircle.backgroundColor = UIColor(red: 255/255, green: 112/255, blue: 0/255, alpha: 1)
            iconView.image = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: symCfg)
        case .congestion:
            bgCircle.backgroundColor = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            iconView.image = UIImage(systemName: "car.2.fill", withConfiguration: symCfg)
        }
    }
}

final class DestinationAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?

    init(coordinate: CLLocationCoordinate2D, title: String, subtitle: String) {
        self.coordinate = coordinate
        self.title = title
        self.subtitle = subtitle
        super.init()
    }
}

enum RoadAlertKind: String {
    case speedCam = "Camera phạt nguội"
    case redLightCam = "Camera đèn đỏ"
    case trafficLight = "Đèn đỏ / Giao lộ"
    case roadwork = "Công trình / Rào chắn"
    case congestion = "Ùn tắc giao thông"
}

final class RoadAlertAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let kind: RoadAlertKind
    let title: String?
    let subtitle: String?

    init(coordinate: CLLocationCoordinate2D, kind: RoadAlertKind, subtitle: String) {
        self.coordinate = coordinate
        self.kind = kind
        self.title = kind.rawValue
        self.subtitle = subtitle
        super.init()
    }
}

// MARK: - Intersection Lane Guidance Model
enum TurnIntent {
    case left
    case right
    case straight
    case uTurn
}

final class RoadStructureAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let isBridge: Bool
    let title: String?

    init(coordinate: CLLocationCoordinate2D, isBridge: Bool) {
        self.coordinate = coordinate
        self.isBridge = isBridge
        self.title = isBridge ? "Cầu vượt" : "Hầm chui"
        super.init()
    }
}

enum LaneMarkingStyle {
    case tunnelCasing
    case tunnelDashed
    case bridgeShadow
    case bridgeDeck
    case bridgeHighlight
    case rampGuide
    case solidYellowCenter
    case dashedYellowCenter
    case dashedWhiteLane
}

final class LaneMarkingPolyline: MKPolyline {
    var style: LaneMarkingStyle = .dashedWhiteLane
}

// MARK: - Main Phone ViewController (v1.5.0 — OSM Lane Markings, Driving POIs, Hybrid VN Search)
/// Smooth right-edge fade mask container so long destination names never crowd action buttons.
final class FadingTextContainerView: UIView {
    private let fadeMask = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        fadeMask.colors = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor
        ]
        fadeMask.locations = [0.0, 0.84, 1.0]
        fadeMask.startPoint = CGPoint(x: 0.0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1.0, y: 0.5)
        layer.mask = fadeMask
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fadeMask.frame = bounds
    }
}

final class NavRoutePolyline: MKPolyline {
    var routeIndex: Int = 0
    var isSelected: Bool = true
    var mode: NavigationVehicleMode = .car
}

final class WazeRecentPlaceCell: UITableViewCell {
    static let reuseId = "WazeRecentPlaceCell"

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        let selBg = UIView()
        selBg.backgroundColor = AppTheme.subtleBg.withAlphaComponent(0.75)
        selectedBackgroundView = selBg

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = UIImage(
            systemName: "clock.arrow.circlepath",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        )
        iconView.tintColor = AppTheme.textPrimary
        iconView.contentMode = .scaleAspectFit

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppleFont.sf(17, weight: .bold)
        titleLabel.textColor = AppTheme.textPrimary
        titleLabel.numberOfLines = 2

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = AppleFont.sf(14, weight: .regular)
        subtitleLabel.textColor = AppTheme.textSecondary
        subtitleLabel.numberOfLines = 2

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 3

        contentView.addSubview(iconView)
        contentView.addSubview(textStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(with item: SavedPlaceItem) {
        titleLabel.text = item.name
        let trimmedAddr = item.address.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitleLabel.text = trimmedAddr.isEmpty ? "Địa điểm đã lưu" : trimmedAddr
        subtitleLabel.isHidden = false
    }
}
