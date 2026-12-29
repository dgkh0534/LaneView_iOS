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

        // Crisp white circular 3D puck disc with slate rim & soft drop shadow
        let haloPath = UIBezierPath(ovalIn: CGRect(x: 6, y: 6, width: 46, height: 46))
        haloLayer.path = haloPath.cgPath
        haloLayer.fillColor = UIColor.white.withAlphaComponent(0.97).cgColor
        haloLayer.strokeColor = UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.55).cgColor
        haloLayer.lineWidth = 2.0
        haloLayer.shadowColor = UIColor.black.cgColor
        haloLayer.shadowOpacity = 0.28
        haloLayer.shadowRadius = 5
        haloLayer.shadowOffset = CGSize(width: 0, height: 2)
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

/// Lane-Calibrated Purple Navigation Route Renderer (`1.72m` real-world lane width + crisp white directional flow chevrons!)
/// Fits strictly inside a single SuperMap HD traffic lane so white/yellow lane dividers stay visible on both sides,
/// and clearly shows progressive S-curve lane changes into turn lanes!
final class NavRoutePolylineRenderer: MKOverlayRenderer {
    private let navPolyline: NavRoutePolyline
    private let mapPoints: [MKMapPoint]

    init(polyline: NavRoutePolyline) {
        self.navPolyline = polyline
        let count = polyline.pointCount
        let ptr = polyline.points()
        var pts: [MKMapPoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            pts.append(ptr[i])
        }
        self.mapPoints = pts
        super.init(overlay: polyline)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard mapPoints.count >= 2 else { return }

        let midCoord = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate
        let clampedLat = max(-75.0, min(75.0, midCoord.latitude))
        let mpA = MKMapPoint(CLLocationCoordinate2D(latitude: clampedLat, longitude: midCoord.longitude))
        let mpB = MKMapPoint(CLLocationCoordinate2D(latitude: clampedLat + 0.0001, longitude: midCoord.longitude))
        let ptA = point(for: mpA)
        let ptB = point(for: mpB)
        let ptsPerMeter = CGFloat(hypot(ptB.x - ptA.x, ptB.y - ptA.y) / 11.132)
        guard ptsPerMeter > 0.00001 else { return }

        let invZoom = 1.0 / max(1e-6, zoomScale)
        let zoomLevel = log2(max(1e-9, Double(zoomScale) * MKMapSize.world.width / 256.0))

        // Clip check with generous padding
        let paddedRect = mapRect.insetBy(dx: -mapRect.width * 0.35, dy: -mapRect.height * 0.35)
        var polyBounds = MKMapRect(x: mapPoints[0].x, y: mapPoints[0].y, width: 0, height: 0)
        var anyInside = paddedRect.contains(mapPoints[0])
        for i in 1..<mapPoints.count {
            if !anyInside && paddedRect.contains(mapPoints[i]) { anyInside = true }
            polyBounds = polyBounds.union(MKMapRect(x: mapPoints[i].x, y: mapPoints[i].y, width: 0, height: 0))
        }
        guard anyInside || polyBounds.intersects(paddedRect) else { return }

        let cgPts = mapPoints.map { point(for: $0) }
        let path = CGMutablePath()
        path.move(to: cgPts[0])
        if cgPts.count >= 3 {
            let cornerMax = 4.5 * ptsPerMeter
            for i in 1..<(cgPts.count - 1) {
                let prev = cgPts[i - 1]
                let curr = cgPts[i]
                let next = cgPts[i + 1]
                let d1 = hypot(curr.x - prev.x, curr.y - prev.y)
                let d2 = hypot(next.x - curr.x, next.y - curr.y)
                let r = min(cornerMax, d1 * 0.35, d2 * 0.35)
                if r > 0.5 {
                    let pIn = CGPoint(x: curr.x - (curr.x - prev.x) * (r / d1), y: curr.y - (curr.y - prev.y) * (r / d1))
                    let pOut = CGPoint(x: curr.x + (next.x - curr.x) * (r / d2), y: curr.y + (next.y - curr.y) * (r / d2))
                    path.addLine(to: pIn)
                    path.addQuadCurve(to: pOut, control: curr)
                } else {
                    path.addLine(to: curr)
                }
            }
            path.addLine(to: cgPts[cgPts.count - 1])
        } else {
            for i in 1..<cgPts.count {
                path.addLine(to: cgPts[i])
            }
        }

        let isMoto = (navPolyline.mode == .motorbike)
        if !navPolyline.isSelected {
            // Unselected alternate route: slim, clean translucent lavender ribbon
            let altW = max(3.2 * invZoom, min(7.0 * invZoom, 1.35 * ptsPerMeter))
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(UIColor(red: 139/255, green: 92/255, blue: 246/255, alpha: 0.44).cgColor)
            ctx.setLineWidth(altW)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        // Selected Active Route: calibrated `1.66m` real-world lane width (~55% of a 3.0m lane!)
        // Clamped to `[4.0pt .. 10.2pt]` on screen so it stays bold at overview zoom AND fits strictly inside 1 lane at street zoom!
        let minScreenPt: CGFloat = 4.0 * invZoom
        let maxScreenPt: CGFloat = 10.2 * invZoom
        let coreWidth = max(minScreenPt, min(maxScreenPt, 1.66 * ptsPerMeter))
        let casingWidth = coreWidth + max(1.3 * invZoom, min(2.6 * invZoom, 0.38 * ptsPerMeter))

        // Urban 3D Emerald-Green Navigation Ribbon (100% pixel-locked to MKMapView road lane)
        let casingColor = isMoto
            ? UIColor(red: 4/255, green: 108/255, blue: 78/255, alpha: 0.98).cgColor
            : UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.98).cgColor
        let coreColor = isMoto
            ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.99).cgColor
            : UIColor(red: 34/255, green: 197/255, blue: 124/255, alpha: 0.99).cgColor
        let sheenColor = isMoto
            ? UIColor(red: 110/255, green: 231/255, blue: 183/255, alpha: 0.52).cgColor
            : UIColor(red: 134/255, green: 239/255, blue: 172/255, alpha: 0.48).cgColor

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // 1. Crisp deep-violet / deep-emerald outer casing
        ctx.setStrokeColor(casingColor)
        ctx.setLineWidth(casingWidth)
        ctx.addPath(path)
        ctx.strokePath()

        // 2. Vibrant Waze/GOFA Purple (`#8B5CF6`) / Motorbike Emerald (`#10B981`) inner lane ribbon
        ctx.setStrokeColor(coreColor)
        ctx.setLineWidth(coreWidth)
        ctx.addPath(path)
        ctx.strokePath()

        // 2B. Subtle glossy center sheen so 3D lane trajectory looks crisp and dimensional
        ctx.setStrokeColor(sheenColor)
        ctx.setLineWidth(coreWidth * 0.34)
        ctx.addPath(path)
        ctx.strokePath()

        // 3. Crisp White Directional Lane-Flow Chevrons (`❯`) every 17m along the lane & lane-change S-curves (Z14.0+)
        if zoomLevel >= 13.8 && coreWidth >= 3.0 * invZoom {
            let spacing = max(12.0 * invZoom, 12.5 * ptsPerMeter)
            let chevHalfW = coreWidth * 0.32
            let chevLen = coreWidth * 0.36
            let chevStroke = max(1.05 * invZoom, coreWidth * 0.205)

            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(chevStroke)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            var walked: CGFloat = 0
            var nextMark: CGFloat = spacing * 0.55
            for i in 0..<(cgPts.count - 1) {
                let a = cgPts[i]
                let b = cgPts[i + 1]
                let dx = b.x - a.x
                let dy = b.y - a.y
                let segLen = hypot(dx, dy)
                if segLen < 1e-4 { continue }

                while nextMark <= walked + segLen {
                    let frac = (nextMark - walked) / segLen
                    let px = a.x + frac * dx
                    let py = a.y + frac * dy
                    let mp = mapPoint(for: CGPoint(x: px, y: py))
                    if paddedRect.contains(mp) {
                        let ux = dx / segLen
                        let uy = dy / segLen
                        let nx = -uy
                        let ny = ux
                        let tip = CGPoint(x: px + ux * (chevLen * 0.55), y: py + uy * (chevLen * 0.55))
                        let tailL = CGPoint(x: px - ux * (chevLen * 0.45) + nx * chevHalfW, y: py - uy * (chevLen * 0.45) + ny * chevHalfW)
                        let tailR = CGPoint(x: px - ux * (chevLen * 0.45) - nx * chevHalfW, y: py - uy * (chevLen * 0.45) - ny * chevHalfW)
                        ctx.beginPath()
                        ctx.move(to: tailL)
                        ctx.addLine(to: tip)
                        ctx.addLine(to: tailR)
                        ctx.strokePath()
                    }
                    nextMark += spacing
                }
                walked += segLen
            }
        }

        ctx.restoreGState()
    }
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
